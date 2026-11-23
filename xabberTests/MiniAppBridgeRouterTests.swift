import XCTest
@testable import xabber

final class MiniAppBridgeRouterTests: XCTestCase {
    func testReadySendsOnlyConfiguredCapabilitiesAndCurrentTheme() throws {
        var messages: [[String: Any]] = []
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["close"],
                                         theme: ["bg_color": "#fff"],
                                         send: { messages.append($0) }, close: {})
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(["type": "xabber:ready"])))
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["type"] as? String, "xabber:init")
        XCTAssertEqual(messages[0]["platform"] as? String, "ios")
        XCTAssertEqual(messages[0]["bot"] as? String, "bot@example.test")
        XCTAssertEqual(messages[0]["capabilities"] as? [String], ["close"])
        XCTAssertEqual((messages[0]["theme"] as? [String: String])?["bg_color"], "#fff")
        XCTAssertNil(messages[0]["initData"])
    }

    func testThemeOnlySentAfterReadyAndIgnoresDuplicates() throws {
        var messages: [[String: Any]] = []
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["theme"],
                                         theme: ["bg_color": "#fff"],
                                         send: { messages.append($0) }, close: {})
        router.updateTheme(["bg_color": "#000"])
        XCTAssertTrue(messages.isEmpty)
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse("xabber-ready")))
        router.updateTheme(["bg_color": "#000"])
        XCTAssertEqual(messages.count, 1)
        router.updateTheme(["bg_color": "#fff"])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages.last?["type"] as? String, "xabber:theme")
    }

    func testCloseIsIdempotentAndInvalidatesLaterCalls() throws {
        var messages: [[String: Any]] = []
        var closes = 0
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["close"],
                                         theme: [:], send: { messages.append($0) },
                                         close: { closes += 1 })
        let close = try XCTUnwrap(MiniAppBridgeMessage.parse(["type": "xabber:close"]))
        router.handle(close)
        router.handle(close)
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(["type": "xabber:ready"])))
        router.updateTheme(["bg_color": "#000"])
        XCTAssertEqual(closes, 1)
        XCTAssertTrue(messages.isEmpty)
    }

    func testUnadvertisedMethodsHaveNoSideEffects() throws {
        var closes = 0
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: [],
                                         theme: [:], send: { _ in }, close: { closes += 1 })
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(["type": "xabber:close"])))
        XCTAssertEqual(closes, 0)
    }
}
