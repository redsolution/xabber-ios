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

    func testSendDataReturnsResultAndClosesOnlyAfterAcceptedSubmission() throws {
        var messages: [[String: Any]] = []
        var closes = 0
        var submissions = 0
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["sendData", "close"],
            theme: [:], send: { messages.append($0) }, close: { closes += 1 },
            sendData: { id, value, close in
                submissions += 1
                XCTAssertEqual(id, "req-1")
                XCTAssertEqual(value as? String, "ok")
                return .accepted(close: close)
            })
        let request = try XCTUnwrap(MiniAppBridgeMessage.parse(
            ["type": "xabber:send-data", "id": "req-1", "data": "ok", "close": true]))
        router.handle(request)
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(messages.last?["type"] as? String, "xabber:send-data:result")
        XCTAssertEqual(messages.last?["id"] as? String, "req-1")
        XCTAssertEqual(messages.last?["ok"] as? Bool, true)
        XCTAssertEqual(closes, 1)
    }

    func testStorageIgnoresLateCompletionAfterInvalidation() throws {
        var messages: [[String: Any]] = []
        var complete: ((MiniAppPrivateStorageService.Result) -> Void)?
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["storage"],
            theme: [:], send: { messages.append($0) }, close: {},
            storage: { _, _, _, _, callback in complete = callback })
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(
            ["type": "xabber:storage:get", "id": "req-1", "key": "state"])))
        router.invalidate()
        complete?(.value("value"))
        XCTAssertTrue(messages.isEmpty)
    }
}
