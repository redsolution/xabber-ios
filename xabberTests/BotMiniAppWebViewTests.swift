import XCTest
import UIKit
import WebKit
@testable import xabber

final class BotMiniAppWebViewTests: XCTestCase {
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
        let minimize = try XCTUnwrap(controller.navigationItem.leftBarButtonItems?.first {
            $0.accessibilityIdentifier == "bot-mini-app-minimize"
        })
        XCTAssertFalse(minimize.isEnabled)
        let page = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? WKWebView }.first)
        controller.suspendForMinimize()
        XCTAssertTrue(controller.view.subviews.contains { $0 === page })
        XCTAssertNotEqual(session.state, .closed)
        XCTAssertEqual(controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier, "bot-mini-app-reconnect")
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
        XCTAssertEqual(controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier, "bot-mini-app-reconnect")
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
