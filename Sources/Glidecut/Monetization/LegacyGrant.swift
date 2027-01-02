import Foundation
import StoreKit

enum LegacyGrant {
    static let v02VersionPrefix = "0.2"

    /// MAS grandfathering uses only a verified AppTransaction.
    static func macAppStoreEligible(originalAppVersion: String?) -> Bool {
        guard let originalAppVersion else { return false }
        let trimmed = originalAppVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "0.2" || trimmed.hasPrefix("0.2.")
    }

    static func signedMacAppStoreTransaction() async -> String? {
        #if GLIDECUT_MAS
        do {
            let result = try await AppTransaction.shared
            guard case .verified = result else { return nil }
            return result.jwsRepresentation
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    static func verifiedMacAppStoreGrant() async -> Bool {
        #if GLIDECUT_MAS
        do {
            let result = try await AppTransaction.shared
            guard case .verified(let transaction) = result else { return false }
            return macAppStoreEligible(originalAppVersion: transaction.originalAppVersion)
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    /// Direct builds record a one-time local grant when v0.2 leftovers exist.
    /// This is easy to imitate and is acceptable because the source is MIT.
    static func detectDirectLegacyInstall(
        moviesFolder: URL = RecordingFiles.folder,
        fileManager: FileManager = .default
    ) -> Bool {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: moviesFolder.path, isDirectory: &isDirectory), isDirectory.boolValue {
            let contents = (try? fileManager.contentsOfDirectory(atPath: moviesFolder.path)) ?? []
            if contents.contains(where: { name in
                let lower = name.lowercased()
                return lower.hasSuffix(".mov") || lower.hasSuffix(".mp4") || lower.hasSuffix(".cursor.json")
            }) {
                return true
            }
        }
        let defaults = UserDefaults.standard.dictionaryRepresentation()
        return defaults.keys.contains { $0.localizedCaseInsensitiveContains("glidecut") }
    }

    static func persistDirectGrantIfNeeded() -> Bool {
        if KeychainStore.get(.legacyGrant) == "v0.2" { return true }
        guard BuildChannel.current.isDirect || BuildChannel.current == .source else { return false }
        guard detectDirectLegacyInstall() else { return false }
        KeychainStore.set("v0.2", for: .legacyGrant)
        return true
    }
}
