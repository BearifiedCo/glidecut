import ScreenCaptureKit
import XCTest
@testable import Glidecut

final class CaptureSettingsTests: XCTestCase {
    @MainActor
    func testScreenOnlyDoesNotAllocateAnAudioMeter() {
        let tap = ScreenRecorder.makeTap(systemAudio: false, microphone: false) { _, _ in
            XCTFail("Unexpected audio callback in a silent take")
        }
        XCTAssertNil(tap)
        for (system, mic) in [(true, false), (false, true), (true, true)] {
            let meter = ScreenRecorder.makeTap(systemAudio: system, microphone: mic) { _, _ in }
            XCTAssertNotNil(meter)
            meter?.invalidate()
        }
    }

    func testStopWaitsForBothStreamAndWriterInEitherOrder() throws {
        for writerFirst in [true, false] {
            var gate = CaptureStopGate()
            let first: CaptureStopGate.Signal = writerFirst ? .writerFinished : .streamStopped(nil)
            let second: CaptureStopGate.Signal = writerFirst ? .streamStopped(nil) : .writerFinished
            XCTAssertNil(gate.receive(first))
            XCTAssertNil(gate.receive(first))
            try XCTUnwrap(gate.receive(second)).get()
            XCTAssertNil(gate.receive(second))
            XCTAssertNil(gate.receive(.writerFailed(CancellationError())))
        }
    }

    func testStreamStopFailureCannotBeMaskedBySuccessfulWriter() throws {
        let error = NSError(domain: "TestCapture", code: 101)
        for writerFirst in [true, false] {
            var gate = CaptureStopGate()
            let first: CaptureStopGate.Signal = writerFirst ? .writerFinished : .streamStopped(error)
            let second: CaptureStopGate.Signal = writerFirst ? .streamStopped(error) : .writerFinished
            XCTAssertNil(gate.receive(first))
            if !writerFirst { XCTAssertNil(gate.receive(.streamStopped(nil))) }
            let result = try XCTUnwrap(gate.receive(second))
            XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as NSError, error) }
        }
    }

    func testWriterFailureTerminatesStopWithoutAnotherCallback() throws {
        let error = NSError(domain: "TestCapture", code: 102)
        var gate = CaptureStopGate()
        let result = try XCTUnwrap(gate.receive(.writerFailed(error)))
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0 as NSError, error) }
        XCTAssertNil(gate.receive(.streamStopped(nil)))
        XCTAssertNil(gate.receive(.writerFinished))
    }

    func testWriterStartFollowedByStreamFailureNeverPublishesTake() {
        var gate = CaptureStartGate()
        XCTAssertNil(gate.receive(.writerReady(42)))
        XCTAssertNil(gate.receive(.abort))
        XCTAssertNil(gate.receive(.streamReady))
        XCTAssertNil(gate.receive(.writerReady(43)))
    }

    func testStartWaitsForBothCallbacksAndUsesFirstWriterClockExactlyOnce() {
        var writerFirst = CaptureStartGate()
        XCTAssertNil(writerFirst.receive(.writerReady(21.5)))
        XCTAssertNil(writerFirst.receive(.writerReady(22)))
        XCTAssertEqual(writerFirst.receive(.streamReady), 21.5)
        XCTAssertNil(writerFirst.receive(.streamReady))

        var streamFirst = CaptureStartGate()
        XCTAssertNil(streamFirst.receive(.streamReady))
        XCTAssertNil(streamFirst.receive(.streamReady))
        XCTAssertEqual(streamFirst.receive(.writerReady(32)), 32)
        XCTAssertNil(streamFirst.receive(.writerReady(33)))
    }

    func testTimeoutOrCancellationBeforeWriterSuppressesLateCallbacks() {
        for streamAlreadyStarted in [false, true] {
            var gate = CaptureStartGate()
            if streamAlreadyStarted { XCTAssertNil(gate.receive(.streamReady)) }
            XCTAssertNil(gate.receive(.abort))
            XCTAssertNil(gate.receive(.writerReady(15)))
            XCTAssertNil(gate.receive(.streamReady))
        }
    }

    func testRetinaAndOddSizedSources() {
        XCTAssertEqual(CaptureSettings.pixelSize(points: CGSize(width: 1512, height: 982), scale: 2),
                       CGSize(width: 3024, height: 1964))
        XCTAssertEqual(CaptureSettings.pixelSize(points: CGSize(width: 901, height: 507), scale: 1),
                       CGSize(width: 900, height: 506))
        XCTAssertEqual(CaptureSettings.pixelSize(points: .zero, scale: 2), .zero)
    }

    func testBoundsForLargeSourcesInBothOrientations() {
        XCTAssertEqual(CaptureSettings.pixelSize(points: CGSize(width: 3200, height: 1800), scale: 2),
                       CGSize(width: 3840, height: 2160))
        XCTAssertEqual(CaptureSettings.pixelSize(points: CGSize(width: 1800, height: 3200), scale: 2),
                       CGSize(width: 2160, height: 3840))
        XCTAssertEqual(CaptureSettings.pixelSize(points: CGSize(width: 1920, height: 1200), scale: 2),
                       CGSize(width: 3456, height: 2160))
    }

    func testHDLimitReducesRetinaPixelsAndKeepsSmallWindowsAtNativeSize() {
        func limited(_ w: CGFloat, _ h: CGFloat, scale: CGFloat = 2) -> CGSize {
            CaptureSettings.pixelSize(points: CGSize(width: w, height: h), scale: scale, limitToHD: true)
        }
        XCTAssertEqual(limited(3200, 1800), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(limited(1800, 3200), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(limited(1920, 1200), CGSize(width: 1728, height: 1080))
        XCTAssertEqual(limited(901, 507, scale: 1), CGSize(width: 900, height: 506))
        XCTAssertEqual(limited(640, 360), CGSize(width: 1280, height: 720))
        XCTAssertEqual(limited(0, 500), .zero)
    }

    func testHDLimitKeepsOffCenterClicksWithinOnePixel() throws {
        let bounds = CGRect(x: -125, y: 68, width: 1512, height: 982)
        let canvas = CaptureSettings.pixelSize(points: bounds.size, scale: 2, limitToHD: true)
        var sampler = CursorSampler(canvas: canvas, clickCount: 0)
        for (i, p) in [CGPoint(x: 0.02, y: 0.03), CGPoint(x: 0.98, y: 0.95)].enumerated() {
            let point = CGPoint(x: bounds.minX + bounds.width * p.x, y: bounds.minY + bounds.height * p.y)
            let click = try XCTUnwrap(sampler.sample(time: Double(i), point: point, bounds: bounds, clicks: UInt32(i + 1)))
            XCTAssertTrue(click.clicked)
            XCTAssertEqual(click.x, p.x, accuracy: 1 / canvas.width)
            XCTAssertEqual(click.y, p.y, accuracy: 1 / canvas.height)
        }
    }

    func testAudioInputsAreIndependentAndOptIn() {
        for system in [false, true] {
            for mic in [false, true] {
                let config = CaptureSettings.configuration(
                    size: CGSize(width: 1280, height: 720), systemAudio: system, microphone: mic
                )
                XCTAssertEqual(config.capturesAudio, system)
                XCTAssertEqual(config.captureMicrophone, mic)
                XCTAssertNil(config.microphoneCaptureDeviceID)
                XCTAssertTrue(config.excludesCurrentProcessAudio)
                XCTAssertTrue(config.showsCursor)
                XCTAssertTrue(config.ignoreShadowsSingleWindow)
                XCTAssertTrue(config.preservesAspectRatio)
            }
        }
    }

    func testSelectedMicrophoneOnlyRoutedWhenEnabled() {
        for enabled in [false, true] {
            let config = CaptureSettings.configuration(
                size: CGSize(width: 1280, height: 720), systemAudio: true,
                microphone: enabled, microphoneID: "test-input"
            )
            XCTAssertEqual(config.microphoneCaptureDeviceID, enabled ? "test-input" : nil)
            XCTAssertEqual(config.captureMicrophone, enabled)
            XCTAssertTrue(config.capturesAudio)
        }
    }

    func testSystemAudioMonitorNeverOpensMicrophone() {
        let config = CaptureSettings.monitorConfiguration()
        XCTAssertTrue(config.capturesAudio)
        XCTAssertTrue(config.excludesCurrentProcessAudio)
        XCTAssertFalse(config.captureMicrophone)
        XCTAssertNil(config.microphoneCaptureDeviceID)
        XCTAssertFalse(config.showsCursor)
        XCTAssertEqual(config.minimumFrameInterval.seconds, 1)
        XCTAssertLessThanOrEqual(config.width * config.height, 256)
    }
}
