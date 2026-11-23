import XCTest
import XMPPFramework
@testable import xabber

final class MiniAppSendDataTests: XCTestCase {
    func testBuildsUserMessageForBoundBotAndApp() throws {
        let stanza = try XCTUnwrap(MiniAppSendData.message(
            bot: "bot@example.test/phone", appID: "game",
            payload: "{\"value\":\"a&b\"}"))
        XCTAssertEqual(stanza.attributeStringValue(forName: "to"), "bot@example.test")
        XCTAssertEqual(stanza.attributeStringValue(forName: "type"), "chat")
        let payloads = SCEReceivePolicy.children(of: stanza, named: "webapp-data",
                                                  xmlns: MiniAppSendData.namespace)
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(payloads.first?.attributeStringValue(forName: "node"), "game")
        XCTAssertEqual(payloads.first?.stringValue, "{\"value\":\"a&b\"}")
        XCTAssertTrue(SCEReceivePolicy.children(of: stanza, named: "no-store",
                                                 xmlns: "urn:xmpp:hints").isEmpty)
    }

    func testRejectsMissingIdentityAndOversizedPayload() {
        XCTAssertNil(MiniAppSendData.message(bot: "bot@example.test", appID: "", payload: "x"))
        XCTAssertNil(MiniAppSendData.message(bot: "", appID: "game", payload: "x"))
        XCTAssertNil(MiniAppSendData.message(bot: "bot@example.test", appID: "game",
                                             payload: String(repeating: "x", count: 4097)))
        XCTAssertNotNil(MiniAppSendData.message(bot: "bot@example.test", appID: "game",
                                                payload: String(repeating: "x", count: 4096)))
    }

    func testQuotaCountsUTF8Bytes() {
        XCTAssertNotNil(MiniAppSendData.message(bot: "bot@example.test", appID: "game",
                                                payload: String(repeating: "é", count: 2048)))
        XCTAssertNil(MiniAppSendData.message(bot: "bot@example.test", appID: "game",
                                             payload: String(repeating: "é", count: 2049)))
    }
}
