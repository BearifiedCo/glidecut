import XCTest
@testable import Glidecut

final class RecordingLimitTests: XCTestCase {
    func testStopIsOnlyOfferedOnceTheWriterHasStarted() {
        for phase: Studio.Phase in [.ready, .starting, .finishing, .opening] {
            let state = RecordingIndicator(phase: phase, elapsed: 75)
            XCTAssertFalse(state.canStop)
            XCTAssertFalse(state.title.contains("REC"))
            XCTAssertFalse(state.title.contains("Stop"))
            XCTAssertFalse(state.label.isEmpty)
        }
        XCTAssertEqual(RecordingIndicator(phase: .ready, elapsed: 0).label, "Not recording")
        XCTAssertEqual(RecordingIndicator(phase: .finishing, elapsed: 15).title, "Saving…")
        let preview = RecordingIndicator(phase: .ready, elapsed: 29, monitoring: true)
        XCTAssertEqual(preview.title, "Preview")
        XCTAssertTrue(preview.label.contains("Not recording"))
        XCTAssertFalse(preview.canStop)
        let live = RecordingIndicator(phase: .recording, elapsed: 75.3)
        XCTAssertTrue(live.canStop)
        XCTAssertEqual(live.title, "REC 01:15  Stop")
        XCTAssertTrue(RecordingIndicator(phase: .recording, elapsed: -1).title.contains("00:00"))
        XCTAssertTrue(RecordingIndicator(phase: .recording, elapsed: 3661).label.contains("1:01:01"))
    }

    @MainActor
    func testQuitBeforeFirstStartupStepCancelsAndWaitsForCleanup() async {
        let quit = RecordingQuit()
        var events: [String] = []
        let task = quit.beginStartup {
            do {
                try Task.checkCancellation()
                XCTFail("Capture must not start after Quit")
            } catch {
                events.append("cleanup")
                XCTAssertTrue(quit.startFailed(cancelled: error is CancellationError, needsRecovery: false))
            }
        }
        XCTAssertTrue(quit.handle(phase: .starting, stop: { XCTFail("No writer yet") },
                                  reply: { events.append($0 ? "quit" : "stay") }))
        XCTAssertTrue(task.isCancelled)
        XCTAssertTrue(events.isEmpty)
        await task.value
        XCTAssertEqual(events, ["cleanup", "quit"])
        XCTAssertFalse(quit.stopIfPending { XCTFail("Stale stop") })
    }

    @MainActor
    func testQuitAsWriterStartsStopsOnceBeforeTrackingAndWaitsForSave() async {
        let quit = RecordingQuit()
        var events: [String] = []
        let task = quit.beginStartup {
            // Model a successful writer callback already queued at Quit.
            if quit.stopIfPending({ events.append("stop") }) { return }
            XCTFail("Should not start tracking or minimize")
        }
        XCTAssertTrue(quit.handle(phase: .starting, stop: { XCTFail("No writer yet") },
                                  reply: { events.append($0 ? "quit" : "stay") }))
        await task.value
        XCTAssertEqual(events, ["stop"])
        XCTAssertTrue(quit.handle(phase: .finishing, stop: { XCTFail("Already stopping") },
                                  reply: { _ in XCTFail("Duplicate reply") }))
        XCTAssertTrue(quit.complete(saved: true, warning: nil))
        XCTAssertEqual(events, ["stop", "quit"])
    }

    @MainActor
    func testFailedOrPartialStartKeepsRecoveryAvailable() {
        let quit = RecordingQuit()
        var replies: [Bool] = []
        for (cancelled, recovery) in [(false, false), (true, true), (false, true)] {
            XCTAssertTrue(quit.handle(phase: .starting, stop: { XCTFail("No writer yet") },
                                      reply: { replies.append($0) }))
            XCTAssertFalse(quit.startFailed(cancelled: cancelled, needsRecovery: recovery))
        }
        XCTAssertEqual(replies, [false, false, false])
    }

    @MainActor
    func testOnlyCapturePhasesDeferTerminationAndRecordingStopsOnce() {
        let quit = RecordingQuit()
        var stops = 0
        var replies: [Bool] = []
        for phase: Studio.Phase in [.opening, .ready] {
            XCTAssertFalse(quit.handle(phase: phase, stop: { stops += 1 }, reply: { replies.append($0) }))
        }
        XCTAssertFalse(quit.stopIfPending { stops += 1 })
        for phase: Studio.Phase in [.recording, .recording, .finishing] {
            XCTAssertTrue(quit.handle(phase: phase, stop: { stops += 1 }, reply: { replies.append($0) }))
        }
        XCTAssertEqual(stops, 1)
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(quit.complete(saved: true, warning: nil))
        XCTAssertEqual(replies, [true])
    }

    @MainActor
    func testQuitWaitsForSaveAndRepliesOnce() {
        let pending = RecordingQuit()
        XCTAssertFalse(pending.complete(saved: true, warning: nil))
        var replies: [Bool] = []
        pending.request { replies.append($0) }
        pending.request { _ in XCTFail("Duplicate Dock quit replaced the pending reply") }
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(pending.complete(saved: true, warning: nil))
        XCTAssertFalse(pending.complete(saved: true, warning: nil))
        XCTAssertEqual(replies, [true])
    }

    @MainActor
    func testQuitLeavesRecoveryVisibleOnMissingMovieOrSidecarWarning() {
        let pending = RecordingQuit()
        var replies: [Bool] = []
        pending.request { replies.append($0) }
        XCTAssertFalse(pending.complete(saved: false, warning: nil))
        pending.request { replies.append($0) }
        XCTAssertFalse(pending.complete(saved: true, warning: "Could not save cursor data"))
        XCTAssertEqual(replies, [false, false])
    }

    func testElapsedWriterTimeCountsTowardLimit() {
        XCTAssertNil(RecordingLimit.off.remaining(elapsed: 100))
        XCTAssertEqual(RecordingLimit.halfMinute.remaining(elapsed: 2.5), .seconds(27.5))
        XCTAssertEqual(RecordingLimit.minute.remaining(elapsed: 65), .zero)
        XCTAssertEqual(RecordingLimit.minute.remaining(elapsed: -1), .seconds(60))
    }

    @MainActor
    func testDisabledLimitSchedulesNothing() {
        let task = RecordingLimit.schedule(after: nil) {
            XCTFail("An unlimited recording should not stop automatically")
        }
        XCTAssertNil(task)
    }

    @MainActor
    func testLimitStopsOnceAfterInterval() async throws {
        let delay = Duration.milliseconds(5)
        let start = ContinuousClock.now
        var stops = 0
        let task = try XCTUnwrap(RecordingLimit.schedule(after: delay) {
            XCTAssertGreaterThanOrEqual(start.duration(to: ContinuousClock.now), delay)
            stops += 1
        })
        XCTAssertEqual(stops, 0)
        await task.value
        XCTAssertEqual(stops, 1)
    }

    @MainActor
    func testImmediateCancellationPreventsStop() async throws {
        let task = try XCTUnwrap(RecordingLimit.schedule(after: .milliseconds(1)) {
            XCTFail("Cancelled limit stopped the recording")
        })
        task.cancel()
        await task.value
    }

    @MainActor
    func testCancelledLimitDoesNotAffectNextRecording() async throws {
        var stopped: [Int] = []
        let first = try XCTUnwrap(RecordingLimit.schedule(after: .milliseconds(1)) { stopped.append(1) })
        first.cancel()
        let second = try XCTUnwrap(RecordingLimit.schedule(after: .milliseconds(2)) { stopped.append(2) })
        await first.value
        await second.value
        XCTAssertEqual(stopped, [2])
    }
}
