import AVFoundation
import ScreenCaptureKit

/// Keep the original Retina pixels when they fit in a 4K H.264 frame.
/// Rounding down to even dimensions avoids chroma subsampling artifacts.
enum CaptureSettings {
    static func pixelSize(for filter: SCContentFilter, limitToHD: Bool = false) -> CGSize {
        pixelSize(points: filter.contentRect.size, scale: CGFloat(filter.pointPixelScale), limitToHD: limitToHD)
    }

    static func pixelSize(points: CGSize, scale: CGFloat, limitToHD: Bool = false) -> CGSize {
        guard points.width > 0, points.height > 0, scale > 0,
              points.width.isFinite, points.height.isFinite, scale.isFinite else { return .zero }

        let landscape = points.width >= points.height
        let longEdge: CGFloat = limitToHD ? 1920 : 3840
        let shortEdge: CGFloat = limitToHD ? 1080 : 2160
        let widthLimit = landscape ? longEdge : shortEdge
        let heightLimit = landscape ? shortEdge : longEdge
        let factor = min(scale, widthLimit / points.width, heightLimit / points.height)
        return CGSize(width: floor(points.width * factor / 2) * 2,
                      height: floor(points.height * factor / 2) * 2)
    }

    static func configuration(
        size: CGSize, systemAudio: Bool, microphone: Bool, microphoneID: String? = nil
    ) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.streamName = "Glidecut"
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 5
        config.showsCursor = true
        config.ignoreShadowsSingleWindow = true
        config.preservesAspectRatio = true
        config.scalesToFit = true
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = microphone
        config.microphoneCaptureDeviceID = microphone ? microphoneID : nil
        return config
    }

    /// An audio-only meter uses the same filter and process exclusion as the
    /// recorder. Minimize the video surface and never attach a video output.
    static func monitorConfiguration() -> SCStreamConfiguration {
        let config = configuration(size: CGSize(width: 2, height: 2), systemAudio: true, microphone: false)
        config.streamName = "Glidecut audio meter"
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3
        config.showsCursor = false
        return config
    }
}
