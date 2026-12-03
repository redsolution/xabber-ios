import RealmSwift
import UIKit
import XCTest
@testable import xabber

final class CloudStorageSubscriptionTests: XCTestCase {
    private let owner = "storage-buyer@example.test"

    @MainActor
    func testOverviewOffersAllStorageSizesAndRoutesTapsForViewedOwner() throws {
        let controller = CloudStorageWithPurchaseSpy()
        controller.jid = owner
        controller.rebuildDatasource(supportsSubscriptions: true)

        let rows = controller.datasource[0].children.indices.dropFirst()
        let options: [(CloudStorageSubscriptionTier, String)] = [
            (.gb3, "cloudStorage.buy3GB"),
            (.gb50, "cloudStorage.buy50GB"),
            (.gb100, "cloudStorage.buy100GB")
        ]
        XCTAssertEqual(rows.count, options.count)
        for (row, option) in zip(rows, options) {
            let (tier, identifier) = option
            let indexPath = IndexPath(row: row, section: 0)
            let cell = controller.tableView(controller.tableView, cellForRowAt: indexPath)
            XCTAssertEqual(cell.accessibilityIdentifier, identifier)
            XCTAssertTrue(cell.accessibilityTraits.contains(.button))
            let title = try XCTUnwrap((cell.contentConfiguration as? UIListContentConfiguration)?.text)
            let capacity = try XCTUnwrap(
                L10n.formatters.numberFormatter().string(from: NSNumber(value: tier.rawValue))
            )
            XCTAssertTrue(title.contains(capacity))

            controller.tableView(controller.tableView, didSelectRowAt: indexPath)
            XCTAssertEqual(controller.purchaseOwner, owner)
            XCTAssertEqual(controller.purchaseTier, tier)
        }
    }

    @MainActor
    func testOverviewHidesBuyButtonsWhenSubscriptionsAreDisabled() {
        let controller = CloudStorageViewController()
        controller.jid = owner
        controller.rebuildDatasource(supportsSubscriptions: false)

        XCTAssertEqual(controller.datasource[0].children.map(\.key), ["quota_info"])
    }

    func testStorageCatalogUsesExactAppleIDsForEachSizeInBillingOrder() {
        let catalog: [String: Any] = [
            "results": [
                [
                    "group": "ios_storage",
                    "prices": [
                        ["price_id": "com_xabber_cloud_storage.3gb.yearly"],
                        ["price_id": "com_xabber_cloud_storage.3gb.monthly"]
                    ]
                ],
                [
                    "group": "ios_storage",
                    "prices": [
                        ["price_id": "com_xabber_cloud_storage.50gb.yearly"],
                        ["price_id": "com_xabber_cloud_storage.50gb.monthly"],
                        ["price_id": "com_xabber_cloud_storage.50gb.weekly"]
                    ]
                ],
                [
                    "group": "ios_storage",
                    "prices": [
                        ["price_id": "com_xabber_cloud_storage.100gb.yearly"],
                        ["price_id": "com_xabber_cloud_storage.100gb.monthly"]
                    ]
                ]
            ]
        ]

        let expectedIDs: [(CloudStorageSubscriptionTier, [String])] = [
            (.gb3, ["com_xabber_cloud_storage.3gb.monthly", "com_xabber_cloud_storage.3gb.yearly"]),
            (.gb50, ["com_xabber_cloud_storage.50gb.monthly", "com_xabber_cloud_storage.50gb.yearly"]),
            (.gb100, ["com_xabber_cloud_storage.100gb.monthly", "com_xabber_cloud_storage.100gb.yearly"])
        ]
        for (tier, ids) in expectedIDs {
            let plans = SubscribtionsManager.cloudStoragePlans(for: tier, in: catalog)
            XCTAssertEqual(plans.map(\.productID), ids)
            XCTAssertEqual(plans.map(\.billingPeriod), [.monthly, .yearly])
        }
    }

    func testStorageCatalogDoesNotOfferPricesFromAnotherGroupOrSize() {
        let catalog: [String: Any] = [
            "results": [
                [
                    "group": "storage",
                    "prices": [["price_id": "com_xabber_cloud_storage.100gb.monthly"]]
                ],
                [
                    "group": "ios_storage",
                    "prices": [["price_id": "com_xabber_cloud_storage.50gb.yearly"]]
                ]
            ]
        ]

        XCTAssertTrue(SubscribtionsManager.cloudStoragePlans(for: .gb100, in: catalog).isEmpty)
        XCTAssertEqual(
            SubscribtionsManager.cloudStoragePlans(for: .gb50, in: catalog).map(\.billingPeriod),
            [.yearly]
        )
    }

    func testStoragePurchasePreflightOnlyBlocksTheExactActivePlanForTheOwner() {
        withSubscriptionRealm {
            let manager = SubscribtionsManager.shared
            save("com_xabber_premium_account.monthly")

            let storageID = "com_xabber_cloud_storage.50gb.monthly"
            XCTAssertFalse(manager.isDuplicateActiveSubscriptionPurchase(productId: storageID, jid: owner))

            save(storageID)
            XCTAssertTrue(manager.isDuplicateActiveSubscriptionPurchase(productId: storageID, jid: owner))
            XCTAssertFalse(manager.isDuplicateActiveSubscriptionPurchase(productId: storageID, jid: "another@example.test"))
            XCTAssertFalse(manager.isDuplicateActiveSubscriptionPurchase(
                productId: "com_xabber_cloud_storage.50gb.yearly",
                jid: owner
            ))
            XCTAssertFalse(manager.isDuplicateActiveSubscriptionPurchase(
                productId: "com_xabber_cloud_storage.100gb.monthly",
                jid: owner
            ))
        }
    }

    func testStorageEntitlementDoesNotUnlockPremium() {
        withSubscriptionRealm {
            let manager = SubscribtionsManager.shared
            save("com_xabber_cloud_storage.100gb.yearly")

            XCTAssertFalse(manager.hasActiveSubsription(for: owner))
            XCTAssertFalse(manager.subscriptionPresentationState(for: owner).hasActiveEntitlement)
            XCTAssertNil(manager.getExpiresDate(for: owner))
            XCTAssertFalse(manager.isDuplicateActiveSubscriptionPurchase(
                productId: "com_xabber_premium_account.yearly",
                jid: owner
            ))
            XCTAssertEqual(manager.getPurchasedProductIds(for: owner), ["com_xabber_cloud_storage.100gb.yearly"])
        }
    }

    func testNewStorageEntitlementRefreshesQuotaAndIdenticalReplayDoesNot() {
        withSubscriptionRealm {
            let coordinator = CloudStorageQuotaRefreshCoordinator.shared
            let previousHandler = coordinator.refreshOwnerHandler
            defer { coordinator.refreshOwnerHandler = previousHandler }
            let storageID = "com_xabber_cloud_storage.50gb.monthly"
            let expiry = Date(timeIntervalSinceNow: 3_600)
            var refreshedOwners: [String] = []
            coordinator.refreshOwnerHandler = { owner, reason, force, _ in
                XCTAssertEqual(SubscribtionsManager.shared.getPurchasedProductIds(for: owner), [storageID])
                XCTAssertEqual(reason, .storageSubscriptionChanged)
                XCTAssertTrue(force)
                refreshedOwners.append(owner)
            }

            save(storageID, expires: expiry)
            XCTAssertEqual(refreshedOwners, [owner])

            save(storageID, expires: expiry)
            XCTAssertEqual(refreshedOwners, [owner])

            save(storageID, expires: expiry.addingTimeInterval(3_600))
            XCTAssertEqual(refreshedOwners, [owner, owner])
        }
    }

    func testExpiredStorageEntitlementDoesNotRefreshQuota() {
        withSubscriptionRealm {
            let coordinator = CloudStorageQuotaRefreshCoordinator.shared
            let previousHandler = coordinator.refreshOwnerHandler
            defer { coordinator.refreshOwnerHandler = previousHandler }
            coordinator.refreshOwnerHandler = { _, _, _, _ in
                XCTFail("An expired storage entitlement must not request quota")
            }

            save("com_xabber_cloud_storage.100gb.yearly", expires: Date(timeIntervalSinceNow: -1))
        }
    }

    func testMixedAccountProductsKeepPremiumAndStorageInSeparatePlans() {
        withSubscriptionRealm {
            let manager = SubscribtionsManager.shared
            let premiumID = "com_xabber_premium_account.monthly"
            let storageID = "com_xabber_cloud_storage.3gb.yearly"

            let snapshot = [
                accountProduct(id: 1, productId: "com_xabber_premium_account", priceId: premiumID, group: "ios"),
                accountProduct(id: 2, productId: "ios_add_quota_3", priceId: storageID, group: "ios_storage"),
                accountProduct(id: 3, productId: "stripe_storage_3", priceId: "price_stripe_storage", group: "storage")
            ]
            XCTAssertEqual(manager.reconcileAccountProductsRefresh(snapshot, for: owner), true)
            XCTAssertEqual(manager.getPurchasedProductIds(for: owner), [premiumID, storageID])
            XCTAssertEqual(manager.subscriptionPresentationState(for: owner).activeProductId, premiumID)
        }
    }

    func testPremiumRefreshKeepsStoreKitStorageRowWhileAwaitingBackend() {
        withSubscriptionRealm {
            let manager = SubscribtionsManager.shared
            let storageID = "com_xabber_cloud_storage.3gb.monthly"
            save(storageID)

            let snapshot = [
                accountProduct(id: 1, productId: "com_xabber_premium_account", priceId: "monthly", group: "ios")
            ]
            XCTAssertEqual(manager.reconcileAccountProductsRefresh(snapshot, for: owner), true)
            XCTAssertTrue(manager.getPurchasedProductIds(for: owner).contains(storageID))
        }
    }

    func testStorageOnlyResponseCannotReplacePremium() {
        withSubscriptionRealm {
            let manager = SubscribtionsManager.shared
            let premiumID = "com_xabber_premium_account.monthly"
            save(premiumID)

            let snapshot = [
                accountProduct(
                    id: 2,
                    productId: "ios_add_quota_3",
                    priceId: "com_xabber_cloud_storage.3gb.yearly",
                    group: "ios_storage"
                )
            ]
            XCTAssertEqual(manager.reconcileAccountProductsRefresh(snapshot, for: owner), true)
            XCTAssertEqual(manager.subscriptionPresentationState(for: owner).activeProductId, premiumID)
        }
    }

    func testEmptySnapshotRemovesServerStorageGrantButKeepsStoreKitEvidence() {
        withSubscriptionRealm {
            let manager = SubscribtionsManager.shared
            let localID = "com_xabber_cloud_storage.3gb.monthly"
            let serverID = "com_xabber_cloud_storage.3gb.yearly"
            save(localID)
            let snapshot = [accountProduct(id: 2, productId: "ios_add_quota_3", priceId: serverID, group: "ios_storage")]

            XCTAssertEqual(manager.reconcileAccountProductsRefresh(snapshot, for: owner), false)
            XCTAssertEqual(manager.reconcileAccountProductsRefresh([[String: Any]](), for: owner), false)
            XCTAssertEqual(manager.getPurchasedProductIds(for: owner), [localID])
        }
    }

    private func withSubscriptionRealm(_ test: () -> Void) {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let realm = try! WRealm.safe()
        let gallery = AccountGalleryConfiguration(owner: owner)
        defer {
            try? realm.write { realm.deleteAll() }
            gallery.clearPersistedState()
            Realm.Configuration.defaultConfiguration = previous
        }
        test()
    }

    private func save(_ productId: String, expires: Date = Date(timeIntervalSinceNow: 3_600)) {
        XCTAssertTrue(SubscribtionsManager.shared.saveSubscriptionInfo(
            productId: productId,
            jid: owner,
            accountUUID: SubscribtionsManager.appAccountToken(for: owner).uuidString,
            expires: expires,
            purchaseDate: Date(),
            transactionId: "storekit-\(productId)"
        ))
    }

    private func accountProduct(id: Int, productId: String, priceId: String, group: String) -> [String: Any] {
        [
            "id": id,
            "status": "active",
            "quantity": 1,
            "expires": Date(timeIntervalSinceNow: 3_600).XMPPFormattedDate,
            "product_data": ["product_id": productId, "group": group],
            "price_data": ["price_id": priceId]
        ]
    }
}

private final class CloudStorageWithPurchaseSpy: CloudStorageViewController {
    private(set) var purchaseOwner: String?
    private(set) var purchaseTier: CloudStorageSubscriptionTier?

    override func openStorageSubscription(for tier: CloudStorageSubscriptionTier) {
        purchaseOwner = jid
        purchaseTier = tier
    }
}
