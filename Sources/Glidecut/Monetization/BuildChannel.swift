import Foundation

/// Official MAS and direct builds compile with a channel flag.
/// Source builds stay fully unlocked under the MIT license.
enum BuildChannel: String, Sendable {
    case source
    case macAppStore
    case direct

    static var current: BuildChannel {
        #if GLIDECUT_MAS
        return .macAppStore
        #elseif GLIDECUT_DIRECT
        return .direct
        #else
        return .source
        #endif
    }

    var isOfficial: Bool { self != .source }
    var isMacAppStore: Bool { self == .macAppStore }
    var isDirect: Bool { self == .direct }

    /// Direct builds may mention the web checkout. MAS must never do so.
    var showsWebCheckout: Bool { self == .direct }
}

enum MonetizationConfig {
    static let productID = Bundle.main.object(forInfoDictionaryKey: "GlideCutProProductID") as? String
        ?? "studio.glidecut.mac.pro"
    static let entitlementAudience = "studio.glidecut.entitlement"
    static let accountAPIHost = Bundle.main.object(forInfoDictionaryKey: "GlideCutAccountAPIHost") as? String
        ?? "accounts.glidecut.app"
    static let allowedNetworkHosts: Set<String> = [
        accountAPIHost,
        "appleid.apple.com",
        "appleid.cdn-apple.com"
    ]
    /// Embedded verification keys only. The signing private key never ships in the app.
    static let entitlementPublicKeys: [String: String] = [
        "gc-2027-a": "U/nVJA37X1htGeLTvFRzjk2x0IquTW69skH2KpiOkeQ=",
        "gc-2027-b": "v/6zAwi1J/9wDwty0CcgREmD8YeyM2sKxBb27KnsnMU="
    ]
    static let tokenMaxAge: TimeInterval = 60 * 60 * 24 * 400
    static let magicLinkTTL: TimeInterval = 15 * 60
}
