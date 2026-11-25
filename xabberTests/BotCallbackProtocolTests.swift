import XCTest
import XMPPFramework
@testable import xabber

final class BotWebAppTransientCommandTests: XCTestCase {
    private final class Memory: OMEMO2StatePersistence {
        private var records: [String: Data] = [:]
        func load(owner: String) throws -> Data? { records[owner] }
        func save(_ data: Data, owner: String) throws { records[owner] = data }
        func remove(owner: String) throws { records.removeValue(forKey: owner) }
    }

    private final class Wire: XMPPStream {
        override var isAuthenticated: Bool { true }
        override var isConnected: Bool { true }
        private(set) var submitted: [XMPPMessage] = []
        override func send(_ element: DDXMLElement) {
            if let message = element as? XMPPMessage { submitted.append(message) }
        }
    }

    private func readyAccount() throws -> (Account, Wire) {
        let owner = "transient-launch-\(UUID().uuidString.lowercased())@example.test"
        let account = Account(jid: owner, queue: DispatchQueue(label: "transient-launch-wire"))
        let wire = Wire()
        wire.myJID = XMPPJID(string: owner + "/test")
        account.xmppStream = wire
        account.omemo.omemo2Storage = try XabberOMEMO2Storage(owner: owner, persistence: Memory())
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        account.noteAuthenticatedArchiveIngressStream(wire)
        AccountManager.shared.users.append(account)
        return (account, wire)
    }

    func testReadyLauncherReachesWillSendWithoutCreatingLocalMessage() throws {
        let (account, wire) = try readyAccount()
        defer {
            account.botWebAppSendPermits.clear()
            AccountManager.shared.users.removeAll { $0 === account }
        }
        let realm = try WRealm.safe()
        let before = realm.objects(MessageStorageItem.self).filter("owner == %@", account.jid).count
        let result = account.sendBotWebAppWithoutQueue(peer: "bot@example.test", node: "console",
                                                       isCurrent: { true }, onFailure: { _ in XCTFail("unexpected failure") })
        guard case let .sent(stanzaID)? = result else { return XCTFail("Expected accepted send") }
        XCTAssertEqual(wire.submitted.count, 1)
        let message = try XCTUnwrap(wire.submitted.first)
        XCTAssertEqual(message.elementID, stanzaID)
        XCTAssertNotNil(account.xmppStream(wire, willSend: message))
        XCTAssertEqual(message.element(forName: "body")?.stringValue, "/console")
        XCTAssertEqual(SCEReceivePolicy.children(of: message, named: "no-store", xmlns: "urn:xmpp:hints").count, 1)
        XCTAssertEqual(SCEReceivePolicy.children(of: message, named: "private", xmlns: "urn:xmpp:carbons:2").count, 1)
        XCTAssertEqual(account.snapshotTrackedPrimaryStanzas().first { $0.stanzaId == stanzaID }?.replayPolicy, .notReplayable)
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", account.jid).count, before)
        account.botWebAppSendPermits.finish(stanzaID, sent: true)
    }

    func testRevocationBetweenAdmissionAndWillSendDropsLauncher() throws {
        let (account, wire) = try readyAccount()
        defer {
            account.botWebAppSendPermits.clear()
            AccountManager.shared.users.removeAll { $0 === account }
        }
        var current = true
        var failures: [Bool] = []
        let result = account.sendBotWebAppWithoutQueue(peer: "bot@example.test", node: "console",
                                                       isCurrent: { current }, onFailure: { failures.append($0) })
        XCTAssertNotNil(result)
        let message = try XCTUnwrap(wire.submitted.first)
        current = false
        XCTAssertNil(account.xmppStream(wire, willSend: message))
        XCTAssertEqual(failures, [false])
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
        let realm = try WRealm.safe()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", account.jid).count, 0)
    }

    func testLauncherUsesPrivateNonArchivedOrdinaryCommand() throws {
        let message = try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test/device", node: "console", id: "1"))
        XCTAssertEqual(message.to?.full, "bot@example.test")
        XCTAssertEqual(message.type, "chat")
        XCTAssertEqual(message.element(forName: "body")?.stringValue, "/console")
        XCTAssertTrue(BotWebAppTransientCommand.isReserved(message))
        XCTAssertEqual(SCEReceivePolicy.children(of: message, named: "private", xmlns: "urn:xmpp:carbons:2").count, 1)
        XCTAssertEqual(SCEReceivePolicy.children(of: message, named: "no-store", xmlns: "urn:xmpp:hints").count, 1)
        XCTAssertEqual(SCEReceivePolicy.children(of: message, named: "no-permanent-store", xmlns: "urn:xmpp:hints").count, 1)
        XCTAssertEqual(PrimaryStreamStanzaTrackingPolicy.replayPolicy(for: message, requestedPolicy: .notReplayable), .notReplayable)
        let manual = XMPPMessage(messageType: .chat, to: XMPPJID(string: "bot@example.test"), elementID: "manual", child: nil)
        manual.addBody("/console")
        XCTAssertFalse(BotWebAppTransientCommand.isReserved(manual))
    }

    func testLauncherRejectsInvalidNodes() {
        for node in ["", "/console", "hello world", String(repeating: "x", count: 257)] {
            XCTAssertNil(BotWebAppTransientCommand.make(peer: "bot@example.test", node: node, id: "1"))
        }
        XCTAssertNil(BotWebAppTransientCommand.make(peer: "not a jid", node: "console", id: "1"))
        XCTAssertNil(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "console", id: ""))
    }

    func testUnreadyLauncherDoesNotCreateAnOutboxMessageOrPermit() throws {
        let owner = "transient-launch-\(UUID().uuidString)@example.test"
        let account = Account(jid: owner, queue: DispatchQueue(label: "transient-launch-unready"))
        AccountManager.shared.users.append(account)
        defer { AccountManager.shared.users.removeAll { $0 === account } }
        let realm = try WRealm.safe()
        let before = realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count
        XCTAssertNil(account.sendBotWebAppWithoutQueue(peer: "bot@example.test", node: "console", isCurrent: { true }, onFailure: { _ in }))
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@", owner).count, before)
        let unsolicited = try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "console", id: "unsolicited"))
        XCTAssertNil(account.xmppStream(account.xmppStream, willSend: unsolicited))
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
    }

    func testPermitBindsPayloadGenerationAndCurrentSourceAndCannotReplay() throws {
        let message = try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "console", id: "1"))
        let permits = BotWebAppSendPermits()
        var current = true
        var failures = 0
        XCTAssertTrue(permits.reserve(message, generation: 7, isCurrent: { current }, onFailure: { _ in failures += 1 }))
        XCTAssertFalse(permits.authorize(message, generation: 8))
        XCTAssertEqual(failures, 1)
        XCTAssertTrue(permits.reserve(message, generation: 7, isCurrent: { current }, onFailure: { _ in failures += 1 }))
        current = false
        XCTAssertFalse(permits.authorize(message, generation: 7))
        XCTAssertEqual(failures, 2)
        current = true
        XCTAssertTrue(permits.reserve(message, generation: 7, isCurrent: { current }, onFailure: { _ in failures += 1 }))
        XCTAssertTrue(permits.authorize(message, generation: 7))
        XCTAssertFalse(permits.authorize(message, generation: 7), "Only one stream send is authorized")
        permits.finish(message.elementID, sent: true)
        XCTAssertEqual(failures, 2)
    }

    func testPermitRejectsModifiedDestinationBodyOrHintsAndFailureIsReported() throws {
        let original = try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "console", id: "1"))
        for changed in [
            try XCTUnwrap(BotWebAppTransientCommand.make(peer: "other@example.test", node: "console", id: "1")),
            try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "other", id: "1")),
            try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "console", id: "1"))
        ] {
            if changed.to?.bare == "bot@example.test", changed.element(forName: "body")?.stringValue == "/console" {
                changed.element(forName: "no-store", xmlns: "urn:xmpp:hints")?.detach()
            }
            let permits = BotWebAppSendPermits()
            var failures = 0
            XCTAssertTrue(permits.reserve(original, generation: 7, isCurrent: { true }, onFailure: { _ in failures += 1 }))
            XCTAssertFalse(permits.authorize(changed, generation: 7))
            XCTAssertEqual(failures, 1)
        }
    }

    func testSendFailureAndDisconnectReleasePermitExactlyOnce() throws {
        let message = try XCTUnwrap(BotWebAppTransientCommand.make(peer: "bot@example.test", node: "console", id: "1"))
        let permits = BotWebAppSendPermits()
        var failures = 0
        var uncertain: [Bool] = []
        XCTAssertTrue(permits.reserve(message, generation: 7, isCurrent: { true }, onFailure: { uncertain.append($0); failures += 1 }))
        XCTAssertTrue(permits.authorize(message, generation: 7))
        permits.finish(message.elementID, sent: false)
        permits.finish(message.elementID, sent: false)
        XCTAssertEqual(failures, 1)
        XCTAssertTrue(permits.reserve(message, generation: 7, isCurrent: { true }, onFailure: { uncertain.append($0); failures += 1 }))
        permits.clear()
        XCTAssertEqual(failures, 2)
        XCTAssertEqual(uncertain, [true, false])
        XCTAssertFalse(permits.authorize(message, generation: 7))
    }

    func testOldSendFailureDoesNotCancelNewLaunchAttempt() throws {
        let coordinator = BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>(
            clock: { 1 }, schedule: { $0() }, scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        let old = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "scene",
            isCurrent: { true }, deliver: { _, _ in }))
        XCTAssertTrue(coordinator.cancelUnsent(old))
        let current = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "scene",
            isCurrent: { true }, deliver: { _, _ in }))
        XCTAssertFalse(coordinator.cancelUnsent(old))
        XCTAssertTrue(coordinator.hasPending(scope: scope))
        XCTAssertTrue(coordinator.cancelUnsent(current))
        XCTAssertFalse(coordinator.hasPending(scope: scope))
    }

    func testAuthorizedFailureMakesLaterResponseRequireReview() throws {
        let coordinator = BotWebAppLaunchCoordinator<String>(
            clock: { 1 }, schedule: { $0() }, scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        let old = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "scene",
            isCurrent: { true }, deliver: { _, _ in }))
        let permits = BotWebAppSendPermits()
        let message = try XCTUnwrap(BotWebAppTransientCommand.make(peer: scope.bot, node: "console", id: "old"))
        XCTAssertTrue(permits.reserve(message, generation: 1, isCurrent: { true }, onFailure: { unknown in
            if unknown { _ = coordinator.cancelUncertain(old) } else { _ = coordinator.cancelUnsent(old) }
        }))
        XCTAssertTrue(permits.authorize(message, generation: 1))
        permits.clear()
        var review = false
        let next = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "scene",
            isCurrent: { true }, deliver: { _, requiresReview in review = requiresReview }))
        XCTAssertTrue(next.isAmbiguous)
        XCTAssertTrue(coordinator.receive(scope: scope, stream: 1, value: "late response"))
        XCTAssertTrue(review, "A late response cannot auto-open with the next attempt's grants")
    }
}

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
