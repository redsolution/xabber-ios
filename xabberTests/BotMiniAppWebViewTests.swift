import XCTest
import WebKit
@testable import xabber

final class BotMiniAppWebViewTests: XCTestCase {
    func testEachConfigurationHasIsolatedNonPersistentWebsiteData() {
        let first = BotMiniAppWebViewFactory.makeConfiguration()
        let second = BotMiniAppWebViewFactory.makeConfiguration()
        XCTAssertFalse(first.websiteDataStore.isPersistent)
        XCTAssertFalse(second.websiteDataStore.isPersistent)
        XCTAssertFalse(first.userContentController === second.userContentController)
        XCTAssertTrue(first.userContentController.userScripts.isEmpty)
    }

    func testControllerRejectsPostUntilRedirectSafetyIsVerified() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/app"))
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: nil, url: url, sceneID: "test"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("token=secret".utf8)
        XCTAssertNil(BotMiniAppViewController(session: BotMiniAppSession(identity: identity), request: request, title: "Bot", closeTitle: "Close"))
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
}

/// Run against the disposable HTTPS redirect fixture described in the stage-3
/// plan. The receiving endpoint counts POSTs independently of WebKit events.
final class BotMiniAppPostRedirectProbeTests: XCTestCase, WKNavigationDelegate {
    private var initialAction = true

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if initialAction {
            initialAction = false
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func test307DoesNotForwardPostBodyAfterNavigationCancellation() throws {
        let base = try XCTUnwrap(URL(string: "https://127.0.0.1:18443"))
        let ready = expectation(description: "HTTPS fixture available")
        var available = false
        URLSession.shared.dataTask(with: base.appendingPathComponent("health")) { _, response, _ in
            available = (response as? HTTPURLResponse)?.statusCode == 200
            ready.fulfill()
        }.resume()
        wait(for: [ready], timeout: 5)
        guard available else { throw XCTSkip("Disposable HTTPS fixture not available") }

        let view = WKWebView(frame: .zero, configuration: BotMiniAppWebViewFactory.makeConfiguration())
        view.navigationDelegate = self
        var request = URLRequest(url: base.appendingPathComponent("start"))
        request.httpMethod = "POST"
        request.httpBody = Data("marker=fixture-only".utf8)
        view.load(request)
        let waitForNetwork = expectation(description: "Redirect processing")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { waitForNetwork.fulfill() }
        wait(for: [waitForNetwork], timeout: 5)
        let result = expectation(description: "Read recipient counters")
        var counters = ""
        URLSession.shared.dataTask(with: base.appendingPathComponent("result")) { data, _, _ in
            counters = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            result.fulfill()
        }.resume()
        wait(for: [result], timeout: 5)
        XCTAssertEqual(counters, "1,0", "Fixture counts initial and redirected POSTs separately")
    }
}
