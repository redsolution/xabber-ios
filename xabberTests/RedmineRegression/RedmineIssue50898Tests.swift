import XCTest
import RealmSwift
@testable import xabber

final class RedmineIssue50898Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/50898
    func testRedmineIssue50898_notificationsRegression() throws {
        // Arrange
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "RedmineIssue50898Tests-\(name)-\(UUID().uuidString)"
        )
        defer { Realm.Configuration.defaultConfiguration = previousConfiguration }

        let deletedOwner = "deleted@example.org"
        let survivingOwner = "surviving@example.org"
        let realm = try WRealm.safe()
        let cleanupStep = try XCTUnwrap(
            AccountDeletionStorageCleanupStep.defaultSteps.first { $0.kind == .notifications }
        )

        try realm.write {
            for index in 0..<3 {
                realm.add(
                    makeNotification(owner: deletedOwner, uniqueId: "deleted-\(index)"),
                    update: .modified
                )
            }
            for index in 0..<2 {
                realm.add(
                    makeNotification(owner: survivingOwner, uniqueId: "surviving-\(index)"),
                    update: .modified
                )
            }
            let deletedStorage = XMPPNotificationsManagerStorageItem()
            deletedStorage.owner = deletedOwner
            deletedStorage.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: deletedOwner)
            deletedStorage.unread = 3
            realm.add(deletedStorage, update: .modified)

            let survivingStorage = XMPPNotificationsManagerStorageItem()
            survivingStorage.owner = survivingOwner
            survivingStorage.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: survivingOwner)
            survivingStorage.unread = 2
            realm.add(survivingStorage, update: .modified)
        }

        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [deletedOwner, survivingOwner]), 5)
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [deletedOwner]), 3)
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [survivingOwner]), 2)

        // Act
        try realm.write { try cleanupStep.perform(deletedOwner) }
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [deletedOwner, survivingOwner]), 2)
        try realm.write { try cleanupStep.perform(deletedOwner) }

        // Assert
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [deletedOwner, survivingOwner]), 2)
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [deletedOwner]), 0)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).filter("owner == %@", deletedOwner).count, 0)
        XCTAssertNil(
            realm.object(
                ofType: XMPPNotificationsManagerStorageItem.self,
                forPrimaryKey: XMPPNotificationsManagerStorageItem.genPrimary(owner: deletedOwner)
            )
        )
        XCTAssertEqual(NotificationsSupport.unreadVisibleCount(in: realm, owners: [survivingOwner]), 2)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).filter("owner == %@", survivingOwner).count, 2)
        XCTAssertEqual(
            realm.object(
                ofType: XMPPNotificationsManagerStorageItem.self,
                forPrimaryKey: XMPPNotificationsManagerStorageItem.genPrimary(owner: survivingOwner)
            )?.unread,
            2
        )
    }

    private func makeNotification(owner: String, uniqueId: String) -> NotificationStorageItem {
        let jid = "notifications.example.org"
        let item = NotificationStorageItem()
        item.owner = owner
        item.jid = jid
        item.uniqueId = uniqueId
        item.primary = NotificationStorageItem.genPrimary(owner: owner, jid: jid, uniqueId: uniqueId)
        item.category = .info
        item.isRead = false
        item.shouldShow = true
        item.text = "Unread notification"
        item.fallbackText = item.text
        item.date = Date(timeIntervalSince1970: 1_711_283_200)
        return item
    }
}
