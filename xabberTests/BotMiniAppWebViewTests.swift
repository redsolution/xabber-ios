import XCTest
import UIKit
import WebKit
import SafariServices
@testable import xabber

final class BotMiniAppWebViewTests: XCTestCase {
    // These overloads keep the regression executable both before and after
    // the minimize callback begins reporting whether it retained the session.
    private func minimizeCallback(_ body: @escaping () -> Void, accepted: Bool) -> () -> Void {
        body
    }

    private func minimizeCallback(_ body: @escaping () -> Void, accepted: Bool) -> () -> Bool {
        { body(); return accepted }
    }

    private func menuAction(_ identifier: String, in controller: BotMiniAppViewController) throws -> UIAction {
        let menu = try XCTUnwrap(controller.navigationItem.rightBarButtonItem?.menu)
        return try XCTUnwrap(menu.children.compactMap { $0 as? UIAction }.first {
            $0.identifier.rawValue == identifier
        })
    }

    func testReloadDoesNotResubmitOriginalPost() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("single-use-token=secret".utf8)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: request, title: "Bot", closeTitle: "Close"))
        var webViews = 0
        controller.onWebViewCreated = { _ in webViews += 1 }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { controller.close(); window.isHidden = true; window.rootViewController = nil }
        controller.loadViewIfNeeded()

        controller.reloadPage()

        XCTAssertEqual(webViews, 1, "Reload must never create a second POST navigation")
        XCTAssertNotNil(controller.presentedViewController as? UIAlertController)
    }

    func testReloadAfterBackgroundExplainsThatTheAppMustBeReopened() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { controller.close(); window.isHidden = true; window.rootViewController = nil }
        controller.loadViewIfNeeded()
        controller.suspendForBackground()

        controller.reloadPage()

        XCTAssertNotNil(controller.presentedViewController as? UIAlertController)
    }

    func testReloadClearsFailureViewWhileStartingSafeGet() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        var webViews = 0
        controller.onWebViewCreated = { _ in webViews += 1 }
        controller.loadViewIfNeeded()
        defer { controller.close() }
        controller.showFailure(.navigation)
        let failure = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UITextView }.first)
        XCTAssertFalse(failure.isHidden)

        controller.reloadPage()

        XCTAssertTrue(failure.isHidden)
        XCTAssertEqual(webViews, 2)
    }

    func testPlatformDocumentsOpenInAppWithoutClosingMiniApp() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let session = BotMiniAppSession(identity: identity)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { controller.dismiss(animated: false); controller.close(); window.isHidden = true; window.rootViewController = nil }
        controller.loadViewIfNeeded()

        controller.openPlatformDocument("https://www.xabber.com/terms/")

        XCTAssertTrue(controller.presentedViewController is SFSafariViewController)
        XCTAssertNotEqual(session.state, .closed)
    }

    func testNavigationBarHasCloseTitleAndFourActionMenu() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "My mini app", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.title, "My mini app")
        XCTAssertNil(controller.navigationItem.prompt)
        let left = try XCTUnwrap(controller.navigationItem.leftBarButtonItems)
        XCTAssertEqual(left.count, 1)
        XCTAssertEqual(left.first?.accessibilityIdentifier, "bot-mini-app-close")
        XCTAssertNotNil(left.first?.image)
        let right = try XCTUnwrap(controller.navigationItem.rightBarButtonItem)
        XCTAssertEqual(right.accessibilityIdentifier, "bot-mini-app-menu")
        let menu = try XCTUnwrap(right.menu)
        XCTAssertEqual(menu.children.count, 4)
        for identifier in ["bot-mini-app-minimize", "bot-mini-app-reload", "bot-mini-app-terms", "bot-mini-app-privacy"] {
            _ = try menuAction(identifier, in: controller)
        }
        XCTAssertTrue(try menuAction("bot-mini-app-minimize", in: controller).attributes.contains(.disabled))
        var closed = 0
        controller.onClose = { closed += 1 }
        let close = try XCTUnwrap(left.first)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(close.action), to: close.target, from: close, for: nil))
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(controller.session.state, .closed)
    }

    func testMiniAppSheetUsesInteractiveNavigationBarPresentation() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        let navigation = UINavigationController(rootViewController: controller)

        controller.configureSheetPresentation(navigation)

        XCTAssertEqual(navigation.modalPresentationStyle, .custom)
        XCTAssertNotNil(navigation.transitioningDelegate)
        XCTAssertTrue(navigation.view.gestureRecognizers?.contains {
            $0 is UIPanGestureRecognizer
        } == true)
        XCTAssertFalse(controller.hasInteractiveDismissal)
        XCTAssertNotEqual(controller.session.state, .closed)
    }

    func testPageSwipeCanMinimizeOnlyAtTopOfWebContent() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        let navigation = UINavigationController(rootViewController: controller)
        var createdWebView: WKWebView?
        controller.onWebViewCreated = { createdWebView = $0 }
        controller.configureSheetPresentation(navigation)
        navigation.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        navigation.view.layoutIfNeeded()
        let webView = try XCTUnwrap(createdWebView)
        let point = controller.view.convert(CGPoint(x: 40, y: 40), from: webView)
        webView.scrollView.contentSize = CGSize(width: 390, height: 2000)
        webView.scrollView.contentOffset = CGPoint(x: 0, y: -webView.scrollView.adjustedContentInset.top)
        XCTAssertTrue(controller.canMinimizeFromPage(at: point))

        webView.scrollView.contentOffset.y += 100
        XCTAssertFalse(controller.canMinimizeFromPage(at: point))
        XCTAssertFalse(controller.canMinimizeFromPage(at: CGPoint(x: -10, y: -10)))
        controller.close()
    }

    func testCustomSheetDismissalDoesNotRepeatMinimize() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        let navigation = UINavigationController(rootViewController: controller)
        controller.configureSheetPresentation(navigation)
        var minimizeCount = 0
        controller.onMinimize = minimizeCallback({ minimizeCount += 1 }, accepted: true)
        let presentation = UIPresentationController(presentedViewController: navigation, presenting: UIViewController())

        controller.presentationControllerDidDismiss(presentation)

        XCTAssertEqual(minimizeCount, 0)
        XCTAssertNotEqual(controller.session.state, .closed)
    }

    func testSwipeDismissMinimizesWithoutClosingSession() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let session = BotMiniAppSession(identity: identity)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        let document = try XCTUnwrap(session.beginDocument())
        XCTAssertTrue(session.didFinishDocument(document))
        var minimized = 0
        controller.onMinimize = minimizeCallback({ minimized += 1 }, accepted: true)
        let presentation = UIPresentationController(presentedViewController: controller, presenting: UIViewController())
        controller.presentationControllerDidDismiss(presentation)
        XCTAssertEqual(minimized, 1)
        XCTAssertNotEqual(session.state, .closed)
        controller.close()
    }

    func testSwipeDismissClosesWhenMinimizationIsUnavailable() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let session = BotMiniAppSession(identity: identity)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        let presentation = UIPresentationController(presentedViewController: controller, presenting: UIViewController())
        controller.presentationControllerDidDismiss(presentation)
        XCTAssertEqual(session.state, .closed)
    }

    func testSwipeDismissClosesWhenMinimizationIsRejected() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let session = BotMiniAppSession(identity: identity)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        let document = try XCTUnwrap(session.beginDocument())
        XCTAssertTrue(session.didFinishDocument(document))
        var called = 0
        controller.onMinimize = minimizeCallback({ called += 1 }, accepted: false)
        let presentation = UIPresentationController(presentedViewController: controller, presenting: UIViewController())
        controller.presentationControllerDidDismiss(presentation)
        XCTAssertEqual(called, 1)
        XCTAssertEqual(session.state, .closed)
    }

    func testDisabledAccountCannotKeepMinimizedSession() {
        XCTAssertFalse(BotMiniAppPresentationPolicy.canKeepSession(
            accountEnabled: false, botBlocked: false, botEligible: true))
        XCTAssertTrue(BotMiniAppPresentationPolicy.canKeepSession(
            accountEnabled: true, botBlocked: false, botEligible: true))
        XCTAssertFalse(BotMiniAppPresentationPolicy.canKeepSession(
            accountEnabled: true, botBlocked: true, botEligible: true))
    }
    func testMinimizingPreservesPageAndOffersExplicitReconnect() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let session = BotMiniAppSession(identity: identity)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        XCTAssertTrue(try menuAction("bot-mini-app-minimize", in: controller).attributes.contains(.disabled))
        let page = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? WKWebView }.first)
        controller.suspendForMinimize()
        XCTAssertTrue(controller.view.subviews.contains { $0 === page })
        XCTAssertNotEqual(session.state, .closed)
        XCTAssertEqual(controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier, "bot-mini-app-menu")
        _ = try menuAction("bot-mini-app-reload", in: controller)
        controller.close()
        XCTAssertEqual(session.state, .closed)
    }

    func testBackgroundSuspensionShowsRecoveryWithoutResending() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "scene"))
        let session = BotMiniAppSession(identity: identity)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("field=once".utf8)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
            request: request, title: "Bot", closeTitle: "Close"))
        var loads = 0
        controller.onWebViewCreated = { _ in loads += 1 }
        controller.loadViewIfNeeded()
        controller.suspendForBackground()
        XCTAssertEqual(session.state, .suspended)
        XCTAssertEqual(loads, 1)
        XCTAssertTrue(controller.view.subviews.compactMap { $0 as? UITextView }.contains {
            !$0.isHidden && !($0.text ?? "").isEmpty
        })
        XCTAssertNotNil(controller.navigationItem.leftBarButtonItems?.first {
            $0.accessibilityIdentifier == "bot-mini-app-close"
        })
        controller.close()
        XCTAssertEqual(session.state, .closed)
    }
    func testReconnectOnlyAllowsGETToOriginalOrigin() throws {
        let origin = try XCTUnwrap(BotMiniAppSession.Origin(url: URL(string: "https://example.test/app")!))
        XCTAssertTrue(BotMiniAppReconnectPolicy.canReopen(url: URL(string: "https://example.test/next"),
                                                           method: "GET", origin: origin))
        XCTAssertFalse(BotMiniAppReconnectPolicy.canReopen(url: URL(string: "https://example.test/next"),
                                                            method: "POST", origin: origin))
        XCTAssertFalse(BotMiniAppReconnectPolicy.canReopen(url: URL(string: "https://other.test/"),
                                                            method: "GET", origin: origin))
    }
    func testEachConfigurationHasIsolatedNonPersistentWebsiteData() {
        let first = BotMiniAppWebViewFactory.makeConfiguration()
        let second = BotMiniAppWebViewFactory.makeConfiguration()
        XCTAssertFalse(first.websiteDataStore.isPersistent)
        XCTAssertFalse(second.websiteDataStore.isPersistent)
        XCTAssertFalse(first.userContentController === second.userContentController)
        XCTAssertTrue(first.userContentController.userScripts.isEmpty)
    }

    func testControllerAcceptsValidatedPost() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("token=secret".utf8)
        XCTAssertNotNil(BotMiniAppViewController(session: BotMiniAppSession(identity: identity), request: request, title: "Bot", closeTitle: "Close"))
    }

    func testPresentationRequiresCurrentForegroundSceneAndAccount() {
        let allowed = BotMiniAppPresentationPolicy.Context(expectedScene: "scene", actualScene: "scene", isForeground: true, accountMatches: true, botEligible: true, isCurrent: true, isPresenting: false)
        XCTAssertTrue(BotMiniAppPresentationPolicy.canPresent(allowed))
        var context = allowed
        context.actualScene = "other"
        XCTAssertFalse(BotMiniAppPresentationPolicy.canPresent(context))
        context = allowed
        context.accountMatches = false
        XCTAssertFalse(BotMiniAppPresentationPolicy.canPresent(context))
        context = allowed
        context.botEligible = false
        XCTAssertFalse(BotMiniAppPresentationPolicy.canPresent(context))
        context = allowed
        context.isForeground = false
        XCTAssertFalse(BotMiniAppPresentationPolicy.canPresent(context))
        context = allowed
        context.isCurrent = false
        XCTAssertFalse(BotMiniAppPresentationPolicy.canPresent(context))
        context = allowed
        context.isPresenting = true
        XCTAssertFalse(BotMiniAppPresentationPolicy.canPresent(context))
    }

    func testFailureRetainsFallbackOnlyUntilClose() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity), request: URLRequest(url: url), title: "Bot", closeTitle: "Close", fallback: "Open example"))
        controller.loadViewIfNeeded()
        controller.showFailure(.navigation)
        XCTAssertEqual(controller.visibleFallback, "Open example")
        controller.close()
        XCTAssertNil(controller.visibleFallback)
    }

    func testStorageConsentBindsFirstOriginAndRejectsChangedOrigin() throws {
        let suite = "miniapp-consent-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bindings = MiniAppOriginBindings(defaults: defaults)
        let first = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: "game", url: XCTUnwrap(URL(string: "https://one.example")), sceneID: "test"))
        let changed = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: "game", url: XCTUnwrap(URL(string: "https://two.example")), sceneID: "test"))
        XCTAssertFalse(BotMiniAppAccess.storageAllowed(identity: first, approved: false, bindings: bindings))
        XCTAssertFalse(bindings.matches(first))
        XCTAssertTrue(BotMiniAppAccess.storageAllowed(identity: first, approved: true, bindings: bindings))
        XCTAssertFalse(BotMiniAppAccess.storageAllowed(identity: changed, approved: true, bindings: bindings))
        XCTAssertTrue(bindings.matches(first))
    }
}

/// Run against the disposable HTTPS redirect fixture described in the stage-3
/// plan. The receiving endpoint counts POSTs independently of WebKit events.
final class BotMiniAppPostRedirectProbeTests: XCTestCase {
    func test307And308NeverForwardPostBodyAfterNavigationCancellation() throws {
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:18443"))
        guard fixtureRead(base.appendingPathComponent("health")) == "ok" else {
            throw XCTSkip("Disposable HTTPS fixture not available")
        }
        XCTAssertEqual(fixtureRead(try XCTUnwrap(URL(string: "https://localhost:18443/health"))), "ok")
        for path in ["start307", "start308", "start307cross", "start308cross"] {
            XCTAssertEqual(fixtureRead(base.appendingPathComponent("reset")), "ok")
            let url = base.appendingPathComponent(path)
            let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data("marker=fixture-only".utf8)
            let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity), request: request, title: "Bot", closeTitle: "Close"))
            controller.loadViewIfNeeded()
            let waitForNetwork = expectation(description: "Redirect processing \(path)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { waitForNetwork.fulfill() }
            wait(for: [waitForNetwork], timeout: 5)
            XCTAssertEqual(fixtureRead(base.appendingPathComponent("result")), "1,0", path)
            controller.close()
        }
    }

    func testRealSDKInitializesInNativeContainer() throws {
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:18443"))
        guard fixtureRead(base.appendingPathComponent("health")) == "ok" else {
            throw XCTSkip("Disposable HTTPS fixture not available")
        }
        let url = base.appendingPathComponent("app")
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity), request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        let view = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? WKWebView }.first)
        let loaded = expectation(description: "Actual SDK ready")
        func poll(_ count: Int) {
            view.evaluateJavaScript("window.XabberApp && window.XabberApp.isReady ? JSON.stringify(window.XabberApp.capabilities) : ''") { value, _ in
                if let value = value as? String, value.contains("theme"), value.contains("close") {
                    loaded.fulfill()
                } else if count > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { poll(count - 1) }
                }
            }
        }
        poll(100)
        wait(for: [loaded], timeout: 15)
        controller.close()
    }

    func testExplicitReopenCreatesNewWebViewAndRestoresSDK() throws {
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:18443"))
        guard fixtureRead(base.appendingPathComponent("health")) == "ok" else {
            throw XCTSkip("Disposable HTTPS fixture not available")
        }
        let url = base.appendingPathComponent("app")
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org",
            bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
            request: URLRequest(url: url), title: "Bot", closeTitle: "Close"))
        var webViews: [WKWebView] = []
        var commits = 0
        let first = expectation(description: "Initial document")
        let second = expectation(description: "Navigated document")
        let third = expectation(description: "Explicit reopen")
        controller.onWebViewCreated = { webViews.append($0) }
        controller.onDocumentCommitted = { _, _ in
            commits += 1
            if commits == 1 { first.fulfill() }
            if commits == 2 { second.fulfill() }
            if commits == 3 { third.fulfill() }
        }
        controller.loadViewIfNeeded()
        wait(for: [first], timeout: 15)
        let original = try XCTUnwrap(webViews.first)
        original.evaluateJavaScript("window.location.href='/app'") { _, _ in }
        wait(for: [second], timeout: 15)
        XCTAssertEqual(controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier, "bot-mini-app-menu")
        let next = try XCTUnwrap(original.url)
        controller.reopenCurrentPage(next)
        wait(for: [third], timeout: 15)
        XCTAssertEqual(webViews.count, 2)
        XCTAssertFalse(original === webViews[1])
        let ready = expectation(description: "SDK ready after reopening")
        func poll(_ count: Int) {
            webViews[1].evaluateJavaScript("window.XabberApp && window.XabberApp.isReady") { value, _ in
                if value as? Bool == true { ready.fulfill() }
                else if count > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { poll(count - 1) } }
            }
        }
        poll(100)
        wait(for: [ready], timeout: 15)
        controller.close()
    }

    func testPostLoadsWithoutRedirectAndReachesOriginalEndpointOnce() throws {
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:18443"))
        guard fixtureRead(base.appendingPathComponent("health")) == "ok" else {
            throw XCTSkip("Disposable HTTPS fixture not available")
        }
        XCTAssertEqual(fixtureRead(base.appendingPathComponent("reset")), "ok")
        let url = base.appendingPathComponent("postok")
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("marker=fixture-only".utf8)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: identity), request: request, title: "Bot", closeTitle: "Close"))
        controller.loadViewIfNeeded()
        let view = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? WKWebView }.first)
        let loaded = expectation(description: "POST page loaded")
        func poll(_ count: Int) {
            view.evaluateJavaScript("document.body && document.body.innerText") { value, _ in
                if (value as? String)?.contains("POST OK") == true {
                    loaded.fulfill()
                } else if count > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { poll(count - 1) }
                }
            }
        }
        poll(100)
        wait(for: [loaded], timeout: 15)
        XCTAssertEqual(fixtureRead(base.appendingPathComponent("result")), "1,0")
        controller.close()
    }

    private func fixtureRead(_ url: URL) -> String? {
        let finished = expectation(description: "Fixture response")
        var result: String?
        URLSession.shared.dataTask(with: url) { data, _, _ in
            result = data.flatMap { String(data: $0, encoding: .utf8) }
            finished.fulfill()
        }.resume()
        wait(for: [finished], timeout: 5)
        return result
    }
}
