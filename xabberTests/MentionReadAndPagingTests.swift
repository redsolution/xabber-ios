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

    func testOlderNotificationSnapshotAloneCannotUndoAggregateRead() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: owner))
        let marker = notification(0)
        let target = notification(1)
        try realm.write { realm.add([marker, target]) }
        try sync(realm, after: nil, unread: 0)
        XCTAssertTrue(target.mentionReadByBoundary)
        try sync(realm, after: marker.stanzaId, unread: 1)
        XCTAssertTrue(target.isRead)
        XCTAssertTrue(target.mentionReadByBoundary)
    }

    func testVerifiedGroupOrderProtectsUnreadTargetFromAggregateNotificationBoundary() throws {
        try checkGroupBoundary(loadHistoryAfterSync: false)
    }

    func testLateHistoryCanProveUnreadPositionWithoutPersonalMarkup() throws {
        try checkGroupBoundary(loadHistoryAfterSync: true)
    }

    private func checkGroupBoundary(loadHistoryAfterSync: Bool) throws {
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
            if !loadHistoryAfterSync {
                realm.add(message)
                realm.add(coverage)
            }
            realm.add([older, target])
        }
        try sync(realm, after: nil, unread: 0)
        if loadHistoryAfterSync {
            XCTAssertTrue(target.mentionReadByBoundary)
            try realm.write {
                realm.add(message)
                realm.add(coverage)
                let read = MentionNotificationSync.reconcileMentionNotifications(
                    for: owner, chats: [group], in: realm)
                XCTAssertTrue(read.isEmpty)
            }
            XCTAssertEqual(target.mentionLinkStatus, .pending)
            XCTAssertFalse(target.mentionReadByBoundary)
        }
        XCTAssertTrue(older.isRead)
        XCTAssertFalse(target.isRead)
        XCTAssertEqual(chat.mentionId, "a-after")
        try realm.write { target.isRead = true; target.metadata?["mentionConsumed"] = true }
        try sync(realm, after: nil, unread: 0)
        XCTAssertTrue(target.isRead)
        XCTAssertNil(chat.mentionId)
    }

    func testPageFillsPastInvalidRowsAndDuplicateAnchors() throws {
        let realm = try WRealm.safe()
        let rows = (0..<163).map { notification($0, source: $0 < 160 ? "old" : nil) }
        for row in rows.prefix(80) { row.mentionLinkStatus = .invalidated }
        try realm.write { realm.add(rows) }
        defer { try? realm.write { realm.delete(rows) } }
        let store = RealmChatTimelineSessionStore(owner: owner, jid: group, conversationType: .group)
        let snapshot = store.unreadMetadata(limit: 80)
        XCTAssertEqual(snapshot.mentions.compactMap(\.archivedId), ["old", "inner-160", "inner-161", "inner-162"])
        XCTAssertLessThanOrEqual(store.diagnosticsSnapshot.queryCount, 2)
        XCTAssertLessThanOrEqual(store.diagnosticsSnapshot.maxCandidateCount, 80)
    }

    func testTotalCountAndJumpWindowRemainIndependentAcrossPageBoundaries() throws {
        let realm = try WRealm.safe()
        let rows = (0..<161).map { notification($0) }
        let hidden = notification(200)
        hidden.shouldShow = false
        let wrongGroup = notification(201)
        wrongGroup.associatedJid = "elsewhere@example.test"
        let secondOwner = notification(202)
        secondOwner.owner = "another@example.test"
        let all = rows + [hidden, wrongGroup, secondOwner]
        try realm.write { realm.add(all) }
        defer { try? realm.write { realm.delete(all) } }
        let store = RealmChatTimelineSessionStore(owner: owner, jid: group, conversationType: .group)
        for count in [161, 100, 99, 81, 80, 79, 1, 0] {
            try realm.write { rows.prefix(rows.count - count).forEach { $0.markExplicitlyRead() } }
            let metadata = store.unreadMetadata(limit: 80)
            XCTAssertEqual(metadata.totalUnreadMentionCount, count)
            XCTAssertEqual(metadata.mentions.count, min(80, count))
            XCTAssertEqual(metadata.mentions.first?.archivedId, rows.suffix(count).first?.sourceArchivedId)
            let state = ChatUnreadMentionNavigationPolicy.resolveState(
                items: metadata.mentions, residentPrimaryPositions: [:], visiblePrimaries: [],
                totalUnreadCount: metadata.totalUnreadMentionCount)
            XCTAssertEqual(state.unreadCount, count)
            XCTAssertEqual(state.jumpTarget?.archivedId, rows.suffix(count).first?.sourceArchivedId)
        }
        XCTAssertEqual(store.diagnosticsSnapshot.fullScanCount, 0)
        XCTAssertLessThanOrEqual(store.diagnosticsSnapshot.maxCandidateCount, 80)
    }

    func testObservingCountBeyondPageWhenLastChatHintAndFirstPageDoNotChange() throws {
        let realm = try WRealm.safe()
        let rows = (0..<161).map { notification($0) }
        try realm.write { realm.add(rows) }
        defer { try? realm.write { realm.delete(rows) } }
        let store = RealmChatTimelineSessionStore(owner: owner, jid: group, conversationType: .group)
        let first = expectation(description: "Initial count from the notification index")
        let updated = expectation(description: "Read outside the navigation page")
        var totals: [Int] = []
        let token = store.observe(baseline: ChatTimelineStoreObservationBaseline(
            isAuthoritative: false, residentItems: [], latestMessageFingerprint: nil,
            unreadCount: 0, unreadMetadataLimit: 80
        )) { change in
            guard case .unreadMetadataChanged(let metadata) = change else { return }
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(metadata.mentions.count, 80)
            totals.append(metadata.totalUnreadMentionCount)
            if totals == [161] { first.fulfill() }
            if totals == [161, 160] { updated.fulfill() }
        }
        defer { token.invalidate() }
        wait(for: [first], timeout: 3)
        try realm.write { rows[120].markExplicitlyRead() }
        wait(for: [updated], timeout: 3)
        XCTAssertEqual(totals, [161, 160])
        XCTAssertEqual(store.diagnosticsSnapshot.observation.mainThreadMetadataQueryCount, 0)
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

    func testLegacyRowWithOnlySourceGroupAgreesWithChatListHint() throws {
        let realm = try WRealm.safe()
        let legacy = notification(0)
        legacy.associatedJid = nil
        let read = notification(2)
        read.markExplicitlyRead()
        read.date = legacy.date.addingTimeInterval(-1)
        let unrelated = notification(1)
        unrelated.associatedJid = nil
        unrelated.sourceChatJid = "elsewhere@example.test"
        let chat = LastChatsStorageItem()
        chat.primary = LastChatsStorageItem.genPrimary(jid: group, owner: owner, conversationType: .group)
        chat.owner = owner
        chat.jid = group
        chat.conversationType = .group
        try realm.write {
            realm.add(chat)
            realm.add([legacy, unrelated, read])
            MentionNotificationSync.refreshLastChatMentionId(owner: owner, groupchatJid: group, in: realm)
        }
        defer { try? realm.write { realm.delete([legacy, unrelated, read]); realm.delete(chat) } }
        let store = RealmChatTimelineSessionStore(owner: owner, jid: group, conversationType: .group)
        let metadata = store.unreadMetadata(limit: 80)
        XCTAssertEqual(chat.mentionId, legacy.sourceArchivedId)
        XCTAssertEqual(metadata.totalUnreadMentionCount, 1)
        XCTAssertEqual(metadata.mentions.first?.notificationPrimary, legacy.primary)
        try realm.write {
            let selection = NotificationsMentionOpenRouter.resolveSelection(
                notificationPrimary: read.primary,
                badge: .init(owner: owner, groupchatJid: group, pageIndexByNotification: [:]),
                in: realm)
            XCTAssertEqual(selection.selectedNotificationPrimary, legacy.primary)
        }
    }

    func testLastChatHintCannotResurrectHiddenOrSelfAuthoredTargets() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: owner))
        let chat = LastChatsStorageItem()
        chat.primary = LastChatsStorageItem.genPrimary(jid: group, owner: owner, conversationType: .group)
        chat.owner = owner
        chat.jid = group
        chat.conversationType = .group
        let valid = notification(0)
        let hidden = notification(1)
        hidden.shouldShow = false
        let own = notification(2)
        own.sourceSenderId = "me"
        own.mentionTargetUserId = "me"
        try realm.write {
            realm.add(chat)
            realm.add([valid, hidden, own])
            MentionNotificationSync.refreshLastChatMentionId(owner: owner, groupchatJid: group, in: realm)
        }
        XCTAssertEqual(chat.mentionId, valid.sourceArchivedId)
        try realm.write {
            valid.markExplicitlyRead()
            MentionNotificationSync.refreshLastChatMentionId(owner: owner, groupchatJid: group, in: realm)
        }
        XCTAssertNil(chat.mentionId)
    }

    @MainActor
    func testNavigatorCapsDisplayNotCount() {
        let view = ChatViewController.UnreadMentionsNavigatorView(frame: .zero)
        for (total, text) in [(161, "99+"), (100, "99+"), (99, "99"), (1, "1")] {
            view.update(mode: .indicator, unreadCount: total, accentColor: .systemBlue)
            XCTAssertEqual(view.currentUnreadCountText, text)
        }
        view.update(mode: .hidden, unreadCount: 0, accentColor: .systemBlue)
        XCTAssertNil(view.currentUnreadCountText)
    }

    func testMissingStanzaIDDoesNotFallBackToAnotherMessagesOriginID() {
        let plan = ChatUnreadMentionBulkQueryPlan(requests: [
            .init(notificationPrimary: "xen", archivedId: "expected", messageId: "reused")
        ], limit: 80)
        let actual = ChatUnreadMentionBulkResolutionPolicy.resolve(plan: plan, candidates: [
            ChatUnreadMentionBulkCandidate(primary: "wrong", archivedId: "different", messageId: "reused")
        ])
        XCTAssertNil(actual["xen"])
    }
}
