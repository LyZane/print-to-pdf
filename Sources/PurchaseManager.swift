import Foundation
import StoreKit

@MainActor
final class PurchaseManager: ObservableObject {
    static let shared = PurchaseManager()
    static let yearlyProductID = "com.printtopdf.app.pro.yearly"
    static let lifetimeProductID = "com.printtopdf.app.pro.lifetime"
    private static let productIDs = [yearlyProductID, lifetimeProductID]

    @Published private(set) var products: [Product] = []
    @Published private(set) var isUnlimited = false
    @Published private(set) var hasLifetime = false
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var purchasingProductID: String?
    @Published private(set) var isRestoring = false
    @Published var message: String?

    var onEntitlementChanged: (() -> Void)?

    private let defaults = UserDefaults.standard
    private let lifetimeKey = "Purchase.Lifetime"
    private let subscriptionExpirationKey = "Purchase.SubscriptionExpiration"
    private var updatesTask: Task<Void, Never>?
    private var started = false

    private init() {
        let lifetime = defaults.bool(forKey: lifetimeKey)
        let expiration = cachedExpiration()
        hasLifetime = lifetime
        isUnlimited = lifetime || (expiration?.timeIntervalSince1970 ?? 0) > Date().timeIntervalSince1970
        UsageQuota.shared.setEntitlement(lifetime: lifetime, subscriptionExpiration: expiration)
    }

    func start() {
        guard !started else { return }
        started = true
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                await self?.handleTransactionUpdate(result)
            }
        }
        Task {
            await refreshProducts()
            await refreshEntitlements()
        }
    }

    func displayPrice(for productID: String) -> String {
        if let product = products.first(where: { $0.id == productID }) {
            return product.displayPrice
        }
        return productID == Self.yearlyProductID ? "$4.00" : "$6.00"
    }

    func product(for productID: String) -> Product? {
        products.first { $0.id == productID }
    }

    func refreshProducts() async {
        isLoadingProducts = true
        message = nil
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(for: Self.productIDs)
            products = Self.productIDs.compactMap { id in loaded.first(where: { $0.id == id }) }
            if products.isEmpty {
                message = L10n.string("membership.unavailable")
            }
        } catch {
            products = []
            message = L10n.string("membership.unavailable")
            DiagnosticLogger.record("store.products.failed", details: ["error": error.localizedDescription])
        }
    }

    func purchase(productID: String) async {
        guard let product = product(for: productID) else {
            message = L10n.string("membership.unavailable")
            return
        }
        purchasingProductID = productID
        message = nil
        defer { purchasingProductID = nil }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await transaction.finish()
                await refreshEntitlements()
                message = L10n.string("membership.purchase_success")
                DiagnosticLogger.record("store.purchase.succeeded", details: ["product": productID])
            case .pending:
                message = L10n.string("membership.pending")
            case .userCancelled:
                break
            @unknown default:
                message = L10n.string("status.operation_incomplete")
            }
        } catch {
            message = L10n.format("membership.purchase_failed", error.localizedDescription)
            DiagnosticLogger.record("store.purchase.failed", details: ["error": error.localizedDescription])
        }
    }

    func restorePurchases() async {
        isRestoring = true
        message = nil
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            message = L10n.string(isUnlimited ? "membership.restore_success" : "membership.no_purchase")
        } catch {
            message = L10n.format("membership.purchase_failed", error.localizedDescription)
            DiagnosticLogger.record("store.restore.failed", details: ["error": error.localizedDescription])
        }
    }

    func refreshEntitlements() async {
        var lifetime = false
        var expiration: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.revocationDate == nil,
                  !transaction.isUpgraded else { continue }
            switch transaction.productID {
            case Self.lifetimeProductID:
                lifetime = true
            case Self.yearlyProductID:
                if let transactionExpiration = transaction.expirationDate,
                   transactionExpiration > Date(),
                   expiration.map({ transactionExpiration > $0 }) ?? true {
                    expiration = transactionExpiration
                }
            default:
                break
            }
        }
        applyEntitlement(lifetime: lifetime, subscriptionExpiration: expiration)
    }

    private func handleTransactionUpdate(_ result: VerificationResult<Transaction>) async {
        do {
            let transaction = try checkVerified(result)
            await transaction.finish()
            await refreshEntitlements()
        } catch {
            message = error.localizedDescription
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .verified(let value):
            return value
        case .unverified:
            throw PurchaseError.verificationFailed
        }
    }

    private func applyEntitlement(lifetime: Bool, subscriptionExpiration: Date?) {
        let unlimited = lifetime || (subscriptionExpiration?.timeIntervalSince1970 ?? 0) > Date().timeIntervalSince1970
        let changed = unlimited != isUnlimited
        hasLifetime = lifetime
        isUnlimited = unlimited
        defaults.set(lifetime, forKey: lifetimeKey)
        if let subscriptionExpiration {
            defaults.set(subscriptionExpiration.timeIntervalSince1970, forKey: subscriptionExpirationKey)
        } else {
            defaults.removeObject(forKey: subscriptionExpirationKey)
        }
        UsageQuota.shared.setEntitlement(lifetime: lifetime, subscriptionExpiration: subscriptionExpiration)
        if changed {
            onEntitlementChanged?()
        }
    }

    private func cachedExpiration() -> Date? {
        guard defaults.object(forKey: subscriptionExpirationKey) != nil else { return nil }
        return Date(timeIntervalSince1970: defaults.double(forKey: subscriptionExpirationKey))
    }
}

private enum PurchaseError: LocalizedError {
    case verificationFailed

    var errorDescription: String? {
        L10n.string("membership.verification_failed")
    }
}
