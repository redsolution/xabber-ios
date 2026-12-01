import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class MessageBareJIDSendTests: XCTestCase {
    private var previousRealmConfiguration: Realm.Configuration!

    func testMiniAppCommandPreservesDraftAndRejectsStaleCatalogOrBlockedPeer() throws {
        let owner = "owner@example.test", peer = "bot@example.test"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = peer
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.draftMessage = "Unsent draft"
        let command = BotCommand(node: "dashboard", kind: "webapp", category: nil,
                                 names: [.init(languageTag: nil, value: "Dashboard")], descriptions: [], usages: [], icon: nil)
        try realm.write { realm.add(chat) }
        try BotCatalogStore(owner: owner).replace(jid: peer, itemID: "v1", data: JSONEncoder().encode([command]), realm: realm)
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }

        let id = manager.sendBotWebAppCommand(to: peer, node: "dashboard", isCurrent: { true })
        XCTAssertFalse(id.isEmpty)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND messageId == %@", owner, peer, id).first?.body, "/dashboard")
        XCTAssertEqual(chat.draftMessage, "Unsent draft")
        XCTAssertTrue(manager.sendBotWebAppCommand(to: peer, node: "other", isCurrent: { true }).isEmpty)
        var checks = 0
        XCTAssertTrue(manager.sendBotWebAppCommand(to: peer, node: "dashboard", isCurrent: { checks += 1; return checks == 1 }).isEmpty)
        let blocked = BlockStorageItem()
        blocked.set(jid: peer, owner: owner)
        try realm.write { realm.add(blocked) }
        XCTAssertTrue(manager.sendBotWebAppCommand(to: peer, node: "dashboard", isCurrent: { true }).isEmpty)
        try realm.write { realm.delete(blocked) }
        try BotCatalogStore(owner: owner).deny(jid: peer, realm: realm)
        XCTAssertTrue(manager.sendBotWebAppCommand(to: peer, node: "dashboard", isCurrent: { true }).isEmpty)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND outgoing == true", owner, peer).count, 1)
    }

    func testInlineKeyboardSendsSelectedDataWithoutClearingDraftAndRejectsStaleRevision() throws {
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = peer
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.draftMessage = "Unsent draft"
        let source = MessageStorageItem()
        source.primary = "inline-source"
        source.owner = owner
        source.opponent = peer
        source.conversationType = .regular
        source.outgoing = false
        source.botKeyboardRevision = 3
        let reference = MessageReferenceStorageItem()
        reference.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: "Weather", action: .command("/weather Paris"), documentIndex: 7)
        try reference.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 5, language: nil,
                                                 oneTime: false, placeholder: nil,
                                                 rows: [[button]], hasRejectedButtons: false))
        BotKeyboardReferenceAdmission.markValidated(reference)
        source.references.append(reference)
        try realm.write { realm.add(chat); realm.add(source) }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }

        let id = manager.sendBotKeyboardInline(to: peer, sourcePrimary: source.primary, revision: 3,
                                               keyboardIndex: 0, buttonIndex: 7, isCurrent: { true })
        XCTAssertFalse(id.isEmpty)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND messageId == %@", owner, id).first?.body, "/weather Paris")
        XCTAssertEqual(chat.draftMessage, "Unsent draft")
        XCTAssertTrue(manager.sendBotKeyboardInline(to: peer, sourcePrimary: source.primary, revision: 2,
                                                    keyboardIndex: 0, buttonIndex: 7, isCurrent: { true }).isEmpty)
        XCTAssertTrue(manager.sendBotKeyboardInline(to: "other@example.test", sourcePrimary: source.primary, revision: 3,
                                                    keyboardIndex: 0, buttonIndex: 7, isCurrent: { true }).isEmpty)
        var checks = 0
        XCTAssertTrue(manager.sendBotKeyboardInline(to: peer, sourcePrimary: source.primary, revision: 3,
            keyboardIndex: 0, buttonIndex: 7, isCurrent: { checks += 1; return checks == 1 }).isEmpty)
        try realm.write {
            let unsafe = BotKeyboard.Button(id: nil, label: "Link", action: .url("https://example.org"), documentIndex: 7)
            try reference.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 5, language: nil,
                oneTime: false, placeholder: nil, rows: [[unsafe]], hasRejectedButtons: false))
            source.botKeyboardRevision = 4
        }
        XCTAssertTrue(manager.sendBotKeyboardInline(to: peer, sourcePrimary: source.primary, revision: 4,
                                                    keyboardIndex: 0, buttonIndex: 7, isCurrent: { true }).isEmpty)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("outgoing == true").count, 1)
    }

    override func setUp() {
        super.setUp()
        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "MessageBareJIDSendTests-\(name)-\(UUID().uuidString)"
        )
        let realm = try! WRealm.safe()
        try! realm.write {
            realm.deleteAll()
        }
    }

    override func tearDown() {
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        previousRealmConfiguration = nil
        super.tearDown()
    }

    private func makeReplySource(owner: String, peer: String, primary: String, oneTime: Bool = true) throws {
        let realm = try WRealm.safe()
        let source = MessageStorageItem()
        source.primary = primary
        source.owner = owner
        source.opponent = peer
        source.conversationType = .regular
        source.outgoing = false
        source.botKeyboardRevision = 1
        let ref = MessageReferenceStorageItem()
        ref.owner = owner
        ref.jid = peer
        ref.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: "Display", action: .send("Payload"), documentIndex: 0)
        try ref.setBotKeyboard(BotKeyboard(kind: .reply, begin: 0, end: 5, language: nil,
                                           oneTime: oneTime, placeholder: nil,
                                           rows: [[button]], hasRejectedButtons: false))
        BotKeyboardReferenceAdmission.markValidated(ref)
        source.references.append(ref)
        try realm.write { realm.add(source) }
    }

    func testOneTimeKeyboardAdmissionIsAtomicAndKeepsDraft() throws {
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = peer
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.draftMessage = "Keep draft"
        try realm.write { realm.add(chat) }
        try makeReplySource(owner: owner, peer: peer, primary: "source")
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        let first = manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1,
                                                  keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
        let second = manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1,
                                                   keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first, second)
        XCTAssertEqual(realm.objects(BotKeyboardReplyReceipt.self).count, 1)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND outgoing == true AND body == %@", owner, peer, "Payload").count, 1)
        XCTAssertEqual(chat.draftMessage, "Keep draft")
        XCTAssertEqual(realm.objects(BotKeyboardReplyReceipt.self).first?.messageID, first)
    }

    func testOneTimeKeyboardRejectsStaleOrRevokedAction() throws {
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        try makeReplySource(owner: owner, peer: peer, primary: "source")
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        XCTAssertTrue(manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 2,
                                                    keyboardIndex: 0, buttonIndex: 0, isCurrent: { true }).isEmpty)
        var checks = 0
        XCTAssertTrue(manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1,
            keyboardIndex: 0, buttonIndex: 0, isCurrent: { checks += 1; return checks == 1 }).isEmpty)
        let realm = try WRealm.safe()
        XCTAssertEqual(realm.objects(BotKeyboardReplyReceipt.self).count, 0)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("outgoing == true").count, 0)
    }

    func testOneTimeReplyReceiptSurvivesRealmReopen() throws {
        let saved = Realm.Configuration.defaultConfiguration
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BotReply-\(UUID().uuidString).realm")
        var configuration = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        configuration.fileURL = url
        Realm.Configuration.defaultConfiguration = configuration
        defer {
            Realm.Configuration.defaultConfiguration = saved
            try? Realm.deleteFiles(for: configuration)
        }
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        let original: String = try autoreleasepool {
            try makeReplySource(owner: owner, peer: peer, primary: "source")
            let manager = MessageManager(withOwner: owner, activeStream: false)
            defer { manager.updateSendingMessagesTimer?.invalidate() }
            return manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
        }
        XCTAssertFalse(original.isEmpty)
        try autoreleasepool {
            let manager = MessageManager(withOwner: owner, activeStream: false)
            defer { manager.updateSendingMessagesTimer?.invalidate() }
            let repeated = manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
            XCTAssertEqual(repeated, original)
            let realm = try WRealm.safe()
            XCTAssertEqual(realm.objects(BotKeyboardReplyReceipt.self).count, 1)
            XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("outgoing == true").count, 1)
        }
    }

    func testOneTimeReplyDoesNotCrossAccounts() throws {
        let peer = "bot@example.test"
        try makeReplySource(owner: "a@example.test", peer: peer, primary: "source-a")
        try makeReplySource(owner: "b@example.test", peer: peer, primary: "source-b")
        let a = MessageManager(withOwner: "a@example.test", activeStream: false)
        let b = MessageManager(withOwner: "b@example.test", activeStream: false)
        defer { a.updateSendingMessagesTimer?.invalidate(); b.updateSendingMessagesTimer?.invalidate() }
        XCTAssertTrue(a.sendBotKeyboardReply(to: peer, sourcePrimary: "source-b", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true }).isEmpty)
        XCTAssertFalse(a.sendBotKeyboardReply(to: peer, sourcePrimary: "source-a", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true }).isEmpty)
        XCTAssertFalse(b.sendBotKeyboardReply(to: peer, sourcePrimary: "source-b", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true }).isEmpty)
        XCTAssertEqual(try WRealm.safe().objects(BotKeyboardReplyReceipt.self).count, 2)
    }

    func testOneTimeAdmissionPersistsQueueAndStanzaInSameRealmTransaction() throws {
        let saved = Realm.Configuration.defaultConfiguration
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BotReplyCrash-\(UUID().uuidString).realm")
        var configuration = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        configuration.fileURL = url
        Realm.Configuration.defaultConfiguration = configuration
        defer {
            Realm.Configuration.defaultConfiguration = saved
            try? Realm.deleteFiles(for: configuration)
        }
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        let admitted: String = try autoreleasepool {
            try makeReplySource(owner: owner, peer: peer, primary: "source")
            let manager = MessageManager(withOwner: owner, activeStream: false)
            defer { manager.updateSendingMessagesTimer?.invalidate() }
            return manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1,
                keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
        }
        XCTAssertFalse(admitted.isEmpty)
        try autoreleasepool {
            let realm = try WRealm.safe()
            let primary = MessageStorageItem.genPrimary(messageId: admitted, owner: owner)
            let queue = try XCTUnwrap(realm.objects(OutgoingMessageQueueItem.self)
                .filter("owner == %@ AND messagePrimary == %@", owner, primary).first)
            let stored = try XCTUnwrap(realm.object(ofType: MessageStanzaStorageItem.self,
                                                    forPrimaryKey: primary + "_stanza"))
            let document = try DDXMLDocument(xmlString: queue.stanzaXML, options: 0)
            let stanza = try XCTUnwrap(document.rootElement())
            XCTAssertEqual(queue.originId, admitted)
            XCTAssertEqual(stanza.attributeStringValue(forName: "to"), peer)
            XCTAssertEqual(stanza.attributeStringValue(forName: "from"), owner)
            XCTAssertEqual(stanza.attributeStringValue(forName: "id"), admitted)
            XCTAssertEqual(stanza.element(forName: "body")?.stringValue, "Payload")
            XCTAssertEqual(stanza.element(forName: "origin-id", xmlns: "urn:xmpp:sid:0")?.attributeStringValue(forName: "id"), admitted)
            XCTAssertEqual(stored.stanza, queue.stanzaXML)
            AccountSendCoordinator.restoreRecoverableRegularMessages(owner: owner)
            XCTAssertEqual(realm.objects(OutgoingMessageQueueItem.self).filter("owner == %@", owner).count, 1)
            XCTAssertEqual(realm.objects(BotKeyboardReplyReceipt.self).first?.messageID, admitted)
        }
    }

    func testMultipleOrMixedKeyboardsCannotAdmitReply() throws {
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        try makeReplySource(owner: owner, peer: peer, primary: "source")
        let realm = try WRealm.safe()
        let source = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "source"))
        let extra = MessageReferenceStorageItem()
        extra.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: "Other", action: .send("Other"), documentIndex: 0)
        try extra.setBotKeyboard(BotKeyboard(kind: .reply, begin: 0, end: 5, language: nil,
            oneTime: true, placeholder: nil, rows: [[button]], hasRejectedButtons: false))
        try realm.write { source.references.append(extra) }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        XCTAssertTrue(manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1,
            keyboardIndex: 0, buttonIndex: 0, isCurrent: { true }).isEmpty)
        try realm.write {
            try extra.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 5, language: nil,
                oneTime: false, placeholder: nil, rows: [[button]], hasRejectedButtons: false))
        }
        XCTAssertTrue(manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1,
            keyboardIndex: 0, buttonIndex: 0, isCurrent: { true }).isEmpty)
        XCTAssertTrue(realm.objects(BotKeyboardReplyReceipt.self).isEmpty)
    }

    func testRepeatableKeyboardAcceptsEachUserAction() throws {
        let owner = "owner@example.test"
        let peer = "bot@example.test"
        try makeReplySource(owner: owner, peer: peer, primary: "source", oneTime: false)
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        let first = manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
        let second = manager.sendBotKeyboardReply(to: peer, sourcePrimary: "source", revision: 1, keyboardIndex: 0, buttonIndex: 0, isCurrent: { true })
        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(second.isEmpty)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try WRealm.safe().objects(BotKeyboardReplyReceipt.self).count, 0)
    }

    func testBotStartPreservesPersistedDraftAndReturnsStoredMessageID() throws {
        let owner = "owner@example.test"
        let jid = "bot@example.test"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.draftMessage = "Unsent draft"
        try realm.write { realm.add(chat) }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }

        let messageID = manager.sendSimpleMessage(
            "/start", to: jid, forwarded: [], conversationType: .regular,
            preserveDraft: true
        )

        let stored = try XCTUnwrap(realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: MessageStorageItem.genPrimary(messageId: messageID, owner: owner)
        ))
        XCTAssertEqual(stored.body, "/start")
        XCTAssertEqual(stored.opponent, jid)
        XCTAssertEqual(chat.draftMessage, "Unsent draft")
    }

    func testBotStartReceiptPreventsDuplicateAdmission() throws {
        let owner = "owner@example.test"
        let jid = "bot@example.test"
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }

        let first = manager.sendBotStart(to: jid, isCurrent: { true })
        let realm = try WRealm.safe()
        realm.refresh()
        let second = manager.sendBotStart(to: jid, isCurrent: { true })

        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(second, first)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND body == %@", owner, jid, "/start").count, 1)
        let receipt = try XCTUnwrap(realm.object(ofType: BotStartReceipt.self, forPrimaryKey: [jid, owner].prp()))
        XCTAssertEqual(receipt.messageID, first)
    }

    func testBotStartReceiptAndMessageSurviveFileReopen() throws {
        let oldConfiguration = Realm.Configuration.defaultConfiguration
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BotStart-\(UUID().uuidString).realm")
        var configuration = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        configuration.fileURL = url
        Realm.Configuration.defaultConfiguration = configuration
        defer {
            Realm.Configuration.defaultConfiguration = oldConfiguration
            try? Realm.deleteFiles(for: configuration)
        }

        let owner = "owner@example.test"
        let jid = "bot@example.test"
        let first: String = autoreleasepool {
            let manager = MessageManager(withOwner: owner, activeStream: false)
            defer { manager.updateSendingMessagesTimer?.invalidate() }
            let id = manager.sendBotStart(to: jid, isCurrent: { true })
            XCTAssertFalse(id.isEmpty)
            return id
        }

        try autoreleasepool {
            let realm = try WRealm.safe()
            let receipt = try XCTUnwrap(realm.object(ofType: BotStartReceipt.self, forPrimaryKey: [jid, owner].prp()))
            XCTAssertEqual(receipt.messageID, first)
            XCTAssertNotNil(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: MessageStorageItem.genPrimary(messageId: first, owner: owner)))
            let manager = MessageManager(withOwner: owner, activeStream: false)
            defer { manager.updateSendingMessagesTimer?.invalidate() }
            XCTAssertEqual(manager.sendBotStart(to: jid, isCurrent: { true }), first)
            XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND body == %@", owner, jid, "/start").count, 1)
        }
    }

    func testBotStartRejectedAfterAccountInvalidation() throws {
        let manager = MessageManager(withOwner: "owner@example.test", activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        XCTAssertTrue(manager.sendBotStart(to: "bot@example.test", isCurrent: { false }).isEmpty)
        let realm = try WRealm.safe()
        XCTAssertTrue(realm.objects(BotStartReceipt.self).isEmpty)
        XCTAssertTrue(realm.objects(MessageStorageItem.self).isEmpty)
    }

    func testBotStartReceiptIsScopedToAccount() throws {
        let first = MessageManager(withOwner: "first@example.test", activeStream: false)
        let second = MessageManager(withOwner: "second@example.test", activeStream: false)
        defer {
            first.updateSendingMessagesTimer?.invalidate()
            second.updateSendingMessagesTimer?.invalidate()
        }
        XCTAssertFalse(first.sendBotStart(to: "bot@example.test", isCurrent: { true }).isEmpty)
        XCTAssertFalse(second.sendBotStart(to: "bot@example.test", isCurrent: { true }).isEmpty)
        let realm = try WRealm.safe()
        XCTAssertEqual(realm.objects(BotStartReceipt.self).count, 2)
    }

    func testPendingSubscriptionIsRecordedOnceAndCanBecomeAnAdmittedStart() throws {
        let manager = MessageManager(withOwner: "owner@example.test", activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        let jid = "bot@example.test"
        XCTAssertTrue(manager.recordBotSubscriptionRequest(to: jid, session: "session-1", isCurrent: { true }))
        XCTAssertFalse(manager.recordBotSubscriptionRequest(to: jid, session: "session-1", isCurrent: { true }))
        XCTAssertTrue(manager.recordBotSubscriptionRequest(to: jid, allowRetry: true, session: "session-2", isCurrent: { true }))
        let messageID = manager.sendBotStart(to: jid, isCurrent: { true })
        XCTAssertEqual(manager.sendBotStart(to: jid, isCurrent: { true }), messageID)
        let realm = try WRealm.safe()
        let receipt = try XCTUnwrap(realm.object(ofType: BotStartReceipt.self, forPrimaryKey: [jid, "owner@example.test"].prp()))
        XCTAssertTrue(receipt.subscriptionRequested)
        XCTAssertEqual(receipt.subscriptionSession, "session-2")
        XCTAssertEqual(receipt.messageID, messageID)
        XCTAssertFalse(messageID.isEmpty)
    }

    func testStartFlowPersistsOneMessageThroughSubscriptionAndRetry() throws {
        let manager = MessageManager(withOwner: "owner@example.test", activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        let jid = "bot@example.test"
        var subscriptions = 0
        let result = BotStartExecution.run(
            decision: .requestSubscription,
            isCurrent: { true },
            recordSubscription: { manager.recordBotSubscriptionRequest(to: jid, isCurrent: { true }) },
            subscribe: { subscriptions += 1 },
            admit: { manager.sendBotStart(to: jid, isCurrent: { true }) }
        )
        guard case .admitted(let first) = result else { return XCTFail("START was not admitted") }
        let again = BotStartExecution.run(
            decision: .sendStart,
            isCurrent: { true },
            recordSubscription: { XCTFail("Must not request subscription again"); return false },
            subscribe: { XCTFail("Must not subscribe again") },
            admit: { manager.sendBotStart(to: jid, isCurrent: { true }) }
        )
        XCTAssertEqual(again, .admitted(first))
        XCTAssertEqual(subscriptions, 1)
        let realm = try WRealm.safe()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND body == %@", "owner@example.test", jid, "/start").count, 1)
    }

    func testStartFlowDoesNotSendAfterConnectionChanges() throws {
        let manager = MessageManager(withOwner: "owner@example.test", activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        let jid = "bot@example.test"
        var current = true
        let result = BotStartExecution.run(
            decision: .requestSubscription,
            isCurrent: { current },
            recordSubscription: { manager.recordBotSubscriptionRequest(to: jid, isCurrent: { true }) },
            subscribe: { current = false },
            admit: { manager.sendBotStart(to: jid, isCurrent: { true }) }
        )
        XCTAssertEqual(result, .unavailable)
        let realm = try WRealm.safe()
        XCTAssertTrue(realm.objects(MessageStorageItem.self).isEmpty)
        XCTAssertTrue(try XCTUnwrap(realm.object(ofType: BotStartReceipt.self, forPrimaryKey: [jid, "owner@example.test"].prp())).subscriptionRequested)
    }

    func testOrdinaryTextSendStillClearsPersistedDraft() throws {
        let owner = "owner@example.test"
        let jid = "bot@example.test"
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .regular
        chat.setPrimary(withOwner: owner)
        chat.draftMessage = "Sent draft"
        try realm.write { realm.add(chat) }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }

        let messageID = manager.sendSimpleMessage(
            "Sent draft", to: jid, forwarded: [], conversationType: .regular
        )

        XCTAssertFalse(messageID.isEmpty)
        XCTAssertNil(chat.draftMessage)
    }

    func testRegularTextSendWithFullJIDStoresAndQueuesBareDestination() throws {
        let owner = "owner@example.test"
        let fullContactJID = "contact@example.test/iPhone"
        let bareContactJID = "contact@example.test"
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer {
            manager.updateSendingMessagesTimer?.invalidate()
            manager.updateSendingMessagesTimer = nil
        }

        let originId = manager.sendSimpleMessage(
            "Hello",
            to: fullContactJID,
            forwarded: [],
            conversationType: .regular
        )

        let realm = try WRealm.safe()
        let message = try XCTUnwrap(realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: MessageStorageItem.genPrimary(messageId: originId, owner: owner)
        ))
        XCTAssertEqual(message.opponent, bareContactJID)
        XCTAssertEqual(message.state, .sending)
        XCTAssertEqual(message.body, "Hello")

        let queueItem = try XCTUnwrap(
            realm.objects(OutgoingMessageQueueItem.self)
                .filter("owner == %@ AND originId == %@", owner, originId)
                .first
        )
        XCTAssertEqual(queueItem.conversationJid, bareContactJID)

        let storedStanza = try XCTUnwrap(realm.object(
            ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: "\(message.primary)_stanza"
        ))
        let stanza = try makeMessage(from: storedStanza.stanza)
        XCTAssertEqual(stanza.to?.bare, bareContactJID)
        XCTAssertNil(stanza.to?.resource)
    }

    func testRegularTextSendWithBareJIDKeepsBareDestination() throws {
        let owner = "owner@example.test"
        let bareContactJID = "contact@example.test"
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer {
            manager.updateSendingMessagesTimer?.invalidate()
            manager.updateSendingMessagesTimer = nil
        }

        let originId = manager.sendSimpleMessage(
            "Hello",
            to: bareContactJID,
            forwarded: [],
            conversationType: .regular
        )

        let realm = try WRealm.safe()
        let message = try XCTUnwrap(realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: MessageStorageItem.genPrimary(messageId: originId, owner: owner)
        ))
        XCTAssertEqual(message.opponent, bareContactJID)

        let storedStanza = try XCTUnwrap(realm.object(
            ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: "\(message.primary)_stanza"
        ))
        let stanza = try makeMessage(from: storedStanza.stanza)
        XCTAssertEqual(stanza.to?.bare, bareContactJID)
        XCTAssertNil(stanza.to?.resource)
    }

    func testSuccessfulLocalSavePublishesTypedOutgoingAdmissionBeforeSendProcessing() throws {
        let owner = "owner@example.test"
        let bareContactJID = "contact@example.test"
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer {
            manager.updateSendingMessagesTimer?.invalidate()
            manager.updateSendingMessagesTimer = nil
        }
        var received: ChatTimelineLocalOutgoingAdmission?
        var wasDurableAtPublication = false
        manager.localOutgoingAdmissionPublisher = { admission in
            received = admission
            let realm = try? WRealm.safe()
            let stored = realm?.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: admission.primaryID
            )
            wasDurableAtPublication = stored?.outgoing == true &&
                stored?.owner == admission.conversation.owner &&
                stored?.opponent == admission.conversation.jid
        }

        let originID = manager.sendSimpleMessage(
            "Immediate",
            to: bareContactJID,
            forwarded: [],
            conversationType: .regular
        )

        XCTAssertEqual(
            received,
            ChatTimelineLocalOutgoingAdmission(
                conversation: ArchiveConversationKey(
                    owner: owner,
                    jid: bareContactJID,
                    conversationType: .regular
                ),
                primaryID: MessageStorageItem.genPrimary(
                    messageId: originID,
                    owner: owner
                )
            )
        )
        XCTAssertTrue(wasDurableAtPublication)
    }

    func testMediaPreparationPublishesTypedOutgoingAdmissionAfterDurableSave() throws {
        let owner = "owner@example.test"
        let jid = "media@example.test"
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer {
            manager.updateSendingMessagesTimer?.invalidate()
            manager.updateSendingMessagesTimer = nil
        }
        var received: [ChatTimelineLocalOutgoingAdmission] = []
        manager.localOutgoingAdmissionPublisher = { received.append($0) }
        let reference = MessageReferenceStorageItem()
        reference.kind = .media
        reference.mimeType = "image/jpeg"
        reference.metadata = [
            "filename": "photo.jpg",
            "media-type": "image/jpeg"
        ]

        let primary = try XCTUnwrap(manager.willSendMediaMessage(
            [reference],
            to: jid,
            forwarded: [],
            conversationType: .regular
        ))

        XCTAssertEqual(received.map(\.primaryID), [primary])
        XCTAssertEqual(received.first?.conversation.jid, jid)
        let stored = try WRealm.safe().object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: primary
        )
        XCTAssertEqual(stored?.state, .uploading)
        XCTAssertTrue(stored?.outgoing == true)
    }

    func testRegularReplayCanonicalizesLegacyFullJIDQueueDestination() throws {
        let recorder = MessageBareJIDSendRecorder()
        let coordinator = AccountSendCoordinator(
            environment: AccountSendCoordinator.Environment(
                owner: "owner@example.test",
                isSendReady: { true },
                decorateMessage: { message, _, _ in message },
                sendMessage: { message in
                    recorder.sentMessages.append(message.copy() as! XMPPMessage)
                },
                log: { _, _ in }
            )
        )

        try coordinator.enqueueRegularMessage(AccountQueuedMessageSendRequest(
            owner: "owner@example.test",
            conversationJid: "contact@example.test/iPhone",
            conversationType: .regular,
            messagePrimary: MessageStorageItem.genPrimary(messageId: "message-1", owner: "owner@example.test"),
            originId: "message-1",
            stanzaXML: """
            <message type='chat' to='contact@example.test/iPhone' id='message-1' from='owner@example.test'>
              <body>Hello</body>
              <origin-id xmlns='urn:xmpp:sid:0' id='message-1'/>
            </message>
            """,
            createdAt: Date(timeIntervalSince1970: 1),
            replayRequired: true
        ))

        let message = try XCTUnwrap(recorder.sentMessages.first)
        XCTAssertEqual(message.to?.bare, "contact@example.test")
        XCTAssertNil(message.to?.resource)
    }

    private func makeMessage(from xml: String) throws -> XMPPMessage {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        let root = try XCTUnwrap(document.rootElement())
        return XMPPMessage(from: root)
    }
}

private final class MessageBareJIDSendRecorder {
    var sentMessages: [XMPPMessage] = []
}
