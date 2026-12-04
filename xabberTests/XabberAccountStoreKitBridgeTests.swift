import Foundation
import XCTest
@testable import xabber

final class XabberAccountStoreKitBridgeTests: XCTestCase {
    private let monthlyPremium = "com_xabber_premium_account.monthly"
    private let monthlyStorage = "com_xabber_cloud_storage.50gb.monthly"

    func testCabinetMessagesRequireTheExactHTTPSOriginAndMainFrame() throws {
        let origin = try XCTUnwrap(XabberAccountCabinetOrigin(url: URL(string: "https://studio.example.test/storage/")))

        XCTAssertTrue(origin.allowsFrame(isMainFrame: true, scheme: "https", host: "studio.example.test", port: 0))
        XCTAssertFalse(origin.allowsFrame(isMainFrame: false, scheme: "https", host: "studio.example.test", port: 443))
        XCTAssertFalse(origin.allowsFrame(isMainFrame: true, scheme: "http", host: "studio.example.test", port: 80))
        XCTAssertFalse(origin.allowsFrame(isMainFrame: true, scheme: "https", host: "studio.example.test", port: 8443))
        XCTAssertFalse(origin.allowsFrame(isMainFrame: true, scheme: "https", host: "other.example.test", port: 443))
    }

    func testBridgeParsesOnlySupportedActionsAndRequiresAnExactProductForPurchaseAndRefresh() {
        XCTAssertEqual(XabberAccountStoreKitAction(body: ["action": "catalog"]), .catalog)
        XCTAssertEqual(XabberAccountStoreKitAction(body: ["action": "storageCatalog"]), .storageCatalog)
        XCTAssertEqual(
            XabberAccountStoreKitAction(body: ["action": "purchase", "productID": monthlyPremium]),
            .purchase(monthlyPremium)
        )
        XCTAssertNil(XabberAccountStoreKitAction(body: ["action": "refresh"]))
        XCTAssertNil(XabberAccountStoreKitAction(body: ["action": "purchase", "productID": " "]))
        XCTAssertNil(XabberAccountStoreKitAction(body: ["action": "arbitrary"]))
    }

    func testCabinetCatalogJoinsApprovedStoreKitIDsToTheirDXSProductAndPrice() throws {
        let premium = [item("com_xabber_premium_account", group: "ios", price: monthlyPremium),
                       item("early_test", group: "ios", price: "monthly")]
        let offers = try XCTUnwrap(SubscribtionsManager.cabinetStoreKitOffers(from: ["results": premium], group: "ios"))
        XCTAssertEqual(offers.map(\.storeProductID), [monthlyPremium])
        XCTAssertEqual(offers.first?.priceID, monthlyPremium)

        let storage = [item("ios_add_quota_50", group: "ios_storage", price: monthlyStorage),
                       item("ios_unknown", group: "ios_storage", price: "com_xabber_cloud_storage.99gb.monthly")]
        let addOns = try XCTUnwrap(SubscribtionsManager.cabinetStoreKitOffers(from: ["results": storage], group: "ios_storage"))
        XCTAssertEqual(addOns.map(\.productID), ["ios_add_quota_50"])
        XCTAssertEqual(addOns.first?.storageGB, 50)
    }

    func testCabinetOnlyConfirmsAnExactActiveOwnedAppleProductInDXS() {
        let expired = entitlement(item("com_xabber_premium_account", group: "ios", price: monthlyPremium), expires: Date(timeIntervalSinceNow: -3_600))
        let yearly = entitlement(item("com_xabber_premium_account", group: "ios",
                                      price: "com_xabber_premium_account.yearly", period: "yearly"))
        let shared = entitlement(item("com_xabber_premium_account", group: "ios", price: monthlyPremium), shared: true)
        let owned = entitlement(item("com_xabber_premium_account", group: "ios", price: monthlyPremium))

        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [expired, yearly, shared]).confirms(monthlyPremium))
        XCTAssertTrue(SubscribtionsManager.cabinetStoreKitAccount(from: [owned]).confirms(monthlyPremium))
    }

    func testPaidWebPlansAndSharedOnlyPlansBlockApplePurchase() {
        let web = entitlement(item("premium", group: "basic", price: "monthly"))
        let shared = entitlement(item("com_xabber_premium_account", group: "ios", price: monthlyPremium), shared: true)
        let owned = entitlement(item("com_xabber_premium_account", group: "ios", price: monthlyPremium))
        var explicitWeb = owned
        explicitWeb["billing_provider"] = "stripe"
        let free = entitlement(item("free", group: "basic", price: "default"))

        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [web]).permitsApplePurchases)
        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [shared]).permitsApplePurchases)
        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [owned, web]).permitsApplePurchases)
        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [explicitWeb]).confirms(monthlyPremium))
        XCTAssertTrue(SubscribtionsManager.cabinetStoreKitAccount(from: [free]).permitsApplePurchases)
    }

    func testStoragePurchaseUsesTheOwnedApplePremiumPeriodAndIncreasesExistingCapacity() throws {
        let premium = entitlement(item("com_xabber_premium_account", group: "ios", price: monthlyPremium))
        let current = entitlement(item("ios_add_quota_3", group: "ios_storage", price: "com_xabber_cloud_storage.3gb.monthly"))
        let target = try XCTUnwrap(SubscribtionsManager.cabinetStoreKitOffers(from: ["results": [
            item("ios_add_quota_50", group: "ios_storage", price: monthlyStorage)
        ]], group: "ios_storage")?.first)
        let account = SubscribtionsManager.cabinetStoreKitAccount(from: [premium, current])

        XCTAssertTrue(account.permitsPurchase(of: target))
        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [current]).permitsPurchase(of: target))
        let bigger = entitlement(item("ios_add_quota_100", group: "ios_storage", price: "com_xabber_cloud_storage.100gb.monthly"))
        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [premium, bigger]).permitsPurchase(of: target))
        let yearly = entitlement(item("com_xabber_premium_account", group: "ios",
                                      price: "com_xabber_premium_account.yearly", period: "yearly"))
        XCTAssertFalse(SubscribtionsManager.cabinetStoreKitAccount(from: [yearly]).permitsPurchase(of: target))
    }

    private func item(_ product: String, group: String, price: String, period: String = "monthly") -> [String: Any] {
        ["product_id": product, "group": group,
         "prices": [["name": period, "price_id": price, "period": period, "price": "5"]]]
    }

    private func entitlement(_ product: [String: Any], shared: Bool = false,
                             expires: Date = Date(timeIntervalSinceNow: 3_600)) -> [String: Any] {
        ["product_data": product, "price_data": (product["prices"] as? [[String: Any]])?.first ?? [:],
         "status": "active", "quantity": 1, "expires": expires.XMPPFormattedDate, "is_shared": shared]
    }
}
