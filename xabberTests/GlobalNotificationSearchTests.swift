import XMPPFramework
import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class GlobalNotificationSearchTests: XCTestCase {
    let a = "a@example.test"
    let b = "b@example.test"
    let service = "notifications.example.test"
    var saved: Realm.Configuration!
    var realm: Realm!

    override func setUpWithError() throws {
        saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        realm = try WRealm.safe()
        try realm.write {
            for owner in [a, b] {
                let account = AccountStorageItem()
                account.jid = owner
                account.enabled = true
                realm.add(account)
                let node = XMPPNotificationsManagerStorageItem()
                node.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: owner)
                node.owner = owner
                node.node = service
                realm.add(node)
            }
        }
    }

    override func tearDown() {
        realm = nil
        Realm.Configuration.defaultConfiguration = saved
    }

    func add(_ owner: String, _ id: String, _ text: String, show: Bool = true) throws {
        let row = NotificationStorageItem()
        row.primary = owner + id
        row.category = .mention
        row.owner = owner
        row.jid = "room@example.test"
        row.uniqueId = id
        row.stanzaId = id
        row.text = text
        row.shouldShow = show
        row.isRead = false
        try realm.write { realm.add(row) }
    }

    func testVisibleOwnerScopedMatchesAndPagingPastSparseRows() throws {
        try add(a, "shared", "garden")
        try add(b, "shared", "Garden")
        for i in 0..<70 { try add(a, "skip-\(i)", "irrelevant") }
        try add(a, "hidden", "garden", show: false)
        let loader = LastChatsSearchLocalPageLoader(enabledOwners: [a,b])
        func page(_ query: String, _ cursor: LastChatsSearchCursor? = nil) -> LastChatsSearchProviderPage {
            loader.load(.init(generation: 1, provider: .localNotifications, query: query, cursor: cursor, ordinal: 0, limit: 1))
        }
        XCTAssertTrue(page("g").items.isEmpty)
        let first = page("garden")
        let second = page("garden", try XCTUnwrap(first.nextCursor))
        XCTAssertEqual(Set((first.items + second.items).map(\.owner)), [a,b])
        XCTAssertNil(second.nextCursor)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).filter("isRead == false").count, 73)
    }

    func testValidatedArchiveCopyUsesLocalKeyAndCannotRevealRawBody() throws {
        try add(a, "shared", "garden")
        let local = LastChatsSearchLocalPageLoader(enabledOwners: [a]).load(
            .init(generation: 1, provider: .localNotifications, query: "garden", cursor: nil, ordinal: 0, limit: 50))
        var hit = ArchiveSearchMessage(primaryID: "", archiveID: "different-MAM-uid", messageID: "",
            owner: a, conversationJID: service, conversationTypeRaw: "urn:xabber:xen:0",
            body: "secret", date: Date(), outgoing: false, deliveryStateRaw: 0, groupAuthorID: nil,
            groupAuthorNickname: nil, groupAuthorAvatarURL: nil, sourceArchiveJID: a)
        let request = LastChatsSearchPageRequest(generation: 1, provider: .remoteArchive(owner: a),
            query: "garden", cursor: nil, ordinal: 0, limit: 50)
        XCTAssertNil(GlobalNotificationSearch.remote(hit, request: request, in: realm))
        hit.notification = .init(stanzaID: "shared", messageID: "", category: "mention")
        let remote = try XCTUnwrap(GlobalNotificationSearch.remote(hit, request: request, in: realm))
        XCTAssertEqual(remote.stableID, local.items.first?.stableID)
        XCTAssertFalse(remote.notification?.body.contains("secret") ?? true)
        hit.sourceArchiveJID = b
        XCTAssertNil(GlobalNotificationSearch.remote(hit, request: request, in: realm))
    }
}

extension GlobalNotificationSearchTests {
    func testRemoteBeforeLocalAndChangedQueryLeaveOneOwnerScopedRow() throws {
        try add(a, "one", "garden")
        var pipeline = LastChatsSearchPipeline()
        let requests = pipeline.begin(query: "garden", providers: [.remoteArchive(owner: a), .localNotifications])
        let local = LastChatsSearchLocalPageLoader(enabledOwners: [a]).load(requests[1])
        let hit = ArchiveSearchMessage(primaryID: "", archiveID: "cursor", messageID: "",
            owner: a, conversationJID: service, conversationTypeRaw: XMPPNotificationsManager.xmlns,
            body: "untrusted", date: Date(), outgoing: false, deliveryStateRaw: 0, groupAuthorID: nil,
            groupAuthorNickname: nil, groupAuthorAvatarURL: nil, sourceArchiveJID: a,
            notification: .init(stanzaID: "one", messageID: "", category: "mention"))
        let remote = try XCTUnwrap(GlobalNotificationSearch.remote(hit, request: requests[0], in: realm))
        XCTAssertTrue(pipeline.receive(.page(.init(request: requests[0], items: [remote], nextCursor: nil))))
        XCTAssertTrue(pipeline.receive(.page(local)))
        XCTAssertEqual(pipeline.snapshot.items.count, 1)
        let controller = ChatSearchResultsController()
        let row = SearchResultsViewController.Datasource.notificationRow(try XCTUnwrap(remote.notification))
        controller.replaceSnapshot(notifications: [row])
        XCTAssertEqual(controller.sections.map(\.kind), [.notifications])
        XCTAssertEqual(controller.numberOfRows(in: 0), 1)
        XCTAssertEqual(controller.item(at: IndexPath(row: 0, section: 0))?.diffId, remote.stableID)
        controller.toggleNotificationResults()
        XCTAssertTrue(controller.notificationsOnly)
        controller.reset()
        XCTAssertEqual(controller.numberOfSections(), 0)
        _ = pipeline.begin(query: "new", providers: [.localNotifications])
        XCTAssertFalse(pipeline.receive(.page(local)))
        XCTAssertTrue(pipeline.snapshot.items.isEmpty)
    }

    func testDisabledOwnersHiddenRowsAndPrivateAddressesDoNotMatch() throws {
        try add(a, "one", "garden petra@example.test")
        try add(b, "two", "garden")
        try realm.write { realm.object(ofType: AccountStorageItem.self, forPrimaryKey: b)?.enabled = false }
        let loader = LastChatsSearchLocalPageLoader(enabledOwners: [a, b])
        func results(_ query: String) -> [LastChatsSearchItem] {
            loader.load(.init(generation: 5, provider: .localNotifications,
                              query: query, cursor: nil, ordinal: 0, limit: 50)).items
        }
        XCTAssertEqual(results("garden").map(\.owner), [a])
        XCTAssertTrue(results("petra").isEmpty)
        XCTAssertTrue(results("   g  ").isEmpty)
        let row = try XCTUnwrap(realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: a + "one"))
        try realm.write { row.mentionLinkStatus = .invalidated }
        XCTAssertTrue(results("garden").isEmpty)
    }

    func testOnlyVerifiedXENMayUseNeutralRemoteDestination() throws {
        let request = LastChatsSearchPageRequest(generation: 1, provider: .remoteArchive(owner: a),
            query: "garden", cursor: nil, ordinal: 0, limit: 50)
        var hit = ArchiveSearchMessage(primaryID: "", archiveID: "uid", messageID: "", owner: a,
            conversationJID: service, conversationTypeRaw: XMPPNotificationsManager.xmlns, body: "untrusted",
            date: Date(), outgoing: false, deliveryStateRaw: 0, groupAuthorID: nil,
            groupAuthorNickname: nil, groupAuthorAvatarURL: nil, sourceArchiveJID: a,
            notification: .init(stanzaID: "one", messageID: "", category: "mention"))
        let item = try XCTUnwrap(GlobalNotificationSearch.remote(hit, request: request, in: realm))
        XCTAssertNil(item.provenance)
        XCTAssertNil(item.archiveMessage)
        XCTAssertFalse(try XCTUnwrap(item.notification).body.contains("untrusted"))
        hit.notification?.visibleText = "masked ██████"
        XCTAssertNil(GlobalNotificationSearch.remote(hit, request: request, in: realm))
        hit.notification?.visibleText = nil
        try add(a, "one", "garden", show: false)
        XCTAssertNil(GlobalNotificationSearch.remote(hit, request: request, in: realm))
    }
}

extension GlobalNotificationSearchTests {
    func testXENIdentityComesFromTheVerifiedWrapperAndNotFromTheCursor() throws {
        let xml = """
        <message xmlns='jabber:client' from='\(a)' to='\(a)/ios'>
          <result xmlns='urn:xmpp:mam:2' id='cursor' queryid='search'>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <message xmlns='jabber:client' from='\(service)' to='\(a)' type='chat' id='wrapper'>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(a)' id='stanza'/>
                <time xmlns='https://xabber.com/protocol/delivery' by='\(a)' stamp='2026-03-25T13:47:05Z'/>
                <notification xmlns='urn:xabber:xen:0' type='alert' category='info'>
                  <info>Notice</info>
                </notification>
              </message>
            </forwarded>
          </result>
        </message>
        """
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        let envelope = XMPPMessage(from: try XCTUnwrap(document.rootElement()))
        let bare = try XCTUnwrap(getArchivedMessageContainer(envelope))
        let verified = XMPPNotificationsManager.searchIdentity(in: envelope, bare: bare, owner: a, service: service)
        XCTAssertEqual(verified?.stanzaID, "stanza")
        XCTAssertEqual(verified?.messageID, "wrapper")
        XCTAssertNil(XMPPNotificationsManager.searchIdentity(in: envelope, bare: bare, owner: b, service: service))
        XCTAssertNil(XMPPNotificationsManager.searchIdentity(in: envelope, bare: bare, owner: a, service: "other.example.test"))
    }
}
