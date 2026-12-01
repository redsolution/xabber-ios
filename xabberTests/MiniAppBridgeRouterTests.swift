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

    func testUnavailableOperationsFailPromptlyWithCorrelatedErrors() throws {
        var responses: [[String: Any]] = []
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: [],
                                         theme: [:], send: { responses.append($0) }, close: {})
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(
            ["type": "xabber:send-data", "id": "send-1", "data": "hello"])))
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(
            ["type": "xabber:storage:get", "id": "storage-1", "key": "state"])))
        XCTAssertEqual(responses.count, 2)
        XCTAssertEqual(responses[0]["type"] as? String, "xabber:send-data:result")
        XCTAssertEqual(responses[0]["id"] as? String, "send-1")
        XCTAssertEqual(responses[0]["error"] as? String, "unsupported")
        XCTAssertEqual(responses[1]["type"] as? String, "xabber:storage:result")
        XCTAssertEqual(responses[1]["id"] as? String, "storage-1")
        XCTAssertEqual(responses[1]["error"] as? String, "unsupported")
    }

    func testMalformedRequestsReceiveInvalidError() throws {
        var responses: [[String: Any]] = []
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["sendData", "storage"],
            theme: [:], send: { responses.append($0) }, close: {},
            sendData: { _, _, _ in XCTFail("malformed request"); return .invalid },
            storage: { _, _, _, _, _ in XCTFail("malformed request") })
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(["type": "xabber:send-data", "id": "1"])))
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(["type": "xabber:storage:get", "id": "2"])))
        XCTAssertEqual(responses.map { $0["error"] as? String }, ["invalid", "invalid"])
    }

    func testStorageSetWithoutValueUsesWebCompatibleNull() throws {
        var receivedValue: Any?
        var responses: [[String: Any]] = []
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["storage"],
            theme: [:], send: { responses.append($0) }, close: {},
            storage: { _, _, _, value, completion in
                receivedValue = value
                completion(.success)
            })
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(
            ["type": "xabber:storage:set", "id": "1", "key": "state"])))
        XCTAssertTrue(receivedValue is NSNull)
        XCTAssertEqual(responses.first?["id"] as? String, "1")
        XCTAssertNil(responses.first?["error"])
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

    func testSendDataWaitsForAcknowledgementDeliveryBeforeClosing() throws {
        var delivered: ((Bool) -> Void)?
        var closes = 0
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["sendData", "close"],
            theme: [:], send: { _ in }, close: { closes += 1 },
            sendData: { _, _, close in .accepted(close: close) },
            sendWithCompletion: { _, completion in delivered = completion })
        router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(
            ["type": "xabber:send-data", "id": "1", "data": "ok", "close": true])))
        XCTAssertEqual(closes, 0)
        delivered?(true)
        XCTAssertEqual(closes, 1)
        delivered?(true)
        XCTAssertEqual(closes, 1)
    }

    func testNavigationAllowsBoundBareJIDAndRejectsOwnOrUnsafeActions() throws {
        var destinations: [(String, Bool)] = []
        let router = MiniAppBridgeRouter(bot: "bot@example.test", capabilities: ["navigate"],
            theme: [:], send: { _ in }, close: {}, owner: "user@example.test",
            navigate: { destinations.append(($0, $1)) })
        for fields: [String: Any] in [
            ["type": "xabber:navigate", "action": "open-chat", "jid": "friend@example.test"],
            ["type": "xabber:navigate", "action": "open-group", "jid": "group@example.test"],
            ["type": "xabber:navigate", "action": "open-chat", "jid": "user@example.test"],
            ["type": "xabber:navigate", "action": "open-chat", "jid": "friend@example.test/mobile"],
            ["type": "xabber:navigate", "action": "open-contacts"],
            ["type": "xabber:navigate", "link": "https://example.test"]
        ] {
            router.handle(try XCTUnwrap(MiniAppBridgeMessage.parse(fields)))
        }
        XCTAssertEqual(destinations.count, 2)
        XCTAssertEqual(destinations[0].0, "friend@example.test")
        XCTAssertFalse(destinations[0].1)
        XCTAssertEqual(destinations[1].0, "group@example.test")
        XCTAssertTrue(destinations[1].1)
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
