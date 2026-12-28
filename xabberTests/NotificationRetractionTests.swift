import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class NotificationRetractionTests: XCTestCase {
    private let owner = "reader@example.test"
    private let service = "notifications.example.test"
    private let group = "team@groups.example.test"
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

    private func message(_ xml: String) throws -> XMPPMessage {
        let doc = try DDXMLDocument(xmlString: xml, options: 0)
        return XMPPMessage(from: try XCTUnwrap(doc.rootElement()))
    }

    private func receive(_ id: String = "outer", issuer: String? = nil, source: String = "inner") throws {
        let stanza = try message("""
        <message xmlns='jabber:client' from='\(service)' to='\(owner)' type='chat' id='wrapper-\(id)'>
          <stanza-id xmlns='urn:xmpp:sid:0' by='\(issuer ?? owner)' id='\(id)'/>
          <notification xmlns='urn:xabber:xen:0' category='mention'>
            <mention xmlns='https://xabber.com/protocol/markup'>xmpp:\(group)?id=\(source)</mention>
          </notification>
          <addresses xmlns='http://jabber.org/protocol/address'><address type='ofrom' jid='\(group)'/></addresses>
          <time xmlns='https://xabber.com/protocol/delivery' by='\(owner)' stamp='2026-03-24T11:00:00Z'/>
        </message>
        """)
        XCTAssertTrue(manager.read(withMessage: stanza))
        let done = expectation(description: "saved")
        manager.flushPendingNotificationPersistenceForTests { ok in
            XCTAssertTrue(ok)
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        realm.refresh()
    }

    private func retract(_ id: String = "outer", from: String? = nil, by: String? = nil) throws {
        let event = try message("""
        <message xmlns='jabber:client' type='headline' from='\(from ?? owner)' to='\(owner)/ios'>
          <retract-message xmlns='https://xabber.com/protocol/rewrite' conversation='\(service)' version='v-\(id)'>
            <stanza-id xmlns='urn:xmpp:sid:0' id='\(id)' by='\(by ?? owner)'/>
          </retract-message>
        </message>
        """)
        XCTAssertTrue(MessageDeleteManager(withOwner: owner).read(headline: event))
        realm.refresh()
    }

    func testOwnerEventRemovesOnlyReceiptAndLatePageCannotRestoreIt() throws {
        try receive()
        try receive("second", source: "other")
        let rows = realm.objects(NotificationStorageItem.self)
        XCTAssertEqual(rows.count, 2)
        let original = MessageStorageItem()
        original.primary = "original"
        original.owner = owner
        original.opponent = group
        original.conversationType = .group
        original.archivedId = "inner"
        try realm.write { realm.add(original) }
        try retract(from: "foreign@example.test")
        try retract(by: group)
        XCTAssertEqual(rows.count, 2)
        try retract()
        XCTAssertEqual(rows.map(\.stanzaId).sorted(), ["second"])
        try retract()
        try receive()
        XCTAssertEqual(rows.map(\.stanzaId).sorted(), ["second"])
        XCTAssertFalse(original.isInvalidated)
        XCTAssertFalse(original.isDeleted)
    }

    func testReplayBeforeDeliverySuppressesOnlyProvenOwnerID() throws {
        try retract()
        try receive()
        XCTAssertTrue(realm.objects(NotificationStorageItem.self).isEmpty)
        try receive("new", issuer: group)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).count, 1)
    }
}

extension NotificationRetractionTests {
    func testRequestUsesOnlyServiceAndIssuedIDFromOwnerArchive() throws {
        try receive()
        let row = try XCTUnwrap(realm.objects(NotificationStorageItem.self).first)
        let key = NotificationSelectionKey(row, in: realm)
        let operation = try XCTUnwrap(NotificationRetraction(key, in: realm))
        let xml = operation.payload
        XCTAssertEqual(xml.attributeStringValue(forName: "conversation"), service)
        XCTAssertEqual(xml.attributeStringValue(forName: "symmetric"), "false")
        XCTAssertEqual(RewriteV3.target(in: xml, by: owner)?.id, "outer")
        XCTAssertFalse(xml.xmlString.contains(group))
        XCTAssertFalse(xml.xmlString.contains("wrapper-"))
        try realm.write { row.stanzaId = "changed" }
        XCTAssertNil(NotificationRetraction(key, in: realm))
    }

    func testUntrustedFallbackAndChangedServiceAreNeverEligible() throws {
        try receive("legacy", issuer: group)
        let row = try XCTUnwrap(realm.objects(NotificationStorageItem.self).first)
        XCTAssertNil(NotificationRetraction(NotificationSelectionKey(row, in: realm), in: realm))
        try receive("verified", source: "other")
        let current = try XCTUnwrap(realm.objects(NotificationStorageItem.self).filter("stanzaId == 'verified'").first)
        let storage = try XCTUnwrap(realm.objects(XMPPNotificationsManagerStorageItem.self).first)
        try realm.write { storage.node = "new.example.test" }
        XCTAssertNil(NotificationRetraction(NotificationSelectionKey(current, in: realm), in: realm))
    }

    func testTransportSuccessIsNotEvidenceAndLateCallbacksCannotFinishRetry() throws {
        try receive()
        let row = try XCTUnwrap(realm.objects(NotificationStorageItem.self).first)
        let operation = try XCTUnwrap(NotificationRetraction(NotificationSelectionKey(row, in: realm), in: realm))
        let requests = NotificationRetractionRequests(timeout: 0.05)
        let failed = expectation(description: "both waiters time out")
        failed.expectedFulfillmentCount = 2
        var replies = [(Bool) -> Void]()
        for _ in 0..<2 {
            requests.submit(operation, send: { replies.append($0) }) { ok in
                XCTAssertFalse(ok)
                failed.fulfill()
            }
        }
        XCTAssertEqual(replies.count, 1)
        replies.first?(true)
        wait(for: [failed], timeout: 1)
        XCTAssertFalse(row.isInvalidated)
        let completed = expectation(description: "committed before IQ response")
        requests.submit(operation, send: { replies.append($0) }) { ok in
            XCTAssertTrue(ok)
            completed.fulfill()
        }
        replies.first?(false)
        requests.committed(operation)
        replies.last?(false)
        wait(for: [completed], timeout: 1)
    }
}

extension NotificationRetractionTests {
    func testBatchRetriesOnlyUnconfirmedRowsAndNeverSendsAfterReadFailure() throws {
        try receive()
        try receive("second", source: "other")
        let rows = realm.objects(NotificationStorageItem.self).sorted(byKeyPath: "stanzaId")
        let keys: [NotificationSelectionKey] = Array(rows).map { NotificationSelectionKey($0, in: self.realm) }
        XCTAssertEqual(keys.count, 2)
        guard keys.count == 2 else { return }
        let done = expectation(description: "partial result")
        var sent = [String]()
        NotificationSelectionActions.deleteFromArchive(keys + keys, in: realm, confirm: { key, _ in
            key == keys[0]
        }, send: { operation, key, reply in
            sent.append(operation.target.id)
            XCTAssertTrue(key.visibleRow(in: self.realm)?.mentionConsumed == true)
            reply(true)
        }) { failed in
            XCTAssertEqual(failed, [keys[1]])
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(sent, ["outer"])
        XCTAssertFalse(rows[1].isRead)
    }

    func testAccountWithSameStanzaIDKeepsItsOwnNotification() throws {
        try receive()
        let other = NotificationStorageItem()
        other.primary = "other"
        other.owner = "other@example.test"
        other.stanzaId = "outer"
        other.category = .mention
        other.shouldShow = true
        other.metadata = ["xenService": service, NotificationRetraction.metadataKey: "outer"]
        try realm.write { realm.add(other) }
        try retract()
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).map(\.owner).sorted(), [other.owner])
    }
}
