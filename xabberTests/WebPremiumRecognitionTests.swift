import RealmSwift
import XCTest
@testable import xabber

@MainActor
final class WebPremiumRecognitionTests: XCTestCase {
    private let owner = "web-premium@example.invalid"
    private let appleSKU = "com_xabber_premium_account.monthly"
    private let storageSKU = "com_xabber_cloud_storage.50gb.monthly"
    private var previousConfiguration: Realm.Configuration!

    override func setUp() {
        super.setUp()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        clearAccount()
    }

    override func tearDown() {
        clearAccount()
        Realm.Configuration.defaultConfiguration = previousConfiguration
        super.tearDown()
    }

    func testFirstRecordingStartsOnceWithChosenNoticeAndPersistsBothOptions() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = CommonConfigManager.shared
        let previous = config.config
        defer { config.config = previous }
        config.config.premium_features = []
        let preferences = RecordingPreferences(owner: owner, defaults: defaults)
        XCTAssertTrue(preferences.needsHint)
        var requests: [Bool] = []
        let hint = RecordingSettingsViewController(preferences: preferences, destination: "Gallery") { announce in
            requests.append(announce)
            return true
        }
        hint.loadViewIfNeeded()
        for section in 0...1 {
            let cell = hint.tableView(hint.tableView, cellForRowAt: IndexPath(row: 0, section: section))
            let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
            toggle.isOn = true
            toggle.sendActions(for: .valueChanged)
        }
        XCTAssertFalse(preferences.automatic)
        XCTAssertFalse(preferences.announce)
        XCTAssertTrue(requests.isEmpty)
        hint.confirmRecording()
        hint.confirmRecording()
        XCTAssertEqual(requests, [true])
        let reopened = RecordingPreferences(owner: owner, defaults: defaults)
        XCTAssertTrue(reopened.automatic)
        XCTAssertTrue(reopened.announce)
        XCTAssertFalse(reopened.needsHint)
        XCTAssertTrue(RecordingPreferences(owner: "other", defaults: defaults).needsHint)
    }

    func testCancelledOrFailedHintDoesNotStartLaterOrSuppressNextPrompt() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = RecordingPreferences(owner: owner, defaults: defaults)
        let cancelled = RecordingSettingsViewController(preferences: prefs, destination: "Local") { _ in
            XCTFail("Cancelled call must not start")
            return true
        }
        cancelled.cancelRecording()
        cancelled.confirmRecording()
        let failed = RecordingSettingsViewController(preferences: prefs, destination: "Local") { _ in false }
        failed.confirmRecording()
        XCTAssertTrue(prefs.needsHint)
        let accepted = RecordingSettingsViewController(preferences: prefs, destination: "Local") { announce in
            XCTAssertFalse(announce)
            return true
        }
        accepted.confirmRecording()
        XCTAssertFalse(prefs.needsHint)
        XCTAssertFalse(prefs.automatic)
        XCTAssertFalse(prefs.announce)
    }

    func testRecordingPrivacyRoutesAccountToConfiguredFeatureOnlyWhenRequired() throws {
        let manager = CommonConfigManager.shared
        let previous = manager.config
        defer { manager.config = previous }
        manager.config.support_calls = true
        manager.config.support_xabber_account = true
        manager.config.xabber_account_url = "https://account.example.test:8443/cabinet/?theme=dark"
        manager.config.xabber_account_call_recording_path = nil
        manager.config.premium_features = ["call_recording"]
        let privacy = PrivacySettingsViewController()
        privacy.recordingOwners = [owner]
        privacy.loadViewIfNeeded()
        privacy.loadDatasource()
        XCTAssertTrue(privacy.datasource.contains { $0.section == .recording })
        let cabinet = try XCTUnwrap(privacy.recordingDestination(owner: owner) as? XabberAccountWebViewController)
        XCTAssertEqual(cabinet.owner, owner)
        XCTAssertEqual(cabinet.initialURL?.absoluteString,
                       "https://account.example.test:8443/cabinet/feature/call-recording/?platform=ios&theme=light")
        manager.config.xabber_account_call_recording_path = "/feature/custom/"
        XCTAssertEqual(cabinet.initialURL?.absoluteString,
                       "https://account.example.test:8443/cabinet/feature/custom/?platform=ios&theme=light")
        manager.config.xabber_account_url = "https://testrun.xabber.com:8084/#/storage/"
        manager.config.xabber_account_call_recording_path = "//foreign.example"
        XCTAssertEqual(cabinet.initialURL?.absoluteString,
                       "https://testrun.xabber.com:8084/feature/call-recording/?platform=ios&theme=light")
        XCTAssertNil(cabinet.initialURL?.fragment)
        XCTAssertEqual(SubscribtionsManager.shared.reconcileAccountProductsRefresh([plan(id: "premium")], for: owner), true)
        XCTAssertTrue(privacy.recordingDestination(owner: owner) is RecordingSettingsViewController)
        XCTAssertTrue(privacy.recordingDestination(owner: "other@example.invalid") is XabberAccountWebViewController)
        manager.config.premium_features = nil
        XCTAssertTrue(privacy.recordingDestination(owner: "other@example.invalid") is RecordingSettingsViewController)
    }

    func testRecordingPrivacySwitchesAreIndependentAndScopedToOwner() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = RecordingPreferences(owner: owner, defaults: defaults)
        XCTAssertFalse(preferences.automatic)
        XCTAssertFalse(preferences.announce)
        let config = CommonConfigManager.shared
        let previous = config.config
        defer { config.config = previous }
        config.config.premium_features = []
        let settings = RecordingSettingsViewController(preferences: preferences)
        settings.loadViewIfNeeded()
        for section in 0...1 {
            let cell = settings.tableView(settings.tableView, cellForRowAt: IndexPath(row: 0, section: section))
            let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
            XCTAssertFalse(toggle.isOn)
            toggle.isOn = true
            toggle.sendActions(for: .valueChanged)
            XCTAssertTrue(preferences.automatic)
            XCTAssertFalse(preferences.needsHint)
            XCTAssertEqual(preferences.announce, section == 1)
        }
        XCTAssertTrue(RecordingPreferences(owner: owner, defaults: defaults).announce)
        XCTAssertFalse(RecordingPreferences(owner: "other", defaults: defaults).automatic)
        config.config.premium_features = ["call_recording"]
        XCTAssertFalse(preferences.shouldAutoStart)
        config.config.premium_features = []
        XCTAssertTrue(preferences.shouldAutoStart)
    }

    func testRecordingWithAnnouncementsOffLeavesMicrophoneUnchanged() throws {
        let writer = try CallRecordingWriter(announce: false)
        XCTAssertEqual(writer.notice.process(123, rate: 48000, muted: false), 123)
        XCTAssertEqual(writer.notice.process(123, rate: 48000, muted: true), 0)
        let finished = expectation(description: "Empty recording discarded")
        writer.finish { _ in finished.fulfill() }
        wait(for: [finished], timeout: 5)
    }

    func testRecordingIsFreeWhenNotListedInPremiumFeatures() throws {
        let config = CommonConfigManager.shared
        let previous = config.config.premium_features
        defer { config.config.premium_features = previous }
        for features: [String]? in [nil, [], ["appearance", "media_upload_quota"]] {
            config.config.premium_features = features
            XCTAssertTrue(CallRecordingCapture.canStart(owner: owner))
        }
        let capture = CallRecordingCapture()
        try capture.start(upload: CallRecordingUpload(owner: owner, gallery: "", sid: "free",
                                                     peer: "peer@example.invalid", outgoing: true))
        let stopped = expectation(description: "Free recording finalized")
        capture.stop { _ in stopped.fulfill() }
        wait(for: [stopped], timeout: 5)
    }

    func testRecordingRequiresPremiumForTheAccountMakingTheCall() throws {
        let config = CommonConfigManager.shared
        let previous = config.config.premium_features
        defer { config.config.premium_features = previous }
        config.config.premium_features = ["call_recording"]
        let manager = SubscribtionsManager.shared
        let job = CallRecordingUpload(owner: owner, gallery: "", sid: "test", peer: "peer@example.invalid", outgoing: true)
        let capture = CallRecordingCapture()
        XCTAssertFalse(CallRecordingCapture.canStart(owner: owner))
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "premium")], for: owner), true)
        XCTAssertTrue(CallRecordingCapture.canStart(owner: owner))
        XCTAssertFalse(CallRecordingCapture.canStart(owner: "other@example.invalid"))
        XCTAssertFalse(CallRecordingCapture.canStart(owner: ""))

        // The entitlement can change while the confirmation alert is visible.
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "free")], for: owner), false)
        XCTAssertThrowsError(try capture.start(upload: job)) { error in
            XCTAssertEqual(error as? CallRecordingCapture.StartError, .premiumRequired)
        }
        XCTAssertFalse(capture.active)
    }

    func testPremiumExpirationDoesNotPreventStoppingRecording() throws {
        let config = CommonConfigManager.shared
        let previous = config.config.premium_features
        defer { config.config.premium_features = previous }
        config.config.premium_features = ["call_recording"]
        let manager = SubscribtionsManager.shared
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "premium")], for: owner), true)
        let capture = CallRecordingCapture()
        try capture.start(upload: CallRecordingUpload(owner: owner, gallery: "", sid: "test",
                                                     peer: "peer@example.invalid", outgoing: false))
        XCTAssertTrue(capture.active)
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "free")], for: owner), false)
        let stopped = expectation(description: "Empty recording finalized")
        capture.stop { _ in stopped.fulfill() }
        XCTAssertFalse(capture.active)
        wait(for: [stopped], timeout: 5)
    }

    func testOwnedAndSharedWebPlansEnableNativePremiumForTheRequestedOwner() {
        let manager = SubscribtionsManager.shared
        let products = [
            ("basic", "premium"), ("basic", "premium_multiple"),
            ("third_party", "tp_premium"), ("third_party", "tp_premium_multiple")
        ]
        for (group, id) in products {
            var sharedPlan = plan(id: id, group: group, status: 2)
            sharedPlan["is_shared"] = true
            XCTAssertEqual(manager.reconcileAccountProductsRefresh([sharedPlan], for: owner), true)
            XCTAssertTrue(manager.hasActiveSubsription(for: owner))
            XCTAssertFalse(manager.hasActiveSubsription(for: "different@example.invalid"))
            XCTAssertTrue(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
            XCTAssertFalse(PremiumSubscribtionViewController.shouldShowManageSubscriptionSection(
                manager.subscriptionPresentationState(for: owner)
            ))
            XCTAssertTrue(manager.isDuplicateActivePremiumPurchase(targetProductId: appleSKU, jid: owner))
            XCTAssertTrue(manager.getPurchasedProductIds(for: owner).isEmpty)
        }
    }

    func testHigherWeightWebPlanSuppliesGalleryAddress() {
        let manager = SubscribtionsManager.shared
        let lower = plan(id: "premium", weight: 1, galleryURL: "https://lower.example/api/")
        let higher = plan(id: "premium_multiple", weight: 10, galleryURL: "https://higher.example/api/")

        XCTAssertEqual(manager.reconcileAccountProductsRefresh([lower, higher], for: owner), true)
        XCTAssertEqual(manager.subscriptionPresentationState(for: owner).activeProductId, "services.premium_multiple")
        XCTAssertEqual(
            AccountGalleryConfiguration(owner: owner).premiumGalleryURL?.absoluteString,
            "https://higher.example/api/"
        )
    }

    func testSharedWebPlanKeepsSeparateCacheEntriesForEachRecipient() {
        let manager = SubscribtionsManager.shared
        let recipient = "web-premium-shared@example.invalid"
        defer {
            manager.remove(for: recipient, commitTransaction: true)
            AccountGalleryConfiguration(owner: recipient).clearPersistedState()
        }
        var sharedPlan = plan(id: "premium_multiple")
        sharedPlan["is_shared"] = true

        XCTAssertEqual(manager.reconcileAccountProductsRefresh([sharedPlan], for: owner), true)
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([sharedPlan], for: recipient), true)
        XCTAssertTrue(manager.hasActiveSubsription(for: owner))
        XCTAssertTrue(manager.hasActiveSubsription(for: recipient))

        XCTAssertEqual(manager.reconcileAccountProductsRefresh([], for: owner), false)
        XCTAssertTrue(manager.hasActiveSubsription(for: recipient))
    }

    func testExpiredDisabledMismatchedAndZeroQuantityPlansCannotGrantWebPremium() {
        let invalid = [
            plan(id: "free"),
            plan(id: "tp_premium", group: "basic"),
            plan(id: "premium", group: "ios_storage"),
            plan(id: "premium", status: "disabled"),
            plan(id: "premium", quantity: 0),
            plan(id: "premium", expires: Date(timeIntervalSinceNow: -60))
        ]

        XCTAssertEqual(SubscribtionsManager.shared.reconcileAccountProductsRefresh(invalid, for: owner), false)
        XCTAssertFalse(AccountGalleryConfiguration(owner: owner).isPremiumGalleryAvailable)
    }

    func testValidFreeSnapshotWithdrawsWebPremiumButMalformedSnapshotKeepsIt() {
        let manager = SubscribtionsManager.shared
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "premium")], for: owner), true)

        let malformed: NSArray = [plan(id: "free"), "not an account product"]
        XCTAssertNil(manager.reconcileAccountProductsRefresh(malformed, for: owner))
        XCTAssertNil(manager.reconcileAccountProductsRefresh([["id": 65]], for: owner))
        XCTAssertTrue(manager.hasActiveSubsription(for: owner))

        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "free")], for: owner), false)
        XCTAssertFalse(AccountGalleryConfiguration(owner: owner).isPremiumGalleryAvailable)
    }

    func testWebRefreshAndWithdrawalPreserveIndependentAppleAndStoragePurchases() {
        let manager = SubscribtionsManager.shared
        for sku in [appleSKU, storageSKU] {
            XCTAssertTrue(manager.saveSubscriptionInfo(
                productId: sku,
                jid: owner,
                accountUUID: SubscribtionsManager.appAccountToken(for: owner).uuidString,
                expires: Date(timeIntervalSinceNow: 3_600),
                purchaseDate: Date(),
                transactionId: sku
            ))
        }

        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "premium")], for: owner), true)
        XCTAssertTrue(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
        XCTAssertTrue(AccountGalleryConfiguration(owner: owner).isPremiumGalleryAvailable)
        XCTAssertEqual(manager.getPurchasedProductIds(for: owner), [appleSKU, storageSKU])

        XCTAssertEqual(manager.reconcileAccountProductsRefresh([], for: owner), true)
        XCTAssertEqual(manager.subscriptionPresentationState(for: owner).activeProductId, appleSKU)
        XCTAssertEqual(manager.getPurchasedProductIds(for: owner), [appleSKU, storageSKU])
        XCTAssertFalse(AccountGalleryConfiguration(owner: owner).isPremiumGalleryAvailable)
    }

    func testAppleRevocationPreservesWebPremiumAndItsGallery() {
        let manager = SubscribtionsManager.shared
        XCTAssertEqual(manager.reconcileAccountProductsRefresh([plan(id: "premium")], for: owner), true)

        XCTAssertTrue(manager.handleTerminalSubscriptionRemoval(
            transactionId: "expired-apple-transaction",
            productId: appleSKU,
            accountUUID: SubscribtionsManager.appAccountToken(for: owner).uuidString,
            fallbackJid: owner
        ))
        XCTAssertTrue(manager.subscriptionPresentationState(for: owner).isExternallyManaged)
        XCTAssertTrue(AccountGalleryConfiguration(owner: owner).isPremiumGalleryAvailable)
    }

    private func clearAccount() {
        SubscribtionsManager.shared.remove(for: owner, commitTransaction: true)
        AccountGalleryConfiguration(owner: owner).clearPersistedState()
    }

    private func plan(
        id: String,
        group: String = "basic",
        weight: Int = 10,
        status: Any = "active",
        quantity: Int = 1,
        expires: Date = Date(timeIntervalSinceNow: 3_600),
        galleryURL: String = "https://gallery.example/api/"
    ) -> [String: Any] {
        [
            "id": 65, "status": status, "quantity": quantity, "expires": expires.XMPPFormattedDate,
            "product_data": ["product_id": id, "group": group, "weight": weight],
            "attributes": ["storage_url": galleryURL, "storage": 3072]
        ]
    }
}
