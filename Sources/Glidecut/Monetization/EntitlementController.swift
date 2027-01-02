import Foundation
import Observation
import StoreKit

@MainActor @Observable
final class EntitlementController {
    private(set) var tier: AccessTier = BuildChannel.current.isOfficial ? .free : .source
    private(set) var storeKitActive = false
    private(set) var accountPro = false
    private(set) var legacyActive = false
    var paywallFeature: ProFeature?
    var showAccount = false
    var showChinaConsent = false
    var purchaseState: PurchaseState = .idle
    var accountMessage: String?

    let store = StoreKitPurchases()
    let account = AccountClient()

    var isSignedIn: Bool { account.session != nil }
    var accountID: UUID? { account.session?.accountID }

    func start() async {
        await ChinaPrivacy.refreshStorefront()
        if ChinaPrivacy.needsConsentScreen { showChinaConsent = true }
        account.restoreCachedSession()
        store.onEntitlementsChanged = { [weak self] in
            await self?.rederive()
        }
        store.start()
        await rederive()
        if account.session != nil {
            _ = await account.refreshEntitlement()
            if let jws = await store.signedTransactionJWS() {
                await account.attachStoreKitTransaction(jws)
            }
            await account.claimLegacyGrant()
            await rederive()
        }
    }

    func rederive() async {
        if !BuildChannel.current.isOfficial {
            tier = .source
            return
        }

        await store.refresh()
        storeKitActive = store.hasActivePurchase

        var tokenLegacy = false
        accountPro = false
        if accountID == nil {
            KeychainStore.delete(.entitlementToken)
        } else if let cached = KeychainStore.get(.entitlementToken) {
            do {
                let claims = try EntitlementToken.verify(cached, allowExpired: true)
                guard let accountID, claims.subject.caseInsensitiveCompare(accountID.uuidString) == .orderedSame else {
                    accountPro = false
                    tokenLegacy = false
                    KeychainStore.delete(.entitlementToken)
                    throw EntitlementTokenError.altered
                }
                accountPro = claims.pro
                tokenLegacy = claims.legacy
            } catch EntitlementTokenError.revoked {
                accountPro = false
                KeychainStore.delete(.entitlementToken)
            } catch {
                accountPro = false
            }
        }

        if BuildChannel.current.isMacAppStore {
            legacyActive = await LegacyGrant.verifiedMacAppStoreGrant()
        } else {
            legacyActive = LegacyGrant.persistDirectGrantIfNeeded() || KeychainStore.get(.legacyGrant) == "v0.2"
        }
        legacyActive = legacyActive || tokenLegacy

        if storeKitActive || accountPro {
            tier = .pro
        } else if legacyActive {
            tier = .legacyV02
        } else {
            tier = .free
        }
        purchaseState = store.state
    }

    func request(_ feature: ProFeature) -> Bool {
        if tier.allows(feature) || !BuildChannel.current.isOfficial { return true }
        paywallFeature = feature
        return false
    }

    func buy() async {
        await store.buy(accountID: accountID)
        purchaseState = store.state
        if store.hasActivePurchase, let jws = await store.signedTransactionJWS() {
            await account.attachStoreKitTransaction(jws)
        }
        await rederive()
    }

    func restore() async {
        await store.restore()
        if account.session != nil {
            _ = await account.refreshEntitlement()
        }
        purchaseState = store.state
        await rederive()
    }

    func signOut() async {
        await account.signOutRemote()
        account.signOut(clearLegacy: false)
        await rederive()
    }

    func deleteAccount() async -> Bool {
        let deleted = await account.deleteAccount()
        await rederive()
        return deleted
    }
}
