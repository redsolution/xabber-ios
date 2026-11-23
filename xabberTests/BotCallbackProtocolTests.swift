import XCTest
import XMPPFramework
@testable import xabber

final class BotCallbackProtocolTests: XCTestCase {
    private var documents: [DDXMLDocument] = []

    private func element(_ xml: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        documents.append(document)
        return try XCTUnwrap(document.rootElement())
    }

    func testCallbackEncodesExactDataAndDirectHints() throws {
        let stanza = try XCTUnwrap(BotCallbackProtocol.makeCallback(
            peer: "weather@example.test/phone", stanzaID: "cb1",
            sourceID: "original", buttonID: "button", data: "a&<b"))
        XCTAssertEqual(stanza.attributeStringValue(forName: "to"), "weather@example.test")
        XCTAssertEqual(stanza.attributeStringValue(forName: "type"), "headline")
        XCTAssertEqual(stanza.attributeStringValue(forName: "id"), "cb1")
        let callbacks = SCEReceivePolicy.children(of: stanza, named: "callback",
                                                   xmlns: BotCallbackProtocol.namespace)
        XCTAssertEqual(callbacks.count, 1)
        XCTAssertEqual(callbacks.first?.attributeStringValue(forName: "data"), "a&<b")
        XCTAssertEqual(callbacks.first?.attributeStringValue(forName: "message"), "original")
        XCTAssertEqual(callbacks.first?.attributeStringValue(forName: "button"), "button")
        XCTAssertEqual(SCEReceivePolicy.children(of: stanza, named: "private", xmlns: "urn:xmpp:carbons:2").count, 1)
        XCTAssertEqual(SCEReceivePolicy.children(of: stanza, named: "no-store", xmlns: "urn:xmpp:hints").count, 1)
        XCTAssertNil(stanza.element(forName: "body"))
    }

    func testCallbackRejectsMissingFieldsAndOmitsEmptyButtonID() throws {
        XCTAssertNil(BotCallbackProtocol.makeCallback(peer: "weather@example.test", stanzaID: "id", sourceID: "", buttonID: nil, data: "x"))
        XCTAssertNil(BotCallbackProtocol.makeCallback(peer: "weather@example.test", stanzaID: "", sourceID: "id", buttonID: nil, data: "x"))
        let stanza = try XCTUnwrap(BotCallbackProtocol.makeCallback(peer: "weather@example.test", stanzaID: "id", sourceID: "source", buttonID: nil, data: "x"))
        XCTAssertNil(SCEReceivePolicy.children(of: stanza, named: "callback", xmlns: BotCallbackProtocol.namespace).first?.attributeStringValue(forName: "button"))
    }

    func testAnswerRequiresHeadlineHintsAndDirectPayload() throws {
        let valid = try element("<message type='headline'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m1' text='Done' alert='true'/></message>")
        XCTAssertEqual(BotCallbackProtocol.parseAnswer(valid), BotCallbackAnswer(sourceID: "m1", text: "Done", alert: true))
        let wrong = [
            "<message type='chat'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m1' text='Done'/></message>",
            "<message type='headline'><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m1' text='Done'/></message>",
            "<message type='headline'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><wrapper><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m1' text='Done'/></wrapper></message>",
            "<message type='headline'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='wrong' message='m1' text='Done'/></message>"
        ]
        for xml in wrong { XCTAssertNil(BotCallbackProtocol.parseAnswer(try element(xml))) }
    }

    func testSourceIdentifierUsesOriginalMessageIDAndRejectsAmbiguousOrigin() throws {
        let both = try element("<message id='original'><origin-id xmlns='urn:xmpp:sid:0' id='origin'/><stanza-id xmlns='urn:xmpp:sid:0' id='server' by='example.test'/></message>")
        XCTAssertEqual(BotCallbackProtocol.sourceIdentifier(both), "origin")
        let original = try element("<message id='original'><stanza-id xmlns='urn:xmpp:sid:0' id='server' by='example.test'/></message>")
        XCTAssertEqual(BotCallbackProtocol.sourceIdentifier(original), "original")
        let onlyServer = try element("<message><stanza-id xmlns='urn:xmpp:sid:0' id='server' by='example.test'/></message>")
        XCTAssertNil(BotCallbackProtocol.sourceIdentifier(onlyServer))
        let ambiguous = try element("<message id='original'><origin-id xmlns='urn:xmpp:sid:0' id='a'/><origin-id xmlns='urn:xmpp:sid:0' id='b'/></message>")
        XCTAssertNil(BotCallbackProtocol.sourceIdentifier(ambiguous))
        let blank = try element("<message id='original'><origin-id xmlns='urn:xmpp:sid:0' id=''/></message>")
        XCTAssertNil(BotCallbackProtocol.sourceIdentifier(blank))
    }

    func testFlightsIsolateAccountsAndExpireWithQuarantine() {
        let flights = BotCallbackFlights(timeout: 15, quarantine: 15, limit: 4)
        let first = BotCallbackFlights.Key(owner: "alice", peer: "bot", sourceID: "m")
        let second = BotCallbackFlights.Key(owner: "bob", peer: "bot", sourceID: "m")
        XCTAssertTrue(flights.begin(first, now: 0))
        XCTAssertFalse(flights.begin(first, now: 1))
        XCTAssertTrue(flights.begin(second, now: 1))
        XCTAssertTrue(flights.finish(second, now: 2))
        XCTAssertFalse(flights.finish(second, now: 2))
        XCTAssertFalse(flights.finish(first, now: 15))
        XCTAssertFalse(flights.begin(first, now: 20))
        XCTAssertTrue(flights.begin(first, now: 30))
    }
}
