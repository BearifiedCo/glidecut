import AVFoundation
import CoreImage
import XCTest
@testable import Glidecut

final class MoviePipelineTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    @MainActor
    func testTrimmedExportMatchesZoomedPreviewAndMixesBothAudioTracks() async throws {
        let folder = try temporaryFolder()
        let tones = [420.0, 990.0]
        let url = try await SyntheticMovie.make(in: folder, tones: tones)
        let source = try await MoviePipeline.inspect(url: url)
        XCTAssertEqual(source.duration, 4, accuracy: 0.05)
        XCTAssertEqual(source.size, CGSize(width: SyntheticMovie.width, height: SyntheticMovie.height))
        XCTAssertTrue(source.hasAudio)
        let inputAudio = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        XCTAssertEqual(inputAudio.count, 2)

        let plan = ZoomPlan(
            samples: [CursorSample(time: 2, x: 0.75, y: 0.25, clicked: true)],
            duration: source.duration, amount: 2
        )
        let item = try await MoviePipeline.preview(url: url, plan: plan)
        let preview = AVAssetImageGenerator(asset: item.asset)
        preview.videoComposition = try XCTUnwrap(item.videoComposition)
        XCTAssertEqual(item.audioMix?.inputParameters.count, 2)
        let previewWidth = try await targetWidth(in: preview, at: 2.5)
        XCTAssertEqual(previewWidth, 48, accuracy: 3)

        let output = folder.appendingPathComponent("finished.mp4")
        let trim = TrimRange(start: 2, end: 3.5)
        try await MoviePipeline.export(url: url, to: output, trim: trim, plan: plan) { progress in
            XCTAssertTrue((0...1).contains(progress))
        }
        let result = try await MoviePipeline.inspect(url: output)
        XCTAssertEqual(result.duration, trim.duration, accuracy: 0.08)
        XCTAssertEqual(result.size, source.size)
        XCTAssertTrue(result.hasAudio)

        let movie = AVURLAsset(url: output)
        let tracks = try await movie.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let formats = try await track.load(.formatDescriptions)
        let format = try XCTUnwrap(formats.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_H264)
        // Export time 0.5 must render the focus at raw time 2.5. Raw time 0.5 is blank.
        let renderedWidth = try await targetWidth(in: AVAssetImageGenerator(asset: movie), at: 0.5)
        XCTAssertEqual(renderedWidth, previewWidth, accuracy: 2)

        let outputAudio = try await movie.loadTracks(withMediaType: .audio)
        XCTAssertEqual(outputAudio.count, 1)
        try assertAudible(tones, in: output)
    }

    func testSingleAudioInputRemainsAudibleAfterTrim() async throws {
        let folder = try temporaryFolder()
        let tones = [600.0]
        let url = try await SyntheticMovie.make(in: folder, tones: tones)
        let output = folder.appendingPathComponent("single.mp4")
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        let trim = TrimRange(start: 0.25, end: 2.75)
        try await MoviePipeline.export(url: url, to: output, trim: trim, plan: plan, progress: { _ in })
        let result = try await MoviePipeline.inspect(url: output)
        XCTAssertEqual(result.duration, trim.duration, accuracy: 0.08)
        try assertAudible(tones, in: output)
    }

    @MainActor
    func testOffsetsShiftBothInputsTogetherInPreviewAndTrimmedExport() async throws {
        let folder = try temporaryFolder()
        let source = try await staggeredTones(in: folder)
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        let trim = TrimRange(start: 0.25, end: 2.75)
        for offset in [-300, -32, 0, 32, 300] {
            let shift = Double(offset) / 1_000
            let item = try await MoviePipeline.preview(url: source, plan: plan, audioOffsetMS: offset)
            let preview = try await audibleRanges(in: item.asset, mix: item.audioMix)
            let duration = try await item.asset.load(.duration)
            XCTAssertEqual(duration.seconds, 4, accuracy: 0.01)
            XCTAssertEqual(preview.count, 2)

            let output = folder.appendingPathComponent("shift-\(offset).mp4")
            try await MoviePipeline.export(
                url: source, to: output, trim: trim, plan: plan, audioOffsetMS: offset, progress: { _ in }
            )
            let movie = AVURLAsset(url: output)
            let rendered = try await audibleRanges(in: movie)
            let info = try await MoviePipeline.inspect(url: output)
            XCTAssertEqual(info.duration, trim.duration, accuracy: 0.04)
            // The white marker must still appear at source time 1, independent of the audio shift.
            let frames = AVAssetImageGenerator(asset: movie)
            let before = try await targetWidth(in: frames, at: 0.9 - trim.start, centered: false)
            let after = try await targetWidth(in: frames, at: 1.1 - trim.start, centered: false)
            XCTAssertEqual(before, 0)
            XCTAssertEqual(after, 24, accuracy: 2)
            XCTAssertEqual(rendered.count, 2)
            guard preview.count == 2, rendered.count == 2 else { continue }
            for (index, start) in [1.0, 1.75].enumerated() {
                XCTAssertEqual(preview[index].lowerBound, start + shift, accuracy: 0.025)
                XCTAssertEqual(rendered[index].lowerBound, start + shift - trim.start, accuracy: 0.025)
            }
        }
    }

    func testOffsetClipsOneContinuousTrackAtMovieBoundaries() async throws {
        let folder = try temporaryFolder()
        let url = try await SyntheticMovie.make(in: folder, tones: [600])
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        for offset in [-300, 300] {
            let output = folder.appendingPathComponent("edge-\(offset).mp4")
            try await MoviePipeline.export(
                url: url, to: output, trim: TrimRange(start: 0, end: 4), plan: plan,
                audioOffsetMS: offset, progress: { _ in }
            )
            let info = try await MoviePipeline.inspect(url: output)
            XCTAssertEqual(info.duration, 4, accuracy: 0.04)
            let ranges = try await audibleRanges(in: AVURLAsset(url: output))
            XCTAssertEqual(ranges.count, 1)
            let range = try XCTUnwrap(ranges.first)
            XCTAssertEqual(range.lowerBound, offset > 0 ? 0.3 : 0, accuracy: 0.025)
            XCTAssertEqual(range.upperBound, offset > 0 ? 4 : 3.7, accuracy: 0.06)
        }
    }

    @MainActor
    func testOffsetEntirelyOutsideMovieLeavesVideoOnly() async throws {
        let folder = try temporaryFolder()
        let url = try await SyntheticMovie.make(in: folder, tones: [600])
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        for offset in [-5_000, 5_000] {
            let item = try await MoviePipeline.preview(url: url, plan: plan, audioOffsetMS: offset)
            let tracks = try await item.asset.loadTracks(withMediaType: .audio)
            XCTAssertTrue(tracks.isEmpty)
            let output = folder.appendingPathComponent("silent-\(offset).mp4")
            try await MoviePipeline.export(
                url: url, to: output, trim: TrimRange(start: 0, end: 4), plan: plan,
                audioOffsetMS: offset, progress: { _ in }
            )
            let result = try await MoviePipeline.inspect(url: output)
            XCTAssertEqual(result.duration, 4, accuracy: 0.04)
            XCTAssertFalse(result.hasAudio)
        }
    }

    @MainActor
    func testAdvancingLongerAudioPreservesFullScreenTimeline() async throws {
        let folder = try temporaryFolder()
        let tones = [420.0, 990.0]
        let url = try await timedMovie(in: folder, pictureDuration: 3.75, starts: [0, 0], toneDuration: 4)
        let source = try await MoviePipeline.inspect(url: url)
        XCTAssertEqual(source.duration, 4, accuracy: 0.01)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let picture = try await XCTUnwrap(tracks.first).load(.timeRange)
        XCTAssertEqual(picture.duration.seconds, 3.75, accuracy: 0.01)
        let plan = ZoomPlan(samples: [], duration: source.duration, amount: 1)
        let preview = try await MoviePipeline.preview(url: url, plan: plan, audioOffsetMS: -300)
        let previewDuration = try await preview.asset.load(.duration)
        XCTAssertEqual(previewDuration.seconds, source.duration, accuracy: 0.01)
        let output = folder.appendingPathComponent("long-audio.mp4")
        try await MoviePipeline.export(
            url: url, to: output, trim: TrimRange(start: 0, end: source.duration),
            plan: plan, audioOffsetMS: -300, progress: { _ in }
        )
        let result = try await MoviePipeline.inspect(url: output)
        XCTAssertEqual(result.duration, source.duration, accuracy: 0.04)
        let rendered = try await AVURLAsset(url: output).loadTracks(withMediaType: .video)
        let timeline = try await XCTUnwrap(rendered.first).load(.timeRange)
        XCTAssertEqual(timeline.duration.seconds, source.duration, accuracy: 0.04)
        try assertAudible(tones, in: output)
    }

    func testSparsePictureTrimHoldsOpeningFrameAndPreservesAudioSync() async throws {
        let folder = try temporaryFolder()
        let url = try await timedMovie(in: folder, pictureDuration: 4, starts: [1], toneDuration: 0.2, sparse: true)
        let output = folder.appendingPathComponent("sparse.mp4")
        // Cut 10 ms into a 250 ms source frame, without enabling zoom.
        let trim = TrimRange(start: 0.26, end: 2.26)
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        try await MoviePipeline.export(
            url: url, to: output, trim: trim, plan: plan, audioOffsetMS: 33, progress: { _ in }
        )
        let asset = AVURLAsset(url: output)
        let audible = try await audibleRanges(in: asset)
        XCTAssertEqual(try XCTUnwrap(audible.first).lowerBound, 1.033 - trim.start, accuracy: 0.025)

        let reader = try AVAssetReader(asset: asset)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let video = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(video)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { reader.cancelReading() }
        var firstPicture: Double?
        var firstWhite: Double?
        while let sample = video.copyNextSampleBuffer() {
            let time = sample.presentationTimeStamp.seconds
            let pixels = try XCTUnwrap(sample.imageBuffer)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels))
            let x = CVPixelBufferGetWidth(pixels) * 3 / 4
            let y = CVPixelBufferGetHeight(pixels) / 4
            let target = base.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(pixels) + x * 4, as: UInt8.self)
            if firstPicture == nil { firstPicture = time }
            // Hold the gray 0.25s frame until the black frame at source time 0.5s.
            if time < 0.2 { XCTAssertEqual(Int(target), 96, accuracy: 15) }
            if target > 180 {
                firstWhite = time
                break
            }
        }
        XCTAssertEqual(try XCTUnwrap(firstPicture), 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(firstWhite), 1 - trim.start, accuracy: 1.0 / 30)
    }

    /// Each source starts at a different movie time, with an edit list before its tone.
    private func staggeredTones(in folder: URL) async throws -> URL {
        try await timedMovie(in: folder, pictureDuration: 4, starts: [1, 1.75], toneDuration: 0.2)
    }

    private func timedMovie(in folder: URL, pictureDuration: Double, starts: [Double], toneDuration: Double,
                            sparse: Bool = false) async throws -> URL {
        let url = try await SyntheticMovie.make(in: folder, tones: [420, 990], sparse: sparse)
        let input = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        let videos = try await input.loadTracks(withMediaType: .video)
        let audio = try await input.loadTracks(withMediaType: .audio)
        func insert(_ track: AVAssetTrack, start: Double, duration: Double) throws {
            let copy = try XCTUnwrap(composition.addMutableTrack(
                withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid
            ))
            // Repeat short sections for full-length audio. AAC priming can
            // shorten the original four-second tone when remuxed.
            let count = track.mediaType == .audio && duration > 2 ? 2 : 1
            let length = CMTime(seconds: duration / Double(count), preferredTimescale: 600)
            var at = CMTime(seconds: start, preferredTimescale: 600)
            for _ in 0..<count {
                try copy.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: at)
                at = at + length
            }
        }
        try insert(XCTUnwrap(videos.first), start: 0, duration: pictureDuration)
        for (track, start) in zip(audio, starts) { try insert(track, start: start, duration: toneDuration) }
        let result = folder.appendingPathComponent("staggered.mov")
        let session = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: result, as: .mov)
        return result
    }

    /// Read decoded PCM on the movie clock. Counting samples from zero would
    /// miss offsets represented by presentation timestamps or track edit lists.
    private func audibleRanges(in asset: AVAsset, mix: AVAudioMix? = nil) async throws -> [ClosedRange<Double>] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000
        ])
        output.audioMix = mix
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var ranges: [ClosedRange<Double>] = []
        while let buffer = output.copyNextSampleBuffer() {
            let pts = buffer.presentationTimeStamp.seconds
            try buffer.withAudioBufferList { buffers, _ in
                let channel = try XCTUnwrap(buffers.first)
                let samples = try XCTUnwrap(channel.mData).assumingMemoryBound(to: Float.self)
                for i in 0..<(Int(channel.mDataByteSize) / MemoryLayout<Float>.size) where abs(samples[i]) > 0.04 {
                    let time = pts + Double(i) / 48_000
                    if let previous = ranges.last, time - previous.upperBound < 0.05 {
                        ranges[ranges.count - 1] = previous.lowerBound...time
                    } else {
                        ranges.append(time...time)
                    }
                }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return ranges
    }

    @MainActor
    func testReopenedScreenOnlyClicksStayInFocusThroughTrimmedExport() async throws {
        let folder = try temporaryFolder()
        let clicks = [
            CursorSample(time: 0.6, x: 20.0 / 320, y: 16.0 / 192, clicked: true),
            CursorSample(time: 1.8, x: 200.0 / 320, y: 72.0 / 192, clicked: true),
            CursorSample(time: 3.0, x: 300.0 / 320, y: 176.0 / 192, clicked: true)
        ]
        // Draw a static desktop with three white buttons. Each 2× crop contains only one.
        let asset = AVURLAsset(url: try await SyntheticMovie.make(in: folder))
        let session = try XCTUnwrap(AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality))
        session.videoComposition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            let bounds = request.sourceImage.extent
            var image = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3)).cropped(to: bounds)
            for click in clicks {
                let button = CGRect(x: bounds.width * click.x - 5, y: bounds.height * (1 - click.y) - 5,
                                    width: 10, height: 10)
                image = CIImage(color: .white).cropped(to: button).composited(over: image)
            }
            request.finish(with: image, context: nil)
        }
        let url = folder.appendingPathComponent("desktop.mov")
        try await session.export(to: url, as: .mov)
        try await RecordingFiles.save(clicks, for: url)
        let reopened = try await RecordingFiles.load(for: url)
        XCTAssertEqual(reopened, clicks)
        XCTAssertNil(try RecordingFiles.loadCamera(for: url))
        let plan = ZoomPlan(samples: reopened, duration: 4, amount: 2)
        let preview = try await MoviePipeline.preview(url: url, plan: plan)
        XCTAssertNil(preview.audioMix)
        let trim = TrimRange(start: 0.6, end: 3.8)
        let output = folder.appendingPathComponent("screen.mp4")
        try await MoviePipeline.export(url: url, to: output, trim: trim, plan: plan, progress: { _ in })

        // Sample after each pan settles. At the edges the crop must stop at the
        // screen boundary, leaving the button twice its original distance from it.
        let times = clicks.map { $0.time + 0.3 }
        let shown = try await buttonCenters(in: preview.asset, composition: XCTUnwrap(preview.videoComposition),
                                            times: times, duration: 4)
        let saved = try await buttonCenters(in: AVURLAsset(url: output), composition: nil,
                                            times: times.map { $0 - trim.start }, duration: trim.duration)
        let expected = [CGPoint(x: 40, y: 32), CGPoint(x: 160, y: 96), CGPoint(x: 280, y: 160)]
        for (target, (live, encoded)) in zip(expected, zip(shown, saved)) {
            XCTAssertEqual(live.x, target.x, accuracy: 2)
            XCTAssertEqual(live.y, target.y, accuracy: 2)
            XCTAssertEqual(encoded.x, live.x, accuracy: 1)
            XCTAssertEqual(encoded.y, live.y, accuracy: 1)
        }
    }

    private func buttonCenters(in asset: AVAsset, composition: AVVideoComposition?,
                               times: [Double], duration: Double) async throws -> [CGPoint] {
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertTrue(audio.isEmpty)
        XCTAssertEqual(tracks.count, 1)
        let reader = try AVAssetReader(asset: asset)
        let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let video: AVAssetReaderOutput
        if let composition {
            let composed = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: settings)
            composed.videoComposition = composition
            video = composed
        } else {
            video = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: settings)
        }
        reader.add(video)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var centers: [CGPoint] = []
        var frames = 0
        while let sample = video.copyNextSampleBuffer() {
            let time = sample.presentationTimeStamp.seconds
            XCTAssertEqual(time, Double(frames) / 30, accuracy: 0.001)
            frames += 1
            let pixels = try XCTUnwrap(sample.imageBuffer)
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
            for y in [1, height / 2, height - 2] {
                for x in [1, width / 2, width - 2] {
                    XCTAssertGreaterThan(base[y * stride + x * 4], 25, "Black pixels at \(time)s")
                }
            }
            guard times.contains(where: { abs($0 - time) < 0.001 }) else { continue }
            var sumX = 0, sumY = 0, count = 0
            for y in 0..<height {
                for x in 0..<width where base[y * stride + x * 4] > 185 {
                    sumX += x
                    sumY += y
                    count += 1
                }
            }
            XCTAssertEqual(count, 20 * 20, accuracy: 45)
            centers.append(CGPoint(x: Double(sumX) / Double(count) + 0.5, y: Double(sumY) / Double(count) + 0.5))
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(frames, Int((duration * 30).rounded()))
        XCTAssertEqual(centers.count, times.count)
        return centers
    }

    func testSilentExportWithZoomOffRetainsOriginalFraming() async throws {
        let folder = try temporaryFolder()
        let url = try await SyntheticMovie.make(in: folder)
        let output = folder.appendingPathComponent("silent.mp4")
        let plan = ZoomPlan(
            samples: [CursorSample(time: 2, x: 0.75, y: 0.25, clicked: true)],
            duration: 4, amount: 1
        )
        try await MoviePipeline.export(
            url: url, to: output, trim: TrimRange(start: 0, end: 4), plan: plan, progress: { _ in }
        )
        let result = try await MoviePipeline.inspect(url: output)
        XCTAssertFalse(result.hasAudio)
        XCTAssertEqual(result.duration, 4, accuracy: 0.08)
        let frames = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        let width = try await targetWidth(in: frames, at: 2.5, centered: false)
        XCTAssertEqual(width, 24, accuracy: 2)
    }

    func testSilentEndOnlyTrimDoesNotKeepPicturesBeyondTheCut() async throws {
        let folder = try temporaryFolder()
        let url = try await SyntheticMovie.make(in: folder)
        let output = folder.appendingPathComponent("end-only.mp4")
        // Cut between frames 32 and 33 of the 24 fps source, away from a keyframe.
        let trim = TrimRange(start: 0, end: 1.35)
        try await MoviePipeline.export(url: url, to: output, trim: trim,
                                       plan: ZoomPlan(samples: [], duration: 4, amount: 1), progress: { _ in })
        let movie = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let audio = try await movie.loadTracks(withMediaType: .audio)
        XCTAssertTrue(audio.isEmpty)
        let tracks = try await movie.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let range = try await track.load(.timeRange)
        XCTAssertEqual(range.start.seconds, 0, accuracy: 0.001)
        XCTAssertEqual(range.duration.seconds, trim.duration, accuracy: 1.0 / 24)

        let reader = try AVAssetReader(asset: movie)
        let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(video)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var decoded = 0
        while let sample = video.copyNextSampleBuffer() {
            let time = sample.presentationTimeStamp.seconds
            XCTAssertEqual(time, Double(decoded) / 24, accuracy: 0.001)
            XCTAssertLessThan(time, trim.end)
            decoded += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(decoded, 33)

        // An MP4 edit list can hide later reference pictures from the reader.
        // Inspect coded samples too, relative to the first presentation timestamp.
        let cursor = try XCTUnwrap(track.makeSampleCursor(presentationTimeStamp: .zero))
        let origin = cursor.presentationTimeStamp
        var coded = 0
        repeat {
            XCTAssertLessThan((cursor.presentationTimeStamp - origin).seconds, trim.end)
            coded += 1
        } while cursor.stepInPresentationOrder(byCount: 1) == 1
        XCTAssertEqual(coded, decoded)
    }

    func testInvalidSelectionsCannotProduceOutput() async throws {
        let folder = try temporaryFolder()
        let url = try await SyntheticMovie.make(in: folder)
        let output = folder.appendingPathComponent("invalid.mp4")
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        for trim in [
            TrimRange(start: -1, end: 1), TrimRange(start: 2, end: 2),
            TrimRange(start: 3, end: 2), TrimRange(start: 0, end: 5),
            TrimRange(start: .nan, end: 2), TrimRange(start: 1, end: .infinity)
        ] {
            do {
                try await MoviePipeline.export(url: url, to: output, trim: trim, plan: plan, progress: { _ in })
                XCTFail("Export succeeded with an invalid range")
            } catch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            }
        }
    }

    @MainActor
    func testExportProtectsExistingFilesAndCleansUpOnCancellation() async throws {
        let folder = try temporaryFolder()
        let url = try await SyntheticMovie.make(in: folder)
        let plan = ZoomPlan(samples: [], duration: 4, amount: 1)
        let trim = TrimRange(start: 0, end: 4)
        let existing = folder.appendingPathComponent("existing.mp4")
        let contents = Data("saved movie".utf8)
        try contents.write(to: existing)
        do {
            try await MoviePipeline.export(url: url, to: existing, trim: trim, plan: plan, progress: { _ in })
            XCTFail("An existing file must never be used as the temporary export destination.")
        } catch {
            XCTAssertEqual(try Data(contentsOf: existing), contents)
        }

        let cancelled = folder.appendingPathComponent("cancelled.mp4")
        let task = Task {
            try await MoviePipeline.export(url: url, to: cancelled, trim: trim, plan: plan, progress: { _ in })
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelled export succeeded")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
    }

    /// Read back the rendered pixels. A zoom centered on the wrong quadrant
    /// either loses the target entirely or leaves it far from the center.
    private func targetWidth(in generator: AVAssetImageGenerator, at seconds: Double, centered: Bool = true) async throws -> Int {
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        let width = image.width, height = image.height
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let row = centered ? height / 2 : height / 4
        let target = (0..<width).filter { pixels[row * width + $0] > 180 }
        guard let left = target.first, let right = target.last else { return 0 }
        XCTAssertEqual((left + right) / 2, centered ? width / 2 : width * 3 / 4, accuracy: 4)
        return target.count
    }

    /// Check the decoded signal, since a nonempty track can still be silent
    /// or contain only one input. Measure each tone independent of its phase.
    private func assertAudible(_ tones: [Double], in url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 12_000))
        try file.read(into: pcm)
        let samples = try XCTUnwrap(pcm.floatChannelData)[0]
        let count = Int(pcm.frameLength)
        XCTAssertGreaterThan(count, 0)
        for frequency in tones {
            var x = 0.0, y = 0.0
            let step = 2 * Double.pi * frequency / file.processingFormat.sampleRate
            for i in 0..<count {
                x += Double(samples[i]) * cos(step * Double(i))
                y += Double(samples[i]) * sin(step * Double(i))
            }
            XCTAssertGreaterThan(2 * hypot(x, y) / Double(count), 0.02, "Missing \(frequency) Hz track")
        }
    }
}
