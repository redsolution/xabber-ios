import XCTest
import UIKit
import RealmSwift
@testable import xabber

@MainActor
final class SettingsXabberAccountStatusTests: XCTestCase {
    func testDisconnectedAccountDoesNotInheritCachedPremium() {
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: false, premium: true, checked: true), .disconnected)
    }

    func testUnverifiedOrFailedPlanReadIsNotPresentedAsFree() {
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: false, checked: false), .unknown)
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: false, checked: true), .free)
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: true, checked: false), .premium)
    }

    func testExpiredOrOfflineLinkedAccountShowsReconnectingRatherThanConnect() {
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: false, premium: true, checked: false, linked: true), .reconnecting)
        XCTAssertEqual(XabberAccountButtonState.resolve(connected: false, premium: false, checked: false, linked: true), .reconnecting)
        let button = GradientBorderButton(frame: .zero)
        button.setAccountState(.reconnecting, accentColor: .systemGreen)
        XCTAssertEqual(button.accessibilityValue, "reconnecting")
        XCTAssertNotEqual(button.accessibilityLabel, XabberAccountButtonState.disconnected.title)
    }

    func testOnlyPremiumHasRainbowAndStarAndReuseClearsThem() {
        let button = GradientBorderButton(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        button.setAccountState(.premium, accentColor: .systemGreen)
        button.layoutIfNeeded()
        XCTAssertNotNil(button.configuration?.image)
        XCTAssertEqual(button.accountState, .premium)
        XCTAssertGreaterThan(try! XCTUnwrap(gradient(in: button).colors).count, 2)

        button.setAccountState(.free, accentColor: .systemGreen)
        XCTAssertNil(button.configuration?.image)
        XCTAssertEqual(button.accountState, .free)
        XCTAssertEqual(gradient(in: button).colors?.count, 2)
        XCTAssertEqual(gradient(in: button).colors![0] as! CGColor, UIColor.systemGreen.resolvedColor(with: button.traitCollection).cgColor)
        XCTAssertNotEqual(button.configuration?.title, "Xabber Account")

        button.setAccountState(.disconnected, accentColor: .systemGreen)
        XCTAssertNil(button.configuration?.image)
        XCTAssertNotEqual(gradient(in: button).colors![0] as! CGColor, UIColor.systemGreen.resolvedColor(with: button.traitCollection).cgColor)
        XCTAssertNotEqual(button.configuration?.title, XabberAccountButtonState.free.title)
    }

    func testStatusIsNamedForAccessibilityAndNotOnlyExpressedByColor() {
        let button = GradientBorderButton(frame: .zero)
        let states: [XabberAccountButtonState] = [.disconnected, .unknown, .free, .premium]
        var labels = Set<String>()
        for state in states {
            button.setAccountState(state, accentColor: .systemBlue)
            labels.insert(button.configuration?.title ?? "")
            XCTAssertEqual(button.accessibilityValue, state.rawValue)
            XCTAssertEqual(button.accessibilityIdentifier, "settings.xabberAccount")
        }
        XCTAssertEqual(labels.count, 4)
    }

    func testPremiumBandIsOnePointAndUsesMaterialStar() throws {
        let button = GradientBorderButton(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        button.setAccountState(.premium, accentColor: .systemBlue)
        button.layoutIfNeeded()
        let mask = try XCTUnwrap(gradient(in: button).mask as? CAShapeLayer)
        let path = try XCTUnwrap(mask.path)
        XCTAssertTrue(path.contains(CGPoint(x: 150, y: 0.5), using: .evenOdd))
        XCTAssertFalse(path.contains(CGPoint(x: 150, y: 1.5), using: .evenOdd))
        let star = try XCTUnwrap(button.configuration?.image)
        XCTAssertFalse(star.isSymbolImage, "Match the web Material star rather than the SF star")
        XCTAssertEqual(star.size, CGSize(width: 18, height: 18))
    }

    func testHeaderRefreshDoesNotDuplicateBorderOrConstraints() {
        let header = InfoScreenHeaderView(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        header.setupXabberAccountButton(state: .free, accentColor: .systemBlue)
        let count = header.xabberAccountButton.constraints.count
        for state in [XabberAccountButtonState.premium, .unknown, .disconnected, .free] {
            header.setupXabberAccountButton(state: state, accentColor: .systemBlue)
        }
        XCTAssertEqual(header.xabberAccountButton.constraints.count, count)
        XCTAssertEqual(header.xabberAccountButton.layer.sublayers?.filter { $0 is CAGradientLayer }.count, 1)
        XCTAssertEqual(header.xabberAccountButton.accountState, .free)
    }

    func testAuthorizationNotificationsIdentifyTheChangedAccount() {
        let manager = XabberAccountManager.shared
        let owner = "account-button-notifications@example.invalid"
        var changedOwners = [String]()
        let observer = NotificationCenter.default.addObserver(forName: XabberAccountManager.authorizationDidChange,
            object: manager, queue: nil) { notification in
            if let jid = notification.userInfo?["jid"] as? String { changedOwners.append(jid) }
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            manager.clearToken(for: owner)
        }
        manager.storeToken(for: owner, token: "test-only-token", expire: Date().timeIntervalSince1970 + 60)
        manager.clearToken(for: owner)
        XCTAssertEqual(changedOwners, [owner, owner])
    }

    func testAnotherAccountsAuthorizationCannotRepaintTheVisibleAccount() {
        let controller = statusController()
        defer { controller.unsubscribe() }
        NotificationCenter.default.post(name: XabberAccountManager.authorizationDidChange, object: nil,
            userInfo: ["jid": "different@example.invalid"])
        let checked = expectation(description: "notification dispatched")
        DispatchQueue.main.async {
            XCTAssertEqual(controller.headerView.xabberAccountButton.accountState, .premium)
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }

    func testQueuedAuthorizationCannotRepaintSettingsAfterLeaving() {
        let controller = statusController()
        NotificationCenter.default.post(name: XabberAccountManager.authorizationDidChange, object: nil,
            userInfo: ["jid": controller.jid])
        controller.unsubscribe()
        let checked = expectation(description: "late notification ignored")
        DispatchQueue.main.async {
            XCTAssertEqual(controller.headerView.xabberAccountButton.accountState, .premium)
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }

    private func statusController() -> SettingsViewController {
        let controller = SettingsViewController()
        controller.jid = "visible@example.invalid"
        controller.loadViewIfNeeded()
        controller.subscribe()
        controller.headerView.setupXabberAccountButton(state: .premium, accentColor: .systemBlue)
        return controller
    }

    private func gradient(in button: UIButton) -> CAGradientLayer {
        try! XCTUnwrap(button.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
    }
}

@MainActor
final class WebPremiumRecognitionTests: XCTestCase {
    private let owner = "web-premium@example.invalid"

    override func setUp() {
        super.setUp()
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "WebPremiumRecognition-\(name)")
        SubscribtionsManager.shared.remove(for: owner, commitTransaction: true)
        AccountGalleryConfiguration(owner: owner).clearPersistedState()
    }

    override func tearDown() {
        SubscribtionsManager.shared.remove(for: owner, commitTransaction: true)
        AccountGalleryConfiguration(owner: owner).clearPersistedState()
        super.tearDown()
    }

    func testFirstAndThirdPartyWebPremiumUnlockNativeFeaturesAndBand() throws {
        for id in ["premium", "tp_premium", "premium_multiple", "tp_premium_multiple"] {
            let manager = SubscribtionsManager.shared
            XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan("free", weight: 0), plan(id)], for: owner), true, id)
            let active = manager.hasActiveSubsription(for: owner)
            XCTAssertTrue(active, id)
            XCTAssertFalse(manager.hasActiveSubsription(for: "other@example.invalid"))
            XCTAssertEqual(XabberAccountButtonState.resolve(connected: true, premium: active, checked: true), .premium)
            XCTAssertNil(CloudStorageUpsellCardState.inlineState(hasActivePremium: active))
            XCTAssertEqual(PasscodeLockPolicy.access(requiredByConfig: true, subscriptionsEnabled: true, hasActiveSubscription: active), .available)
            XCTAssertEqual(AutoDeleteMessagesPolicy.access(timerSeconds: 60, subscriptionsEnabled: true, hasActiveSubscription: active), .available)
            XCTAssertTrue(try XCTUnwrap(manager.subscriptionPresentationState(for: owner).activeProductId).hasPrefix("services."))
            XCTAssertTrue(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
            XCTAssertFalse(PremiumSubscribtionViewController.shouldShowManageSubscriptionSection(manager.subscriptionPresentationState(for: owner)))
            for target in ["com_xabber_premium_account.monthly", "com_xabber_premium_account.yearly"] {
                XCTAssertTrue(manager.isDuplicateActivePremiumPurchase(targetProductId: target, jid: owner), "Web Premium must block duplicate Apple purchases")
            }
        }
    }

    func testWebAndSharedProductsNeverConfirmAnApplePurchase() throws {
        var shared = plan("com_xabber_premium_account", group: "ios")
        shared["is_shared"] = true
        XCTAssertTrue(try XCTUnwrap(SubscribtionsManager.ownedStoreKitAccountProducts(from: [plan("premium"), plan("tp_premium"), shared])).isEmpty)
        shared["is_shared"] = false
        XCTAssertEqual(SubscribtionsManager.ownedStoreKitAccountProducts(from: [shared])?.first?.storeKitProductId, "com_xabber_premium_account.yearly")
    }

    func testExistingIOSPremiumProductVariantsRemainRecognized() {
        let manager = SubscribtionsManager.shared
        for id in ["com_xabber_premium_account", "com_xabber_premium_account_multiple", "early_test_xabber_subs_1_month_prod_id"] {
            XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id, group: "ios")], for: owner), true, id)
            XCTAssertFalse(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
        }
    }

    func testWebGalleryUsesHighestWeightPlanAndAPIMetadata() throws {
        var lower = plan("premium", weight: 1)
        lower["attributes"] = ["storage_url": "https://old.example/api/", "storage": 100]
        let products = [lower, plan("free", weight: 0), plan("premium", weight: 10)]
        XCTAssertEqual(SubscribtionsManager.shared.reconcileAccountProductsRefresh(products, for: owner), true)
        let gallery = AccountGalleryConfiguration(owner: owner)
        XCTAssertTrue(gallery.isPremiumGalleryAvailable)
        XCTAssertEqual(gallery.currentGalleryType, .premium)
        XCTAssertEqual(gallery.premiumGalleryURL?.absoluteString, "https://gallery.example/api/")
    }

    func testFreeExpiredDisabledStorageAndZeroQuantityCannotGrantPremium() {
        var expired = plan("premium"); expired["expires"] = Date(timeIntervalSinceNow: -60).XMPPFormattedDate
        var disabled = plan("premium"); disabled["status"] = "disabled"
        var zero = plan("premium"); zero["quantity"] = 0
        let products = [plan("free"), plan("tp_free"), plan("add_quota_100"), plan("plugins"), expired, disabled, zero]
        XCTAssertEqual(SubscribtionsManager.shared.reconcileAccountProductsRefresh(products, for: owner), false)
        XCTAssertFalse(SubscribtionsManager.shared.hasActiveSubsription(for: owner))
    }

    func testAuthoritativeFreeResponseRemovesWebGrantButMalformedReadDoesNot() {
        let manager = SubscribtionsManager.shared
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan("premium")], for: owner), true)
        XCTAssertNil(manager.reconcileAccountProductsRefresh(["error": "unavailable"], for: owner))
        XCTAssertTrue(manager.hasActiveSubsription(for: owner))
        XCTAssertNil(manager.reconcileAccountProductsRefresh(["not an account product"] as NSArray, for: owner))
        XCTAssertTrue(manager.hasActiveSubsription(for: owner))
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan("free")], for: owner), false)
        XCTAssertFalse(manager.hasActiveSubsription(for: owner))
    }

    func testAppleRevocationDoesNotRevokeWebPremiumOrItsGallery() {
        let manager = SubscribtionsManager.shared
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan("premium")], for: owner), true)
        XCTAssertTrue(manager.handleTerminalSubscriptionRemoval(transactionId: "old-apple-transaction", productId: "com_xabber_premium_account.yearly", accountUUID: SubscribtionsManager.appAccountToken(for: owner).uuidString, fallbackJid: owner))
        XCTAssertTrue(manager.hasActiveSubsription(for: owner))
        XCTAssertTrue(AccountGalleryConfiguration(owner: owner).isPremiumGalleryAvailable)
    }

    func testWithdrawingWebGrantPreservesPendingLocalAppleEntitlement() {
        let manager = SubscribtionsManager.shared
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan("premium")], for: owner), true)
        XCTAssertTrue(manager.saveSubscriptionInfo(productId: "com_xabber_premium_account.monthly", jid: owner,
            accountUUID: SubscribtionsManager.appAccountToken(for: owner).uuidString,
            expires: Date(timeIntervalSinceNow: 3600), purchaseDate: Date(), transactionId: "pending-apple"))
        XCTAssertTrue(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan("free")], for: owner), true)
        XCTAssertFalse(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
        XCTAssertEqual(manager.getPurchasedProductIds(for: owner), ["com_xabber_premium_account.monthly"])
    }

    private func plan(_ id: String, group: String = "basic", weight: Int = 10) -> [String: Any] {
        ["id": 65, "status": "active", "quantity": 1, "expires": Date(timeIntervalSinceNow: 3600).XMPPFormattedDate,
         "product_data": ["product_id": id, "group": id.hasPrefix("tp_") ? "third_party" : group, "weight": weight],
         "price_data": ["price_id": "yearly", "period": "year"],
         "attributes": ["storage_url": "https://gallery.example/api/", "storage": 3072]]
    }
}
