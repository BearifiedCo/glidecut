import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

/// AVFoundation decodes and seeks both tracks together. The compositor has
/// no playback cursor, so scrubbing and nonsequential export requests agree.
final class CameraCompositor: NSObject, AVVideoCompositing {
    private let context = CIContext(options: [.cacheIntermediates: false])

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA
        ]]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    static func makeVideo(
        in asset: AVMutableComposition, screen: AVMutableCompositionTrack,
        duration: CMTime, camera: CameraOverlay, plan: ZoomPlan
    ) async throws -> AVVideoComposition? {
        let file = AVURLAsset(url: camera.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await file.loadTracks(withMediaType: .video).first,
              camera.offset.isFinite, camera.diameter.isFinite else { throw CocoaError(.fileReadCorruptFile) }

        // cameraTime = screenTime + offset. Intersect before inserting so an
        // early or late camera can never extend or shift the primary movie.
        let offset = CMTime(seconds: camera.offset, preferredTimescale: 60_000)
        let recording = CMTimeRange(start: .zero, duration: duration)
        let source = try await track.load(.timeRange)
        let shifted = CMTimeRange(start: source.start - offset, duration: source.duration)
        let visible = CMTimeRangeGetIntersection(shifted, otherRange: recording)
        guard visible.isValid, !visible.isEmpty else { return nil }

        guard let insert = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CocoaError(.fileReadCorruptFile) }
        let slice = CMTimeRange(start: visible.start + offset, duration: visible.duration)
        try insert.insertTimeRange(slice, of: track, at: visible.start)
        let size = try await screen.load(.naturalSize)
        let output = CGRect(origin: .zero, size: size).applying(screen.preferredTransform).size
        let instruction = Instruction(
            recording: recording, visible: visible, plan: plan,
            screen: Layer(id: screen.trackID, orientation: screen.preferredTransform),
            camera: Layer(id: insert.trackID, orientation: try await track.load(.preferredTransform)),
            bubble: Bubble(size: output, camera: camera)
        )
        let result = AVMutableVideoComposition()
        result.customVideoCompositorClass = CameraCompositor.self
        result.renderSize = output
        result.frameDuration = CMTime(value: 1, timescale: 30)
        result.instructions = [instruction]
        return result
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    // Each request is completed synchronously on AVFoundation's rendering
    // thread. There is no second queue of stale requests to drain when seeking.
    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? Instruction,
              let buffer = request.renderContext.newPixelBuffer() else {
            request.finish(with: CocoaError(.coderInvalidValue))
            return
        }
        let canvas = CGRect(origin: .zero, size: request.renderContext.size)
        let screen = instruction.screen.image(in: request) ?? CIImage(color: .black).cropped(to: canvas)
        let time = request.compositionTime
        var image = MoviePipeline.zoom(screen, frame: instruction.plan.frame(at: time.seconds))
        if instruction.visible.containsTime(time), let camera = instruction.camera.image(in: request) {
            image = instruction.bubble.place(camera, on: image)
        }
        context.render(image.cropped(to: canvas), to: buffer)
        request.finish(withComposedVideoFrame: buffer)
    }

    private final class Instruction: NSObject, AVVideoCompositionInstructionProtocol {
        let timeRange: CMTimeRange
        let visible: CMTimeRange
        let plan: ZoomPlan
        let screen: Layer
        let camera: Layer
        let bubble: Bubble
        let enablePostProcessing = false
        let containsTweening = true
        let passthroughTrackID = kCMPersistentTrackID_Invalid
        var requiredSourceTrackIDs: [NSValue]? { [NSNumber(value: screen.id), NSNumber(value: camera.id)] }

        init(recording: CMTimeRange, visible: CMTimeRange, plan: ZoomPlan,
             screen: Layer, camera: Layer, bubble: Bubble) {
            self.timeRange = recording
            self.visible = visible
            self.plan = plan
            self.screen = screen
            self.camera = camera
            self.bubble = bubble
        }
    }

    private struct Layer: Sendable {
        let id: CMPersistentTrackID
        let orientation: CGAffineTransform

        func image(in request: AVAsynchronousVideoCompositionRequest) -> CIImage? {
            guard let buffer = request.sourceFrame(byTrackID: id) else { return nil }
            let image = CIImage(cvPixelBuffer: buffer)
            guard !orientation.isIdentity else { return image }
            // Convert the track's upper-left coordinates to Core Image's
            // lower-left origin, then move the upright image to (0, 0).
            let upright = image.transformed(by: CGAffineTransform(
                a: orientation.a, b: -orientation.b, c: -orientation.c, d: orientation.d, tx: 0, ty: 0
            ))
            return upright.transformed(by: CGAffineTransform(
                translationX: -upright.extent.minX, y: -upright.extent.minY
            ))
        }
    }

    private struct Bubble: Sendable {
        let rect: CGRect
        let mask: CIImage
        let frame: CIImage

        init(size: CGSize, camera: CameraOverlay) {
            let placement = camera.layout(in: size)
            // Convert the editor's top-left layout once for Core Image.
            rect = CGRect(x: placement.minX, y: size.height - placement.maxY,
                          width: placement.width, height: placement.height)
            let radius = camera.shape.cornerRadius(forHeight: rect.height)

            func shape(_ bounds: CGRect, _ color: CIColor, inset: CGFloat = 0) -> CIImage {
                let filter = CIFilter.roundedRectangleGenerator()
                filter.extent = bounds.insetBy(dx: inset, dy: inset)
                filter.radius = Float(max(0, radius - inset))
                filter.color = color
                return filter.outputImage ?? .empty()
            }
            let stroke = min(rect.height * 0.25, max(1, rect.height * 0.012))
            mask = shape(rect, .white, inset: stroke)
            let ring = shape(rect, CIColor(red: 1, green: 1, blue: 1, alpha: 0.92))
            let shadow = shape(rect.offsetBy(dx: 0, dy: -rect.height * 0.018),
                               CIColor(red: 0, green: 0, blue: 0, alpha: 0.38))
                .applyingGaussianBlur(sigma: rect.height * 0.035)
            frame = ring.composited(over: shadow)
        }

        func place(_ image: CIImage, on screen: CIImage) -> CIImage {
            let size = image.extent
            let scale = max(rect.width / size.width, rect.height / size.height)
            let fill = image.transformed(by: CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale,
                tx: rect.midX - size.midX * scale, ty: rect.midY - size.midY * scale
            ))
            let portrait = fill.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            return portrait.composited(over: frame).composited(over: screen)
        }
    }
}
