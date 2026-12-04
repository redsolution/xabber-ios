import Foundation

struct XabberAccountCabinetOrigin: Equatable {
    let host: String
    let port: Int

    init?(url: URL?) {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        let port = url.port ?? 443
        guard (1...65535).contains(port) else { return nil }
        self.host = host.lowercased()
        self.port = port
    }

    var javascriptOrigin: String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port == 443 ? nil : port
        return components.string ?? ""
    }

    func matches(_ url: URL?) -> Bool {
        XabberAccountCabinetOrigin(url: url) == self
    }

    func allowsFrame(isMainFrame: Bool, scheme: String, host: String, port: Int) -> Bool {
        isMainFrame && scheme.lowercased() == "https" && self.host == host.lowercased()
            && self.port == (port == 0 ? 443 : port)
    }
}

enum XabberAccountStoreKitAction: Equatable {
    case capabilities
    case catalog
    case storageCatalog
    case purchase(String)
    case refresh(String)
    case restore
    case manageSubscriptions

    init?(body: Any) {
        guard let body = body as? [String: Any], let action = body["action"] as? String else { return nil }
        switch action {
        case "capabilities": self = .capabilities
        case "catalog": self = .catalog
        case "storageCatalog": self = .storageCatalog
        case "restore": self = .restore
        case "manageSubscriptions": self = .manageSubscriptions
        case "purchase", "refresh":
            guard let productID = body["productID"] as? String, !productID.isEmpty,
                  productID.utf8.count <= 255,
                  productID == productID.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            self = action == "purchase" ? .purchase(productID) : .refresh(productID)
        default: return nil
        }
    }
}

struct XabberAccountStoreKitOffer: Equatable {
    let productID: String
    let priceID: String
    let storeProductID: String
    let period: String
    let storageGB: Int?

    func payload(displayPrice: String) -> [String: String] {
        [
            "productID": productID,
            "priceID": priceID,
            "storeProductID": storeProductID,
            "period": period,
            "displayPrice": displayPrice
        ]
    }
}

struct XabberAccountStoreKitAccount {
    struct ActivePlan {
        let isApple: Bool
        let shared: Bool
        let confirmedOffer: XabberAccountStoreKitOffer?
    }

    let activePlans: [ActivePlan]

    private var ownedPlans: [ActivePlan] {
        activePlans.filter { !$0.shared }
    }

    var ownedOffers: [XabberAccountStoreKitOffer] {
        ownedPlans.compactMap(\.confirmedOffer)
    }

    var permitsApplePurchases: Bool {
        activePlans.isEmpty || (!ownedPlans.isEmpty && ownedPlans.allSatisfy(\.isApple))
    }

    func confirms(_ storeProductID: String) -> Bool {
        ownedOffers.contains { $0.storeProductID == storeProductID }
    }

    func permitsPurchase(of offer: XabberAccountStoreKitOffer) -> Bool {
        guard permitsApplePurchases else { return false }
        guard let storageGB = offer.storageGB else { return true }
        let paidPremiumPeriods = Set(ownedOffers.filter { $0.storageGB == nil }.map(\.period))
        let currentStorageGB = ownedOffers.compactMap(\.storageGB).reduce(0, +)
        return paidPremiumPeriods == [offer.period] && storageGB > currentStorageGB
    }
}

enum XabberAccountStoreKitStatus: String {
    case confirmed, pending, verificationPending, cancelled, failed, busy, readyToRetry

    func payload(owner: String, productID: String? = nil) -> [String: String] {
        var reply = ["jid": owner, "status": rawValue]
        reply["productID"] = productID
        return reply
    }
}
