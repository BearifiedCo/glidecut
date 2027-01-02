import Foundation

/// The direct-build updater stays behind GLIDECUT_DIRECT and is omitted from MAS.
enum DirectUpdates {
    static var isEnabled: Bool {
        #if GLIDECUT_DIRECT && canImport(Sparkle)
        return true
        #else
        return false
        #endif
    }

    static func startIfNeeded() {
        #if GLIDECUT_DIRECT && canImport(Sparkle)
        // The Sparkle EdDSA public key is supplied at direct-build signing time.
        // The private key stays in Alex's vault and is never stored in this repo.
        #endif
    }
}
