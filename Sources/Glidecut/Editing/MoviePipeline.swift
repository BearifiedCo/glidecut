import AVFoundation
import CoreImage
import Foundation

struct MovieInfo {
    let duration: Double
    let size: CGSize
    let hasAudio: Bool
}

enum MoviePipeline {
    private enum Failure: LocalizedError {
        case noVideo, invalidTrim, cannotMix, cannotExport

        var errorDescription: String? {
            switch self {
            case .noVideo: return "This file has no readable video frames."
            case .invalidTrim: return "Choose a nonempty range within the recording."
            case .cannotMix: return "Glidecut couldn’t combine the recording’s tracks."
            case .cannotExport: return "This video can’t be exported as an H.264 MP4."
            }
        }
    }

    static func inspect(url: URL) async throws -> MovieInfo {
        let source = try await Source(url: url)
        let (size, transform) = try await source.video.load(.naturalSize, .preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(transform)
        guard bounds.width > 0, bounds.height > 0 else { throw Failure.noVideo }
        return MovieInfo(duration: source.duration.seconds, size: bounds.size, hasAudio: !source.audio.isEmpty)
    }

    @MainActor
    static func preview(
        url: URL, plan: ZoomPlan, camera: CameraOverlay? = nil, audioOffsetMS: Int = 0
    ) async throws -> AVPlayerItem {
        let render = try await Render(source: Source(url: url), plan: plan, camera: camera, audioOffsetMS: audioOffsetMS)
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: render.asset)
        item.videoComposition = render.video
        item.audioMix = render.mix
        return item
    }

    /// Writes a new MP4. The caller owns the final save-panel replacement decision.
    /// Cancelling the calling task also cancels AVFoundation's export.
    static func export(
        url: URL,
        to destination: URL,
        trim: TrimRange,
        plan: ZoomPlan,
        camera: CameraOverlay? = nil,
        audioOffsetMS: Int = 0,
        presetName: String = AVAssetExportPresetHighestQuality,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists)
        }

        let source = try await Source(url: url)
        let range = try source.selection(trim)
        let render = try await Render(source: source, plan: plan, camera: camera, audioOffsetMS: audioOffsetMS)
        guard let session = AVAssetExportSession(asset: render.asset, presetName: presetName),
              session.supportedFileTypes.contains(.mp4) else { throw Failure.cannotExport }
        if render.video == nil, range.start > .zero || range.end < source.duration {
            // Render either cut boundary. Copying compressed samples may keep
            // an out-of-range reference frame after a tail cut, or shift the
            // first frame for a cut inside a variable-duration screen frame.
            // Keep the screen's original presentation timestamps.
            let output = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: render.asset)
            output.sourceTrackIDForFrameTiming = render.screenID
            session.videoComposition = output
        } else {
            session.videoComposition = render.video
        }
        session.audioMix = render.mix
        // Trim at the session, after applying effects on the recording's absolute timeline.
        session.timeRange = range
        session.shouldOptimizeForNetworkUse = true

        // Use a sibling so moving the completed file is atomic. An existing file
        // created by another process during export will never be deleted.
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".glidecut-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        progress(0)
        // Only the state sequence crosses tasks. Join the monitor even on a
        // failed or cancelled export so it cannot report stale progress.
        let states = session.states(updateInterval: 0.15)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var last = 0.0
                for await state in states {
                    guard !Task.isCancelled else { break }
                    guard case let .exporting(value) = state else { continue }
                    let fraction = value.fractionCompleted
                    guard fraction > last, fraction < 1 else { continue }
                    last = fraction
                    progress(fraction)
                }
            }
            defer { group.cancelAll() }
            try await session.export(to: temporary, as: .mp4)
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: destination)
        progress(1)
    }

    private struct Source {
        let asset: AVURLAsset
        let video: AVAssetTrack
        let audio: [AVAssetTrack]
        let duration: CMTime

        init(url: URL) async throws {
            try Task.checkCancellation()
            let input = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let (duration, tracks) = try await input.load(.duration, .tracks)
            try Task.checkCancellation()
            guard duration.isNumeric, duration > .zero,
                  let video = tracks.first(where: { $0.mediaType == .video }) else {
                throw Failure.noVideo
            }
            self.asset = input
            self.duration = duration
            self.video = video
            self.audio = tracks.filter { $0.mediaType == .audio }
        }

        func selection(_ trim: TrimRange) throws -> CMTimeRange {
            guard trim.start >= 0, trim.end <= duration.seconds, trim.end > trim.start else {
                throw Failure.invalidTrim
            }
            let start = CMTime(seconds: trim.start, preferredTimescale: 60_000)
            let end = trim.end == duration.seconds
                ? duration : CMTime(seconds: trim.end, preferredTimescale: 60_000)
            guard end > start else { throw Failure.invalidTrim }
            return CMTimeRange(start: start, end: end)
        }

        /// A movie may mark the microphone and system tracks as alternatives.
        /// Put them on separate enabled composition tracks and mix explicitly
        /// so a player doesn't silently choose just the first one.
        func editableTracks(audioOffsetMS: Int) async throws -> (AVMutableComposition, AVMutableCompositionTrack, AVAudioMix?) {
            let composition = AVMutableComposition()
            func insert(_ track: AVAssetTrack, range: CMTimeRange, at start: CMTime) throws -> AVMutableCompositionTrack {
                guard let copy = composition.addMutableTrack(
                    withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { throw Failure.cannotMix }
                try copy.insertTimeRange(range, of: track, at: start)
                return copy
            }
            let (picture, transform) = try await video.load(.timeRange, .preferredTransform)
            let screen = try insert(video, range: picture, at: picture.start)
            screen.preferredTransform = transform
            let timeline = CMTimeRange(start: .zero, duration: duration)
            let delay = CMTime(value: Int64(audioOffsetMS), timescale: 1_000)
            var inputs: [AVAudioMixInputParameters] = []
            for track in audio {
                // Shift every original start by the same amount. A negative delay
                // skips the audio before zero. A positive delay clips the tail.
                let range = try await track.load(.timeRange)
                let shifted = CMTimeRange(start: range.start + delay, duration: range.duration)
                let audible = CMTimeRangeGetIntersection(shifted, otherRange: timeline)
                guard audible.isValid, !audible.isEmpty else { continue }
                let slice = CMTimeRange(start: audible.start - delay, duration: audible.duration)
                let copy = try insert(track, range: slice, at: audible.start)
                let input = AVMutableAudioMixInputParameters(track: copy)
                // Allow both tracks to reach full scale simultaneously without clipping.
                input.setVolume(1 / Float(audio.count), at: .zero)
                inputs.append(input)
            }
            guard !inputs.isEmpty, audio.count > 1 else { return (composition, screen, nil) }
            let mix = AVMutableAudioMix()
            mix.inputParameters = inputs
            return (composition, screen, mix)
        }
    }

    /// Both AVPlayer and AVAssetExportSession consume this exact configuration.
    private struct Render {
        let asset: AVAsset
        let screenID: CMPersistentTrackID
        let video: AVVideoComposition?
        let mix: AVAudioMix?

        init(source: Source, plan: ZoomPlan, camera: CameraOverlay?, audioOffsetMS: Int) async throws {
            var holdsLastFrame = false
            if camera != nil || source.audio.count > 1 || (audioOffsetMS != 0 && !source.audio.isEmpty) {
                let (composition, screen, mix) = try await source.editableTracks(audioOffsetMS: audioOffsetMS)
                self.asset = composition
                self.screenID = screen.trackID
                self.mix = mix
                // Audio can define the movie's end. AVFoundation drops trailing
                // empty edits, so hold just the last picture if advancing audio
                // would shorten the movie. No other video timestamp changes.
                if audioOffsetMS != 0, try await composition.load(.duration) < source.duration {
                    let picture = try await source.video.load(.timeRange)
                    let tick = CMTime(value: 1, timescale: max(60_000, picture.duration.timescale))
                    guard let cursor = source.video.makeSampleCursor(presentationTimeStamp: picture.end - tick)
                    else { throw Failure.noVideo }
                    let last = max(picture.start, cursor.presentationTimeStamp)
                    screen.scaleTimeRange(CMTimeRange(start: last, end: picture.end), toDuration: source.duration - last)
                    holdsLastFrame = true
                }
                if let camera, let overlay = try await CameraCompositor.makeVideo(
                    in: composition, screen: screen, duration: source.duration, camera: camera, plan: plan
                ) {
                    video = overlay
                    return
                }
            } else {
                asset = source.asset
                screenID = source.video.trackID
                mix = nil
            }
            guard plan.isEnabled || holdsLastFrame else {
                video = nil
                return
            }

            let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
                let frame = plan.frame(at: request.compositionTime.seconds)
                let image = MoviePipeline.zoom(request.sourceImage, frame: frame)
                request.finish(with: image, context: nil)
            }
            // ScreenCaptureKit can emit sparse frames on a stationary desktop.
            // Animate even between those frames at the recorder's 30 fps cadence.
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            composition.frameDuration = CMTime(value: 1, timescale: 30)
            video = composition
        }
    }

    static func zoom(_ image: CIImage, frame: ZoomFrame) -> CIImage {
        guard frame.scale > 1 else { return image }
        let bounds = image.extent
        let x = bounds.minX + frame.centerX * bounds.width
        // Cursor samples start at the upper left. Core Image starts at the lower left.
        let y = bounds.maxY - frame.centerY * bounds.height
        let transform = CGAffineTransform(
            a: frame.scale, b: 0, c: 0, d: frame.scale,
            tx: bounds.midX - frame.scale * x, ty: bounds.midY - frame.scale * y
        )
        return image.clampedToExtent().transformed(by: transform).cropped(to: bounds)
    }
}
