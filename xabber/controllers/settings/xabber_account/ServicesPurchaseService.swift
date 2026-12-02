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

struct ServicesAppleStorageSKU: Equatable {
    static let group = "ios_storage"
    let gibibytes: Int
    let period: String

    init?(_ identifier: String) {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "com_xabber_cloud_storage",
              parts[1].hasSuffix("gb"), let size = Int(parts[1].dropLast(2)),
              [3, 50, 100].contains(size), parts[1] == "\(size)gb",
              parts[2] == "monthly" || parts[2] == "yearly" else { return nil }
        gibibytes = size
        period = String(parts[2])
    }

    var productID: String { "ios_add_quota_\(gibibytes)" }

    func matches(productID: String, group: String) -> Bool {
        switch group {
        case Self.group: return productID == self.productID
        case "storage": return productID == "add_quota_\(gibibytes)"
        default: return false
        }
    }
}

struct ServicesAppleStorageCatalog {
    struct Price: Decodable {
        let price_id: String
        let period: String
    }

    struct ProductEntry: Decodable {
        let product_id: String
        let group: String
        let prices: [Price]
    }

    struct Page: Decodable {
        let results: [ProductEntry]
        let next: URL?
    }

    static func matchedPrices(_ entries: [ProductEntry]) -> [String: ServicesAppleStorageSKU] {
        var matches: [String: ServicesAppleStorageSKU] = [:]
        for entry in entries where entry.group == ServicesAppleStorageSKU.group {
            for price in entry.prices {
                guard let sku = ServicesAppleStorageSKU(price.price_id),
                      sku.productID == entry.product_id, sku.period == price.period else { continue }
                matches[price.price_id] = sku
            }
        }
        return matches
    }

    static func isCatalogPage(_ url: URL, endpoint: URLComponents) -> Bool {
        guard let page = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return page.scheme == endpoint.scheme && page.host == endpoint.host
            && page.port == endpoint.port && page.percentEncodedPath == endpoint.percentEncodedPath
            && page.user == nil && page.password == nil
    }

    static func prices() async throws -> [String: ServicesAppleStorageSKU] {
        guard let api = SubscribtionsSecretStore.bundle?.api_url,
              var endpoint = URLComponents(string: api + "accounts/products/"),
              endpoint.scheme == "https", endpoint.host != nil else { throw ServicesPurchaseService.ServiceError.catalog }
        endpoint.queryItems = [.init(name: "group", value: ServicesAppleStorageSKU.group)]
        var next = endpoint.url
        var visited = Set<URL>()
        var entries: [ProductEntry] = []
        let decoder = JSONDecoder()
        while let url = next {
            guard isCatalogPage(url, endpoint: endpoint), visited.insert(url).inserted else {
                throw ServicesPurchaseService.ServiceError.catalog
            }
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10))
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw ServicesPurchaseService.ServiceError.catalog }
            if let list = try? decoder.decode([ProductEntry].self, from: data) {
                entries.append(contentsOf: list)
                next = nil
            } else {
                let page = try decoder.decode(Page.self, from: data)
                entries.append(contentsOf: page.results)
                next = page.next
            }
        }
        return matchedPrices(entries)
    }
}

enum ServicesStoreStatus: String {
    case verified, cancelled, pending, failed
}

enum ServicesStoreOutcome {
    case verified(Transaction)
    case cancelled, pending, failed
}

enum ServicesPurchaseStatus: String, Codable {
    case confirmed, verificationPending, cancelled, pending, failed, busy, readyToRetry
}

enum ServicesStoreRecovery {
    case noTransaction, transactionFound, awaitingApple, unavailable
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
        var recover: (String, String) async -> ServicesStoreRecovery = { _, _ in .unavailable }
        var pendingPhase: (String) -> String? = { _ in nil }
        var rememberPhase: (String, String?) -> Void = { _, _ in }
        var storageCatalog: () async throws -> [ServicesStoreProduct] = { [] }
        var canPurchaseStorage: (String, ServicesAppleStorageSKU) async -> Bool = { _, _ in false }
    }

    static let shared = ServicesPurchaseService(dependencies: .live)
    private let dependencies: Dependencies
    private var purchasing = false
    // Retain unresolved transactions so reopening the cabinet cannot charge again.
    private var awaitingConfirmation: [String: String] = [:]
    private var phases: [String: String] = [:]

    init(dependencies: Dependencies) { self.dependencies = dependencies }

    func authorize(jid: String) async -> String? {
        guard !jid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return await dependencies.authorize(jid)
    }

    func catalog(jid: String, storage: Bool = false) async throws -> [ServicesStoreProduct] {
        guard await authorize(jid: jid) != nil else { throw ServiceError.authorization }
        if storage { return try await dependencies.storageCatalog() }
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
            return await reconcile(jid: jid, productID: pendingProduct)
        }
        let products: [ServicesStoreProduct]?
        if let sku = ServicesAppleStorageSKU(productID) {
            guard await dependencies.canPurchaseStorage(jid, sku) else { return response(.failed) }
            products = try? await dependencies.storageCatalog()
        } else {
            products = try? await dependencies.catalog(jid)
        }
        guard let products,
              products.contains(where: { $0.storeProductID == productID }) else { return response(.failed) }
        // Save the attempt before presenting Apple: process termination must not
        // turn a possibly completed purchase into a new charge on relaunch.
        awaitingConfirmation[jid] = productID
        dependencies.rememberPending(jid, productID)
        rememberPhase("started", jid: jid)
        switch await dependencies.purchase(productID, jid, SubscribtionsManager.appAccountToken(for: jid)) {
        case .verified:
            rememberPhase("confirmation", jid: jid)
            awaitingConfirmation[jid] = productID
            let confirmed = await dependencies.verify(jid, productID)
            if confirmed { clearPending(jid: jid) }
            return response(confirmed ? .confirmed : .verificationPending)
        case .cancelled: clearPending(jid: jid); return response(.cancelled)
        case .pending: rememberPhase("approval", jid: jid); return response(.pending)
        case .failed: clearPending(jid: jid); return response(.failed)
        }
    }

    func refresh(jid: String, productID: String? = nil) async -> ServicesPurchaseResponse {
        // Never clear a marker while the original Apple call can still complete.
        guard !purchasing else { return .init(status: .busy, jid: jid, productID: productID) }
        purchasing = true
        defer { purchasing = false }
        guard await authorize(jid: jid) != nil else { return .init(status: .failed, jid: jid, productID: productID) }
        let target = awaitingConfirmation[jid] ?? dependencies.pendingProduct(jid) ?? productID
        return await reconcile(jid: jid, productID: target)
    }

    private func reconcile(jid: String, productID: String?) async -> ServicesPurchaseResponse {
        func response(_ status: ServicesPurchaseStatus) -> ServicesPurchaseResponse {
            .init(status: status, jid: jid, productID: productID)
        }
        if await dependencies.verify(jid, productID) {
            clearPending(jid: jid)
            return response(.confirmed)
        }
        guard let productID else { return response(.readyToRetry) }
        switch await dependencies.recover(jid, productID) {
        case .transactionFound:
            awaitingConfirmation[jid] = productID
            dependencies.rememberPending(jid, productID)
            rememberPhase("confirmation", jid: jid)
            if await dependencies.verify(jid, productID) {
                clearPending(jid: jid)
                return response(.confirmed)
            }
        case .awaitingApple:
            awaitingConfirmation[jid] = productID
            dependencies.rememberPending(jid, productID)
            return response(.pending)
        case .unavailable:
            break // Unknown state cannot authorize another purchase.
        case .noTransaction:
            let phase = phases[jid] ?? dependencies.pendingPhase(jid)
            // Known approvals and completed purchases can outlive StoreKit's
            // local queue. Retain them until the backend confirms delivery.
            if phase != "approval" && phase != "confirmation" {
                clearPending(jid: jid)
                return response(.readyToRetry)
            }
        }
        return response(.verificationPending)
    }

    func restore(jid: String) async -> ServicesPurchaseResponse {
        guard !purchasing else { return .init(status: .busy, jid: jid, productID: nil) }
        purchasing = true
        defer { purchasing = false }
        guard await authorize(jid: jid) != nil else { return .init(status: .failed, jid: jid, productID: nil) }
        do { try await dependencies.restore(jid) }
        catch { return .init(status: .failed, jid: jid, productID: nil) }
        let target = awaitingConfirmation[jid] ?? dependencies.pendingProduct(jid)
        return await reconcile(jid: jid, productID: target)
    }

    private func rememberPhase(_ phase: String?, jid: String) {
        phases[jid] = phase
        dependencies.rememberPhase(jid, phase)
    }

    private func clearPending(jid: String) {
        rememberPhase(nil, jid: jid)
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
                guard result.source == .remote, let product = result.product, product.group == "ios" else { return [] }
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
            },
            recover: { jid, productID in
                await ServicesPurchaseService.recoverStoreTransaction(jid: jid, productID: productID)
            },
            pendingPhase: { jid in UserDefaults.standard.string(forKey: "xabber.services.pending-phase.\(jid)") },
            rememberPhase: { jid, phase in
                let key = "xabber.services.pending-phase.\(jid)"
                if let phase { UserDefaults.standard.set(phase, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            },
            storageCatalog: {
                let prices = try await ServicesAppleStorageCatalog.prices()
                guard !prices.isEmpty else { return [] }
                let storeProducts = try await Product.products(for: Array(prices.keys))
                let manager = SubscribtionsManager.shared
                manager.products.removeAll { ServicesAppleStorageSKU($0.id) != nil }
                manager.products.append(contentsOf: storeProducts)
                return storeProducts.compactMap { store in
                    guard store.type == .autoRenewable, let sku = prices[store.id] else { return nil }
                    return .init(productID: sku.productID, priceID: store.id, storeProductID: store.id,
                                 name: store.displayName, displayPrice: store.displayPrice, period: sku.period)
                }
            },
            canPurchaseStorage: { jid, sku in
                await withCheckedContinuation { continuation in
                    SubscribtionsManager.shared.checkXMPPAccountState(jid: jid, verifiedProductsCallback: { products in
                        let owned = products ?? []
                        let hasMatchingPremium = owned.contains {
                            $0.productId == SubscribtionsManager.premiumProductId && $0.storeKitProductId.hasSuffix(".\(sku.period)")
                        }
                        let current = owned.compactMap { ServicesAppleStorageSKU($0.storeKitProductId)?.gibibytes }.max() ?? 0
                        continuation.resume(returning: hasMatchingPremium && sku.gibibytes > current)
                    })
                }
            }
        )
    }
}

extension ServicesPurchaseService {
    /// Read/re-deliver existing purchases; this never presents another payment.
    fileprivate static func recoverStoreTransaction(jid: String, productID: String) async -> ServicesStoreRecovery {
        let accountToken = SubscribtionsManager.appAccountToken(for: jid)
        var found = false
        func process(_ result: VerificationResult<Transaction>) async -> Bool {
            switch result {
            case .verified(let transaction):
                guard transaction.productID == productID else { return true }
                guard transaction.appAccountToken == accountToken else { return false }
                guard transaction.revocationDate == nil,
                      (transaction.expirationDate ?? .distantPast) > Date() else { return true }
                found = true
                let persisted = await SubscribtionsManager.shared.handleVerifiedTransaction(transaction, fallbackJid: jid)
                if persisted { await transaction.finish() }
                return true
            case .unverified(let transaction, _):
                return transaction.productID != productID
            }
        }
        for await result in Transaction.unfinished {
            guard await process(result) else { return .unavailable }
        }
        if let latest = await Transaction.latest(for: productID) {
            guard await process(latest) else { return .unavailable }
        }
        if found { return .transactionFound }
        // Preserve any purchase/deferred payment still visible in Apple's queue.
        if SKPaymentQueue.default().transactions.contains(where: {
            $0.payment.productIdentifier == productID && $0.transactionState != .failed
        }) { return .awaitingApple }
        return .noTransaction
    }
}
