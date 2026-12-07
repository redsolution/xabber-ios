import XCTest
import RealmSwift
import UserNotifications
@testable import xabber

final class RedmineIssue50899Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/50899
    func testRedmineIssue50899_notificationsRegression() throws {
        // Arrange
        let owner = "romeo@example.org"
        let otherOwner = "mercutio@example.org"
        let archiveXML = """
        <message>
          <result>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <message from='juliet@example.org/mobile' to='romeo@example.org' id='push-message-1'>
                <body>Push pipeline smoke message</body>
                <stanza-id xmlns='urn:xmpp:sid:0' by='juliet@example.org' id='push-archive-1'/>
              </message>
            </forwarded>
          </result>
        </message>
        """
        let realm = try Realm(
            configuration: Realm.Configuration(
                inMemoryIdentifier: "RedmineIssue50899Tests-\(name)-\(UUID().uuidString)"
            )
        )
        try realm.write {
            realm.add(
                makeNotification(owner: otherOwner, jid: "benvolio@example.org", uniqueId: "other-1"),
                update: .modified
            )
        }

        // Act
        let preview = try XCTUnwrap(
            PushNotificationArchiveParser.parseArchivedMessage(xmlString: archiveXML, owner: owner)
        )
        let route = try XCTUnwrap(PushNotificationRoutePayload(userInfo: preview.route.userInfo()))
        let routeJid = try XCTUnwrap(route.routeJid)
        let stanzaId = try XCTUnwrap(route.stanzaId)
        try realm.write {
            realm.add(makeNotification(owner: route.owner, jid: routeJid, uniqueId: stanzaId), update: .modified)
            realm.add(makeNotification(owner: route.owner, jid: routeJid, uniqueId: stanzaId), update: .modified)
        }

        // Assert
        XCTAssertEqual(route.kind, .message)
        XCTAssertEqual(route.owner, owner)
        XCTAssertEqual(route.routeJid, "juliet@example.org")
        XCTAssertEqual(route.messageId, "push-message-1")
        XCTAssertEqual(route.stanzaId, "push-archive-1")
        XCTAssertEqual(preview.body, "Push pipeline smoke message")
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [owner]), 1)
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [otherOwner]), 1)
        XCTAssertNil(
            PushNotificationRoutePayload(
                userInfo: [PushNotificationUserInfoKey.routeKind: PushNotificationRoutePayload.Kind.message.rawValue]
            ),
            "A malformed payload without owner evidence must not enter notification storage or routing"
        )
    }

    func testParsedMessageSchedulesOneNotificationWithMatchingRoute() async throws {
        let owner = "romeo@example.org"
        let xml = """
        <message><result xmlns='urn:xmpp:mam:2'><forwarded xmlns='urn:xmpp:forward:0'>
          <delay xmlns='urn:xmpp:delay' stamp='2026-12-01T10:00:00Z'/>
          <message xmlns='jabber:client' from='juliet@example.org/mobile' to='romeo@example.org' id='message-50899'>
            <body>Push pipeline smoke message</body>
            <stanza-id xmlns='urn:xmpp:sid:0' by='juliet@example.org' id='archive-50899'/>
          </message>
        </forwarded></result></message>
        """
        let preview = try XCTUnwrap(PushNotificationArchiveParser.parseArchivedMessage(xmlString: xml, owner: owner))
        let added = expectation(description: "Notification is scheduled")
        let duplicate = expectation(description: "Duplicate is not scheduled")
        duplicate.isInverted = true
        let center = Redmine50899NotificationCenterSpy(onAdd: { count in
            if count == 1 { added.fulfill() } else { duplicate.fulfill() }
        })
        let scheduler = LocalRichNotificationScheduler(
            center: center,
            renderer: LocalRichNotificationContentRenderer(avatarData: { _ in nil }, donateInteractions: false),
            isSoundEnabled: { _ in false }
        )
        let request = LocalRichNotificationRequest(
            identifier: "archive-50899",
            preview: preview,
            categoryIdentifier: PushNotificationCategory.message,
            sound: nil
        )

        scheduler.schedule(request)
        await fulfillment(of: [added], timeout: 5)
        let storedRequest = try XCTUnwrap(center.addedRequests.first)
        XCTAssertEqual(storedRequest.content.body, "Push pipeline smoke message")
        let route = try XCTUnwrap(PushNotificationRoutePayload(userInfo: storedRequest.content.userInfo))
        XCTAssertEqual(route.owner, owner)
        XCTAssertEqual(route.routeJid, "juliet@example.org")
        XCTAssertEqual(route.messageId, "message-50899")
        XCTAssertEqual(route.stanzaId, "archive-50899")
        XCTAssertEqual(route.timestamp, preview.route.timestamp)

        let replayScheduler = LocalRichNotificationScheduler(
            center: center,
            renderer: LocalRichNotificationContentRenderer(avatarData: { _ in nil }, donateInteractions: false),
            isSoundEnabled: { _ in false }
        )
        replayScheduler.schedule(request)
        await fulfillment(of: [duplicate], timeout: 0.5)
        XCTAssertEqual(center.addedRequests.count, 1)
    }

    private func makeNotification(owner: String, jid: String, uniqueId: String) -> NotificationStorageItem {
        let item = NotificationStorageItem()
        item.owner = owner
        item.jid = jid
        item.uniqueId = uniqueId
        item.primary = NotificationStorageItem.genPrimary(owner: owner, jid: jid, uniqueId: uniqueId)
        item.category = .info
        item.isRead = false
        item.shouldShow = true
        item.text = "Push pipeline smoke message"
        item.fallbackText = item.text
        item.date = Date(timeIntervalSince1970: 1_711_283_200)
        return item
    }
}

private final class Redmine50899NotificationCenterSpy: LocalNotificationCenterScheduling {
    private let lock = NSLock()
    private var requests: [UNNotificationRequest] = []
    private let onAdd: (Int) -> Void

    init(onAdd: @escaping (Int) -> Void) {
        self.onAdd = onAdd
    }

    var addedRequests: [UNNotificationRequest] {
        lock.withLock { requests }
    }

    func deliveredNotifications() async -> [UNNotification] { [] }
    func pendingNotificationRequests() async -> [UNNotificationRequest] { addedRequests }
    func add(_ request: UNNotificationRequest) async throws {
        let count = lock.withLock {
            requests.append(request)
            return requests.count
        }
        onAdd(count)
    }
}
