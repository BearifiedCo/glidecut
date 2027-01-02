import Foundation
import StoreKit

enum PurchaseState: Equatable {
    case idle
    case purchasing
    case pending
    case cancelled
    case restored
    case failed(String)
}

enum StoreKitEntitlementScan {
    struct Snapshot: Equatable {
        var productID: String
        var revoked: Bool
        var familyShared: Bool
    }

    /// Recompute from the full entitlement set. A revoked family-shared
    /// transaction must not hide another still-valid purchase.
    static func hasActivePro(productID: String, transactions: [Snapshot]) -> Bool {
        transactions.contains { $0.productID == productID && !$0.revoked }
    }
}

/// StoreKit 2 wrapper used by the MAS build. Direct and source builds compile
/// the type but never start a purchase session.
@MainActor
final class StoreKitPurchases {
    private(set) var product: Product?
    private(set) var hasActivePurchase = false
    private(set) var state: PurchaseState = .idle
    private var updates: Task<Void, Never>?
    var onEntitlementsChanged: (() async -> Void)?

    func start() {
        #if GLIDECUT_MAS
        updates?.cancel()
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.handleTransactionUpdate(update)
            }
        }
        Task { await refresh() }
        #endif
    }

    func stop() {
        updates?.cancel()
        updates = nil
    }

    func refresh() async {
        #if GLIDECUT_MAS
        var snapshots: [StoreKitEntitlementScan.Snapshot] = []
        for await entitlement in Transaction.currentEntitlements {
            guard case .verified(let transaction) = entitlement else { continue }
            snapshots.append(.init(
                productID: transaction.productID,
                revoked: transaction.revocationDate != nil,
                familyShared: transaction.ownershipType == .familyShared
            ))
        }
        hasActivePurchase = StoreKitEntitlementScan.hasActivePro(productID: MonetizationConfig.productID, transactions: snapshots)
        do {
            let products = try await Product.products(for: [MonetizationConfig.productID])
            product = products.first
        } catch {
            product = nil
        }
        #endif
    }

    func buy(accountID: UUID?) async {
        #if GLIDECUT_MAS
        state = .purchasing
        do {
            if product == nil { await refresh() }
            guard let product else {
                state = .failed("Pro is not available from the App Store yet.")
                return
            }
            var options: Set<Product.PurchaseOption> = []
            if let accountID {
                options.insert(.appAccountToken(accountID))
            }
            let result = try await product.purchase(options: options)
            switch result {
            case .success(let verification):
                await finishAndRecompute(verification)
                state = hasActivePurchase ? .idle : .failed("The purchase could not be verified.")
            case .userCancelled:
                state = .cancelled
            case .pending:
                state = .pending
            @unknown default:
                state = .failed("The App Store returned an unknown purchase result.")
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
        #else
        state = .failed("In-app purchase is only available in the Mac App Store build.")
        #endif
    }

    func restore() async {
        #if GLIDECUT_MAS
        do {
            try await AppStore.sync()
            await refresh()
            state = hasActivePurchase ? .restored : .idle
        } catch is CancellationError {
            state = .cancelled
        } catch {
            let nsError = error as NSError
            if nsError.domain == SKErrorDomain && nsError.code == SKError.paymentCancelled.rawValue {
                state = .cancelled
            } else {
                state = .failed(error.localizedDescription)
            }
        }
        #endif
    }

    func signedTransactionJWS() async -> String? {
        #if GLIDECUT_MAS
        for await entitlement in Transaction.currentEntitlements {
            if case .verified(let transaction) = entitlement,
               transaction.productID == MonetizationConfig.productID,
               transaction.revocationDate == nil {
                return entitlement.jwsRepresentation
            }
        }
        #endif
        return nil
    }

    /// Every Transaction.updates event finishes a verified transaction, then
    /// re-derives Pro from the full currentEntitlements set and notifies the
    /// entitlement controller so the app tier updates immediately.
    func handleTransactionUpdate(_ result: VerificationResult<Transaction>) async {
        #if GLIDECUT_MAS
        if case .verified(let transaction) = result {
            await transaction.finish()
        }
        await refresh()
        #endif
        await notifyEntitlementsChanged()
    }

    func noteEntitlementChangeForTests() async {
        await refresh()
        await notifyEntitlementsChanged()
    }

    private func notifyEntitlementsChanged() async {
        await onEntitlementsChanged?()
    }

    private func finishAndRecompute(_ result: VerificationResult<Transaction>) async {
        await handleTransactionUpdate(result)
    }
}
