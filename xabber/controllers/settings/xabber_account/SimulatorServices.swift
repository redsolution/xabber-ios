import Foundation

enum SimulatorServicesMode {
    static var enabled: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["XABBER_SIMULATOR_SERVICES"] == "1"
        #else
        return false
        #endif
    }
}

#if DEBUG && targetEnvironment(simulator)
import StoreKit
import StoreKitTest
import Darwin
import UIKit

/// Isolated test data. Never writes real account/entitlement Realm rows.
final class SimulatorSubscriptionStore {
    static let shared = SimulatorSubscriptionStore(defaults: UserDefaults(suiteName: "xabber.simulator.services.v1")!)
    let defaults: UserDefaults
    init(defaults: UserDefaults) { self.defaults = defaults }
    func set(jid: String, productID: String, expires: Date) {
        defaults.set(["productID": productID, "expires": expires.timeIntervalSince1970], forKey: "plan.\(jid)")
    }
    func presentation(jid: String?) -> SubscriptionPresentationState {
        let plan = defaults.dictionary(forKey: "plan.\(jid ?? "")")
        let expiry = (plan?["expires"] as? Double).map(Date.init(timeIntervalSince1970:))
        let active = (expiry ?? .distantPast) > Date()
        return .init(activeProductId: active ? plan?["productID"] as? String : nil,
                     activeExpires: active ? expiry : nil, scheduledProductId: nil,
                     scheduledEffectiveDate: nil, hasActiveEntitlement: active)
    }
    func reset() { for key in defaults.dictionaryRepresentation().keys { defaults.removeObject(forKey: key) } }
}

@MainActor
final class SimulatorServices {
    static let shared = SimulatorServices()
    static let productID = "com_xabber_premium_account"
    static let productIDs = [productID + ".monthly", productID + ".yearly"]
    let store = SimulatorSubscriptionStore.shared
    private(set) var session: SKTestSession?
    private var owners: [UUID: String] = [:]

    func prepare() throws {
        guard session == nil else { return }
        // SKTestSession loads XCTest lazily. A plain simctl launch without
        // Xcode's framework path would abort inside Apple code; fail closed.
        guard NSClassFromString("XCTestConfiguration") != nil || dlopen("XCTest.framework/XCTest", RTLD_NOW) != nil else {
            throw SimulatorError.testRuntimeUnavailable
        }
        let value = try SKTestSession(configurationFileNamed: "XabberSimulator")
        value.disableDialogs = ProcessInfo.processInfo.environment["XABBER_SIMULATOR_DIALOGS"] == "0"
        session = value
        if ProcessInfo.processInfo.environment["XABBER_SIMULATOR_RESET"] == "1" { reset() }
    }
    func register(_ jid: String) {
        let token = SubscribtionsManager.appAccountToken(for: jid)
        owners[token] = jid
        store.defaults.set(jid, forKey: "owner.\(token.uuidString)")
    }
    func reset() { session?.clearTransactions(); store.reset() }
    func accept(_ transaction: Transaction, jid: String?) -> Bool {
        guard #available(iOS 16.0, *) else { return false }
        guard transaction.environment == .xcode, Self.productIDs.contains(transaction.productID),
              let token = transaction.appAccountToken,
              let owner = jid ?? owners[token] ?? store.defaults.string(forKey: "owner.\(token.uuidString)"),
              token == SubscribtionsManager.appAccountToken(for: owner) else { return false }
        if transaction.revocationDate != nil {
            store.set(jid: owner, productID: transaction.productID, expires: .distantPast)
        } else {
            store.set(jid: owner, productID: transaction.productID, expires: transaction.expirationDate ?? .distantPast)
        }
        return true
    }
    static var apiProduct: APIProduct {
        .init(id: 25, productId: productID, displayName: "Premium (Simulator)", group: "ios", weight: 2,
              description: "Local simulator subscription", priceDescription: nil, isDefault: false,
              includes: ["3 GB File Storage", "Unlimited Message Storage", "Safe Link Relay", "Premium Support"],
              prices: [.init(name: "Monthly", price: "5", priceId: "monthly", priceDescription: nil, period: "monthly"),
                       .init(name: "Yearly", price: "50", priceId: "yearly", priceDescription: nil, period: "yearly")])
    }
    func entitlements(jid: String) -> [AccountProductEntitlement] {
        let state = store.presentation(jid: jid)
        guard let id = state.activeProductId, let expiry = state.activeExpires else { return [] }
        return [.init(accountProductId: 1, productId: Self.productID, storeKitProductId: id, expires: expiry)]
    }
    func api(jid: String, method: String, path: String, params: [String: Any]) throws -> [String: Any] {
        guard method.lowercased() == "get" else { throw SimulatorError.unsupported }
        let route = URLComponents(string: path)?.path ?? path
        let state = store.presentation(jid: jid)
        let active = state.hasActiveEntitlement
        let basic: [String: Any] = ["product_id": "basic", "group": "basic", "default": true, "display_name": "Basic", "weight": 0,
             "prices": [], "services": [["service": "gallery", "attributes": ["storage": 30]], ["service": "xabber", "attributes": ["message_retention": 30]]], "includes": ["Safe Link Relay", "Basic Support"]]
        let premium: [String: Any] = ["product_id": Self.productID, "group": "ios", "default": false, "display_name": "Premium", "weight": 2,
             "prices": [["price_id": "monthly", "name": "Monthly", "period": "monthly", "price": 5], ["price_id": "yearly", "name": "Yearly", "period": "yearly", "price": 50]],
             "services": [["service": "gallery", "attributes": ["storage": 3072]], ["service": "xabber", "attributes": ["message_retention": "Unlimited"]]], "includes": ["3 GB File Storage", "Safe Link Relay", "Premium Support"]]
        func collection(_ values: [[String: Any]]) -> [String: Any] { ["results": values, "next": NSNull()] }
        let data: Any
        switch route {
        case "/api/v1/accounts/current/": data = ["jid": jid, "managed_host": true, "email_list": []] as [String: Any]
        case "/api/v1/accounts/products/":
            let group = params["group"] as? String
            data = collection(group == "ios" ? [premium] : group == "basic" ? [basic] : [])
        case "/api/v1/accounts/account-products/":
            if active {
                let period = state.activeProductId?.hasSuffix("yearly") == true ? "yearly" : "monthly"
                data = collection([["id": 1, "status": 2, "quantity": 1, "is_shared": false,
                    "product_data": premium, "price_data": ["price_id": period, "period": period, "price": period == "yearly" ? 50 : 5],
                    "expires": ISO8601DateFormatter().string(from: state.activeExpires!)]])
            } else { data = collection([]) }
        default: throw SimulatorError.unsupported
        }
        return ["status": 200, "data": data]
    }
    enum SimulatorError: LocalizedError {
        case unsupported, testRuntimeUnavailable
        var errorDescription: String? {
            switch self {
            case .unsupported: return "This operation is not available in the local simulator service."
            case .testRuntimeUnavailable: return "Launch Simulator Purchases in Xcode, or use tools/run_simulator_purchases.sh."
            }
        }
    }
}

extension ServicesPurchaseService.Dependencies {
    @MainActor static var simulator: Self {
        let local = SimulatorServices.shared
        let defaults = local.store.defaults
        return .init(
            authorize: { @MainActor jid in
                do { try local.prepare(); local.register(jid); return "simulator-local-no-credentials" }
                catch { return nil }
            },
            catalog: { @MainActor _ in
                try local.prepare()
                let values = try await Product.products(for: SimulatorServices.productIDs)
                SubscribtionsManager.shared.products = values
                return values.map { .init(productID: SimulatorServices.productID, priceID: $0.id.hasSuffix("yearly") ? "yearly" : "monthly",
                    storeProductID: $0.id, name: $0.displayName, displayPrice: $0.displayPrice, period: $0.id.hasSuffix("yearly") ? "yearly" : "monthly") }.sorted { $0.period < $1.period }
            },
            purchase: { @MainActor id, jid, token in
                do {
                    guard let product = try await Product.products(for: [id]).first else { return .failed }
                    switch try await product.purchase(options: [.appAccountToken(token)]) {
                    case .success(.verified(let transaction)):
                        guard local.accept(transaction, jid: jid) else { return .failed }
                        await transaction.finish()
                        return .verified
                    case .success(.unverified): return .failed
                    case .userCancelled: return .cancelled
                    case .pending: return .pending
                    @unknown default: return .failed
                    }
                } catch { return .failed }
            },
            verify: { @MainActor jid, id in
                let state = local.store.presentation(jid: jid)
                return state.hasActiveEntitlement && (id == nil || state.activeProductId == id)
            },
            restore: { @MainActor jid in
                for await result in Transaction.currentEntitlements {
                    if case .verified(let transaction) = result, local.accept(transaction, jid: jid) { await transaction.finish() }
                }
            },
            pendingProduct: { defaults.string(forKey: "pending.\($0)") },
            rememberPending: { defaults.set($1, forKey: "pending.\($0)") },
            recover: { @MainActor jid, id in
                if let result = await Transaction.latest(for: id), case .verified(let transaction) = result,
                   local.accept(transaction, jid: jid), local.store.presentation(jid: jid).hasActiveEntitlement { return .transactionFound }
                return .noTransaction
            },
            pendingPhase: { defaults.string(forKey: "phase.\($0)") },
            rememberPhase: { defaults.set($1, forKey: "phase.\($0)") }
        )
    }
}
#endif
