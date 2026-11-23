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
}
