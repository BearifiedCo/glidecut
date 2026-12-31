import AVFoundation
import XCTest
@testable import Glidecut

final class EditorTests: XCTestCase {
    private var example: URL {
        URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Assets/Example.mov")
    }

    private func outputURL() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("Finished.mp4")
    }

    @MainActor
    private func waitForEditor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Editor operation timed out", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @MainActor
    private func openExample() async throws -> MovieEditor {
        let info = try await MoviePipeline.inspect(url: example)
        let samples = try await RecordingFiles.load(for: example)
        let editor = MovieEditor(url: example, info: info, samples: samples)
        editor.onError = { XCTFail("Unexpected editor error \($0)") }
        try await editor.prepare()
        try await waitForEditor { editor.playback.player.currentItem?.status == .readyToPlay }
        return editor
    }

    @MainActor
    func testCancelledPreparationDoesNotPublishFocusOrPlayer() async throws {
        let info = try await MoviePipeline.inspect(url: example)
        let samples = try await RecordingFiles.load(for: example)
        let editor = MovieEditor(url: example, info: info, samples: samples)
        defer { editor.close() }
        let opening = Task { @MainActor in try await editor.prepare() }
        opening.cancel()
        do {
            try await opening.value
            XCTFail("Cancelled preparation should throw")
        } catch is CancellationError {}
        XCTAssertNil(editor.playback.player.currentItem)
        XCTAssertFalse(editor.hasFocus)
        XCTAssertFalse(editor.enabled)

        try await editor.prepare()
        XCTAssertTrue(editor.hasFocus)
        XCTAssertTrue(editor.enabled)
        XCTAssertNotNil(editor.playback.player.currentItem?.videoComposition)
    }

    @MainActor
    func testRapidZoomChangesKeepLastRequestAndPlayheadOnDenseTrack() async throws {
        let info = try await MoviePipeline.inspect(url: example)
        // An hour's worth of 30 Hz samples compressed into the example.
        let count = 108_000
        let spacing = info.duration / Double(count)
        let samples = (0..<count).map { (index: Int) -> CursorSample in
            let x = Double(index % 200) / 200.0
            return CursorSample(time: Double(index) * spacing, x: x, y: 0.4, clicked: index % 900 == 0)
        }
        let editor = MovieEditor(url: example, info: info, samples: samples)
        defer { editor.close() }
        editor.onError = { XCTFail("Unexpected editor error \($0)") }
        try await editor.prepare()
        editor.trim = TrimRange(start: 0.25, end: info.duration - 0.25)
        editor.playback.seek(1)
        for index in 0..<80 {
            editor.setZoom(enabled: index % 3 != 0, amount: index.isMultiple(of: 2) ? 1.4 : 2.2)
        }
        editor.setZoom(enabled: true, amount: 2.6)
        try await waitForEditor { !editor.updating && editor.playback.player.currentItem?.status == .readyToPlay }
        XCTAssertTrue(editor.enabled)
        XCTAssertEqual(editor.zoom, 2.6)
        XCTAssertEqual(editor.playback.time, 1)
        let item = try XCTUnwrap(editor.playback.player.currentItem)
        XCTAssertNotNil(item.videoComposition)
        XCTAssertEqual(item.forwardPlaybackEndTime.seconds, editor.trim.end, accuracy: 0.001)

        editor.setZoom(enabled: true, amount: 2.6)
        XCTAssertFalse(editor.updating)
        XCTAssertIdentical(item, editor.playback.player.currentItem)
        editor.setZoom(enabled: true, amount: 1.4)
        editor.close()
        XCTAssertFalse(editor.updating)
        XCTAssertNil(editor.playback.player.currentItem)
    }

    @MainActor
    func testExamplePreviewZoomControlsTrimAndExport() async throws {
        let editor = try await openExample()
        defer { editor.close() }
        XCTAssertFalse(editor.info.hasAudio)
        editor.setAudioOffset(33)
        XCTAssertFalse(editor.updating)
        XCTAssertEqual(editor.audioOffsetMS, 0)
        let player = editor.playback.player
        let click = try XCTUnwrap(editor.samples.first(where: \.clicked))
        XCTAssertEqual(editor.clicks.times.first, click.time)
        XCTAssertEqual(editor.clicks.count(in: editor.trim), editor.samples.filter { $0.clicked && $0.time < editor.info.duration }.count)
        let frameTime = click.time + 0.3
        let last = try XCTUnwrap(editor.samples.last)
        XCTAssertEqual(last.time, editor.info.duration, accuracy: 0.05)
        let plan = ZoomPlan(samples: editor.samples, duration: editor.info.duration, amount: 2)
        XCTAssertTrue(plan.isEnabled)
        XCTAssertEqual(plan.frame(at: frameTime).scale, 2, accuracy: 0.01)
        XCTAssertTrue(editor.hasFocus)
        XCTAssertTrue(editor.enabled)
        XCTAssertNotNil(player.currentItem?.videoComposition)

        let trim = TrimRange(start: click.time - 0.5, end: click.time + 1)
        editor.trim = trim
        XCTAssertEqual(editor.playback.time, trim.start)
        editor.playback.seek(frameTime)

        editor.setZoom(enabled: false, amount: 2)
        try await waitForEditor { !editor.updating && player.currentItem?.status == .readyToPlay }
        XCTAssertFalse(editor.enabled)
        XCTAssertNil(player.currentItem?.videoComposition)
        let original = try await thumbnail(of: XCTUnwrap(player.currentItem), at: frameTime)

        editor.setZoom(enabled: true, amount: 2)
        try await waitForEditor { !editor.updating && player.currentItem?.status == .readyToPlay }
        XCTAssertTrue(editor.enabled)
        XCTAssertEqual(editor.zoom, 2)
        XCTAssertEqual(editor.playback.time, frameTime)
        let item = try XCTUnwrap(player.currentItem)
        XCTAssertEqual(item.forwardPlaybackEndTime.seconds, trim.end, accuracy: 0.001)
        let focused = try await thumbnail(of: item, at: frameTime)

        let destination = try outputURL()
        editor.export(to: destination, allowReplacement: false)
        XCTAssertTrue(editor.exporting)
        XCTAssertEqual(editor.progress, 0)
        var previous = 0.0
        try await waitForEditor {
            XCTAssertGreaterThanOrEqual(editor.progress, previous)
            XCTAssertLessThanOrEqual(editor.progress, 1)
            previous = editor.progress
            return !editor.exporting
        }
        XCTAssertEqual(editor.progress, 1)
        XCTAssertEqual(editor.exported, destination)
        let info = try await MoviePipeline.inspect(url: destination)
        XCTAssertEqual(info.duration, trim.duration, accuracy: 0.05)
        XCTAssertEqual(info.size, editor.info.size)
        XCTAssertEqual(info.hasAudio, editor.info.hasAudio)

        let exported = try await thumbnail(of: AVPlayerItem(url: destination), at: frameTime - trim.start)
        // Compare decoded luminance, allowing small differences from H.264 recompression.
        func difference(from preview: [UInt8]) -> Double {
            let total = zip(exported, preview).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            return Double(total) / Double(exported.count)
        }
        XCTAssertLessThan(difference(from: focused), 8)
        XCTAssertGreaterThan(difference(from: original), 2 * difference(from: focused))
        editor.resetTrim()
        XCTAssertEqual(editor.trim, TrimRange(start: 0, end: editor.info.duration))
        XCTAssertEqual(editor.playback.time, 0)
        XCTAssertNil(editor.exported)
    }

    @MainActor
    func testAudioSyncPreservesTrimAndLocksDuringExport() async throws {
        let destination = try outputURL()
        let url = try await SyntheticMovie.make(in: destination.deletingLastPathComponent(), tones: [440, 880])
        let info = try await MoviePipeline.inspect(url: url)
        let editor = MovieEditor(url: url, info: info, samples: [])
        defer { editor.close() }
        editor.onError = { XCTFail("Unexpected editor error \($0)") }
        try await editor.prepare()
        XCTAssertFalse(editor.hasFocus)
        XCTAssertFalse(editor.enabled)
        let selection = TrimRange(start: 0.2, end: 3.8)
        editor.trim = selection
        for amount in [-600, 600, 33] {
            editor.setAudioOffset(amount)
            try await waitForEditor { !editor.updating && editor.playback.player.currentItem?.status == .readyToPlay }
            XCTAssertEqual(editor.audioOffsetMS, min(500, max(-500, amount)))
            XCTAssertEqual(editor.trim, selection)
        }
        editor.export(to: destination, allowReplacement: false)
        editor.setAudioOffset(-33)
        XCTAssertEqual(editor.audioOffsetMS, 33)
        try await waitForEditor { !editor.exporting }
        XCTAssertEqual(editor.exported, destination)
        editor.setAudioOffset(0)
        try await waitForEditor { !editor.updating }
        XCTAssertNil(editor.exported)
        XCTAssertEqual(editor.audioOffsetMS, 0)
        XCTAssertEqual(editor.trim, selection)
    }

    @MainActor
    func testCancellingReplacementLeavesTheExistingMovieAlone() async throws {
        let editor = try await openExample()
        defer { editor.close() }
        let destination = try outputURL()
        let prior = Data("existing file".utf8)
        try prior.write(to: destination)
        editor.export(to: destination, allowReplacement: true)
        editor.cancelExport()
        try await waitForEditor { !editor.exporting }
        XCTAssertNil(editor.exported)
        XCTAssertEqual(try Data(contentsOf: destination), prior)
        let folder = destination.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])
    }

    @MainActor
    private func thumbnail(of item: AVPlayerItem, at seconds: Double) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = item.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: 64 * 36))
    }
}
