import XCTest
@testable import xabber

final class BotMiniAppNavigationPolicyTests: XCTestCase {
    func testOnlyInitialHTTPSOriginLoadsInsideContainer() throws {
        let policy = BotMiniAppNavigationPolicy(initialURL: try XCTUnwrap(URL(string: "https://example.org/app")))!
        XCTAssertEqual(policy.decide(url: URL(string: "https://EXAMPLE.org:443/other"), isMainFrame: true, isUserInitiated: false, postInFlight: false), .allow)
        XCTAssertEqual(policy.decide(url: URL(string: "https://evil.example/app"), isMainFrame: true, isUserInitiated: false, postInFlight: false), .cancel)
        XCTAssertEqual(policy.decide(url: URL(string: "http://example.org/app"), isMainFrame: true, isUserInitiated: true, postInFlight: false), .cancel)
    }

    func testExternalHTTPSRequiresMainFrameAndUserAction() throws {
        let policy = BotMiniAppNavigationPolicy(initialURL: try XCTUnwrap(URL(string: "https://example.org/app")))!
        let external = URL(string: "https://other.example/")
        XCTAssertEqual(policy.decide(url: external, isMainFrame: true, isUserInitiated: true, postInFlight: false), .confirmExternal)
        XCTAssertEqual(policy.decide(url: external, isMainFrame: false, isUserInitiated: true, postInFlight: false), .cancel)
        XCTAssertEqual(policy.decide(url: external, isMainFrame: true, isUserInitiated: false, postInFlight: false), .cancel)
    }

    func testPostInFlightDoesNotAllowRedirectsOrExternalOpen() throws {
        let policy = BotMiniAppNavigationPolicy(initialURL: try XCTUnwrap(URL(string: "https://example.org/app")))!
        XCTAssertEqual(policy.decide(url: URL(string: "https://example.org/other"), isMainFrame: true, isUserInitiated: false, postInFlight: true), .cancel)
        XCTAssertEqual(policy.decide(url: URL(string: "https://evil.example/app"), isMainFrame: true, isUserInitiated: true, postInFlight: true), .cancel)
    }
}
