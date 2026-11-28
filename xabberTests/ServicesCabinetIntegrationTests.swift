import XCTest
import WebKit
import UIKit
import StoreKit
import JavaScriptCore
@testable import xabber

@MainActor
final class ServicesCabinetIntegrationTests: XCTestCase {
    func testCabinetConfirmedPurchaseCompletionIsAccountBoundAndConsumedOnce() {
        let controller = PremiumSubscribtionViewController()
        controller.jid = "alice@example.com"
        var completions = 0
        controller.onPurchaseConfirmed = { completions += 1; return true }
        for status in [ServicesPurchaseStatus.failed, .pending, .verificationPending, .cancelled] {
            XCTAssertFalse(controller.finishConfirmedCabinetPurchase(.init(status: status, jid: controller.jid, productID: "premium.monthly")))
        }
        XCTAssertFalse(controller.finishConfirmedCabinetPurchase(.init(status: .confirmed, jid: "bob@example.com", productID: "premium.monthly")))
        XCTAssertEqual(completions, 0)
        let success = ServicesPurchaseResponse(status: .confirmed, jid: "alice@example.com", productID: "premium.monthly")
        XCTAssertTrue(controller.finishConfirmedCabinetPurchase(success))
        XCTAssertTrue(controller.finishConfirmedCabinetPurchase(success))
        XCTAssertEqual(completions, 1)
    }

    func testRegularNativePremiumEntryAndUnavailableCabinetKeepTheirExistingConfirmation() {
        let controller = PremiumSubscribtionViewController()
        controller.jid = "alice@example.com"
        let success = ServicesPurchaseResponse(status: .confirmed, jid: controller.jid, productID: "premium.monthly")
        XCTAssertFalse(controller.finishConfirmedCabinetPurchase(success))
        controller.onPurchaseConfirmed = { false }
        XCTAssertFalse(controller.finishConfirmedCabinetPurchase(success))
    }

    func testCabinetPremiumEntryUsesExistingNativeControllerForTheCapturedAccount() throws {
        let controller = try XCTUnwrap(SubscribtionsPresenter.makePremiumController(owner: "alice@example.com"))
        XCTAssertTrue(type(of: controller) == PremiumSubscribtionViewController.self)
        XCTAssertEqual(controller.owner, "alice@example.com")
        XCTAssertEqual(controller.jid, "alice@example.com")
        XCTAssertFalse(controller.isViewLoaded)
        XCTAssertNil(SubscribtionsPresenter.makePremiumController(owner: "  "))
    }

    func testNativePremiumCloseEventOnlyReportsTheAccountAndNeverConfirmsPayment() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var events = [];
        var window = {dispatchEvent: function(event) { events.push(event); }};
        function CustomEvent(name, options) { this.type = name; this.detail = options.detail; }
        """)
        context.evaluateScript(try XabberAccountWebViewController.premiumOffersClosedScript(jid: "alice@example.com"))
        XCTAssertNil(context.exception)
        let events = try XCTUnwrap(context.evaluateScript("events")?.toArray() as? [[String: Any]])
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?["type"] as? String, "xabber-premium-offers-closed")
        XCTAssertEqual(events.first?["detail"] as? [String: String], ["jid": "alice@example.com"])
    }

    func testNativeOfferPreviewKeepsAPIPeriodsWithoutInventingAppStorePrices() {
        let product = offerPreviewProduct
        let offers = ServicesSubscriptionOfferCatalog(product: product, storePrices: [:])
        XCTAssertEqual(offers.rows.map(\.name), ["Monthly", "Yearly"])
        XCTAssertEqual(offers.rows.map(\.period), ["monthly", "yearly"])
        XCTAssertTrue(offers.rows.allSatisfy { $0.storePrice == nil })
        let localized = ServicesSubscriptionOfferCatalog(product: product, storePrices: ["com_xabber_premium_account.monthly": "€4,99"])
        XCTAssertEqual(localized.rows.first?.storePrice, "€4,99")
        XCTAssertNil(localized.rows.last?.storePrice)
    }

    func testNativeOffersPreviewIsAccountBoundAndSelectableWithoutPurchaseControls() async {
        let loaded = expectation(description: "Read-only catalog loaded")
        let controller = ServicesSubscriptionOffersViewController(accountJID: "alice@example.com", loader: { jid in
            XCTAssertEqual(jid, "alice@example.com")
            loaded.fulfill()
            return ServicesSubscriptionOfferCatalog(product: self.offerPreviewProduct, storePrices: [:])
        })
        controller.loadViewIfNeeded()
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 0), 2)
        XCTAssertEqual(controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier, "servicesOffers.done")
        XCTAssertNil(controller.toolbarItems)
        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(controller.selectedOfferID, "com_xabber_premium_account.yearly")
    }

    private var offerPreviewProduct: APIProduct {
        .init(id: 1, productId: "com_xabber_premium_account", displayName: "Premium", group: "ios", weight: 2,
              description: "Premium plan", priceDescription: nil, isDefault: false, includes: nil,
              prices: [.init(name: "Monthly", price: "$5 API value", priceId: "monthly", priceDescription: nil, period: "monthly"),
                       .init(name: "Yearly", price: "$50 API value", priceId: "yearly", priceDescription: nil, period: "yearly")])
    }

    func testEmbedForwardsTrustedHeaderAppearanceAndReset() throws {
        let context = try cabinetAppearanceContext()
        context.evaluateScript("""
        for (const background of ['grouped', 'surface']) {
          cabinetListener({source: window, origin: window.location.origin,
            data: {type: 'CABINET_APPEARANCE', headerBackground: background}});
        }
        """)
        let requests = try XCTUnwrap(context.evaluateScript("cabinetRequests")?.toArray() as? [[String: Any]])
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.compactMap { $0["action"] as? String }, ["appearance", "appearance"])
        XCTAssertEqual(requests.compactMap { $0["headerBackground"] as? String }, ["grouped", "surface"])
        XCTAssertNil(context.exception)
    }

    func testEmbedIgnoresAppearanceFromAnotherOriginOrFrame() throws {
        let context = try cabinetAppearanceContext()
        context.evaluateScript("""
        cabinetListener({source: window, origin: 'https://untrusted.example',
          data: {type: 'CABINET_APPEARANCE', headerBackground: 'grouped'}});
        cabinetListener({source: {}, origin: window.location.origin,
          data: {type: 'CABINET_APPEARANCE', headerBackground: 'grouped'}});
        """)
        XCTAssertEqual(context.evaluateScript("cabinetRequests.length")?.toInt32(), 0)
        XCTAssertNil(context.exception)
    }

    func testHeaderAppearanceMatchesGroupedAndSurfaceColorsInBothThemes() throws {
        let cabinet = XabberAccountWebViewController()
        let navigation = UINavigationController(rootViewController: cabinet)
        navigation.navigationBar.tintColor = .white
        for style in [UIUserInterfaceStyle.light, .dark, .light] {
            cabinet.overrideUserInterfaceStyle = style
            for (background, expected) in [("grouped", UIColor.systemGroupedBackground), ("surface", UIColor.secondarySystemGroupedBackground)] {
                XCTAssertTrue(cabinet.applyCabinetAppearance(headerBackground: background))
                XCTAssertEqual(navigation.navigationBar.tintColor, .label)
                navigation.navigationBar.tintColor = .white
                cabinet.viewDidAppear(false)
                XCTAssertEqual(navigation.navigationBar.tintColor, .label)
                let appearances = [cabinet.navigationItem.standardAppearance, cabinet.navigationItem.scrollEdgeAppearance,
                                   cabinet.navigationItem.compactAppearance, cabinet.navigationItem.compactScrollEdgeAppearance]
                for appearance in appearances {
                    let actual = try XCTUnwrap(appearance?.backgroundColor)
                    XCTAssertEqual(appearance?.titleTextAttributes[.foregroundColor] as? UIColor, .label)
                    XCTAssertEqual(actual, expected.resolvedColor(with: cabinet.traitCollection))
                }
            }
        }
    }

    func testLightCabinetHeaderStaysWhiteWhenTheBarRendersInAnotherTraitContext() throws {
        let cabinet = XabberAccountWebViewController()
        cabinet.overrideUserInterfaceStyle = .light
        cabinet.loadViewIfNeeded()
        XCTAssertTrue(cabinet.applyCabinetAppearance(headerBackground: "surface"))
        let appearance = try XCTUnwrap(cabinet.navigationItem.standardAppearance)
        let color = try XCTUnwrap(appearance.backgroundColor)
        // UIKit can render the navigation bar outside the content's trait
        // context. Its backing color must already represent the light page.
        UITraitCollection(userInterfaceStyle: .dark).performAsCurrent {
            let rendered = UIColor(cgColor: color.cgColor)
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(rendered.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            XCTAssertEqual(red, 1, accuracy: 0.001)
            XCTAssertEqual(green, 1, accuracy: 0.001)
            XCTAssertEqual(blue, 1, accuracy: 0.001)
            XCTAssertEqual(alpha, 1, accuracy: 0.001)
        }
    }

    func testUnsupportedHeaderAppearanceDoesNotChangeTheCurrentPage() throws {
        let cabinet = XabberAccountWebViewController()
        XCTAssertTrue(cabinet.applyCabinetAppearance(headerBackground: "grouped"))
        for value in [nil, "", "invalid", "#ffffff"] as [String?] {
            XCTAssertFalse(cabinet.applyCabinetAppearance(headerBackground: value))
            let actual = try XCTUnwrap(cabinet.navigationItem.standardAppearance?.backgroundColor)
            let traits = UITraitCollection(userInterfaceStyle: .light)
            XCTAssertEqual(actual.resolvedColor(with: traits), UIColor.systemGroupedBackground.resolvedColor(with: traits))
        }
    }

    func testCabinetHeaderRestoresItsContentThemeAfterNativeOffersAndReleasesOverrideOnExit() {
        let cabinet = XabberAccountWebViewController()
        let navigation = UINavigationController(rootViewController: cabinet)
        cabinet.overrideUserInterfaceStyle = .light
        cabinet.loadViewIfNeeded()
        cabinet.viewWillDisappear(false)
        // Simulate the contrast environment of the outgoing purple hero.
        navigation.navigationBar.overrideUserInterfaceStyle = .dark
        cabinet.viewWillAppear(false)
        cabinet.viewDidAppear(false)
        XCTAssertEqual(navigation.navigationBar.overrideUserInterfaceStyle, .light)
        XCTAssertEqual(navigation.navigationBar.tintColor, .label)
        cabinet.viewWillDisappear(false)
        XCTAssertEqual(navigation.navigationBar.overrideUserInterfaceStyle, .dark)
    }

    private func cabinetAppearanceContext() throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var cabinetRequests = [];
        var cabinetListener;
        var window = {
          location: {origin: 'https://testrun.xabber.com:8084'},
          addEventListener: function(type, listener) { if (type === 'message') cabinetListener = listener; },
          webkit: {messageHandlers: {xabberServices: {
            postMessage: function(request) { cabinetRequests.push(request); return Promise.resolve({}); }
          }}}
        };
        window.top = window;
        function XMLHttpRequest() {}
        XMLHttpRequest.prototype.open = function() {};
        """)
        context.evaluateScript(try ServicesCabinetEmbed.script(cabinetURL: URL(string: "https://testrun.xabber.com:8084/")!))
        XCTAssertNil(context.exception)
        return context
    }

    func testBridgeRequiresMainFrameAndExactHTTPSOrigin() throws {
        let policy = try XCTUnwrap(ServicesCabinetPolicy(baseURL: URL(string: "https://ui.dxs.xabber.com/cabinet")!))
        XCTAssertTrue(policy.allows(URL(string: "https://ui.dxs.xabber.com/#/billing")!, isMainFrame: true))
        for address in ["http://ui.dxs.xabber.com/", "https://ui.dxs.xabber.com:444/", "https://ui.dxs.xabber.com.evil.test/", "file:///cabinet"] {
            XCTAssertFalse(policy.allows(URL(string: address)!, isMainFrame: true), address)
        }
        XCTAssertFalse(policy.allows(URL(string: "https://ui.dxs.xabber.com/")!, isMainFrame: false))
        XCTAssertNil(ServicesCabinetPolicy(baseURL: URL(string: "http://example.com")!))
    }

    func testTestDeploymentPortIsPartOfOrigin() throws {
        let policy = try XCTUnwrap(ServicesCabinetPolicy(baseURL: URL(string: "https://testrun.xabber.com:8084/")!))
        XCTAssertTrue(policy.allows(URL(string: "https://testrun.xabber.com:8084/#/account")!, isMainFrame: true))
        XCTAssertFalse(policy.allows(URL(string: "https://testrun.xabber.com/")!, isMainFrame: true))
    }

    func testCabinetURLPreservesHashAndSetsPlatform() throws {
        let policy = try XCTUnwrap(ServicesCabinetPolicy(baseURL: URL(string: "https://example.com/?color=teal&platform=web#/account/")!))
        let components = try XCTUnwrap(URLComponents(url: policy.launchURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.fragment, "/account/")
        XCTAssertEqual(components.queryItems?.filter { $0.name == "platform" }.map(\.value), ["ios"])
        XCTAssertEqual(components.queryItems?.first { $0.name == "color" }?.value, "teal")
    }

    func testEmbedUsesExistingWebClientTokenAndBreadcrumbMessages() throws {
        let url = URL(string: "https://testrun.xabber.com:8084/?platform=ios")!
        let html = try ServicesCabinetEmbed.script(cabinetURL: url)
        XCTAssertTrue(html.contains("REQUEST_TOKEN"))
        XCTAssertTrue(html.contains("TOKEN_RESPONSE"))
        XCTAssertTrue(html.contains("BREADCRUMBS_BACK"))
        XCTAssertTrue(html.contains("ACCOUNT_UNAUTHORIZED"))
        XCTAssertFalse(html.contains("localStorage.setItem"))
        XCTAssertFalse(html.contains("capabilities"))
    }

    func testTokenShimRequiresExactOriginAndTopLevelMessageSource() throws {
        let script = try ServicesCabinetEmbed.script(cabinetURL: URL(string: "https://testrun.xabber.com:8084/")!)
        XCTAssertTrue(script.contains("window.location.origin !== cabinetOrigin"))
        XCTAssertTrue(script.contains("event.source !== window || event.origin !== cabinetOrigin"))
        XCTAssertTrue(script.contains("window.opener = window"))
        XCTAssertFalse(script.contains("postMessage({type: 'TOKEN_RESPONSE'}, '*')"))
    }

    func testCabinetTitleUsesNativeFallbackUntilBreadcrumbsArrive() {
        XCTAssertEqual(ServicesCabinetPresentation.title(for: nil), "Xabber Account")
        XCTAssertEqual(ServicesCabinetPresentation.title(for: "Account"), "Xabber Account")
        XCTAssertEqual(ServicesCabinetPresentation.title(for: "Billing"), "Billing")
        XCTAssertEqual(ServicesCabinetPresentation.title(for: "  "), "Xabber Account")
    }

    func testRootBackExitsCabinetEvenWhenWebHistoryHasPreviousPages() {
        let settings = UIViewController()
        let cabinet = XabberAccountWebViewController()
        let navigation = UINavigationController(rootViewController: settings)
        navigation.pushViewController(cabinet, animated: false)
        let browser = CabinetHistoryWebView()
        cabinet.webView = browser

        cabinet.perform(NSSelectorFromString("backButtonTapped"))

        XCTAssertTrue(navigation.topViewController === settings)
        XCTAssertFalse(browser.usedHistoryBack)
    }

    func testNativeAndCabinetEntryPointsShareBusyPurchaseGate() async {
        var resumePurchase: CheckedContinuation<ServicesStoreStatus, Never>?
        var calls = 0
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { _ in "token" }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in
                calls += 1
                return await withCheckedContinuation { resumePurchase = $0 }
            }, verify: { _, _ in true }, restore: { _ in }
        ))
        let native = Task { await service.purchase(productID: product.storeProductID, jid: "alice@example.com") }
        while resumePurchase == nil { await Task.yield() }
        let cabinet = await service.purchase(productID: product.storeProductID, jid: "alice@example.com")
        XCTAssertEqual(cabinet.status, .busy)
        let refresh = await service.refresh(jid: "alice@example.com", productID: product.storeProductID)
        XCTAssertEqual(refresh.status, .busy)
        XCTAssertEqual(calls, 1)
        resumePurchase?.resume(returning: .cancelled)
        let result = await native.value
        XCTAssertEqual(result.status, .cancelled)
    }

    func testNoAuthenticationPreventsPurchase() async {
        var purchaseCalls = 0
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { _ in nil }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in purchaseCalls += 1; return .verified },
            verify: { _, _ in true }, restore: { _ in }
        ))
        let result = await service.purchase(productID: product.storeProductID, jid: "alice@example.com")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(purchaseCalls, 0)
    }

    func testCatalogRejectsArbitraryProductIdentifiers() async {
        var purchaseCalls = 0
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { _ in "token" }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in purchaseCalls += 1; return .verified },
            verify: { _, _ in true }, restore: { _ in }
        ))
        let result = await service.purchase(productID: "arbitrary.web.product", jid: "alice@example.com")
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(purchaseCalls, 0)
    }

    func testPurchaseRemainsBoundToCapturedJIDAndDeterministicStoreKitToken() async {
        var selectedJID = "alice@example.com"
        var purchasedJID: String?, verifiedJID: String?, purchaseToken: UUID?
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { jid in selectedJID = "bob@example.com"; return "token-for-\(jid)" },
            catalog: { _ in [self.product] },
            purchase: { _, jid, token in purchasedJID = jid; purchaseToken = token; return .verified },
            verify: { jid, _ in verifiedJID = jid; return true }, restore: { _ in }
        ))
        let result = await service.purchase(productID: product.storeProductID, jid: selectedJID)
        XCTAssertEqual(selectedJID, "bob@example.com")
        XCTAssertEqual(purchasedJID, "alice@example.com")
        XCTAssertEqual(verifiedJID, "alice@example.com")
        XCTAssertEqual(purchaseToken, SubscribtionsManager.appAccountToken(for: "alice@example.com"))
        XCTAssertEqual(result.status, .confirmed)
    }

    func testAppleSuccessIsNotBackendConfirmation() async {
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { _ in "token" }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in .verified }, verify: { _, _ in false }, restore: { _ in }
        ))
        let result = await service.purchase(productID: product.storeProductID, jid: "alice@example.com")
        XCTAssertEqual(result.status, .verificationPending)
    }

    func testCancelAndPendingNeverBecomeConfirmation() async {
        for storeStatus in [ServicesStoreStatus.cancelled, .pending, .failed] {
            var verificationCalls = 0
            let service = ServicesPurchaseService(dependencies: .init(
                authorize: { _ in "token" }, catalog: { _ in [self.product] },
                purchase: { _, _, _ in storeStatus },
                verify: { _, _ in verificationCalls += 1; return true }, restore: { _ in }
            ))
            let result = await service.purchase(productID: product.storeProductID, jid: "alice@example.com")
            XCTAssertEqual(result.status.rawValue, storeStatus.rawValue)
            XCTAssertEqual(verificationCalls, 0)
        }
    }

    func testUnconfirmedPurchaseBlocksSecondChargeEvenAfterServiceRecreation() async {
        var pending: String?
        var calls = 0
        let dependencies = ServicesPurchaseService.Dependencies(
            authorize: { _ in "token" }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in calls += 1; return .verified },
            verify: { _, _ in false }, restore: { _ in },
            pendingProduct: { _ in pending }, rememberPending: { _, id in pending = id }
        )
        let first = ServicesPurchaseService(dependencies: dependencies)
        _ = await first.purchase(productID: product.storeProductID, jid: "alice@example.com")
        let reopened = ServicesPurchaseService(dependencies: dependencies)
        let result = await reopened.purchase(productID: product.storeProductID, jid: "alice@example.com")
        XCTAssertEqual(result.status, .verificationPending)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(pending, product.storeProductID)
    }

    func testInterruptedAttemptWithoutAppleTransactionCanBeRetriedAfterRecreation() async {
        var pending: String? = product.storeProductID
        var purchaseCalls = 0
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { _ in "token" }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in purchaseCalls += 1; return .cancelled },
            verify: { _, _ in false }, restore: { _ in },
            pendingProduct: { _ in pending }, rememberPending: { _, id in pending = id },
            recover: { _, _ in .noTransaction }
        ))
        let recovered = await service.refresh(jid: "alice@example.com", productID: product.storeProductID)
        XCTAssertEqual(recovered.status, .readyToRetry)
        XCTAssertNil(pending)
        XCTAssertEqual(purchaseCalls, 0)
        let retried = await service.purchase(productID: product.storeProductID, jid: "alice@example.com")
        XCTAssertEqual(retried.status, .cancelled)
        XCTAssertEqual(purchaseCalls, 1)
    }

    func testRecoveryRetainsRealTransactionsAndUnknownStoreState() async {
        for recovery in [ServicesStoreRecovery.transactionFound, .awaitingApple, .unavailable] {
            var pending: String? = product.storeProductID
            let service = ServicesPurchaseService(dependencies: .init(
                authorize: { _ in "token" }, catalog: { _ in [self.product] },
                purchase: { _, _, _ in XCTFail("Must not repurchase"); return .failed },
                verify: { _, _ in false }, restore: { _ in },
                pendingProduct: { _ in pending }, rememberPending: { _, id in pending = id },
                recover: { _, _ in recovery }
            ))
            let result = await service.refresh(jid: "alice@example.com")
            XCTAssertNotEqual(result.status, .readyToRetry)
            XCTAssertEqual(pending, product.storeProductID)
        }
    }

    func testAppleApprovalAndCompletedPurchaseMarkersSurviveEmptyRecovery() async {
        for outcome in [ServicesStoreStatus.pending, .verified] {
            var pending: String?
            var phase: String?
            let dependencies = ServicesPurchaseService.Dependencies(
                authorize: { _ in "token" }, catalog: { _ in [self.product] },
                purchase: { _, _, _ in outcome }, verify: { _, _ in false }, restore: { _ in },
                pendingProduct: { _ in pending }, rememberPending: { _, id in pending = id },
                recover: { _, _ in .noTransaction },
                pendingPhase: { _ in phase }, rememberPhase: { _, value in phase = value }
            )
            _ = await ServicesPurchaseService(dependencies: dependencies).purchase(productID: product.storeProductID, jid: "alice@example.com")
            let result = await ServicesPurchaseService(dependencies: dependencies).refresh(jid: "alice@example.com")
            XCTAssertNotEqual(result.status, .readyToRetry)
            XCTAssertNotNil(pending)
        }
    }

    func testRecoveredTransactionCreatesDurableMarkerBeforeBackendConfirmation() async {
        var pending: String?
        var purchaseCalls = 0
        let service = ServicesPurchaseService(dependencies: .init(
            authorize: { _ in "token" }, catalog: { _ in [self.product] },
            purchase: { _, _, _ in purchaseCalls += 1; return .failed },
            verify: { _, _ in false }, restore: { _ in },
            pendingProduct: { _ in pending }, rememberPending: { _, id in pending = id },
            recover: { _, _ in .transactionFound }
        ))
        let result = await service.refresh(jid: "alice@example.com", productID: product.storeProductID)
        XCTAssertEqual(result.status, .verificationPending)
        XCTAssertEqual(pending, product.storeProductID)
        _ = await service.purchase(productID: product.storeProductID, jid: "alice@example.com")
        XCTAssertEqual(purchaseCalls, 0)
    }

    #if DEBUG && targetEnvironment(simulator)
    func testSimulatorRuntimeProbeUsesTheSameLibraryPathAsStoreKitTest() {
        // A loaded XCTestConfiguration class is not sufficient: StoreKitTest
        // soft-links this absolute path again and aborts if that load fails.
        var paths: [String] = []
        XCTAssertFalse(SimulatorServices.testRuntimeAvailable { path in paths.append(path); return false })
        XCTAssertEqual(paths, ["/System/Library/Frameworks/XCTest.framework/XCTest"])
        XCTAssertTrue(SimulatorServices.testRuntimeAvailable { _ in true })
    }

    func testSimulatorPurchaseModeAndAutomaticApprovalSurviveAnOrdinaryRelaunch() {
        let suite = "xabber.simulator.mode.persistence.unit-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = SimulatorServicesMode.configuration(environment: [
            "XABBER_SIMULATOR_SERVICES": "1", "XABBER_SIMULATOR_DIALOGS": "0"
        ], defaults: defaults)
        XCTAssertTrue(first.enabled)
        XCTAssertTrue(first.disableDialogs)
        let relaunched = SimulatorServicesMode.configuration(environment: [:], defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(relaunched, first)
    }

    func testExplicitLiveLaunchDisablesRememberedLocalPurchaseMode() {
        let suite = "xabber.simulator.mode.disable.unit-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = SimulatorServicesMode.configuration(environment: ["XABBER_SIMULATOR_SERVICES": "1"], defaults: defaults)
        XCTAssertFalse(SimulatorServicesMode.configuration(environment: ["XABBER_SIMULATOR_SERVICES": "0"], defaults: defaults).enabled)
        XCTAssertFalse(SimulatorServicesMode.configuration(environment: [:], defaults: defaults).enabled)
    }

    func testSimulatorPurchaseModeDefaultsToLiveUntilExplicitlyEnabled() {
        let suite = "xabber.simulator.mode.defaults.unit-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(SimulatorServicesMode.configuration(environment: [:], defaults: defaults).enabled)
        XCTAssertFalse(SimulatorServicesMode.configuration(environment: ["XABBER_SIMULATOR_SERVICES": "invalid"], defaults: defaults).enabled)
    }

    func testSimulatorFirstPartyBasicQuotaMatchesNativeAndCabinet() throws {
        let jid = "quota-regression@dxs.xabber.com"
        let defaults = UserDefaults(suiteName: "xabber.simulator.first-party-quota.unit-tests")!
        let store = SimulatorSubscriptionStore(defaults: defaults)
        store.reset()
        defer { store.reset() }
        XCTAssertEqual(store.storageMegabytes(jid: jid), 300)

        let local = SimulatorServices()
        let account = try local.api(jid: jid, method: "get", path: "/api/v1/accounts/current/", params: [:])
        let accountData = try XCTUnwrap(account["data"] as? [String: Any])
        XCTAssertEqual(accountData["managed_host"] as? Bool, true)
        let reply = try local.api(jid: jid, method: "get", path: "/api/v1/accounts/products/", params: ["group": "basic"])
        let data = try XCTUnwrap(reply["data"] as? [String: Any])
        let basic = try XCTUnwrap((data["results"] as? [[String: Any]])?.first)
        let gallery = try XCTUnwrap((basic["services"] as? [[String: Any]])?.first { $0["service"] as? String == "gallery" })
        let attributes = try XCTUnwrap(gallery["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["storage"] as? Int, 300)
    }

    func testSimulatorBenefitListsIncludeSecurityAndPrivacyConsistently() throws {
        let native = try XCTUnwrap(SimulatorServices.apiProduct.includes)
        XCTAssertTrue(native.contains("Enhanced App Security"))
        XCTAssertTrue(native.contains("Privacy proxy"))
        let local = SimulatorServices()
        for (group, expected) in [("basic", ["Privacy proxy"]), ("ios", ["Enhanced App Security", "Privacy proxy"])] {
            let reply = try local.api(jid: "benefits@dxs.xabber.com", method: "get", path: "/api/v1/accounts/products/", params: ["group": group])
            let data = try XCTUnwrap(reply["data"] as? [String: Any])
            let product = try XCTUnwrap((data["results"] as? [[String: Any]])?.first)
            let includes = try XCTUnwrap(product["includes"] as? [String])
            for feature in expected { XCTAssertTrue(includes.contains(feature), "Missing \(feature) in \(group)") }
        }
    }

    func testSimulatorEntitlementsAreAccountScopedAndResetWithoutRealState() {
        let defaults = UserDefaults(suiteName: "xabber.simulator.services.unit-tests")!
        let store = SimulatorSubscriptionStore(defaults: defaults)
        store.reset()
        store.set(jid: "local-alice", productID: "com_xabber_premium_account.monthly", expires: Date().addingTimeInterval(3600))
        XCTAssertTrue(store.presentation(jid: "local-alice").hasActiveEntitlement)
        XCTAssertFalse(store.presentation(jid: "local-bob").hasActiveEntitlement)
        store.reset()
        XCTAssertFalse(store.presentation(jid: "local-alice").hasActiveEntitlement)
    }

    func testSimulatorStorageReplacesAddonAndKeepsPremiumAccountScoped() throws {
        let defaults = UserDefaults(suiteName: "xabber.simulator.storage.unit-tests")!
        let store = SimulatorSubscriptionStore(defaults: defaults)
        store.reset()
        defer { store.reset() }
        let expiry = Date().addingTimeInterval(3600)
        store.set(jid: "alice", productID: "com_xabber_premium_account.yearly", expires: expiry)
        store.set(jid: "alice", productID: "sim.storage.50.yearly", expires: expiry)
        XCTAssertEqual(store.storageMegabytes(jid: "alice"), 53 * 1024)
        XCTAssertEqual(store.presentation(jid: "alice").activeProductId, "com_xabber_premium_account.yearly")
        store.set(jid: "alice", productID: "sim.storage.100.yearly", expires: expiry)
        XCTAssertEqual(store.storageMegabytes(jid: "alice"), 103 * 1024)
        let instant = Date()
        store.set(jid: "alice", productID: "sim.storage.100.yearly", expires: expiry, purchasedAt: instant, transactionID: "20")
        store.set(jid: "alice", productID: "sim.storage.50.yearly", expires: expiry, purchasedAt: instant, transactionID: "10")
        XCTAssertEqual(store.storageMegabytes(jid: "alice"), 103 * 1024, "An older restored transaction cannot replace the latest upgrade")
        XCTAssertEqual(store.storageMegabytes(jid: "bob"), 300)
        store.set(jid: "alice", productID: "com_xabber_premium_account.yearly", expires: .distantPast)
        XCTAssertEqual(store.storageMegabytes(jid: "alice"), 300 + 100 * 1024)
        XCTAssertNotNil(store.storagePlan(jid: "alice"))
        XCTAssertFalse(store.presentation(jid: "alice").hasActiveEntitlement)
        store.set(jid: "alice", productID: "sim.storage.100.yearly", expires: .distantPast)
        XCTAssertEqual(store.storageMegabytes(jid: "alice"), 300)
    }

    func testSimulatorStorageEntryRendersAnActionableCell() throws {
        guard SimulatorServicesMode.enabled else { throw XCTSkip("Run with the Simulator Purchases scheme") }
        let controller = CloudStorageViewController()
        controller.rebuildDatasource()
        let section = try XCTUnwrap(controller.datasource.firstIndex { $0.children.contains { $0.key == "simulator_storage" } })
        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: section))
        XCTAssertEqual(cell.accessibilityIdentifier, "cloudStorage.simulatorStorage")
        XCTAssertFalse((cell.contentConfiguration as? UIListContentConfiguration)?.text?.isEmpty ?? true)
        XCTAssertEqual(cell.accessoryType, .disclosureIndicator)
    }

    func testSimulatorStorageQuoteMatchesWebTiersAndVolumePricing() throws {
        XCTAssertEqual(SimulatorStorageOption.fixed.map(\.gigabytes), [3, 50, 100])
        XCTAssertEqual(try SimulatorStorageOption(gigabytes: 101).amount(period: "monthly"), 4.03, accuracy: 0.001)
        XCTAssertEqual(try SimulatorStorageOption(gigabytes: 200).amount(period: "yearly"), 70, accuracy: 0.001)
        XCTAssertThrowsError(try SimulatorStorageOption(gigabytes: 4))
        XCTAssertThrowsError(try SimulatorStorageOption(gigabytes: 0))
        XCTAssertThrowsError(try SimulatorStorageOption(gigabytes: 10001))
    }

    func testLocalStoreKitStorageUpgradeAndCustomAmount() async throws {
        guard SimulatorServicesMode.enabled else { throw XCTSkip("Run with the Simulator Purchases scheme") }
        let local = SimulatorServices.shared
        try local.prepare()
        local.session?.disableDialogs = true
        defer { local.reset(); local.session?.disableDialogs = false }
        local.reset()
        let jid = "storage-test@example.invalid"
        let service = ServicesPurchaseService(dependencies: .simulator)
        let denied = await service.purchase(productID: "sim.storage.50.monthly", jid: jid)
        XCTAssertEqual(denied.status, .failed)
        let premium = await service.purchase(productID: SimulatorServices.productIDs[0], jid: jid)
        XCTAssertEqual(premium.status, .confirmed)
        let storage = await service.purchase(productID: "sim.storage.50.monthly", jid: jid)
        XCTAssertEqual(storage.status, .confirmed)
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 53 * 1024)
        // Reconfiguring a custom StoreKit product must preserve existing transactions.
        let quote = try await local.storageQuote(jid: jid, gigabytes: 200)
        XCTAssertEqual(quote.storeProductID, "sim.storage.200.monthly")
        let custom = await service.purchase(productID: quote.storeProductID, jid: jid)
        XCTAssertEqual(custom.status, .confirmed)
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 203 * 1024)
        XCTAssertTrue(local.session?.allTransactions().contains { $0.productIdentifier == SimulatorServices.productIDs[0] } == true)
        // Restore must reconstruct both grants from actual local StoreKit transactions.
        local.store.reset()
        let restored = await service.restore(jid: jid)
        XCTAssertEqual(restored.status, .confirmed)
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 203 * 1024)
        XCTAssertEqual(SimulatorSubscriptionStore(defaults: local.store.defaults).storageMegabytes(jid: jid), 203 * 1024)
        let reply = try local.api(jid: jid, method: "get", path: "/api/v1/accounts/account-products/", params: [:])
        let data = try XCTUnwrap(reply["data"] as? [String: Any])
        XCTAssertEqual((data["results"] as? [[String: Any]])?.count, 2)
        let wrongPeriod = await service.purchase(productID: "sim.storage.100.yearly", jid: jid)
        XCTAssertEqual(wrongPeriod.status, .failed)
        local.reset()
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 300)
    }

    func testLocalStorageSurvivesPremiumExpiryAndRestoresWithoutPremium() async throws {
        guard SimulatorServicesMode.enabled else { throw XCTSkip("Run with the Simulator Purchases scheme") }
        let local = SimulatorServices.shared
        try local.prepare()
        local.session?.disableDialogs = true
        defer { local.reset(); local.session?.disableDialogs = false }
        local.reset()
        let jid = "expiry-test@example.invalid"
        let service = ServicesPurchaseService(dependencies: .simulator)
        let premium = await service.purchase(productID: SimulatorServices.productIDs[0], jid: jid)
        XCTAssertEqual(premium.status, .confirmed)
        let storage = await service.purchase(productID: "sim.storage.50.monthly", jid: jid)
        XCTAssertEqual(storage.status, .confirmed)
        let premiumTransaction = try XCTUnwrap(local.session?.allTransactions().first { $0.productIdentifier == SimulatorServices.productIDs[0] })
        try local.session?.disableAutoRenewForTransaction(identifier: premiumTransaction.identifier)
        let afterCancellation = await service.restore(jid: jid)
        XCTAssertEqual(afterCancellation.status, .confirmed)
        XCTAssertTrue(local.store.presentation(jid: jid).hasActiveEntitlement, "Cancelling renewal keeps paid Premium access")
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 53 * 1024)
        try await service.simulatorExpirePremium(jid: jid)
        XCTAssertFalse(local.store.presentation(jid: jid).hasActiveEntitlement)
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 300 + 50 * 1024)
        let api = try local.api(jid: jid, method: "get", path: "/api/v1/accounts/account-products/", params: [:])
        let owned = (api["data"] as? [String: Any])?["results"] as? [[String: Any]]
        XCTAssertEqual(owned?.count, 1)
        XCTAssertEqual((owned?.first?["product_data"] as? [String: Any])?["group"] as? String, "storage")
        let denied = await service.purchase(productID: "sim.storage.100.monthly", jid: jid)
        XCTAssertEqual(denied.status, .failed)
        local.store.reset()
        let restored = await service.restore(jid: jid)
        XCTAssertEqual(restored.status, .confirmed)
        XCTAssertFalse(local.store.presentation(jid: jid).hasActiveEntitlement)
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 300 + 50 * 1024)
        let checked = await service.refresh(jid: jid, productID: "sim.storage.50.monthly")
        XCTAssertEqual(checked.status, .confirmed)
        let oldIDs = Set(local.session?.allTransactions().map(\.identifier) ?? [])
        try local.session?.forceRenewalOfSubscription(productIdentifier: "sim.storage.50.monthly")
        var delivered = false
        for _ in 0..<60 {
            if let latest = await Transaction.latest(for: "sim.storage.50.monthly"), case .verified(let transaction) = latest,
               !oldIDs.contains(UInt(transaction.id)), (transaction.expirationDate ?? .distantPast) > Date() {
                delivered = true; break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(delivered, "The forced local renewal must deliver a new signed transaction")
        let renewed = await service.restore(jid: jid)
        XCTAssertEqual(renewed.status, .confirmed)
        XCTAssertFalse(local.store.presentation(jid: jid).hasActiveEntitlement)
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 300 + 50 * 1024)
        let returningPremium = await service.purchase(productID: SimulatorServices.productIDs[1], jid: jid)
        XCTAssertEqual(returningPremium.status, .confirmed, "Premium can return on its own billing cycle")
        XCTAssertEqual(local.store.storagePlan(jid: jid)?.id, "sim.storage.50.monthly")
        XCTAssertEqual(local.store.storageMegabytes(jid: jid), 53 * 1024)
    }

    func testLocalStoreKitPurchaseActivatesSimulatorService() async throws {
        guard SimulatorServicesMode.enabled else { throw XCTSkip("Run with the Simulator Purchases scheme") }
        let simulator = SimulatorServices.shared
        try simulator.prepare()
        simulator.session?.disableDialogs = true
        defer { simulator.session?.disableDialogs = false }
        simulator.reset()
        let service = ServicesPurchaseService(dependencies: .simulator)
        let products = try await service.catalog(jid: "local-test@example.invalid")
        XCTAssertEqual(Set(products.map(\.storeProductID)), Set(simulator.allProductIDs))
        let result = await service.purchase(productID: SimulatorServices.productIDs[0], jid: "local-test@example.invalid")
        XCTAssertEqual(result.status, .confirmed)
        XCTAssertTrue(simulator.store.presentation(jid: "local-test@example.invalid").hasActiveEntitlement)
        simulator.reset()
    }
    #endif

    func testBackendConfirmationExcludesSharedPlans() throws {
        let plan: [String: Any] = [
            "id": 42, "status": 2, "is_shared": true,
            "product_data": ["product_id": "premium", "group": "ios"],
            "price_data": ["price_id": "monthly"],
            "expires": "2099-01-01T00:00:00Z"
        ]
        XCTAssertTrue(try XCTUnwrap(SubscribtionsManager.ownedStoreKitAccountProducts(from: [plan])).isEmpty)
        var owned = plan
        owned["is_shared"] = false
        XCTAssertEqual(SubscribtionsManager.ownedStoreKitAccountProducts(from: [owned])?.first?.storeKitProductId, "premium.monthly")
    }

    private var product: ServicesStoreProduct {
        .init(productID: "premium", priceID: "monthly", storeProductID: "premium.monthly", name: "Premium", displayPrice: "$4.99", period: "monthly")
    }
}

@MainActor
private final class CabinetHistoryWebView: WKWebView {
    var usedHistoryBack = false
    override var canGoBack: Bool { true }
    override func goBack() -> WKNavigation? {
        usedHistoryBack = true
        return nil
    }
}
