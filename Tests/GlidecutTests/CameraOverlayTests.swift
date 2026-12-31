import AVFoundation
import CoreImage
import XCTest
@testable import Glidecut

final class CameraOverlayTests: XCTestCase {
    func testLiveCameraConvertsDisplaysAboveAndBelowThePrimaryScreen() {
        let aboveLeft = CGRect(x: -1440, y: -1080, width: 1440, height: 1080)
        let belowRight = CGRect(x: 1600, y: 900, width: 1280, height: 720)
        XCTAssertEqual(LiveCameraGeometry.appKitFrame(for: aboveLeft, primaryHeight: 900),
                       CGRect(x: -1440, y: 900, width: 1440, height: 1080))
        XCTAssertEqual(LiveCameraGeometry.appKitFrame(for: belowRight, primaryHeight: 900),
                       CGRect(x: 1600, y: -720, width: 1280, height: 720))
    }

    func testLiveCameraDragRoundTripsAnOffOriginWindowForEveryShape() {
        let window = CGRect(x: -1600, y: 1175, width: 1200, height: 600)
        let position = CameraPosition(x: 0.25, y: 0.75)
        for shape in CameraShape.allCases {
            let frame = LiveCameraGeometry.frame(in: window, shape: shape, diameter: 0.3, position: position)
            // AppKit counts upward. Three quarters down the available travel
            // leaves a quarter of 372 points plus the 24-point bottom inset.
            XCTAssertEqual(frame.minY, 1292, accuracy: 1e-6)
            XCTAssertEqual(frame.minX, shape == .rectangle ? -1368 : -1333, accuracy: 1e-6)
            XCTAssertEqual(frame.width, shape == .rectangle ? 320 : 180, accuracy: 1e-6)
            XCTAssertEqual(frame.height, 180, accuracy: 1e-6)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let drag = LiveCameraGeometry.position(for: center, in: window, shape: shape, diameter: 0.3)
            XCTAssertEqual(drag.x, position.x, accuracy: 1e-6)
            XCTAssertEqual(drag.y, position.y, accuracy: 1e-6)
        }
    }

    func testLiveCameraDragOutsideSecondaryDisplayClampsToPaddedCorners() {
        let canvas = CGRect(x: 1770, y: -830, width: 1000, height: 600)
        let upper = LiveCameraGeometry.position(for: CGPoint(x: 1500, y: 80), in: canvas,
                                                shape: .rectangle, diameter: 0.3)
        let lower = LiveCameraGeometry.position(for: CGPoint(x: 3000, y: -920), in: canvas,
                                                shape: .rectangle, diameter: 0.3)
        XCTAssertEqual(upper, CameraPosition(corner: .topLeft))
        XCTAssertEqual(lower, CameraPosition(corner: .bottomRight))
        let topLeft = LiveCameraGeometry.frame(in: canvas, shape: .rectangle, diameter: 0.3, position: upper)
        let bottomRight = LiveCameraGeometry.frame(in: canvas, shape: .rectangle, diameter: 0.3, position: lower)
        XCTAssertEqual(topLeft.minX, canvas.minX + 24, accuracy: 1e-6)
        XCTAssertEqual(topLeft.maxY, canvas.maxY - 24, accuracy: 1e-6)
        XCTAssertEqual(bottomRight.maxX, canvas.maxX - 24, accuracy: 1e-6)
        XCTAssertEqual(bottomRight.minY, canvas.minY + 24, accuracy: 1e-6)
    }

    func testDraggedCenterRoundTripsWithinEachShapesAvailableTravel() {
        let canvas = CGSize(width: 1000, height: 600)
        let position = CameraPosition(x: 0.2, y: 0.75)
        let url = URL(fileURLWithPath: "camera.mov")
        for shape in CameraShape.allCases {
            var camera = CameraOverlay(url: url, offset: 0, diameter: 0.30, shape: shape, position: position)
            let rect = camera.layout(in: canvas)
            // A 24-point inset on each side leaves 952 × 552 for placement.
            let width: CGFloat = shape == .rectangle ? 320 : 180
            XCTAssertEqual(rect.width, width, accuracy: 1e-6)
            XCTAssertEqual(rect.height, 180, accuracy: 1e-6)
            XCTAssertEqual(rect.minX, 24 + (952 - width) * 0.2, accuracy: 1e-6)
            XCTAssertEqual(rect.minY, 303, accuracy: 1e-6)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let drag = CameraPosition.from(center: center, in: canvas, shape: shape, diameter: camera.diameter)
            XCTAssertEqual(drag.x, position.x, accuracy: 1e-6)
            XCTAssertEqual(drag.y, position.y, accuracy: 1e-6)

            let outside = CGPoint(x: 2000, y: -200)
            let clamped = CameraPosition.from(center: outside, in: canvas, shape: shape, diameter: camera.diameter)
            XCTAssertEqual(clamped, CameraPosition(corner: .topRight))
            camera.position = clamped
            XCTAssertEqual(camera.layout(in: canvas).maxX, 976, accuracy: 1e-6)
            XCTAssertEqual(camera.layout(in: canvas).minY, 24, accuracy: 1e-6)
            for corner in CameraCorner.allCases {
                camera.corner = corner
                camera.position = nil
                let anchored = camera.layout(in: canvas)
                camera.position = CameraPosition(corner: corner)
                XCTAssertEqual(camera.layout(in: canvas), anchored)
            }
        }
    }

    func testWideCameraFitsPortraitScreenWhenHorizontalTravelRunsOut() {
        let canvas = CGSize(width: 600, height: 1000)
        var camera = CameraOverlay(url: URL(fileURLWithPath: "camera.mov"), offset: 0,
                                   corner: .bottomRight, diameter: 0.85, shape: .rectangle)
        let rect = camera.layout(in: canvas)
        XCTAssertEqual(rect.minX, 24, accuracy: 1e-6)
        XCTAssertEqual(rect.width, 552, accuracy: 1e-6)
        XCTAssertEqual(rect.height, 310.5, accuracy: 1e-6)
        XCTAssertEqual(rect.maxY, 976, accuracy: 1e-6)
        let drag = CameraPosition.from(center: CGPoint(x: rect.midX, y: rect.midY), in: canvas,
                                       shape: .rectangle, diameter: camera.diameter)
        XCTAssertTrue(drag.x.isFinite)
        XCTAssertEqual(drag.y, 1, accuracy: 1e-6)
        camera.position = drag
        XCTAssertEqual(camera.layout(in: canvas).midX, rect.midX, accuracy: 1e-6)
    }

    @MainActor
    func testBundledCameraCanBeHiddenAndRepositionedWithoutLosingFocusOrTrim() async throws {
        let movie = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Assets/Example.mov")
        let overlay = try XCTUnwrap(RecordingFiles.loadCamera(for: movie))
        let samples = try await RecordingFiles.load(for: movie)
        let info = try await MoviePipeline.inspect(url: movie)
        let editor = MovieEditor(url: movie, info: info, samples: samples, camera: overlay)
        defer { editor.close() }
        editor.onError = { XCTFail("Unexpected preview failure \($0)") }
        try await editor.prepare()

        func checkPreview(videoCount: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(15)
            let player = editor.playback.player
            while editor.updating || player.currentItem?.status != .readyToPlay {
                guard ContinuousClock.now < deadline else {
                    XCTFail("Camera preview never became ready")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            let item = try XCTUnwrap(player.currentItem)
            let tracks = try await item.asset.loadTracks(withMediaType: .video)
            XCTAssertEqual(tracks.count, videoCount)
            XCTAssertTrue(editor.enabled)
            XCTAssertNotNil(item.videoComposition)
        }
        try await checkPreview(videoCount: 2)
        XCTAssertTrue(editor.showCamera)
        let trim = TrimRange(start: 1, end: 3)
        editor.trim = trim
        editor.playback.seek(1.8)
        editor.setCamera(visible: false)
        try await checkPreview(videoCount: 1)
        XCTAssertFalse(editor.showCamera)
        editor.setCamera(visible: true, corner: .bottomRight, diameter: 0.32)
        try await checkPreview(videoCount: 2)
        XCTAssertTrue(editor.showCamera)
        XCTAssertEqual(editor.camera?.corner, .bottomRight)
        XCTAssertEqual(editor.camera?.diameter, 0.32)
        let position = CameraPosition(x: 0.36, y: 0.74)
        editor.setCamera(visible: true, shape: .rectangle, position: position)
        try await checkPreview(videoCount: 2)
        XCTAssertEqual(editor.camera?.shape, .rectangle)
        XCTAssertEqual(editor.camera?.position, position)
        editor.setCamera(visible: true, shape: .square)
        try await checkPreview(videoCount: 2)
        XCTAssertEqual(editor.camera?.shape, .square)
        XCTAssertEqual(editor.camera?.position, position)
        editor.setCamera(visible: true, corner: .topLeft)
        try await checkPreview(videoCount: 2)
        XCTAssertNil(editor.camera?.position)
        XCTAssertEqual(editor.camera?.corner, .topLeft)
        XCTAssertEqual(editor.camera?.diameter, 0.32)
        XCTAssertEqual(editor.trim, trim)
        XCTAssertEqual(editor.playback.time, 1.8)
    }

    @MainActor
    func testDraggedShapesRenderAtTheSamePositionInPreviewAndTrimmedExport() async throws {
        let clips = try await makeClips()
        let canvas = CGSize(width: SyntheticMovie.width, height: SyntheticMovie.height)
        let trim = TrimRange(start: 0.4, end: 1.8)
        let plan = ZoomPlan(samples: [CursorSample(time: 1.2, x: 0.75, y: 0.25, clicked: true)],
                            duration: 4, amount: 2)
        let placements: [(CameraShape, CameraPosition)] = [
            (.circle, CameraPosition(x: 0.23, y: 0.18)),
            (.square, CameraPosition(x: 0.78, y: 0.21)),
            (.rectangle, CameraPosition(x: 0.63, y: 0.86))
        ]
        for (shape, position) in placements {
            let camera = CameraOverlay(url: clips.camera, offset: 0, diameter: 0.30, shape: shape, position: position)
            let expected = camera.layout(in: canvas)
            let item = try await MoviePipeline.preview(url: clips.screen, plan: plan, camera: camera)
            let preview = AVAssetImageGenerator(asset: item.asset)
            preview.videoComposition = try XCTUnwrap(item.videoComposition)
            let output = clips.export.deletingLastPathComponent().appendingPathComponent("\(shape.rawValue).mp4")
            try await MoviePipeline.export(url: clips.screen, to: output, trim: trim,
                                           plan: plan, camera: camera, progress: { _ in })
            let exported = AVAssetImageGenerator(asset: AVURLAsset(url: output))
            for (generator, start) in [(preview, 0.0), (exported, trim.start)] {
                let red = try await Frame(generator, at: 0.6 - start)
                let green = try await Frame(generator, at: 1.5 - start)
                XCTAssertGreaterThan(red.red, 1_000)
                XCTAssertGreaterThan(green.green, 1_000)
                XCTAssertEqual(green.centerTargetWidth, 48, accuracy: 3)
                for frame in [red, green] {
                    let bounds = frame.coloredBounds
                    XCTAssertEqual(bounds.midX, expected.midX, accuracy: 3, shape.rawValue)
                    XCTAssertEqual(bounds.midY, expected.midY, accuracy: 3, shape.rawValue)
                    XCTAssertEqual(bounds.width, expected.width, accuracy: 5, shape.rawValue)
                    XCTAssertEqual(bounds.height, expected.height, accuracy: 5, shape.rawValue)
                    // A circular mask covers about 79% of its box. A rounded
                    // square or rectangle should keep most of its corners.
                    let fill = CGFloat(frame.red + frame.green) / max(1, bounds.width * bounds.height)
                    XCTAssertEqual(fill, shape == .circle ? .pi / 4 : 0.98, accuracy: 0.07, shape.rawValue)
                }
            }
        }
    }

    @MainActor
    func testLateCameraRendersOnlyDuringOverlapAndStaysFixedThroughZoomAndTrim() async throws {
        let tones = [420.0, 990.0]
        let clips = try await makeClips(tones: tones)
        let camera = CameraOverlay(url: clips.camera, offset: -1)
        let plan = ZoomPlan(
            samples: [CursorSample(time: 2, x: 0.75, y: 0.25, clicked: true)],
            duration: 4, amount: 2
        )
        let item = try await MoviePipeline.preview(url: clips.screen, plan: plan, camera: camera)
        let preview = AVAssetImageGenerator(asset: item.asset)
        preview.videoComposition = try XCTUnwrap(item.videoComposition)
        XCTAssertEqual(item.audioMix?.inputParameters.count, 2)

        let trim = TrimRange(start: 0.2, end: 3.8)
        try await MoviePipeline.export(
            url: clips.screen, to: clips.export, trim: trim, plan: plan, camera: camera, progress: { _ in }
        )
        let result = try await MoviePipeline.inspect(url: clips.export)
        XCTAssertEqual(result.duration, trim.duration, accuracy: 0.08)
        XCTAssertEqual(result.size, CGSize(width: SyntheticMovie.width, height: SyntheticMovie.height))
        XCTAssertTrue(result.hasAudio)
        try assertMixedAudio(clips.export, tones: tones)
        let exported = AVAssetImageGenerator(asset: AVURLAsset(url: clips.export))

        // The camera starts at screen time 1, changes color at 2 and stops at 3.
        // The screen target grows and moves to center, the camera does neither.
        for (generator, start) in [(preview, 0.0), (exported, trim.start)] {
            let before = try await Frame(generator, at: 0.5 - start)
            let red = try await Frame(generator, at: 1.5 - start)
            let green = try await Frame(generator, at: 2.5 - start)
            let after = try await Frame(generator, at: 3.5 - start)
            XCTAssertTrue(before.coloredBounds.isNull)
            XCTAssertTrue(after.coloredBounds.isNull)
            XCTAssertGreaterThan(red.red, 1_000)
            XCTAssertGreaterThan(green.green, 1_000)
            assertCircle(red, x: 31, y: 161, diameter: 46)
            assertCircle(green, x: 31, y: 161, diameter: 46)
            XCTAssertEqual(red.centerTargetWidth, 0)
            XCTAssertEqual(green.centerTargetWidth, 48, accuracy: 3)
        }
    }

    @MainActor
    func testEarlyCameraSkipsPrerollSupportsCustomCornerAndSizeWithoutZoom() async throws {
        let clips = try await makeClips()
        let camera = CameraOverlay(url: clips.camera, offset: 0.75, corner: .topRight, diameter: 0.32)
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        let item = try await MoviePipeline.preview(url: clips.screen, plan: plan, camera: camera)
        let preview = AVAssetImageGenerator(asset: item.asset)
        preview.videoComposition = try XCTUnwrap(item.videoComposition)
        let trim = TrimRange(start: 0.4, end: 2)
        try await MoviePipeline.export(
            url: clips.screen, to: clips.export, trim: trim, plan: plan, camera: camera, progress: { _ in }
        )
        let exported = AVAssetImageGenerator(asset: AVURLAsset(url: clips.export))
        for (generator, start) in [(preview, 0.0), (exported, trim.start)] {
            let frame = try await Frame(generator, at: 0.6 - start)
            // At screen time 0.6 the camera is already 1.35 seconds into its movie.
            XCTAssertGreaterThan(frame.green, 2_000)
            assertCircle(frame, x: 282, y: 38, diameter: 61)
            let pastEnd = try await Frame(generator, at: 1.6 - start)
            XCTAssertTrue(pastEnd.coloredBounds.isNull)
        }
    }

    @MainActor
    func testDisjointCameraDoesNotExtendTheScreenTimeline() async throws {
        let clips = try await makeClips()
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        for offset in [-5.0, 3.0] {
            let camera = CameraOverlay(url: clips.camera, offset: offset)
            let item = try await MoviePipeline.preview(url: clips.screen, plan: plan, camera: camera)
            let duration = try await item.asset.load(.duration)
            XCTAssertEqual(duration.seconds, 4, accuracy: 0.05)
            let preview = AVAssetImageGenerator(asset: item.asset)
            preview.videoComposition = item.videoComposition
            let frame = try await Frame(preview, at: 1.5)
            XCTAssertTrue(frame.coloredBounds.isNull)
        }
    }

    /// Expected coordinates are in the original 320×192 screen, measured
    /// from the top left. Allow a few pixels for the border and chroma bleed.
    private func assertCircle(_ frame: Frame, x: CGFloat, y: CGFloat, diameter: CGFloat,
                              file: StaticString = #filePath, line: UInt = #line) {
        let bounds = frame.coloredBounds
        XCTAssertEqual(bounds.midX, x, accuracy: 3, file: file, line: line)
        XCTAssertEqual(bounds.midY, y, accuracy: 3, file: file, line: line)
        XCTAssertEqual(bounds.width, diameter, accuracy: 5, file: file, line: line)
        XCTAssertEqual(bounds.height, diameter, accuracy: 5, file: file, line: line)
        let fill = CGFloat(frame.red + frame.green) / max(1, bounds.width * bounds.height)
        XCTAssertEqual(fill, .pi / 4, accuracy: 0.07, file: file, line: line)
    }

    /// One second of red, then one second of green. Independent timing and
    /// distinct colors expose frozen frames, incorrect offsets and camera bleed.
    private func makeClips(tones: [Double] = []) async throws -> (screen: URL, camera: URL, export: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let screen = try await SyntheticMovie.make(in: folder, tones: tones)
        let camera = folder.appendingPathComponent("camera.mov")
        let source = AVURLAsset(url: folder.appendingPathComponent("video.mov"))
        let colors = try await AVMutableVideoComposition.videoComposition(with: source) { request in
            let color = request.compositionTime.seconds < 1 ? CIColor.red : CIColor.green
            let image = CIImage(color: color).cropped(to: request.sourceImage.extent)
            request.finish(with: image, context: nil)
        }
        let session = try XCTUnwrap(AVAssetExportSession(asset: source, presetName: AVAssetExportPresetHighestQuality))
        session.videoComposition = colors
        session.timeRange = CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 1))
        try await session.export(to: camera, as: .mov)
        return (screen, camera, folder.appendingPathComponent("export.mp4"))
    }

    private struct Frame {
        var red = 0
        var green = 0
        var centerTargetWidth = 0
        var coloredBounds = CGRect.null

        init(_ generator: AVAssetImageGenerator, at time: Double) async throws {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let (image, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
            let w = image.width, h = image.height
            let context = try XCTUnwrap(CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let r = bytes[i], g = bytes[i + 1], b = bytes[i + 2]
                    if y == h / 2 && r > 200 && g > 200 && b > 200 {
                        centerTargetWidth += 1
                    }
                    if r > 160 && g < 90 && b < 90 {
                        red += 1
                    } else if g > 160 && r < 90 && b < 90 {
                        green += 1
                    } else {
                        continue
                    }
                    coloredBounds = coloredBounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
    }

    private func assertMixedAudio(_ url: URL, tones: [Double]) throws {
        let file = try AVAudioFile(forReading: url)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 12_000))
        try file.read(into: pcm)
        let samples = try XCTUnwrap(pcm.floatChannelData)[0]
        let count = Int(pcm.frameLength)
        for frequency in tones {
            let step = 2 * Double.pi * frequency / file.processingFormat.sampleRate
            var signal = SIMD2<Double>.zero
            for i in 0..<count {
                let phase = Double(i) * step
                signal += SIMD2(cos(phase), sin(phase)) * Double(samples[i])
            }
            XCTAssertGreaterThan(2 * hypot(signal.x, signal.y) / Double(count), 0.02)
        }
    }
}
