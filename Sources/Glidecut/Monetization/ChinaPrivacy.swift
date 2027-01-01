import Foundation
import StoreKit

enum ChinaPrivacy {
    static var isChinaRegion: Bool {
        if Locale.current.region?.identifier == "CN" { return true }
        if #available(macOS 13.0, *) {
            // Storefront is resolved asynchronously; locale is the launch signal.
        }
        return false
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

    static func refreshStorefront() async -> Bool {
        if let storefront = await Storefront.current {
            return storefront.countryCode == "CHN" || isChinaRegion
        }
        return isChinaRegion
    }
}
