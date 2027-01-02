import Foundation
import StoreKit

enum ChinaPrivacy {
    /// MAS uses the StoreKit storefront. Direct builds fall back to locale
    /// when Storefront.current is unavailable.
    nonisolated(unsafe) static var storefrontCountryCode: String?

    nonisolated(unsafe) static var localeRegionOverride: String?

    static var isChinaRegion: Bool {
        if storefrontCountryCode == "CHN" { return true }
        let locale = localeRegionOverride ?? Locale.current.region?.identifier
        return locale == "CN"
    }

    static var hasConsent: Bool {
        KeychainStore.get(.chinaConsent) == "granted"
    }

    static var needsConsentScreen: Bool {
        isChinaRegion && !hasConsent
    }

    static var allowsAccountNetwork: Bool {
        !isChinaRegion || hasConsent
    }

    static let blockedMessage = "Account sign-in needs a separate consent for China-region users before any personal information leaves this Mac."

    static func grantConsent() {
        KeychainStore.set("granted", for: .chinaConsent)
    }

    static func revokeConsent() {
        KeychainStore.delete(.chinaConsent)
    }

    @discardableResult
    static func refreshStorefront() async -> Bool {
        if let storefront = await Storefront.current {
            storefrontCountryCode = storefront.countryCode
            return storefront.countryCode == "CHN"
        }
        storefrontCountryCode = nil
        return Locale.current.region?.identifier == "CN"
    }
}
