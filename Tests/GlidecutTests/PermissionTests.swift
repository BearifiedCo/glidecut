import AppKit
import AVFoundation
import XCTest
@testable import Glidecut

final class PermissionTests: XCTestCase {
    @MainActor
    private enum FakeAccess: CaptureAccess {
        static var screenAuthorized = false
        static var microphoneStatus = AVAuthorizationStatus.notDetermined
        static var cameraStatus = AVAuthorizationStatus.notDetermined
        static var cameraRequests = 0
        static var screenRequests = 0
        static var micRequests = 0
        static var discoveries = 0
        static var holdResponses = false
        static var holdDiscoveries = false
        static var pendingScreen: [CheckedContinuation<Bool, Never>] = []
        static var pendingDiscoveries: [CheckedContinuation<[CaptureSource], Error>] = []
        static var pendingMic: [CheckedContinuation<Bool, Never>] = []
        static var pendingCamera: [CheckedContinuation<Bool, Never>] = []
        static var replies = 0

        static func reset() {
            for request in pendingScreen + pendingMic + pendingCamera { request.resume(returning: false) }
            for discovery in pendingDiscoveries { discovery.resume(throwing: CancellationError()) }
            pendingScreen = []
            pendingDiscoveries = []
            holdDiscoveries = false
            pendingMic = []
            pendingCamera = []
            holdResponses = false
            replies = 0
            screenAuthorized = false
            microphoneStatus = .notDetermined
            cameraStatus = .notDetermined
            cameraRequests = 0
            screenRequests = 0
            micRequests = 0
            discoveries = 0
        }

        static func requestScreen() async -> Bool {
            screenRequests += 1
            if holdResponses {
                return await withCheckedContinuation { pendingScreen.append($0) }
            }
            return screenAuthorized
        }

        static func requestMicrophone() async -> Bool {
            micRequests += 1
            if holdResponses {
                defer { replies += 1 }
                return await withCheckedContinuation { pendingMic.append($0) }
            }
            return microphoneStatus == .authorized
        }

        static func requestCamera() async -> Bool {
            cameraRequests += 1
            if holdResponses {
                defer { replies += 1 }
                return await withCheckedContinuation { pendingCamera.append($0) }
            }
            return cameraStatus == .authorized
        }

        static func discover() async throws -> [CaptureSource] {
            discoveries += 1
            if holdDiscoveries {
                return try await withCheckedThrowingContinuation { pendingDiscoveries.append($0) }
            }
            return []
        }
    }

    func testRecordingSpaceGuardReservesRoomToSaveAndAllowsUnknownCapacity() async throws {
        let folder = FileManager.default.temporaryDirectory
        let reserve = RecordingSpace.reserve
        for (bytes, expected) in [(UInt64?(0), true), (reserve - 1, true), (reserve, false), (nil, false)] {
            let guardrail = RecordingSpace(directory: folder, available: { url in
                XCTAssertEqual(url, folder)
                return bytes
            })
            let low = try await guardrail.isLow()
            XCTAssertEqual(low, expected)
        }
        let low = RecordingSpace(directory: folder, available: { _ in 0 })
        try await low.waitForLowSpace(interval: .milliseconds(1))
        let monitor = Task { try await low.waitForLowSpace() }
        monitor.cancel()
        do {
            try await monitor.value
            XCTFail("Stopped recordings should cancel the disk check")
        } catch is CancellationError {}
    }

    @MainActor
    func testSilentTakeDoesNotPrepareUnusedInputs() async {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        let browser = SourceBrowser(access: FakeAccess.self)
        let devices = InputDevices(center: NotificationCenter()) {
            XCTFail("Silent recording should not scan for input devices")
            return (InputOptions(), InputOptions())
        }
        let inputs = LiveInputs(devices: devices)
        for _ in 0..<3 {
            XCTAssertFalse(browser.camera || browser.microphone || browser.systemAudio)
            XCTAssertTrue(browser.trackCursor)
            XCTAssertTrue(inputs.ready(for: browser))
            await inputs.previewCamera(id: inputs.cameraSelection(for: browser))
            await inputs.previewAudio(for: browser)
            await inputs.prepareToRecord(for: browser)
            browser.disarmInputs()
            await inputs.shutdown()
            XCTAssertNil(inputs.activeCamera)
            XCTAssertNil(inputs.monitor)
        }
        XCTAssertEqual(FakeAccess.screenRequests + FakeAccess.cameraRequests + FakeAccess.micRequests, 0)
    }

    @MainActor
    func testPreflightStillChecksDevicesWhenMicrophoneEnabled() async {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.microphoneStatus = .authorized
        let browser = SourceBrowser(access: FakeAccess.self)
        browser.setMicrophone(true)
        var scans = 0
        let inputs = LiveInputs(devices: InputDevices(center: NotificationCenter()) {
            scans += 1
            return (InputOptions(), InputOptions())
        })
        await inputs.prepareToRecord(for: browser)
        XCTAssertEqual(scans, 1)
        XCTAssertFalse(inputs.ready(for: browser))
        XCTAssertNil(inputs.activeCamera)
        XCTAssertNil(inputs.monitor)
    }

    @MainActor
    func testSettingsGrantRefreshesWhileScreenDialogIsStillPending() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let prompt = Task { await browser.refresh(request: true) }
        try await waitUntil { FakeAccess.pendingScreen.count == 1 }
        XCTAssertTrue(browser.requested)
        XCTAssertTrue(browser.requestingScreen)
        XCTAssertFalse(browser.loading)
        FakeAccess.holdResponses = false
        await browser.refresh(request: true)
        XCTAssertEqual(FakeAccess.screenRequests, 1)
        XCTAssertTrue(browser.requestingScreen)
        FakeAccess.screenAuthorized = true
        await browser.updateAccess()
        XCTAssertTrue(browser.authorized)
        XCTAssertFalse(browser.requestingScreen)
        XCTAssertFalse(browser.loading)
        XCTAssertEqual(browser.revision, 1)
        // The original callback can report a stale denial long after activation.
        FakeAccess.pendingScreen.removeFirst().resume(returning: false)
        await prompt.value
        XCTAssertTrue(browser.authorized)
        XCTAssertTrue(browser.requested)
        XCTAssertEqual(FakeAccess.discoveries, 1)
    }

    @MainActor
    func testDelayedScreenDenialThenRetryUsesCurrentAuthorization() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let denied = Task { await browser.refresh(request: true) }
        try await waitUntil { FakeAccess.pendingScreen.count == 1 }
        await browser.updateAccess()
        FakeAccess.pendingScreen.removeFirst().resume(returning: false)
        await denied.value
        XCTAssertTrue(browser.requested)
        XCTAssertFalse(browser.requestingScreen)
        XCTAssertFalse(browser.authorized)
        XCTAssertFalse(browser.loading)
        XCTAssertEqual(FakeAccess.discoveries, 0)
        let retry = Task { await browser.refresh(request: true) }
        try await waitUntil { FakeAccess.pendingScreen.count == 1 }
        FakeAccess.screenAuthorized = true
        FakeAccess.pendingScreen.removeFirst().resume(returning: true)
        await retry.value
        XCTAssertTrue(browser.authorized)
        XCTAssertFalse(browser.requestingScreen)
        XCTAssertEqual(FakeAccess.discoveries, 1)
    }

    @MainActor
    func testCancelledScreenRequestDoesNotApplyLateGrantOrBlockRecheck() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let prompt = Task { await browser.refresh(request: true) }
        try await waitUntil { FakeAccess.pendingScreen.count == 1 }
        prompt.cancel()
        try await waitUntil { !browser.requestingScreen }
        XCTAssertTrue(browser.requested)
        XCTAssertFalse(browser.loading)
        FakeAccess.screenAuthorized = true
        FakeAccess.pendingScreen.removeFirst().resume(returning: true)
        await prompt.value
        XCTAssertEqual(FakeAccess.discoveries, 0)
        await browser.refresh()
        XCTAssertTrue(browser.authorized)
        XCTAssertEqual(FakeAccess.discoveries, 1)
    }

    @MainActor
    func testOpeningExampleRetiresScreenRequestUntilReturningToRecorder() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let studio = Studio(browser: browser)
        let prompt = Task { await browser.refresh(request: true) }
        try await waitUntil { FakeAccess.pendingScreen.count == 1 }
        XCTAssertTrue(browser.requestingScreen)

        let example = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Assets/Example.mov")
        studio.open(example)
        XCTAssertFalse(browser.requestingScreen)
        try await waitUntil { studio.phase == .ready }
        XCTAssertEqual(studio.editor?.url, example, studio.message ?? "")

        // A button task queued just before the example opened cannot ask again.
        await studio.refreshSources(request: true)
        XCTAssertEqual(FakeAccess.screenRequests, 1)
        // The system dialog outlives the recorder view and its button task.
        FakeAccess.screenAuthorized = true
        await studio.recheckAccess()
        XCTAssertEqual(FakeAccess.discoveries, 0)
        FakeAccess.pendingScreen.removeFirst().resume(returning: true)
        await prompt.value
        XCTAssertFalse(browser.requestingScreen)
        XCTAssertFalse(browser.loading)
        XCTAssertEqual(browser.revision, 0)
        XCTAssertEqual(FakeAccess.discoveries, 0)

        studio.back()
        await studio.refreshSources()
        XCTAssertTrue(browser.authorized)
        XCTAssertFalse(browser.loading)
        XCTAssertEqual(browser.revision, 1)
        XCTAssertEqual(FakeAccess.discoveries, 1)
        XCTAssertEqual(FakeAccess.screenRequests, 1)
    }

    @MainActor
    func testLeavingRecorderDiscardsLateDiscoverySuccessAndFailure() async throws {
        for fails in [false, true] {
            FakeAccess.reset()
            defer { FakeAccess.reset() }
            FakeAccess.screenAuthorized = true
            FakeAccess.holdDiscoveries = true
            let browser = SourceBrowser(access: FakeAccess.self)
            let listing = Task { await browser.refresh() }
            try await waitUntil { FakeAccess.pendingDiscoveries.count == 1 }
            XCTAssertTrue(browser.loading)
            browser.disarmInputs()
            XCTAssertFalse(browser.loading)

            let reply = FakeAccess.pendingDiscoveries.removeFirst()
            if fails {
                reply.resume(throwing: CocoaError(.fileReadUnknown))
            } else {
                reply.resume(returning: [])
            }
            await listing.value
            XCTAssertFalse(browser.loading)
            XCTAssertNil(browser.problem)
            XCTAssertEqual(browser.revision, 0)
            XCTAssertEqual(FakeAccess.discoveries, 1)
        }
    }

    @MainActor
    func testLateDiscoveryFromPreviousSetupCannotFinishFreshRefresh() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.screenAuthorized = true
        FakeAccess.holdDiscoveries = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let old = Task { await browser.refresh() }
        try await waitUntil { FakeAccess.pendingDiscoveries.count == 1 }
        browser.disarmInputs()
        XCTAssertFalse(browser.loading)
        let fresh = Task { await browser.refresh() }
        try await waitUntil { FakeAccess.pendingDiscoveries.count == 2 }

        FakeAccess.pendingDiscoveries.removeFirst().resume(throwing: CocoaError(.fileReadUnknown))
        await old.value
        XCTAssertTrue(browser.loading)
        XCTAssertNil(browser.problem)
        XCTAssertEqual(browser.revision, 0)
        FakeAccess.pendingDiscoveries.removeFirst().resume(returning: [])
        await fresh.value
        XCTAssertFalse(browser.loading)
        XCTAssertNil(browser.problem)
        XCTAssertEqual(browser.revision, 1)
        XCTAssertEqual(FakeAccess.discoveries, 2)
    }

    @MainActor
    func testNewListingSurvivesCancelledDiscoveryAndLateError() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.screenAuthorized = true
        FakeAccess.holdDiscoveries = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let stale = Task { await browser.refresh() }
        try await waitUntil { FakeAccess.pendingDiscoveries.count == 1 }
        stale.cancel()
        try await waitUntil { !browser.loading }
        let latest = Task { await browser.updateAccess() }
        try await waitUntil { FakeAccess.pendingDiscoveries.count == 2 }
        FakeAccess.pendingDiscoveries.removeFirst().resume(throwing: CocoaError(.userCancelled))
        await stale.value
        XCTAssertTrue(browser.loading)
        XCTAssertNil(browser.problem)
        FakeAccess.pendingDiscoveries.removeFirst().resume(returning: [])
        await latest.value
        XCTAssertFalse(browser.loading)
        XCTAssertEqual(browser.revision, 1)
    }

    @MainActor
    func testRevocationInvalidatesPendingDiscovery() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.screenAuthorized = true
        FakeAccess.holdDiscoveries = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let listing = Task { await browser.refresh() }
        try await waitUntil { FakeAccess.pendingDiscoveries.count == 1 }
        FakeAccess.screenAuthorized = false
        await browser.updateAccess()
        XCTAssertFalse(browser.loading)
        XCTAssertFalse(browser.authorized)
        FakeAccess.pendingDiscoveries.removeFirst().resume(returning: [])
        await listing.value
        XCTAssertFalse(browser.authorized)
        XCTAssertEqual(browser.revision, 0)
        XCTAssertNil(browser.problem)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the simulated permission or editor transition")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testCancellingBeforeRequestsStartDoesNotPrompt() async {
        FakeAccess.reset()
        let browser = SourceBrowser(access: FakeAccess.self)
        browser.setMicrophone(true)
        browser.setCamera(true)
        browser.disarmInputs()
        await Task.yield()
        XCTAssertFalse(browser.requestingMic)
        XCTAssertFalse(browser.requestingCamera)
        XCTAssertEqual(FakeAccess.micRequests, 0)
        XCTAssertEqual(FakeAccess.cameraRequests, 0)
    }

    @MainActor
    func testLateGrantCannotOverrideRetryOrCancelTheOtherInput() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        browser.setMicrophone(true)
        browser.setCamera(true)
        try await waitUntil { FakeAccess.pendingMic.count == 1 && FakeAccess.pendingCamera.count == 1 }
        browser.setMicrophone(false)
        XCTAssertFalse(browser.requestingMic)
        XCTAssertTrue(browser.requestingCamera)
        browser.setMicrophone(true)
        XCTAssertTrue(browser.requestingMic)
        // The current authorization can change while the original dialog
        // still has a stale approval queued for delivery.
        FakeAccess.microphoneStatus = .denied
        FakeAccess.cameraStatus = .authorized
        FakeAccess.pendingMic.removeFirst().resume(returning: true)
        FakeAccess.pendingCamera.removeFirst().resume(returning: true)
        try await waitUntil { FakeAccess.replies == 2 && !browser.requestingCamera && !browser.requestingMic }
        XCTAssertTrue(browser.camera)
        XCTAssertFalse(browser.microphone)
        XCTAssertTrue(browser.micDenied)
        XCTAssertEqual(FakeAccess.micRequests, 1)
        XCTAssertEqual(FakeAccess.cameraRequests, 1)
    }

    @MainActor
    func testRepeatedRearmSharesOnePendingPromptPerDevice() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        browser.setCamera(true)
        browser.setMicrophone(true)
        try await waitUntil { FakeAccess.pendingMic.count == 1 && FakeAccess.pendingCamera.count == 1 }
        for _ in 0..<3 {
            browser.disarmInputs()
            XCTAssertFalse(browser.requestingMic || browser.requestingCamera)
            browser.setMicrophone(true)
            browser.setCamera(true)
            await Task.yield()
            XCTAssertTrue(browser.requestingMic && browser.requestingCamera)
            XCTAssertFalse(browser.microphone || browser.camera)
        }
        XCTAssertEqual(FakeAccess.micRequests, 1)
        XCTAssertEqual(FakeAccess.cameraRequests, 1)
        FakeAccess.microphoneStatus = .authorized
        FakeAccess.cameraStatus = .authorized
        FakeAccess.pendingMic.removeFirst().resume(returning: true)
        FakeAccess.pendingCamera.removeFirst().resume(returning: true)
        try await waitUntil { !browser.requestingMic && !browser.requestingCamera }
        XCTAssertTrue(browser.microphone && browser.camera)
    }

    @MainActor
    func testExternalApprovalAfterCancelRequiresRearmAndIgnoresOldCallback() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        browser.setCamera(true)
        browser.setMicrophone(true)
        try await waitUntil { FakeAccess.pendingMic.count == 1 && FakeAccess.pendingCamera.count == 1 }
        browser.setCamera(false)
        FakeAccess.cameraStatus = .authorized
        FakeAccess.microphoneStatus = .authorized
        await browser.updateAccess()
        XCTAssertFalse(browser.camera)
        XCTAssertTrue(browser.microphone)
        XCTAssertFalse(browser.requestingMic || browser.requestingCamera)
        browser.setCamera(true)
        XCTAssertTrue(browser.camera)
        FakeAccess.pendingMic.removeFirst().resume(returning: false)
        FakeAccess.pendingCamera.removeFirst().resume(returning: false)
        try await waitUntil { FakeAccess.replies == 2 }
        XCTAssertTrue(browser.microphone && browser.camera)
        XCTAssertFalse(browser.micDenied || browser.cameraDenied)
        XCTAssertEqual(FakeAccess.micRequests, 1)
        XCTAssertEqual(FakeAccess.cameraRequests, 1)
    }

    @MainActor
    func testExampleOpensDuringRequestsAndLateGrantsStayDisarmed() async throws {
        FakeAccess.reset()
        defer { FakeAccess.reset() }
        FakeAccess.holdResponses = true
        let browser = SourceBrowser(access: FakeAccess.self)
        let studio = Studio(browser: browser)
        let delegate = GlideDelegate()
        delegate.studio = studio
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        browser.setCamera(true)
        browser.setMicrophone(true)
        try await waitUntil { FakeAccess.pendingMic.count == 1 && FakeAccess.pendingCamera.count == 1 }
        let example = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Assets/Example.mov")
        XCTAssertTrue(studio.canRestart)
        studio.open(example)
        XCTAssertEqual(studio.phase, .opening)
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        XCTAssertFalse(studio.canRestart)
        XCTAssertFalse(browser.requestingMic)
        XCTAssertFalse(browser.requestingCamera)
        try await waitUntil { studio.phase == .ready }
        XCTAssertEqual(studio.editor?.url, example, studio.message ?? "")
        XCTAssertTrue(delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        XCTAssertFalse(studio.canRestart)
        studio.back()
        XCTAssertTrue(studio.canRestart)
        FakeAccess.pendingMic.removeFirst().resume(returning: true)
        FakeAccess.pendingCamera.removeFirst().resume(returning: true)
        try await waitUntil { FakeAccess.replies == 2 }
        XCTAssertFalse(browser.microphone)
        XCTAssertFalse(browser.camera)
        XCTAssertFalse(browser.micDenied)
        XCTAssertFalse(browser.cameraDenied)
        XCTAssertEqual(FakeAccess.screenRequests, 0)
    }

    @MainActor
    func testLeavingRecorderDisarmsApprovedInputsUntilNextOptIn() async {
        FakeAccess.reset()
        FakeAccess.microphoneStatus = .authorized
        FakeAccess.cameraStatus = .authorized
        let browser = SourceBrowser(access: FakeAccess.self)
        browser.setMicrophone(true)
        browser.setCamera(true)
        browser.systemAudio = true
        while browser.requestingMic || browser.requestingCamera { await Task.yield() }
        XCTAssertTrue(browser.camera && browser.microphone && browser.systemAudio)
        browser.disarmInputs()
        await browser.refresh()
        await browser.updateAccess()
        XCTAssertFalse(browser.camera)
        XCTAssertFalse(browser.microphone)
        XCTAssertFalse(browser.systemAudio)
        // Previously authorized devices need explicit opt-in, never another prompt.
        XCTAssertEqual(FakeAccess.cameraRequests, 0)
        XCTAssertEqual(FakeAccess.micRequests, 0)
    }

    @MainActor
    func testOldMonitorCallbacksCannotLightUpMetersInNewSession() async {
        let inputs = LiveInputs()
        let previous = inputs.handler()
        inputs.resetLevels()
        let live = inputs.handler()
        previous(.system, 0.9)
        live(.microphone, 0.4)
        // Handlers enqueue work on the main actor, just like the live sample queues.
        for _ in 0..<100 where !inputs.levels.reading(.microphone).receiving {
            await Task.yield()
        }
        XCTAssertEqual(inputs.levels.reading(.system), .idle)
        XCTAssertTrue(inputs.levels.reading(.microphone).receiving)
        inputs.resetLevels()
        XCTAssertEqual(inputs.levels.reading(.microphone), .idle)
    }

    @MainActor
    func testCameraIsOptInAndRevocationStopsSelection() async {
        FakeAccess.reset()
        let browser = SourceBrowser(access: FakeAccess.self)
        await browser.refresh()
        XCTAssertFalse(browser.camera)
        XCTAssertEqual(FakeAccess.cameraRequests, 0)
        FakeAccess.cameraStatus = .denied
        browser.setCamera(true)
        while browser.requestingCamera { await Task.yield() }
        XCTAssertFalse(browser.camera)
        XCTAssertTrue(browser.cameraDenied)
        FakeAccess.cameraStatus = .authorized
        await browser.updateAccess()
        XCTAssertFalse(browser.cameraDenied)
        XCTAssertFalse(browser.camera)
        browser.setCamera(true)
        while browser.requestingCamera { await Task.yield() }
        XCTAssertTrue(browser.camera)
        FakeAccess.cameraStatus = .restricted
        await browser.updateAccess()
        XCTAssertFalse(browser.camera)
        XCTAssertTrue(browser.cameraDenied)
        XCTAssertEqual(FakeAccess.micRequests, 0)
        XCTAssertEqual(FakeAccess.screenRequests, 0)
    }

    @MainActor
    func testRefreshNeverPromptsAndDenialNeverEnumeratesScreens() async {
        FakeAccess.reset()
        let browser = SourceBrowser(access: FakeAccess.self)
        await browser.refresh()
        await browser.updateAccess()
        XCTAssertFalse(browser.requested)
        XCTAssertFalse(browser.microphone)
        XCTAssertFalse(browser.systemAudio)
        XCTAssertEqual(FakeAccess.screenRequests, 0)
        XCTAssertEqual(FakeAccess.micRequests, 0)
        await browser.refresh(request: true)
        XCTAssertEqual(FakeAccess.screenRequests, 1)
        XCTAssertTrue(browser.requested)
        XCTAssertFalse(browser.authorized)
        XCTAssertFalse(browser.loading)
        XCTAssertNil(browser.selection)
        XCTAssertEqual(FakeAccess.discoveries, 0)
    }

    @MainActor
    func testExternalGrantAndRevocationOnReturn() async {
        FakeAccess.reset()
        let browser = SourceBrowser(access: FakeAccess.self)
        FakeAccess.screenAuthorized = true
        await browser.updateAccess()
        XCTAssertTrue(browser.authorized)
        XCTAssertEqual(FakeAccess.discoveries, 1)
        FakeAccess.screenAuthorized = false
        await browser.updateAccess()
        XCTAssertFalse(browser.authorized)
        XCTAssertNil(browser.selection)
        XCTAssertEqual(FakeAccess.discoveries, 1)
        XCTAssertEqual(FakeAccess.screenRequests, 0)
    }

    @MainActor
    func testMicrophoneNeedsExplicitOptInEvenAfterGrant() async {
        FakeAccess.reset()
        let browser = SourceBrowser(access: FakeAccess.self)
        FakeAccess.microphoneStatus = .denied
        browser.setMicrophone(true)
        while browser.requestingMic { await Task.yield() }
        XCTAssertTrue(browser.micDenied)
        XCTAssertFalse(browser.microphone)
        FakeAccess.microphoneStatus = .authorized
        await browser.updateAccess()
        XCTAssertFalse(browser.micDenied)
        XCTAssertFalse(browser.microphone)
        browser.setMicrophone(true)
        while browser.requestingMic { await Task.yield() }
        XCTAssertTrue(browser.microphone)
        FakeAccess.microphoneStatus = .restricted
        await browser.refresh()
        XCTAssertTrue(browser.micDenied)
        XCTAssertFalse(browser.microphone)
        XCTAssertEqual(FakeAccess.screenRequests, 0)
    }
}
