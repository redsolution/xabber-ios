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

    func testControlDetectionIsRestrictedToDirectHeadlinePayload() throws {
        let namespace = "https://xabber.com/protocol/bot-ui"
        let valid = try element("<message type='headline'><body>ignored</body><callback-answer xmlns='\(namespace)'/></message>")
        let callback = try element("<message type='headline'><callback xmlns='\(namespace)'/></message>")
        let chat = try element("<message type='chat'><body>keep</body><callback-answer xmlns='\(namespace)'/></message>")
        let nested = try element("<message type='headline'><wrapper><callback-answer xmlns='\(namespace)'/></wrapper></message>")
        let wrong = try element("<message type='headline'><callback-answer xmlns='wrong'/></message>")
        XCTAssertTrue(BotCallbackProtocol.isControl(valid))
        XCTAssertTrue(BotCallbackProtocol.isControl(callback))
        XCTAssertFalse(BotCallbackProtocol.isControl(chat))
        XCTAssertFalse(BotCallbackProtocol.isControl(nested))
        XCTAssertFalse(BotCallbackProtocol.isControl(wrong))
    }

    func testControlScopeRequiresOwnerAsSenderOrRecipient() throws {
        let outgoing = try element("<message type='headline' from='alice@example.test/ios' to='bot@example.test'><callback xmlns='https://xabber.com/protocol/bot-ui'/></message>")
        let incoming = try element("<message type='headline' from='bot@example.test' to='alice@example.test/ios'><callback-answer xmlns='https://xabber.com/protocol/bot-ui'/></message>")
        let unrelated = try element("<message type='headline' from='bot@example.test' to='other@example.test'><callback-answer xmlns='https://xabber.com/protocol/bot-ui'/></message>")
        let missing = try element("<message type='headline' to='alice@example.test'><callback-answer xmlns='https://xabber.com/protocol/bot-ui'/></message>")
        XCTAssertTrue(BotCallbackProtocol.isScopedControl(outgoing, owner: "alice@example.test"))
        XCTAssertTrue(BotCallbackProtocol.isScopedControl(incoming, owner: "alice@example.test"))
        XCTAssertFalse(BotCallbackProtocol.isScopedControl(unrelated, owner: "alice@example.test"))
        XCTAssertFalse(BotCallbackProtocol.isScopedControl(missing, owner: "alice@example.test"))
    }

    func testUnreadyAccountDoesNotQueueCallback() throws {
        let owner = "bot-callback-\(UUID().uuidString)@example.test"
        let account = Account(jid: owner, queue: DispatchQueue(label: "bot-callback-unready"))
        AccountManager.shared.users.append(account)
        defer { AccountManager.shared.users.removeAll { $0 === account } }
        XCTAssertNil(account.sendBotCallbackWithoutQueue(peer: "bot@example.test",
            sourceID: "m", buttonID: nil, data: "x", sceneID: "test", isCurrent: { true }, deliver: { _ in }))
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
        let message = XMPPMessage(from: try XCTUnwrap(BotCallbackProtocol.makeCallback(
            peer: "bot@example.test", stanzaID: "unsolicited", sourceID: "m", buttonID: nil, data: "x")))
        XCTAssertNil(account.xmppStream(account.xmppStream, willSend: message))
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
    }

    func testSendPermitRejectsStaleGenerationAndSource() throws {
        let permits = BotCallbackSendPermits()
        let payload = try XCTUnwrap(BotCallbackProtocol.makeCallback(peer: "bot@example.test",
            stanzaID: "callback-id", sourceID: "message", buttonID: "b", data: "payload"))
        let message = XMPPMessage(from: payload)
        var sourceIsCurrent = true
        XCTAssertTrue(permits.reserve(message, generation: 12, isCurrent: { sourceIsCurrent }))
        XCTAssertFalse(permits.authorize(message, generation: 13))
        XCTAssertFalse(permits.authorize(message, generation: 12))

        XCTAssertTrue(permits.reserve(message, generation: 12, isCurrent: { sourceIsCurrent }))
        sourceIsCurrent = false
        XCTAssertFalse(permits.authorize(message, generation: 12))
        sourceIsCurrent = true
        XCTAssertTrue(permits.reserve(message, generation: 12, isCurrent: { sourceIsCurrent }))
        XCTAssertTrue(permits.authorize(message, generation: 12))
        XCTAssertFalse(permits.authorize(message, generation: 12))
    }

    func testExpiredSendPermitDoesNotAuthorize() throws {
        var now: TimeInterval = 1
        let permits = BotCallbackSendPermits(clock: { now })
        let message = XMPPMessage(from: try XCTUnwrap(BotCallbackProtocol.makeCallback(
            peer: "bot@example.test", stanzaID: "expired", sourceID: "m", buttonID: nil, data: "x")))
        XCTAssertTrue(permits.reserve(message, generation: 1, isCurrent: { true }))
        now = 16
        XCTAssertFalse(permits.authorize(message, generation: 1))
    }

    func testSendPermitBindsTheStanzaAndIsClearedOnReset() throws {
        let permits = BotCallbackSendPermits()
        let original = XMPPMessage(from: try XCTUnwrap(BotCallbackProtocol.makeCallback(peer: "bot@example.test", stanzaID: "callback-id", sourceID: "m", buttonID: nil, data: "x")))
        let changed = XMPPMessage(from: try XCTUnwrap(BotCallbackProtocol.makeCallback(peer: "other@example.test", stanzaID: "callback-id", sourceID: "m", buttonID: nil, data: "x")))
        XCTAssertTrue(permits.reserve(original, generation: 1, isCurrent: { true }))
        XCTAssertFalse(permits.authorize(changed, generation: 1))
        XCTAssertTrue(permits.reserve(original, generation: 1, isCurrent: { true }))
        permits.clear()
        XCTAssertFalse(permits.authorize(original, generation: 1))
    }

    func testAnswerRequiresMatchingOwnerPeerGenerationAndCurrentScene() throws {
        var now: TimeInterval = 1
        var sceneCurrent = true
        var posted: [() -> Void] = []
        var displayed: [String] = []
        let coordinator = BotCallbackAnswerCoordinator(clock: { now }, schedule: { posted.append($0) })
        let key = BotCallbackAnswerCoordinator.Key(owner: "alice@example.test", peer: "bot@example.test", sourceID: "m")
        XCTAssertTrue(coordinator.begin(key, generation: 7, sceneID: "scene-1", stanzaID: "cb-scene-1",
                                        isCurrent: { sceneCurrent }, deliver: { displayed.append($0.text) }))
        XCTAssertFalse(coordinator.begin(key, generation: 7, sceneID: "scene-2", stanzaID: "cb-scene-2",
                                         isCurrent: { true }, deliver: { _ in }))
        let wrongPeer = try element("<message type='headline' from='other@example.test' to='alice@example.test/ios'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m' text='wrong'/></message>")
        XCTAssertFalse(coordinator.receive(wrongPeer, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 7))
        let valid = try element("<message type='headline' from='bot@example.test/server' to='alice@example.test/ios'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m' text='Done'/></message>")
        XCTAssertFalse(coordinator.receive(valid, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 8))
        XCTAssertTrue(coordinator.receive(valid, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 7))
        XCTAssertFalse(coordinator.receive(valid, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 7))
        sceneCurrent = false
        posted.forEach { $0() }
        XCTAssertTrue(displayed.isEmpty)
        now = 40
        XCTAssertFalse(coordinator.receive(valid, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 7))
    }

    func testAnswerRejectsOtherResourceAndExpiredFlight() throws {
        var now: TimeInterval = 0
        var posted: [() -> Void] = []
        let coordinator = BotCallbackAnswerCoordinator(clock: { now }, schedule: { posted.append($0) })
        let key = BotCallbackAnswerCoordinator.Key(owner: "alice@example.test", peer: "bot@example.test", sourceID: "m")
        XCTAssertTrue(coordinator.begin(key, generation: 1, sceneID: "one", stanzaID: "cb-one", isCurrent: { true }, deliver: { _ in XCTFail("late answer") }))
        let wrongResource = try element("<message type='headline' from='bot@example.test' to='alice@example.test/other'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m' text='Done'/></message>")
        XCTAssertFalse(coordinator.receive(wrongResource, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 1))
        now = 15
        let rightResource = try element("<message type='headline' from='bot@example.test' to='alice@example.test/ios'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m' text='Done'/></message>")
        XCTAssertFalse(coordinator.receive(rightResource, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 1))
        XCTAssertTrue(posted.isEmpty)
    }

    func testClearCancelsScheduledAnswerAndOldFailureDoesNotCancelNewFlight() throws {
        var now: TimeInterval = 0
        var posted: [() -> Void] = []
        var count = 0
        let coordinator = BotCallbackAnswerCoordinator(clock: { now }, schedule: { posted.append($0) })
        let key = BotCallbackAnswerCoordinator.Key(owner: "alice@example.test", peer: "bot@example.test", sourceID: "m")
        let answer = try element("<message type='headline' from='bot@example.test' to='alice@example.test/ios'><private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/><callback-answer xmlns='https://xabber.com/protocol/bot-ui' message='m' text='Done'/></message>")
        XCTAssertTrue(coordinator.begin(key, generation: 1, sceneID: "one", stanzaID: "old", isCurrent: { true }, deliver: { _ in count += 1 }))
        coordinator.cancel(key, stanzaID: "old")
        now = 16
        XCTAssertTrue(coordinator.begin(key, generation: 1, sceneID: "two", stanzaID: "new", isCurrent: { true }, deliver: { _ in count += 1 }))
        coordinator.cancel(key, stanzaID: "old")
        XCTAssertTrue(coordinator.receive(answer, owner: "alice@example.test", localJID: "alice@example.test/ios", generation: 1))
        coordinator.clear()
        posted.forEach { $0() }
        XCTAssertEqual(count, 0)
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
