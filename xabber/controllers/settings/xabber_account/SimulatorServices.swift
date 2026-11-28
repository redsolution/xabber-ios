import Foundation

enum SimulatorServicesMode {
    #if DEBUG && targetEnvironment(simulator)
    struct Configuration: Equatable {
        let enabled: Bool
        let disableDialogs: Bool
    }

    // Explicit launch choices belong to this simulator installation. A launch
    // from the app icon must not mix a live service with persisted Xcode StoreKit.
    static func configuration(environment: [String: String], defaults: UserDefaults) -> Configuration {
        let modeKey = "xabber.simulator.purchase-mode.enabled"
        let dialogsKey = "xabber.simulator.purchase-mode.disable-dialogs"
        if let value = environment["XABBER_SIMULATOR_SERVICES"] {
            defaults.set(value == "1", forKey: modeKey)
        }
        if let value = environment["XABBER_SIMULATOR_DIALOGS"] {
            defaults.set(value == "0", forKey: dialogsKey)
        }
        return .init(enabled: defaults.bool(forKey: modeKey), disableDialogs: defaults.bool(forKey: dialogsKey))
    }
    private static let selected = configuration(environment: ProcessInfo.processInfo.environment, defaults: .standard)
    static var disableDialogs: Bool { selected.disableDialogs }
    #endif

    static var enabled: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return selected.enabled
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
    // The local catalog models a hosted/first-party account (managed_host=true).
    static let basicStorageMiB = 300
    static let shared = SimulatorSubscriptionStore(defaults: UserDefaults(suiteName: "xabber.simulator.services.v1")!)
    let defaults: UserDefaults
    init(defaults: UserDefaults) { self.defaults = defaults }
    func set(jid: String, productID: String, expires: Date, purchasedAt: Date = Date(), transactionID: String? = nil) {
        let key = (productID.hasPrefix("sim.storage.") ? "storage." : "plan.") + jid
        if let old = defaults.dictionary(forKey: key), let previous = old["purchasedAt"] as? Double,
           old["transactionID"] as? String != transactionID {
            if previous > purchasedAt.timeIntervalSince1970 { return }
            if previous == purchasedAt.timeIntervalSince1970,
               let oldID = (old["transactionID"] as? String).flatMap(UInt64.init),
               let newID = transactionID.flatMap(UInt64.init), oldID > newID { return }
        }
        var record: [String: Any] = ["productID": productID, "expires": expires.timeIntervalSince1970, "purchasedAt": purchasedAt.timeIntervalSince1970]
        record["transactionID"] = transactionID
        defaults.set(record, forKey: key)
    }
    func storagePlan(jid: String) -> (id: String, expires: Date)? {
        guard let record = defaults.dictionary(forKey: "storage." + jid),
              let id = record["productID"] as? String, let expiry = record["expires"] as? Double,
              expiry > Date().timeIntervalSince1970 else { return nil }
        return (id, Date(timeIntervalSince1970: expiry))
    }
    func storageMegabytes(jid: String) -> Int {
        let included = presentation(jid: jid).hasActiveEntitlement ? 3072 : Self.basicStorageMiB
        return included + (storagePlan(jid: jid).flatMap { SimulatorStorageOption.parse($0.id)?.option.gigabytes } ?? 0) * 1024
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

/// Mirrors the cabinet catalog. The custom amount uses graduated volume pricing.
struct SimulatorStorageOption {
    let gigabytes: Int
    static let fixed = [3, 50, 100].map { try! SimulatorStorageOption(gigabytes: $0) }
    init(gigabytes: Int) throws {
        guard [3, 50, 100].contains(gigabytes) || (101...10000).contains(gigabytes) else { throw SimulatorServices.SimulatorError.unsupported }
        self.gigabytes = gigabytes
    }
    var productID: String { gigabytes > 100 ? "add_quota_over_100" : "add_quota_\(gigabytes)" }
    var quantity: Int { gigabytes > 100 ? gigabytes : 1 }
    func identifier(period: String) -> String { "sim.storage.\(gigabytes).\(period)" }
    func amount(period: String) -> Double {
        let monthly: Double
        switch gigabytes {
        case 3: monthly = 1
        case 50: monthly = 2
        case 100: monthly = 4
        default: monthly = 4 + Double(gigabytes - 100) * 0.03
        }
        return (monthly * (period == "yearly" ? 10 : 1) * 100).rounded() / 100
    }
    static func parse(_ id: String) -> (option: Self, period: String)? {
        let parts = id.split(separator: ".").map(String.init)
        guard parts.count == 4, parts[0] == "sim", parts[1] == "storage", let gb = Int(parts[2]),
              ["monthly", "yearly"].contains(parts[3]), let option = try? Self(gigabytes: gb) else { return nil }
        return (option, parts[3])
    }
    var apiProduct: [String: Any] {
        let flexible = gigabytes > 100
        return ["product_id": productID, "group": "storage", "default": false,
                "display_name": flexible ? "Custom storage" : "+\(gigabytes) GB", "weight": 0,
                "prices": ["monthly", "yearly"].map { period -> [String: Any] in
                    ["price_id": period, "period": period, "price": flexible ? (period == "yearly" ? 0.4 : 0.04) : amount(period: period),
                     "tiered_pricing": flexible, "tiered_quantity": 100, "tiered_price": period == "yearly" ? 0.3 : 0.03]
                },
                "services": [["service": "gallery", "attributes": ["storage": flexible ? 1024 : gigabytes * 1024, "allow_quantity": flexible, "min_quantity": flexible ? 101 : 1]]]]
    }
}

@MainActor
final class SimulatorServices {
    static let shared = SimulatorServices()
    static let productID = "com_xabber_premium_account"
    static let productIDs = [productID + ".monthly", productID + ".yearly"]
    let store = SimulatorSubscriptionStore.shared
    private(set) var session: SKTestSession?
    private var customAmounts: Set<Int> = []
    var allProductIDs: [String] {
        Self.productIDs + (SimulatorStorageOption.fixed + customAmounts.sorted().compactMap { try? SimulatorStorageOption(gigabytes: $0) }).flatMap { option in
            ["monthly", "yearly"].map { option.identifier(period: $0) }
        }
    }
    private var owners: [UUID: String] = [:]

    static func testRuntimeAvailable(load: (String) -> Bool) -> Bool {
        // Match StoreKitTest's own soft-link. A preloaded class or an @rpath
        // alias can succeed while this lookup still fails and aborts in Apple.
        load("/System/Library/Frameworks/XCTest.framework/XCTest")
    }

    func prepare() throws {
        guard session == nil else { return }
        // The simulator launcher configures Xcode's framework search path for
        // subsequent app-icon launches. Missing runtimes fail closed here.
        guard Self.testRuntimeAvailable(load: { dlopen($0, RTLD_NOW) != nil }) else {
            throw SimulatorError.testRuntimeUnavailable
        }
        customAmounts = Set(store.defaults.array(forKey: "customAmounts") as? [Int] ?? [])
        let value = try configuredSession()
        value.disableDialogs = SimulatorServicesMode.disableDialogs
        session = value
        if ProcessInfo.processInfo.environment["XABBER_SIMULATOR_RESET"] == "1" { reset() }
    }
    private func configuredSession() throws -> SKTestSession {
        let url = Bundle.main.url(forResource: "XabberSimulator", withExtension: "storekit")!
        var configuration = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        var groups = configuration["subscriptionGroups"] as! [[String: Any]]
        let template = (groups[0]["subscriptions"] as! [[String: Any]])[0]
        let options = SimulatorStorageOption.fixed + customAmounts.sorted().compactMap { try? SimulatorStorageOption(gigabytes: $0) }
        let subscriptions = options.flatMap { option in ["monthly", "yearly"].map { period -> [String: Any] in
            var item = template
            let id = option.identifier(period: period)
            item["productID"] = id; item["internalID"] = id; item["referenceName"] = id
            item["subscriptionGroupID"] = "simulator-storage-group"
            item["groupNumber"] = 10001 - option.gigabytes
            item["displayPrice"] = String(format: "%.2f", option.amount(period: period))
            item["recurringSubscriptionPeriod"] = period == "yearly" ? "P1Y" : "P1M"
            item["localizations"] = [["locale": "en_US", "displayName": "+\(option.gigabytes) GB storage", "description": "Simulator test storage. No charges."]]
            return item
        } }
        groups.append(["id": "simulator-storage-group", "name": "Xabber Storage Simulator", "localizations": [], "subscriptions": subscriptions])
        configuration["subscriptionGroups"] = groups
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("XabberStorageSimulator.storekit")
        try JSONSerialization.data(withJSONObject: configuration).write(to: file, options: .atomic)
        return try SKTestSession(contentsOf: file)
    }
    func storageQuote(jid: String, gigabytes: Int) async throws -> ServicesStoreProduct {
        try prepare()
        let option = try SimulatorStorageOption(gigabytes: gigabytes)
        guard let premiumID = store.presentation(jid: jid).activeProductId else { throw SimulatorError.unsupported }
        if gigabytes > 100 && !customAmounts.contains(gigabytes) {
            customAmounts.insert(gigabytes)
            store.defaults.set(Array(customAmounts), forKey: "customAmounts")
            let dialogs = session?.disableDialogs ?? false
            session = try configuredSession()
            session?.disableDialogs = dialogs
        }
        let period = premiumID.hasSuffix("yearly") ? "yearly" : "monthly"
        guard let product = try await Product.products(for: [option.identifier(period: period)]).first else { throw SimulatorError.unsupported }
        return .init(productID: option.productID, priceID: period, storeProductID: product.id,
                     name: product.displayName, displayPrice: product.displayPrice, period: period)
    }
    func expirePremium(jid: String) async throws {
        try prepare()
        guard let id = store.presentation(jid: jid).activeProductId else { throw SimulatorError.unsupported }
        let token = SubscribtionsManager.appAccountToken(for: jid)
        var found = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == id, transaction.appAccountToken == token {
                try session?.disableAutoRenewForTransaction(identifier: UInt(transaction.id))
                found = true
            }
        }
        guard found else { throw SimulatorError.unsupported }
        try session?.expireSubscription(productIdentifier: id)
        store.set(jid: jid, productID: id, expires: .distantPast)
    }
    func register(_ jid: String) {
        let token = SubscribtionsManager.appAccountToken(for: jid)
        owners[token] = jid
        store.defaults.set(jid, forKey: "owner.\(token.uuidString)")
    }
    func reset() { session?.clearTransactions(); store.reset(); customAmounts.removeAll() }
    func accept(_ transaction: Transaction, jid: String?) -> Bool {
        guard #available(iOS 16.0, *) else { return false }
        guard transaction.environment == .xcode, !transaction.isUpgraded, allProductIDs.contains(transaction.productID),
              let token = transaction.appAccountToken,
              let owner = jid ?? owners[token] ?? store.defaults.string(forKey: "owner.\(token.uuidString)"),
              token == SubscribtionsManager.appAccountToken(for: owner) else { return false }
        if transaction.revocationDate != nil {
            store.set(jid: owner, productID: transaction.productID, expires: .distantPast, purchasedAt: transaction.purchaseDate, transactionID: String(transaction.id))
        } else {
            // SKTestSession expiry changes can precede StoreKit 2's cached
            // signed transaction update. The test session is authoritative only
            // inside this explicitly enabled local simulator service.
            let testExpiry = session?.allTransactions().first { $0.identifier == UInt(transaction.id) }?.expirationDate
            let expiry = min(transaction.expirationDate ?? .distantPast, testExpiry ?? .distantFuture)
            store.set(jid: owner, productID: transaction.productID, expires: expiry, purchasedAt: transaction.purchaseDate, transactionID: String(transaction.id))
        }
        return true
    }
    static var apiProduct: APIProduct {
        .init(id: 25, productId: productID, displayName: "Premium (Simulator)", group: "ios", weight: 2,
              description: "Local simulator subscription", priceDescription: nil, isDefault: false,
              includes: ["3 GB File Storage", "Unlimited Message Storage", "Enhanced App Security", "Safe Link Relay", "Privacy proxy", "Premium Support"],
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
             "prices": [], "services": [["service": "gallery", "attributes": ["storage": SimulatorSubscriptionStore.basicStorageMiB]], ["service": "xabber", "attributes": ["message_retention": 30]]], "includes": ["Safe Link Relay", "Privacy proxy", "Basic Support"]]
        let premium: [String: Any] = ["product_id": Self.productID, "group": "ios", "default": false, "display_name": "Premium", "weight": 2,
             "prices": [["price_id": "monthly", "name": "Monthly", "period": "monthly", "price": 5], ["price_id": "yearly", "name": "Yearly", "period": "yearly", "price": 50]],
             "services": [["service": "gallery", "attributes": ["storage": 3072]], ["service": "xabber", "attributes": ["message_retention": "Unlimited"]]], "includes": Self.apiProduct.includes ?? []]
        func collection(_ values: [[String: Any]]) -> [String: Any] { ["results": values, "next": NSNull()] }
        let data: Any
        switch route {
        case "/api/v1/accounts/current/": data = ["jid": jid, "managed_host": true, "email_list": []] as [String: Any]
        case "/api/v1/accounts/products/":
            let group = params["group"] as? String
            let storageCatalog = (SimulatorStorageOption.fixed + [try SimulatorStorageOption(gigabytes: 101)]).map(\.apiProduct)
            data = collection(group == "ios" ? [premium] : group == "basic" ? [basic] : group == "storage" ? storageCatalog : [])
        case "/api/v1/accounts/account-products/":
            var owned: [[String: Any]] = []
            if active {
                let period = state.activeProductId?.hasSuffix("yearly") == true ? "yearly" : "monthly"
                owned.append(["id": 1, "status": 2, "quantity": 1, "is_shared": false,
                    "product_data": premium, "price_data": ["price_id": period, "period": period, "price": period == "yearly" ? 50 : 5],
                    "expires": ISO8601DateFormatter().string(from: state.activeExpires!)])
            }
            if let storage = store.storagePlan(jid: jid), let parsed = SimulatorStorageOption.parse(storage.id) {
                let option = parsed.option
                let price = (option.apiProduct["prices"] as! [[String: Any]]).first { $0["period"] as? String == parsed.period }!
                owned.append(["id": 2, "status": 2, "quantity": option.quantity, "is_shared": false,
                              "product_data": option.apiProduct, "price_data": price,
                              "expires": ISO8601DateFormatter().string(from: storage.expires)])
            }
            data = collection(owned)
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
                let values = try await Product.products(for: local.allProductIDs)
                SubscribtionsManager.shared.products = values
                return values.map { .init(productID: SimulatorStorageOption.parse($0.id)?.option.productID ?? SimulatorServices.productID, priceID: $0.id.hasSuffix("yearly") ? "yearly" : "monthly",
                    storeProductID: $0.id, name: $0.displayName, displayPrice: $0.displayPrice, period: $0.id.hasSuffix("yearly") ? "yearly" : "monthly") }.sorted { $0.period < $1.period }
            },
            purchase: { @MainActor id, jid, token in
                do {
                    if let parsed = SimulatorStorageOption.parse(id) {
                        guard let premium = local.store.presentation(jid: jid).activeProductId,
                              premium.hasSuffix(parsed.period) else { return .failed }
                    }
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
                let storageID = local.store.storagePlan(jid: jid)?.id
                return id == nil ? state.hasActiveEntitlement || storageID != nil : state.activeProductId == id || storageID == id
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
                   local.accept(transaction, jid: jid),
                   (local.store.presentation(jid: jid).activeProductId == id || local.store.storagePlan(jid: jid)?.id == id) { return .transactionFound }
                return .noTransaction
            },
            pendingPhase: { defaults.string(forKey: "phase.\($0)") },
            rememberPhase: { defaults.set($1, forKey: "phase.\($0)") }
        )
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
/// Native entry point for the same local products used by the embedded cabinet.
@MainActor
final class SimulatorStorageViewController: UITableViewController {
    let jid: String
    private var options: [ServicesStoreProduct] = []
    private var busy = false
    private var unresolvedID: String?
    private var message: String?
    private var premiumActive: Bool { SimulatorSubscriptionStore.shared.presentation(jid: jid).hasActiveEntitlement }
    init(jid: String) { self.jid = jid; super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Storage upgrades"
        navigationItem.prompt = "Simulator test · no charges"
        Task { await reloadOptions() }
    }
    private func reloadOptions() async {
        do {
            let products = try await ServicesPurchaseService.shared.catalog(jid: jid)
            let period = SimulatorSubscriptionStore.shared.presentation(jid: jid).activeProductId?.hasSuffix("yearly") == true ? "yearly" : "monthly"
            options = products.filter { SimulatorStorageOption.parse($0.storeProductID) != nil && $0.period == period && SimulatorStorageOption.parse($0.storeProductID)!.option.gigabytes <= 100 }
                .sorted { SimulatorStorageOption.parse($0.storeProductID)!.option.gigabytes < SimulatorStorageOption.parse($1.storeProductID)!.option.gigabytes }
        } catch { message = "Couldn’t load local storage options. Try reopening this screen." }
        tableView.reloadData()
    }
    override func numberOfSections(in tableView: UITableView) -> Int { 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : section == 1 ? (premiumActive ? options.count + 1 : 0) : 2
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "Local test allowance" : section == 1 ? (premiumActive ? "Replace your storage add-on" : nil) : "Manage subscriptions"
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return message ?? (premiumActive ? "Premium’s 3 GB stays included. These purchases update only simulator data, not server upload limits." : "Your paid add-on remains active with the Basic allowance. Premium benefits have ended; renew Premium to buy or upgrade storage. Server upload limits are unchanged.")
        }
        return section == 1 && premiumActive ? "One add-on, billed on the same cycle as Premium. Custom storage starts at 101 GB (up to 10,000 GB in this test)." : nil
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        if indexPath.section == 0 {
            let mb = SimulatorSubscriptionStore.shared.storageMegabytes(jid: jid)
            cell.textLabel?.text = "\(ByteCountFormatter.string(fromByteCount: Int64(mb) * 1024 * 1024, countStyle: .binary)) total"
            cell.detailTextLabel?.text = unresolvedID == nil ? (premiumActive ? "Premium + current storage add-on" : "Basic allowance + paid storage add-on") : "Tap to check subscription status"
            cell.accessibilityIdentifier = "simulator.storage.allowance"
        } else if indexPath.section == 2 {
            cell.textLabel?.text = indexPath.row == 0 ? "Restore purchases" : "Manage Apple subscriptions"
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = indexPath.row == 0 ? "simulator.storage.restore" : "simulator.storage.manage"
        } else if indexPath.row == options.count {
            cell.textLabel?.text = "Choose your amount…"
            cell.detailTextLabel?.text = "101 GB or more · volume pricing"
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "simulator.storage.custom"
        } else {
            let option = options[indexPath.row]
            cell.textLabel?.text = option.name
            cell.detailTextLabel?.text = "\(option.displayPrice) / \(option.period == "yearly" ? "year" : "month")"
            let owned = SimulatorSubscriptionStore.shared.storagePlan(jid: jid)?.id == option.storeProductID
            cell.accessoryType = owned ? .checkmark : .disclosureIndicator
            cell.accessibilityIdentifier = "simulator.storage.\(SimulatorStorageOption.parse(option.storeProductID)!.option.gigabytes)"
        }
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.numberOfLines = 0
        cell.isUserInteractionEnabled = !busy && (unresolvedID == nil || indexPath.section == 0)
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !busy else { return }
        if let id = unresolvedID {
            Task { await perform(id: id, refresh: true) }
        } else if indexPath.section == 2 {
            busy = true; tableView.reloadData()
            Task {
                defer { busy = false; tableView.reloadData() }
                if indexPath.row == 0 {
                    let result = await ServicesPurchaseService.shared.restore(jid: jid)
                    message = result.status == .confirmed ? "Your active subscriptions were restored." : "No confirmed subscription found. Check your subscription status before purchasing again."
                } else {
                    do {
                        guard let scene = view.window?.windowScene else { return }
                        try await AppStore.showManageSubscriptions(in: scene)
                    } catch { message = "Couldn’t open Apple subscriptions. Please try again." }
                }
                await reloadOptions()
            }
        } else if indexPath.section == 1 && premiumActive && indexPath.row < options.count {
            confirm(options[indexPath.row])
        } else if indexPath.section == 1 && premiumActive {
            let alert = UIAlertController(title: "Custom storage", message: "Enter additional GB (101–10,000).", preferredStyle: .alert)
            alert.addTextField { $0.keyboardType = .numberPad; $0.text = "101"; $0.accessibilityIdentifier = "simulator.storage.amount" }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Continue", style: .default) { [weak self, weak alert] _ in
                guard let self, let gb = Int(alert?.textFields?.first?.text ?? ""), (101...10000).contains(gb) else {
                    self?.message = "Enter a whole number from 101 to 10,000 GB."; self?.tableView.reloadData(); return
                }
                self.busy = true; self.tableView.reloadData()
                Task {
                    do { let quote = try await ServicesPurchaseService.shared.simulatorStorageQuote(jid: self.jid, gigabytes: gb); self.confirm(quote) }
                    catch { self.message = "Couldn’t prepare the storage option. Please try again." }
                    self.busy = false; self.tableView.reloadData()
                }
            })
            present(alert, animated: true)
        }
    }
    private func confirm(_ option: ServicesStoreProduct) {
        guard SimulatorSubscriptionStore.shared.storagePlan(jid: jid)?.id != option.storeProductID else { return }
        let alert = UIAlertController(title: option.name, message: "\(option.displayPrice) / \(option.period == "yearly" ? "year" : "month"). Replaces your current storage add-on; Premium’s 3 GB remains included. Simulator only · no charges.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Subscribe", style: .default) { [weak self] _ in
            guard let self else { return }; Task { await self.perform(id: option.storeProductID, refresh: false) }
        })
        present(alert, animated: true)
    }
    private func perform(id: String, refresh: Bool) async {
        busy = true; tableView.reloadData()
        let result = refresh ? await ServicesPurchaseService.shared.refresh(jid: jid, productID: id) : await ServicesPurchaseService.shared.purchase(productID: id, jid: jid)
        switch result.status {
        case .confirmed: unresolvedID = nil; message = "Your local storage allowance is updated."
        case .pending, .verificationPending, .busy: unresolvedID = result.productID ?? id; message = "Purchase not finished. Complete any Apple dialog, then tap your allowance to check."
        case .cancelled: unresolvedID = nil; message = "Purchase cancelled. Your allowance is unchanged."
        case .readyToRetry: unresolvedID = nil; message = "No completed purchase found. You can try again."
        case .failed: unresolvedID = nil; message = "Couldn’t update storage. Check that Premium is active and try again."
        }
        busy = false; await reloadOptions()
    }
}
#endif
