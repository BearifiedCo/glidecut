import AVFoundation
import Foundation

enum ExportPolicy {
    static func presetName(for size: CGSize, tier: AccessTier) -> String {
        if !BuildChannel.current.isOfficial || tier.allows(.fourK) || !FeatureGate.exportExceedsFreeHD(size) {
            return AVAssetExportPresetHighestQuality
        }
        return AVAssetExportPreset1920x1080
    }
}
