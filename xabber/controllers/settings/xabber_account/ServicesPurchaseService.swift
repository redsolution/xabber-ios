import Foundation
import StoreKit
import UIKit

/// First-party cabinet pages are privileged. Host equality alone is insufficient.
struct ServicesCabinetPolicy {
    let baseURL: URL

    init?(baseURL: URL) {
        guard baseURL.scheme?.lowercased() == "https", baseURL.host != nil,
              baseURL.user == nil, baseURL.password == nil else { return nil }
        self.baseURL = baseURL
    }

    var launchURL: URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        var query = components.queryItems?.filter { $0.name != "platform" } ?? []
        query.append(URLQueryItem(name: "platform", value: "ios"))
        components.queryItems = query
        return components.url!
    }

    func allows(_ url: URL, isMainFrame: Bool) -> Bool {
        isMainFrame && url.scheme?.lowercased() == "https"
            && url.host?.lowercased() == baseURL.host?.lowercased()
            && (url.port ?? 443) == (baseURL.port ?? 443)
            && url.user == nil && url.password == nil
    }
}

struct ServicesStoreProduct: Codable, Equatable {
    let productID: String
    let priceID: String
    let storeProductID: String
    let name: String
    let displayPrice: String
    let period: String
}

enum ServicesStoreStatus: String {
    case verified, cancelled, pending, failed
}

enum ServicesStoreOutcome {
    case verified(Transaction)
    case cancelled, pending, failed
}

enum ServicesPurchaseStatus: String, Codable {
    case confirmed, verificationPending, cancelled, pending, failed, busy
}

struct ServicesPurchaseResponse: Codable {
    let status: ServicesPurchaseStatus
    let jid: String
    let productID: String?
}

/// Shared by the cabinet bridge and native Premium screens. No global selected
/// account is consulted after an operation begins.
@MainActor
final class ServicesPurchaseService {
    struct Dependencies {
        var authorize: (String) async -> String?
        var catalog: (String) async throws -> [ServicesStoreProduct]
        var purchase: (String, String, UUID) async -> ServicesStoreStatus
        var verify: (String, String?) async -> Bool
        var restore: (String) async throws -> Void
        var pendingProduct: (String) -> String? = { _ in nil }
        var rememberPending: (String, String?) -> Void = { _, _ in }
    }

    static let shared = ServicesPurchaseService(dependencies: .live)
    private let dependencies: Dependencies
    private var purchasing = false
    // Retain unresolved transactions so reopening the cabinet cannot charge again.
    private var awaitingConfirmation: [String: String] = [:]

    init(dependencies: Dependencies) { self.dependencies = dependencies }

    func authorize(jid: String) async -> String? {
        guard !jid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return await dependencies.authorize(jid)
    }

    func catalog(jid: String) async throws -> [ServicesStoreProduct] {
        guard await authorize(jid: jid) != nil else { throw ServiceError.authorization }
        return try await dependencies.catalog(jid)
    }

    func purchase(productID: String, jid: String) async -> ServicesPurchaseResponse {
        func response(_ status: ServicesPurchaseStatus) -> ServicesPurchaseResponse {
            .init(status: status, jid: jid, productID: productID)
        }
        guard !purchasing else { return response(.busy) }
        purchasing = true
        defer { purchasing = false }
        guard await authorize(jid: jid) != nil else { return response(.failed) }
        if let pendingProduct = awaitingConfirmation[jid] ?? dependencies.pendingProduct(jid) {
            let confirmed = await dependencies.verify(jid, pendingProduct)
            if confirmed { clearPending(jid: jid) }
            return .init(status: confirmed ? .confirmed : .verificationPending, jid: jid, productID: pendingProduct)
        }
        guard let products = try? await dependencies.catalog(jid),
              products.contains(where: { $0.storeProductID == productID }) else { return response(.failed) }
        // Save the attempt before presenting Apple: process termination must not
        // turn a possibly completed purchase into a new charge on relaunch.
        awaitingConfirmation[jid] = productID
        dependencies.rememberPending(jid, productID)
        switch await dependencies.purchase(productID, jid, SubscribtionsManager.appAccountToken(for: jid)) {
        case .verified:
            awaitingConfirmation[jid] = productID
            let confirmed = await dependencies.verify(jid, productID)
            if confirmed { clearPending(jid: jid) }
            return response(confirmed ? .confirmed : .verificationPending)
        case .cancelled: clearPending(jid: jid); return response(.cancelled)
        case .pending: return response(.pending)
        case .failed: clearPending(jid: jid); return response(.failed)
        }
    }

    func refresh(jid: String, productID: String? = nil) async -> ServicesPurchaseResponse {
        guard await authorize(jid: jid) != nil else { return .init(status: .failed, jid: jid, productID: productID) }
        let target = awaitingConfirmation[jid] ?? dependencies.pendingProduct(jid) ?? productID
        let confirmed = await dependencies.verify(jid, target)
        if confirmed { clearPending(jid: jid) }
        return .init(status: confirmed ? .confirmed : .verificationPending, jid: jid, productID: target)
    }

    func restore(jid: String) async -> ServicesPurchaseResponse {
        guard !purchasing else { return .init(status: .busy, jid: jid, productID: nil) }
        purchasing = true
        defer { purchasing = false }
        guard await authorize(jid: jid) != nil else { return .init(status: .failed, jid: jid, productID: nil) }
        do { try await dependencies.restore(jid) }
        catch { return .init(status: .failed, jid: jid, productID: nil) }
        return await refresh(jid: jid)
    }

    private func clearPending(jid: String) {
        awaitingConfirmation[jid] = nil
        dependencies.rememberPending(jid, nil)
    }

    enum ServiceError: Error { case authorization, catalog }
}

extension ServicesPurchaseService.Dependencies {
    static var live: Self {
        .init(
            authorize: { jid in
                if let token = XabberAccountManager.shared.token(for: jid), !token.isEmpty { return token }
                return await withCheckedContinuation { continuation in
                    XabberAccountManager.shared.requestToken(for: jid) { token in
                        continuation.resume(returning: token?.isEmpty == false ? token : nil)
                    }
                }
            },
            catalog: { jid in
                let manager = SubscribtionsManager.shared
                let result: SubscriptionCatalogFetchResult = await withCheckedContinuation { continuation in
                    manager.fetchProducts(jid: jid) { continuation.resume(returning: $0) }
                }
                guard let product = result.product, product.group == "ios" else { return [] }
                let identifiers = SubscribtionsManager.storeKitProductIdentifiers(for: product, fallbackIds: [])
                let storeProducts = try await Product.products(for: identifiers)
                manager.products = storeProducts
                return product.prices.compactMap { price in
                    let id = SubscribtionsManager.storeKitProductIdentifier(productId: product.productId, priceId: price.priceId)
                    guard let store = storeProducts.first(where: { $0.id == id }), store.type == .autoRenewable else { return nil }
                    return .init(productID: product.productId, priceID: price.priceId, storeProductID: store.id,
                                 name: store.displayName, displayPrice: store.displayPrice, period: price.period)
                }
            },
            purchase: { productID, jid, accountToken in
                await withCheckedContinuation { continuation in
                    SubscribtionsManager.shared.purchaseWithOutcome(subscribtion: productID, accountUUID: accountToken.uuidString, jid: jid) { outcome in
                        switch outcome {
                        case .verified(let transaction):
                            // Never report a transaction belonging to another account as this purchase.
                            continuation.resume(returning: transaction.appAccountToken == accountToken ? .verified : .failed)
                        case .cancelled: continuation.resume(returning: .cancelled)
                        case .pending: continuation.resume(returning: .pending)
                        case .failed: continuation.resume(returning: .failed)
                        }
                    }
                }
            },
            verify: { jid, productID in
                await withCheckedContinuation { continuation in
                    SubscribtionsManager.shared.checkXMPPAccountState(jid: jid, verifiedProductsCallback: { products in
                        let confirmed = products?.contains { entitlement in
                            entitlement.expires > Date() && (productID == nil || entitlement.storeKitProductId == productID)
                        } ?? false
                        continuation.resume(returning: confirmed)
                    })
                }
            },
            restore: { jid in
                try await AppStore.sync()
                for await result in Transaction.currentEntitlements {
                    guard case .verified(let transaction) = result,
                          transaction.appAccountToken == SubscribtionsManager.appAccountToken(for: jid) else { continue }
                    let persisted = await SubscribtionsManager.shared.handleVerifiedTransaction(transaction, fallbackJid: jid)
                    if persisted { await transaction.finish() }
                }
            },
            pendingProduct: { jid in UserDefaults.standard.string(forKey: "xabber.services.pending-purchase.\(jid)") },
            rememberPending: { jid, productID in
                let key = "xabber.services.pending-purchase.\(jid)"
                if let productID { UserDefaults.standard.set(productID, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        )
    }
}
