import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class MentionNotificationSourceTests: XCTestCase {
    private let owner = "\(UUID().uuidString.lowercased())@example.test"
    private let group = "team@groups.example.test"
    private let service = "notifications.example.test"
    private var saved: Realm.Configuration!
    private var realm: Realm!
    private var manager: XMPPNotificationsManager!

    override func setUpWithError() throws {
        saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        realm = try WRealm.safe()
        let node = XMPPNotificationsManagerStorageItem()
        node.owner = owner
        node.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: owner)
        node.node = service
        try realm.write { realm.add(node) }
        manager = XMPPNotificationsManager(withOwner: owner)
        manager.node = service
    }

    override func tearDownWithError() throws {
        manager.invalidatePendingNotificationPersistence()
        manager = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = saved
    }

    private func receive(_ content: String?, from: String? = nil, to: String? = nil) throws -> NotificationStorageItem {
        let copy = content.map {
            """
            <forwarded xmlns='urn:xmpp:forward:0'>
              <message xmlns='jabber:client' from='\(from ?? group)' to='\(to ?? owner)' type='chat' id='inner'>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(group)' id='target'/>
                \($0)
              </message>
            </forwarded>
            """
        } ?? ""
        let doc = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' type='chat' from='\(service)' to='\(owner)' id='wrapper'>
          <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='outer'/>
          <notification xmlns='urn:xabber:xen:0' category='mention'>
            <mention xmlns='https://xabber.com/protocol/markup'>xmpp:\(group)?id=target</mention>
            \(copy)
          </notification>
          <addresses xmlns='http://jabber.org/protocol/address'><address type='ofrom' jid='\(group)'/></addresses>
          <time xmlns='https://xabber.com/protocol/delivery' by='\(owner)' stamp='2026-03-24T11:00:00Z'/>
        </message>
        """, options: 0)
        XCTAssertTrue(manager.read(withMessage: XMPPMessage(from: try XCTUnwrap(doc.rootElement()))))
        let done = expectation(description: "notification persisted")
        manager.flushPendingNotificationPersistenceForTests { saved in
            XCTAssertTrue(saved)
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        realm.refresh()
        return try XCTUnwrap(realm.objects(NotificationStorageItem.self).first)
    }

    private func details(_ row: NotificationStorageItem, limit: Int = 8192) throws -> MentionCardDetails? {
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let ready = expectation(description: "first presentation")
        var value: MentionCardDetails?
        let token = MentionCardDetails.observe(source, expandedLimit: limit) { incoming, changed in
            guard !changed else { return }
            value = incoming
            ready.fulfill()
        }
        defer { token?.invalidate() }
        wait(for: [ready], timeout: 2)
        return value
    }

    func testXENReachesLastPageWithoutWritingFullTextOrMarkingRead() throws {
        let text = String(repeating: "я", count: 9100) + "👨‍👩‍👧‍👧 конец"
        let row = try receive("<body>\(text)</body>")
        XCTAssertLessThanOrEqual(try XCTUnwrap(row.text).utf8.count, 4096)
        XCTAssertFalse((row.metadata_ ?? "").contains("конец"))
        let page = try XCTUnwrap(details(row))
        XCTAssertTrue(page.expandedBody?.hasMore == true)
        XCTAssertEqual(try details(row, limit: 16384)?.expandedBody?.text, text)
        XCTAssertFalse(row.isRead)
        XCTAssertTrue(realm.objects(MessageStorageItem.self).isEmpty)
    }

    func testPhotoAndForwardAreAvailableWithoutHistoryButNeverWrittenToRealm() throws {
        let row = try receive("""
        <body>fallback https://private.test/photo comment</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='8'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <message xmlns='jabber:client' from='friend@example.test' to='\(owner)' type='chat' id='nested'>
              <body>Nested text</body>
              <x xmlns='https://xabber.com/protocol/groups'><user id='member'><nickname>Alice</nickname></user></x>
            </message>
          </forwarded>
        </reference>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='9' end='35'>
          <file-sharing xmlns='https://xabber.com/protocol/files'>
            <file><media-type>image/jpeg</media-type></file>
            <sources><uri>https://private.test/photo</uri></sources>
          </file-sharing>
        </reference>
        """)
        let card = try XCTUnwrap(details(row))
        XCTAssertEqual(card.media.first?.url.lastPathComponent, "photo")
        XCTAssertEqual(card.forwards.first?.body, "Nested text")
        XCTAssertEqual(card.forwards.first?.author, "Alice")
        XCTAssertFalse((row.metadata_ ?? "").contains("private.test"))
        XCTAssertFalse((row.metadata_ ?? "").contains("Nested text"))
        XCTAssertTrue(realm.objects(MessageStorageItem.self).isEmpty)
        XCTAssertTrue(realm.objects(MessageMediaAttachmentStorageItem.self).isEmpty)
    }

    func testPointerWithoutCopyDoesNotFabricateDetails() throws {
        XCTAssertNil(try details(receive(nil)))
    }
}

extension MentionNotificationSourceTests {
    func testOriginalBecomesSoleAuthorityAndRemovalNeverRestoresCopy() throws {
        let row = try receive("<body>Before edit</body>")
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let first = try XCTUnwrap(details(row))
        let original = MessageStorageItem()
        original.primary = "original"
        original.owner = owner
        original.opponent = group
        original.archivedId = "target"
        original.conversationType = .group
        original.body = "After edit"
        try realm.write {
            realm.add(original)
            _ = MentionNotificationSync.reconcile(notification: row, in: realm)
        }
        XCTAssertFalse(first.valid(for: source))
        XCTAssertEqual(try details(row)?.expandedBody?.text, "After edit")
        try realm.write {
            original.isDeleted = true
            _ = MentionNotificationSync.reconcile(notification: row, in: realm)
        }
        XCTAssertNil(try details(row))
        try realm.write { realm.delete(original) }
        _ = try receive("<body>Before edit</body>")
        XCTAssertNil(try details(row))
        XCTAssertNil(row.text)
    }

    func testMissingHistoryDoesNotRequireContactAddressesForMemberColors() throws {
        let row = try receive("""
        <body>@One @Two @all</body>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='4'>
         <mention xmlns='https://xabber.com/protocol/markup'>xmpp:\(group)?members;id=one</mention>
        </reference>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='5' end='9'>
         <mention xmlns='https://xabber.com/protocol/markup'>xmpp:\(group)?members;id=two</mention>
        </reference>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='10' end='14'>
         <mention xmlns='https://xabber.com/protocol/markup'>xmpp:\(group)?members</mention>
        </reference>
        """)
        let colors = try XCTUnwrap(details(row)).tints
        XCTAssertEqual(colors.count, 2)
        XCTAssertNotEqual(colors[0]?.key, colors[5]?.key)
        XCTAssertNil(colors[10])
        XCTAssertFalse(row.metadata_?.contains("members;id") ?? true)
    }

    func testHiddenSpoilerIsNotRevealedByExpandingCopy() throws {
        let row = try receive("""
        <body>hidden visible</body>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='6'>
          <spoiler xmlns='https://xabber.com/protocol/markup'/>
        </reference>
        """)
        let text = try XCTUnwrap(details(row)?.expandedBody?.text)
        XCTAssertFalse(text.contains("hidden"))
    }

    func testLosingServiceDoesNotExposeExpiredCopy() throws {
        let row = try receive("<body>private</body>")
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let card = try XCTUnwrap(details(row))
        let node = try XCTUnwrap(realm.objects(XMPPNotificationsManagerStorageItem.self).first)
        try realm.write { node.node = "other.example.test" }
        XCTAssertFalse(card.valid(for: source))
        XCTAssertNil(try details(row))
    }
}

extension MentionNotificationSourceTests {
    private func enableAccount() throws {
        let account = AccountStorageItem()
        account.jid = owner
        account.enabled = true
        try realm.write { realm.add(account) }
    }

    func testEvictionRevertsToCompactPreviewWithoutLeakingExpandedCopyToPasteboard() throws {
        try enableAccount()
        let row = try receive("<body>\(String(repeating: "a", count: 6200))end</body>")
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let card = try XCTUnwrap(details(row))
        XCTAssertFalse(NotificationCopySnapshot.resolve([source.key], in: realm).isEmpty)
        XCTAssertTrue(NotificationCopySnapshot.resolve([source.key], in: realm, expandedPrimaries: [row.primary]).isEmpty)
        MentionNotificationCopies.shared.removeAll(owner: owner)
        XCTAssertFalse(card.valid(for: source))
        XCTAssertNil(try details(row))
        XCTAssertTrue(MentionNotificationPreview.stored(in: row)?.isTruncated == true)
        XCTAssertTrue(source.canLoadOriginal(in: realm))
    }

    @MainActor
    func testExplicitLookupOnlyUsesGroupStanzaAndIgnoresOfflineAndStaleResults() async throws {
        try enableAccount()
        let row = try receive(nil)
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let failed = await source.loadOriginal { reference, key in
            XCTAssertEqual(reference, "target")
            XCTAssertEqual(key.owner, self.owner)
            XCTAssertEqual(key.jid, self.group)
            XCTAssertEqual(key.conversationType, .group)
            throw ArchiveTransportError.disconnected
        }
        XCTAssertFalse(failed)
        XCTAssertFalse(row.isRead)
        XCTAssertTrue(source.canLoadOriginal(in: realm))
        try realm.write { row.mentionLinkStatus = .invalidated }
        let stale = await source.loadOriginal { _, _ in XCTFail("No lookup for an invalid receipt") }
        XCTAssertFalse(stale)
        XCTAssertTrue(realm.objects(MessageStorageItem.self).isEmpty)
    }

    func testRejectsForeignEncryptedAndExpiredDetails() throws {
        let row = try receive("<body>never show</body>", to: "other@example.test")
        XCTAssertNil(MentionCardSource(row, in: realm))
        let encrypted = try receive("<body>secret</body><encrypted xmlns='urn:xmpp:omemo:2'/>")
        XCTAssertNil(try details(encrypted))
        let timed = try receive("""
            <body>expired</body><ephemeral xmlns='urn:xmpp:ephemeral:0' timer='1'/>
            <time xmlns='https://xabber.com/protocol/delivery' by='\(group)' stamp='2001-01-01T10:00:00Z'/>
            """)
        XCTAssertNil(try details(timed))
        XCTAssertNil(timed.text)
    }
}

extension MentionNotificationSourceTests {
    @MainActor
    func testPointerShowsExplicitButtonAndClearsItOnReuseWithoutReading() throws {
        try enableAccount()
        let row = try receive(nil)
        let card = try XCTUnwrap(MentionNotificationCard.resolve([row], in: realm, rosterMap: [:])[row.primary])
        let cell = NotificationsListViewController.NotificationItemCell(style: .default, reuseIdentifier: nil)
        cell.configure(jid: row.jid, owner: row.owner, avatarUrl: nil, icon: "at",
            title: card.formattedTitle(), message: card.formattedBody(), date: row.date,
            isRead: false, mentionCard: card)
        let ready = expectation(description: "Load button visible")
        cell.observeMentionDetails { _ in
            if !cell.loadOriginalButton.isHidden { ready.fulfill() }
        }
        wait(for: [ready], timeout: 2)
        XCTAssertEqual(cell.loadOriginalButton.accessibilityIdentifier, "notifications.mention.loadOriginal")
        cell.loadOriginalButton.sendActions(for: .touchUpInside)
        XCTAssertFalse(cell.loadOriginalButton.isEnabled)
        cell.prepareForReuse()
        XCTAssertTrue(cell.loadOriginalButton.isHidden)
        XCTAssertFalse(row.isRead)
    }
}

extension MentionNotificationSourceTests {
    func testVideoOffersOnlyThePosterWithoutPersistingSourceURL() throws {
        let row = try receive("""
        <body>https://private.test/movie</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='26'>
          <file-sharing xmlns='https://xabber.com/protocol/files'>
            <file><media-type>video/mp4</media-type>
              <thumbnail xmlns='urn:xmpp:thumbs:1' uri='https://private.test/poster' media-type='image/jpeg'/>
            </file>
            <sources><uri>https://private.test/movie</uri></sources>
          </file-sharing>
        </reference>
        """)
        let card = try XCTUnwrap(details(row))
        XCTAssertEqual(card.media.map(\.video), [true])
        XCTAssertEqual(card.media.first?.url.lastPathComponent, "poster")
        XCTAssertFalse((row.metadata_ ?? "").contains("private.test"))
        XCTAssertTrue(realm.objects(MessageMediaAttachmentStorageItem.self).isEmpty)
    }

    func testStagedAndPublishedCopiesShareBudgetAndOnlyMatchOneOwner() throws {
        let row = try receive("<body>owner one</body>")
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let (_, copy) = try XCTUnwrap(MentionNotificationCopies.shared.value(for: source, in: realm))
        let cache = MentionNotificationCopies(budget: copy.cost)
        let first = try XCTUnwrap(cache.stage(copy))
        XCTAssertNil(cache.value(for: source, in: realm))
        cache.publish(first, row: row, in: realm)
        XCTAssertEqual(cache.value(for: source, in: realm)?.0, first)
        let second = try XCTUnwrap(cache.stage(copy))
        XCTAssertNil(cache.value(for: source, in: realm))
        let other = NotificationStorageItem(value: row)
        other.owner = "other@example.test"
        other.primary = NotificationStorageItem.genPrimary(owner: other.owner, jid: other.jid, uniqueId: row.uniqueId)
        let node = XMPPNotificationsManagerStorageItem()
        node.owner = other.owner
        node.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: other.owner)
        node.node = service
        try realm.write { realm.add(node); realm.add(other) }
        cache.publish(second, row: other, in: realm)
        let otherSource = try XCTUnwrap(MentionCardSource(other, in: realm))
        XCTAssertNil(cache.value(for: otherSource, in: realm))
        XCTAssertNil(try details(other))
        XCTAssertEqual(try details(row)?.expandedBody?.text, "owner one")
    }
}

extension MentionNotificationSourceTests {
    func testAmbiguousGroupAuthorsAreNotAValidSource() throws {
        let row = try receive("""
        <body>untrusted text</body>
        <x xmlns='https://xabber.com/protocol/groups'><user id='a'/></x>
        <x xmlns='https://xabber.com/protocol/groups'><user id='b'/></x>
        """)
        XCTAssertNil(row.text)
        XCTAssertNil(row.metadata?["mentionPreview"])
        XCTAssertNil(MentionCardSource(row, in: realm))
    }

    func testLostMembershipInvalidatesAlreadyVisibleDetailsAndDisablesLookup() throws {
        try enableAccount()
        let row = try receive("<body>hidden after leaving</body>")
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let card = try XCTUnwrap(details(row))
        let membership = GroupSelfMembershipStorageItem()
        membership.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: group)
        membership.groupJID = group
        membership.owner = owner
        membership.stateRaw = GroupSelfMembershipState.none.rawValue
        try realm.write { realm.add(membership) }
        XCTAssertFalse(card.valid(for: source))
        XCTAssertNil(try details(row))
        XCTAssertNil(MentionNotificationCard.resolve([row], in: realm, rosterMap: [:])[row.primary])
        XCTAssertFalse(source.canLoadOriginal(in: realm))
    }

    @MainActor
    func testCellPagesFullXENAndRevertsToCompactPresentationOnEviction() throws {
        try enableAccount()
        let row = try receive("<body>\(String(repeating: "a", count: 9100))tail</body>")
        let card = try XCTUnwrap(MentionNotificationCard.resolve([row], in: realm, rosterMap: [:])[row.primary])
        let cell = NotificationsListViewController.NotificationItemCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 360, height: 320)
        cell.configure(jid: row.jid, owner: row.owner, avatarUrl: nil, icon: "at",
            title: card.formattedTitle(), message: card.formattedBody(), date: row.date,
            isRead: false, mentionCard: card, isExpanded: true)
        cell.layoutIfNeeded()
        defer { cell.prepareForReuse() }
        let first = expectation(description: "First page")
        let tail = expectation(description: "Last page")
        let compact = expectation(description: "Compact fallback")
        cell.observeMentionDetails { [weak cell] _ in
            guard let cell else { return }
            if !cell.moreTextButton.isHidden { first.fulfill() }
            else if cell.messageLabel.text?.hasSuffix("tail") == true { tail.fulfill() }
            else if !cell.loadOriginalButton.isHidden { compact.fulfill() }
        }
        wait(for: [first], timeout: 3)
        XCTAssertTrue(cell.loadOriginalButton.isHidden)
        cell.moreTextButton.sendActions(for: .touchUpInside)
        wait(for: [tail], timeout: 3)
        MentionNotificationCopies.shared.removeAll(owner: owner)
        wait(for: [compact], timeout: 3)
        XCTAssertFalse(cell.messageLabel.text?.contains("tail") ?? true)
        XCTAssertFalse(cell.messageLabel.accessibilityLabel?.contains("tail") ?? false)
        XCTAssertFalse(row.isRead)
    }
}

extension MentionNotificationSourceTests {
    @MainActor
    func testLookupAcceptsReconciledOriginalAndPreservesUnreadState() async throws {
        try enableAccount()
        let row = try receive(nil)
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let loaded = await source.loadOriginal { reference, chat in
            let database = try WRealm.safe()
            let receipt = try XCTUnwrap(source.key.visibleRow(in: database))
            let original = MessageStorageItem()
            original.primary = "loaded"
            original.owner = chat.owner
            original.opponent = chat.jid
            original.archivedId = reference
            original.conversationType = .group
            original.body = "From history"
            original.isRead = false
            try database.write {
                database.add(original)
                _ = MentionNotificationSync.reconcile(notification: receipt, in: database)
            }
        }
        realm.refresh()
        XCTAssertTrue(loaded)
        XCTAssertFalse(row.isRead)
        XCTAssertFalse(try XCTUnwrap(realm.objects(MessageStorageItem.self).first).isRead)
        let updated = try XCTUnwrap(MentionCardSource(row, in: realm))
        let displayed = MentionCardDetails.resolve(updated, in: realm, expandedLimit: 8192)
        XCTAssertEqual(displayed?.expandedBody?.text, "From history")
        XCTAssertFalse(source.canLoadOriginal(in: realm))
    }
}

extension MentionNotificationSourceTests {
    func testLongRichMentionKeepsDetailsFromCopyToHistoryWithoutExportingThem() throws {
        let sources = ["garden@groups.example.test", "sailing@groups.example.test"]
        let titles = ["Garden", "Sailing"]
        try realm.write {
            for (index, jid) in sources.enumerated() {
                let snapshot = GroupSnapshotStorageItem()
                snapshot.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: jid)
                snapshot.owner = owner
                snapshot.groupJID = jid
                snapshot.name = titles[index]
                snapshot.privacyRaw = GroupPrivacy.publicGroup.rawValue
                realm.add(snapshot)
            }
        }
        let markup = "https://xabber.com/protocol/markup"
        var raw = ""
        var refs = ""
        func add(_ fallback: String, _ element: String, decoration: Bool = false) {
            let start = raw.unicodeScalars.count
            raw += fallback
            refs += """
            <reference xmlns='https://xabber.com/protocol/references' type='\(decoration ? "decoration" : "mutable")'
                       begin='\(start)' end='\(raw.unicodeScalars.count)'>\(element)</reference>
            """
        }
        for (index, jid) in sources.enumerated() {
            add("fallback\(index)", """
            <forwarded xmlns='urn:xmpp:forward:0'>
              <delay xmlns='urn:xmpp:delay' stamp='2023-11-14T22:1\(index):20Z'/>
              <message xmlns='jabber:client' from='\(jid)' to='\(owner)' type='chat' id='inner\(index)'>
                <body>Nested \(index) hidden</body>
                <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='9' end='15'>
                  <spoiler xmlns='https://xabber.com/protocol/markup'/>
                </reference>
                <x xmlns='https://xabber.com/protocol/groups'><user id='a'><nickname>Leaf</nickname></user></x>
              </message>
            </forwarded>
            """)
        }
        for mime in ["image/jpeg", "audio/ogg", "application/pdf"] {
            let url = "https://private.test/\(mime)"
            let file = """
            <file-sharing xmlns='https://xabber.com/protocol/files'>
              <file><media-type>\(mime)</media-type><name>Test</name><size>400</size><duration>3</duration></file>
              <sources><uri>\(url)</uri></sources>
            </file-sharing>
            """
            add(url, mime == "audio/ogg"
                ? "<voice-message xmlns='https://xabber.com/protocol/voice-messages'>\(file)</voice-message>"
                : file)
        }
        add("@One", "<link xmlns='\(markup)'>xmpp:\(group)?members;id=one</link>", decoration: true)
        raw += " "
        add("@Two", "<link xmlns='\(markup)'>xmpp:\(group)?members;id=two</link>", decoration: true)
        raw += " https://trail.example/path " + String(repeating: "д", count: 2500)
        refs += """
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='0'>
          <ogp xmlns='https://xabber.com/protocol/ogp' url='https://trail.example/path'>
            <meta property='og:title' content='Sent title'/>
          </ogp>
        </reference>
        """
        let content = "<body>\(raw)</body>" + refs
        let row = try receive(content)
        let first = try XCTUnwrap(details(row))
        XCTAssertNotNil(first.copyID)
        XCTAssertFalse(row.metadata_?.contains("Nested") ?? true)
        XCTAssertFalse(row.metadata_?.contains("private.test") ?? true)
        XCTAssertFalse(row.metadata_?.contains("Sent title") ?? true)
        let message = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='\(group)' to='\(owner)' type='chat' id='inner'>\(content)</message>
        """)
        let original = MessageStorageItem()
        original.owner = owner
        original.primary = "original"
        original.opponent = group
        original.archivedId = "target"
        original.conversationType = .group
        let elements = SCEReceivePolicy.children(of: message, named: "reference", xmlns: "https://xabber.com/protocol/references")
        original.body = raw.excludeFromBody(elements, groupchat: nil)
        original.references.append(objectsIn: parseReferences(message, primary: original.primary, jid: group, owner: owner))
        original.inlineForwards.append(objectsIn: parseInlineMessages(message, parentId: original.primary, jid: group, owner: owner))
        try realm.write {
            realm.add(original)
            _ = MentionNotificationSync.reconcile(notification: row, in: realm)
        }
        let second = try XCTUnwrap(details(row))
        XCTAssertNil(second.copyID)
        for card in [first, second] {
            let text = try XCTUnwrap(card.expandedBody)
            XCTAssertGreaterThan(text.text.utf8.count, 4096)
            XCTAssertEqual(text.runs.filter(\.mention).count, 2)
            XCTAssertEqual(card.attachments.count, 3)
            XCTAssertEqual(card.media.count, 1)
            XCTAssertEqual(card.markup.cards(through: text.text.utf16.count).first?.title, "Sent title")
            XCTAssertEqual(card.forwards.map(\.body), ["Nested 0 ██████", "Nested 1 ██████"])
            XCTAssertEqual(card.forwards.map(\.author), ["Leaf", "Leaf"])
            XCTAssertEqual(card.forwards.compactMap { $0.attribution.sourceTitle }, titles)
            XCTAssertEqual(card.forwards.compactMap { $0.attribution.date }.count, 2)
        }
        XCTAssertEqual(first.expandedBody?.text, second.expandedBody?.text)
        XCTAssertEqual(first.forwards.map { $0.attribution.date }, second.forwards.map { $0.attribution.date })
        XCTAssertFalse(row.isRead)
    }
}
