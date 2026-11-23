import XCTest
@testable import xabber

final class MiniAppBridgeSourcePolicyTests: XCTestCase {
    func testRequiresMatchingHTTPSOriginAndMainFrame() throws {
        let origin = try XCTUnwrap(MiniAppBridgeSourcePolicy.Origin(url: URL(string: "https://example.test/app")!))
        let policy = MiniAppBridgeSourcePolicy(origin: origin)
        XCTAssertTrue(policy.accepts(scheme: "https", host: "EXAMPLE.TEST", port: 443, isMainFrame: true))
        XCTAssertTrue(policy.accepts(scheme: "https", host: "example.test", port: 0, isMainFrame: true))
        XCTAssertFalse(policy.accepts(scheme: "https", host: "example.test", port: 443, isMainFrame: false))
        XCTAssertFalse(policy.accepts(scheme: "http", host: "example.test", port: 443, isMainFrame: true))
        XCTAssertFalse(policy.accepts(scheme: "https", host: "other.test", port: 443, isMainFrame: true))
        XCTAssertFalse(policy.accepts(scheme: "https", host: "example.test", port: 444, isMainFrame: true))
    }

    func testRejectsNonHTTPSAndCredentials() {
        XCTAssertNil(MiniAppBridgeSourcePolicy.Origin(url: URL(string: "http://example.test")!))
        XCTAssertNil(MiniAppBridgeSourcePolicy.Origin(url: URL(string: "https://user@example.test")!))
    }

    func testMessageRequiresKnownTypeAndBoundedJSON() {
        XCTAssertEqual(MiniAppBridgeMessage.parse(["type": "xabber:ready"])?.type, "xabber:ready")
        XCTAssertEqual(MiniAppBridgeMessage.parse("xabber-close")?.type, "xabber-close")
        XCTAssertNil(MiniAppBridgeMessage.parse(["type": "xabber:init"]))
        XCTAssertNil(MiniAppBridgeMessage.parse(["type": "xabber:send-data", "data": String(repeating: "x", count: 140_000)]))
        XCTAssertNil(MiniAppBridgeMessage.parse(["type": "xabber:ready", "extra": Date()]))
    }
}
