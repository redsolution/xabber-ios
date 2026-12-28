import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

@MainActor
final class NotificationAccountCounterTests: XCTestCase {
    let a = "a@example.test"
    let b = "b@example.test"
    let service = "notifications.example.test"

    private func row(_ owner: String, _ id: String, _ category: XMPPNotificationsManager.Category,
                     read: Bool = false, hidden: Bool = false) -> NotificationStorageItem {
        let item = NotificationStorageItem()
        item.owner = owner
        item.jid = "origin@example.test"
        item.primary = owner + "|" + id
        item.uniqueId = id
        item.category = category
        item.isRead = read
        item.shouldShow = !hidden
        item.text = "You signed in"
        return item
    }

    func testCountsBeforeAccountCategoryTextAndReadFiltersAndUpdatesOnRemoval() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let disabled = "disabled@example.test"
        let target = row(b, "same", .mention)
        let security = row(a, "device", .device)
        let controller = NotificationsListViewController()
        try realm.write {
            for owner in [a, b, disabled] {
                let account = AccountStorageItem()
                account.jid = owner
                account.username = owner
                account.enabled = owner != disabled
                realm.add(account)
                for item in [row(owner, "info", .info), row(owner, "read", .mention, read: true),
                             row(owner, "hidden", .mention, hidden: true), row(owner, "contact", .contact)] {
                    realm.add(item)
                }
                for category in [XMPPNotificationsManager.Category.info, .device, .mention] {
                    let copy = row(owner, "mine-" + category.rawValue, category)
                    copy.originalSenderJid = owner
                    realm.add(copy)
                }
            }
            realm.add(target)
            realm.add(security)
            realm.add(row(a, "same", .mention))
            realm.add(row(a, "second", .mention))
            realm.add(row(b, "second", .info))
            realm.add(row(b, "second", .info), update: .modified)
        }
        func counts(_ owner: String? = nil, query: String? = nil) -> [String: Int] {
            controller.buildDatasourceSnapshot(filter: owner == nil ? .all : .mentions, filterAccount: owner,
                unreadOnly: owner != nil, searchQuery: query).unreadByAccount
        }
        XCTAssertEqual(counts(), [a: 4, b: 3])
        XCTAssertEqual(counts(a, query: "no hits"), [a: 4, b: 3])
        XCTAssertEqual(NotificationsSupport.incomingUnreadMentionCount(in: realm, owners: [a, b], filterAccount: nil), 3)
        try realm.write { target.isRead = true }
        XCTAssertEqual(counts(b), [a: 4, b: 2])
        try realm.write { realm.delete(security) }
        XCTAssertEqual(counts(), [a: 3, b: 2])
        try realm.write {
            for item in realm.objects(NotificationStorageItem.self) where item.owner == a { item.isRead = true }
            realm.object(ofType: AccountStorageItem.self, forPrimaryKey: b)?.enabled = false
        }
        let disabledRows = controller.buildDatasourceSnapshot(filter: .all, filterAccount: b).datasource
        XCTAssertTrue(disabledRows.flatMap(\.childs).allSatisfy(\.isHeader))
        XCTAssertEqual(counts(), [a: 0])
    }

    func testXENDirectionComesFromUnwrappedSenderAndNotEventActor() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        func payload(from: String, to: String, category: String) throws -> XMPPNotificationsManager.ParsedPayload {
            let xml = """
            <message type='chat' from='\(from)' to='\(to)' id='wrapper'>
              <notification xmlns='urn:xabber:xen:0' type='alert' category='\(category)'/>
              <body>You signed in</body>
              <addresses xmlns='http://jabber.org/protocol/address'>
                <address type='ofrom' jid='\(a)'/>
              </addresses>
              <time xmlns='https://xabber.com/protocol/delivery' by='\(a)' stamp='2026-03-24T10:15:30Z'/>
            </message>
            """
            let message = try XMPPMessage(xmlString: xml)
            return try XCTUnwrap(XMPPNotificationsManager.parsePayload(from: message, owner: a, notificationService: service))
        }
        let incoming = try payload(from: service, to: a, category: "security")
        let outgoing = try payload(from: a + "/phone", to: service, category: "info")
        XCTAssertEqual(incoming.metadata?["xenIncoming"] as? Bool, true)
        XCTAssertEqual(outgoing.metadata?["xenIncoming"] as? Bool, false)
        let storage = XMPPNotificationsManagerStorageItem()
        storage.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: a)
        storage.owner = a
        storage.node = service
        let device = row(a, "in", .device)
        device.jid = a
        device.originalSenderJid = a
        device.metadata = incoming.metadata
        let copy = row(a, "out", .info)
        copy.metadata = outgoing.metadata
        let legacy = row(a, "legacy", .info)
        legacy.jid = a
        let duplicate = row(a, "replay", .device)
        device.stanzaId = "shared-stanza"
        duplicate.stanzaId = device.stanzaId
        duplicate.metadata = incoming.metadata
        try realm.write { realm.add(storage); realm.add([device, copy, legacy, duplicate]) }
        XCTAssertEqual(NotificationsSupport.accountUnreadCounts(in: realm, owners: [a]).total, [a: 1])
        try realm.write { storage.node = "other.example.test" }
        XCTAssertEqual(NotificationsSupport.accountUnreadCounts(in: realm, owners: [a]).total, [a: 0])
    }

    func testAccountActionPreservesNameAndCheckmarkAndSpeaksZero() {
        let controller = NotificationsListViewController()
        controller.filterAccount.accept(a)
        let selected = controller.accountAction(owner: a, name: "Ana", unread: 4)
        XCTAssertTrue(selected.title.contains("4"))
        XCTAssertTrue(selected.title.contains("Ana"))
        XCTAssertEqual(selected.state, .on)
        let empty = controller.accountAction(owner: b, name: "Ben", unread: 0)
        XCTAssertEqual(empty.title, "Ben")
        XCTAssertEqual(empty.state, .off)
        XCTAssertNotNil(empty.accessibilityValue)
        XCTAssertNotEqual(empty.accessibilityValue, selected.accessibilityValue)
    }
}
