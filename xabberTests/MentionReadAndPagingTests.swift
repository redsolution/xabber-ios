import XCTest
import RealmSwift
@testable import xabber

final class MentionReadAndPagingTests: XCTestCase {
    private let owner = "\(UUID().uuidString)@example.test"
    private let group = "room@example.test"

    private func notification(_ index: Int, source: String? = nil) -> NotificationStorageItem {
        let row = NotificationStorageItem()
        row.primary = "\(owner)-\(index)"
        row.owner = owner
        row.category = .mention
        row.associatedJid = group
        row.isRead = false
        row.shouldShow = true
        row.date = Date(timeIntervalSince1970: Double(index + 400))
        row.stanzaId = "outer-\(index)"
        row.metadata = ["sourceChatJid": group, "sourceArchivedId": source ?? "inner-\(index)",
                        "linkStatus_": "resolved"]
        return row
    }

    private func sync(_ realm: Realm, after: String?, unread: Int) throws {
        let storage = XMPPNotificationsManagerStorageItem()
        storage.owner = owner
        storage.unreadAfterId = after
        storage.unread = unread
        try realm.write {
            XMPPNotificationsManagerStorageItem.reconcileStoredNotificationReadState(
                owner: owner, storage: storage, in: realm)
        }
    }

    func testOlderSyncCannotResurrectConsumedOrDeletedMentions() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: owner))
        let rows = (0...4).map { notification($0) }
        rows[1].metadata?["mentionConsumed"] = true
        rows[1].isRead = true
        rows[2].mentionLinkStatus = .missing
        rows[3].mentionLinkStatus = .invalidated
        rows[2].isRead = true
        rows[3].isRead = true
        try realm.write { realm.add(rows) }
        try sync(realm, after: rows[0].stanzaId, unread: 4)
        XCTAssertEqual(rows.map(\.isRead), [true, true, true, true, false])
    }

    func testEqualDatesAndUnknownCursorDoNotResetReadState() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: owner))
        let marker = notification(0)
        let prior = notification(1)
        prior.isRead = true
        prior.date = marker.date
        try realm.write { realm.add([prior, marker]) }
        try sync(realm, after: marker.stanzaId, unread: 1)
        XCTAssertTrue(prior.isRead)
        XCTAssertTrue(marker.isRead)
        try sync(realm, after: "unloaded", unread: 1)
        XCTAssertTrue(prior.isRead)
    }

    func testVerifiedGroupOrderProtectsUnreadTargetFromAggregateNotificationBoundary() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: owner))
        let chat = LastChatsStorageItem()
        chat.primary = LastChatsStorageItem.genPrimary(jid: group, owner: owner, conversationType: .group)
        chat.owner = owner
        chat.jid = group
        chat.conversationType = .group
        chat.syncUnreadCount = 1
        chat.syncUnreadAfterId = "z-before"
        let target = notification(1, source: "a-after")
        let older = notification(0, source: "z-before")
        let message = MessageStorageItem()
        message.primary = "group-message"
        message.owner = owner
        message.opponent = group
        message.conversationType = .group
        message.archivedId = "a-after"
        message.mamArchiveId = "m-first-lexically"
        let ids = try ["z-before", "m-first-lexically"].map { try XCTUnwrap(ArchiveCursor(rawValue: $0)) }
        let coverage = ConversationArchiveCoverageStorageItem()
        coverage.primary = ConversationArchiveCoverageStorageItem.genPrimary(owner: owner, jid: group, conversationType: .group)
        coverage.owner = owner
        coverage.jid = group
        coverage.conversationType = .group
        coverage.segments = [try XCTUnwrap(ArchiveCoverageSegment(oldest: ids[0], newest: ids[1],
            reachesArchiveStart: true, reachesLiveEdge: true, fingerprint: "order",
            isVerified: true, orderedArchiveIDs: ids))]
        try realm.write {
            realm.add(chat)
            realm.add(message)
            realm.add(coverage)
            realm.add([older, target])
        }
        try sync(realm, after: nil, unread: 0)
        XCTAssertTrue(older.isRead)
        XCTAssertFalse(target.isRead)
        XCTAssertEqual(chat.mentionId, "a-after")
        try realm.write { target.isRead = true; target.metadata?["mentionConsumed"] = true }
        try sync(realm, after: nil, unread: 0)
        XCTAssertTrue(target.isRead)
        XCTAssertNil(chat.mentionId)
    }

    func testAggregateReadCanRecoverAfterHistoryArrivesButExplicitReadCannot() throws {
        let row = notification(1)
        row.applyMentionBoundary(true)
        XCTAssertTrue(row.mentionReadByBoundary)
        row.markExplicitlyRead()
        row.mergeNotificationReadState(false)
        row.applyMentionBoundary(false)
        XCTAssertTrue(row.mentionConsumed)
        XCTAssertFalse(row.mentionReadByBoundary)
        XCTAssertTrue(row.isRead)
        XCTAssertEqual(row.sourceArchivedId, "inner-1")
    }

}
