import AVFoundation
import XCTest
@testable import Glidecut

final class CameraRecorderTests: XCTestCase {
    func testCameraPanelAndOverlayCannotDoubleRecordScopedDisplays() {
        for mode: ScopedCameraMode in [.live, .editable] {
            for scoped in [false, true] {
                let off = CameraCapturePlan(enabled: false, scopedDisplay: scoped, mode: mode)
                XCTAssertFalse(off.showsPanel)
                XCTAssertFalse(off.recordsSidecar)
            }
            let regular = CameraCapturePlan(enabled: true, scopedDisplay: false, mode: mode)
            XCTAssertTrue(regular.showsPanel)
            XCTAssertTrue(regular.recordsSidecar)
            let scoped = CameraCapturePlan(enabled: true, scopedDisplay: true, mode: mode)
            XCTAssertEqual(scoped.showsPanel, mode == .live)
            XCTAssertEqual(scoped.recordsSidecar, mode == .editable)
        }
    }

    @MainActor
    func testNativePreviewMaskUpdatesWhenShapeChanges() {
        let preview = CameraRecorder().previewLayer
        let surface = PreviewSurface(frame: CGRect(x: 0, y: 0, width: 120, height: 120))
        surface.show(preview)
        surface.layoutSubtreeIfNeeded()
        XCTAssertEqual(surface.layer?.cornerRadius, 60)
        for shape: CameraShape in [.square, .rectangle] {
            surface.shape = shape
            surface.layoutSubtreeIfNeeded()
            XCTAssertEqual(surface.layer?.cornerRadius ?? 0, 14.4, accuracy: 0.001)
        }
        surface.detach()
    }

    @MainActor
    func testPreviewHandoffDoesNotDetachSessionDuringTeardown() async throws {
        let owner = CameraRecorder()
        let preview = owner.previewLayer
        let session = try XCTUnwrap(preview.session)
        XCTAssertFalse(session.isRunning)
        for _ in 0..<3 {
            let setup = PreviewSurface()
            let panel = PreviewSurface()
            setup.show(preview)
            XCTAssertTrue(preview.superlayer === setup.layer)
            panel.show(preview)
            CameraPreview.dismantleNSView(setup, coordinator: ())
            XCTAssertTrue(preview.superlayer === panel.layer)
            async let stop: Void = owner.stopPreview()
            CameraPreview.dismantleNSView(panel, coordinator: ())
            await stop
            XCTAssertNil(preview.superlayer)
            XCTAssertTrue(preview.session === session)
            XCTAssertTrue(owner.previewLayer === preview)
            XCTAssertTrue(session.inputs.isEmpty)
        }
    }

    func testCameraStartsBeforeScreenOnCommonHostClock() {
        // A first frame can be delivered slightly before the writer request.
        let start = CameraTiming.firstFrame(request: 200, callback: 200.28, elapsed: 0.13, hostPTS: 199.98)
        XCTAssertEqual(start, 199.98)
        let screenStart = 200.5
        XCTAssertEqual(screenStart - start, 0.52, accuracy: 0.000_001)
    }

    func testInvalidOrUnavailableTimestampUsesElapsedRecordingTime() {
        let invalid: [Double?] = [nil, .nan, .infinity, 0, 12.4]
        for pts in invalid {
            let start = CameraTiming.firstFrame(request: 12, callback: 12.3, elapsed: 0.15, hostPTS: pts)
            XCTAssertEqual(start, 12.15, accuracy: 0.000_001)
        }
        XCTAssertEqual(CameraTiming.firstFrame(request: 12, callback: 12.3, elapsed: .nan, hostPTS: nil), 12.3)
        XCTAssertEqual(CameraTiming.firstFrame(request: 12, callback: 12.3, elapsed: 99, hostPTS: nil), 12)
    }

    func testFinalizationRequiresStartedWriterAndNonemptyFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await SyntheticMovie.make(in: folder)
        XCTAssertTrue(CameraMovie.saved(at: url, started: true, error: nil))
        XCTAssertFalse(CameraMovie.saved(at: url, started: false, error: nil))
        XCTAssertFalse(CameraMovie.saved(at: url, started: true, error: CocoaError(.fileWriteUnknown)))
        let partial = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.deviceWasDisconnected.rawValue,
                              userInfo: [AVErrorRecordingSuccessfullyFinishedKey: true])
        XCTAssertTrue(CameraMovie.saved(at: url, started: true, error: partial))

        let empty = folder.appendingPathComponent("empty.mov")
        XCTAssertFalse(CameraMovie.saved(at: empty, started: true, error: nil))
        try Data().write(to: empty)
        XCTAssertFalse(CameraMovie.saved(at: empty, started: true, error: partial))
    }
}
