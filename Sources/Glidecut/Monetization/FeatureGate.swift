import Foundation

enum ProFeature: String, CaseIterable, Sendable {
    case camera
    case systemAudio
    case adjustableZoom
    case fourK
    case manualAudioSync
    case savedProjects
    case styleTemplates
    case batchExport

    var title: String {
        switch self {
        case .camera: return "Camera presenter overlay"
        case .systemAudio: return "System audio recording"
        case .adjustableZoom: return "Adjustable zoom"
        case .fourK: return "4K recording and export"
        case .manualAudioSync: return "Manual audio sync"
        case .savedProjects: return "Saved editable projects"
        case .styleTemplates: return "Reusable style templates"
        case .batchExport: return "Batch export"
        }
    }

    /// Features that shipped in v0.2. New v0.3 tools are Pro-only, even for early users.
    var shippedInV02: Bool {
        switch self {
        case .camera, .systemAudio, .adjustableZoom, .fourK, .manualAudioSync:
            return true
        case .savedProjects, .styleTemplates, .batchExport:
            return false
        }
    }
}

enum AccessTier: Equatable, Sendable {
    case source
    case free
    case legacyV02
    case pro

    func allows(_ feature: ProFeature) -> Bool {
        switch self {
        case .source, .pro:
            return true
        case .legacyV02:
            return feature.shippedInV02
        case .free:
            return false
        }
    }
}

enum FeatureGate {
    static let freeZoom = 1.8
    static let proZoomAmounts = [1.4, 1.8, 2.2, 2.6]
    static let freeExportLongEdge = 1920.0
    static let freeExportShortEdge = 1080.0

    static func allowedZoomAmounts(for tier: AccessTier) -> [Double] {
        tier.allows(.adjustableZoom) ? proZoomAmounts : [freeZoom]
    }

    static func clampedZoom(_ amount: Double, enabled: Bool, tier: AccessTier) -> Double {
        guard enabled else { return amount }
        if tier.allows(.adjustableZoom) {
            return proZoomAmounts.contains(amount) ? amount : freeZoom
        }
        return freeZoom
    }

    static func requiresPaywall(_ feature: ProFeature, tier: AccessTier) -> Bool {
        BuildChannel.current.isOfficial && !tier.allows(feature)
    }

    static func recordingLimitToHD(userWantsHDLimit: Bool, tier: AccessTier) -> Bool {
        if !BuildChannel.current.isOfficial { return userWantsHDLimit }
        return tier.allows(.fourK) ? userWantsHDLimit : true
    }

    static func exportExceedsFreeHD(_ size: CGSize) -> Bool {
        let longEdge = max(size.width, size.height)
        let shortEdge = min(size.width, size.height)
        return longEdge > freeExportLongEdge + 1 || shortEdge > freeExportShortEdge + 1
    }
}
