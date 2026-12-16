import XCTest
import RealmSwift
import UIKit
import XMPPFramework
@testable import xabber

final class ChatViewportReadBoundaryTests: XCTestCase {
    private var previousRealmConfiguration: Realm.Configuration!
    private let owner = "owner@example.com"
    private let jid = "romeo@example.com"

    override func setUp() {
        super.setUp()
        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "ChatViewportReadBoundaryTests-\(name)-\(UUID().uuidString)"
        )
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept(Set<String>())
        AccountManager.shared.connectingUsers.accept(Set<String>())
        AccountManager.shared.authenticatedUsers.accept(Set<String>())
        let realm = try! WRealm.safe()
        try! realm.write {
            realm.deleteAll()
        }
    }

    override func tearDown() {
        AccountManager.shared.users.removeAll()
        AccountManager.shared.activeUsers.accept(Set<String>())
        AccountManager.shared.connectingUsers.accept(Set<String>())
        AccountManager.shared.authenticatedUsers.accept(Set<String>())
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        previousRealmConfiguration = nil
        super.tearDown()
    }

    func testBottommostVisibleIncomingAdvancesBoundary() {
        let target = ChatViewportReadBoundaryPolicy.nextVisibleIncomingTarget(
            visiblePrimaries: ["incoming-old", "incoming-new"],
            orderedMessages: [
                orderedMessage(primary: "incoming-old", orderIndex: 1),
                orderedMessage(primary: "outgoing-between", orderIndex: 2, outgoing: true),
                orderedMessage(primary: "incoming-new", orderIndex: 3)
            ],
            currentBoundaryIndex: nil
        )

        XCTAssertEqual(target?.primary, "incoming-new")
        XCTAssertEqual(target?.orderIndex, 3)
    }

    func testVisibleOutgoingDoesNotAdvanceIncomingBoundary() {
        let target = ChatViewportReadBoundaryPolicy.nextVisibleIncomingTarget(
            visiblePrimaries: ["incoming-old", "outgoing-new"],
            orderedMessages: [
                orderedMessage(primary: "incoming-old", orderIndex: 1),
                orderedMessage(primary: "outgoing-new", orderIndex: 4, outgoing: true)
            ],
            currentBoundaryIndex: nil
        )

        XCTAssertEqual(target?.primary, "incoming-old")
        XCTAssertEqual(target?.orderIndex, 1)
    }

    func testBackwardScrollingDoesNotRegressBoundary() {
        let target = ChatViewportReadBoundaryPolicy.nextVisibleIncomingTarget(
            visiblePrimaries: ["incoming-old"],
            orderedMessages: [
                orderedMessage(primary: "incoming-old", orderIndex: 1),
                orderedMessage(primary: "incoming-current", orderIndex: 5)
            ],
            currentBoundaryIndex: 5
        )

        XCTAssertNil(target)
    }

    func testUnresolvedMarkerTargetIsNoOpUntilLoadedInOrder() {
        let orderedMessages = [
            orderedMessage(primary: "incoming-old", orderIndex: 1),
            orderedMessage(primary: "incoming-new", orderIndex: 2)
        ]

        XCTAssertNil(ChatViewportReadBoundaryPolicy.resolvedDisplayedMarkerTarget(
            primary: "missing",
            orderedMessages: orderedMessages,
            currentBoundaryIndex: nil
        ))

        let target = ChatViewportReadBoundaryPolicy.resolvedDisplayedMarkerTarget(
            primary: "incoming-new",
            orderedMessages: orderedMessages,
            currentBoundaryIndex: nil
        )
        XCTAssertEqual(target?.primary, "incoming-new")
        XCTAssertEqual(target?.orderIndex, 2)
    }

    func testPendingFlushUsesLoadedOrderInsteadOfSentDate() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.account"))
        AccountManager.shared.users.append(account)
        let controller = makeController()
        try seedOutOfOrderDateUnreadChat()
        controller.datasource = [
            makeDatasource(primary: "incoming-old", archivedId: "100", sentDate: Date(timeIntervalSince1970: 300)),
            makeDatasource(primary: "incoming-new", archivedId: "200", sentDate: Date(timeIntervalSince1970: 100))
        ]
        controller.messagesToReadObserver.accept(["incoming-old", "incoming-new"])
        authorizeReadVisiblePresentation(controller)

        XCTAssertTrue(controller.flushPendingVisibleReadTarget())

        let chat = try storedChat()
        XCTAssertEqual(chat.syncUnreadCount, 0)
        XCTAssertEqual(chat.unread, 0)
        XCTAssertEqual(chat.lastReadId, "200")
    }

    @MainActor
    func testVisibleAlreadyReadSnapshotHeadReconcilesServerUnread() throws {
        let queue = DispatchQueue(label: "read.visible-snapshot-head")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        let actionStarted = DispatchSemaphore(value: 0)
        let releaseAction = DispatchSemaphore(value: 0)
        queue.async {
            actionStarted.signal()
            releaseAction.wait()
        }
        XCTAssertEqual(actionStarted.wait(timeout: .now() + 2), .success)
        defer { releaseAction.signal() }
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            chat.syncSnapshotLastArchiveId = target.archivedId
            target.isRead = true
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        XCTAssertTrue(controller.advanceReadBoundaryFromVisibleMessages(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ))
        XCTAssertEqual(try storedChat().unread, 1, "Read state waits for displayed to be sent")
        releaseAction.signal()
        queue.sync {}
        drainMainQueue(description: "validate visible presentation")
        queue.sync {}
        realm.refresh()
        XCTAssertEqual(try storedChat().syncUnreadCount, 0)
        XCTAssertEqual(try storedChat().unread, 0)
        XCTAssertEqual(try storedChat().lastReadId, "200")
        XCTAssertEqual(wire.displayedIDs, ["incoming-last"])
    }

    @MainActor
    func testPostAtomicFrameReconcilesVisibleAlreadyReadSnapshotHead() throws {
        let queue = DispatchQueue(label: "read.post-atomic-snapshot-head")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        let actionStarted = DispatchSemaphore(value: 0)
        let releaseAction = DispatchSemaphore(value: 0)
        queue.async {
            actionStarted.signal()
            releaseAction.wait()
        }
        XCTAssertEqual(actionStarted.wait(timeout: .now() + 2), .success)
        defer { releaseAction.signal() }
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            chat.syncSnapshotLastArchiveId = target.archivedId
            target.isRead = true
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        controller.enqueuePostAtomicInitialFrameReceiptScrollWorkResample()
        drainMainQueue(description: "post-atomic visible snapshot head")
        releaseAction.signal()
        queue.sync {}
        drainMainQueue(description: "validate visible presentation")
        queue.sync {}
        realm.refresh()
        XCTAssertEqual(try storedChat().syncUnreadCount, 0)
        XCTAssertEqual(wire.displayedIDs, ["incoming-last"])
    }

    @MainActor
    func testLayoutAfterPresentationReceiptReconcilesVisibleAlreadyReadSnapshotHead() throws {
        let queue = DispatchQueue(label: "read.layout-snapshot-head")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        let actionStarted = DispatchSemaphore(value: 0)
        let releaseAction = DispatchSemaphore(value: 0)
        queue.async {
            actionStarted.signal()
            releaseAction.wait()
        }
        XCTAssertEqual(actionStarted.wait(timeout: .now() + 2), .success)
        defer { releaseAction.signal() }
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            chat.syncSnapshotLastArchiveId = target.archivedId
            target.isRead = true
        }
        let controller = makeController()
        let layout = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        controller.synchronizeReadVisibleGeometryEpoch(scheduleStableRetry: false)
        authorizeReadVisiblePresentation(controller)
        // The production chat reserves space for its navigation header and
        // composer. Give the fixture enough height for both adjusted insets
        // and position the row inside the remaining visible viewport.
        controller.messagesCollectionView.frame = CGRect(x: 0, y: 0, width: 320, height: 800)
        controller.messagesCollectionView.bounds = CGRect(x: 0, y: 0, width: 320, height: 800)
        layout.frames[IndexPath(item: 0, section: 0)] = CGRect(x: 0, y: 200, width: 320, height: 80)
        layout.invalidateLayout()
        controller.messagesCollectionView.layoutIfNeeded()

        controller.viewDidLayoutSubviews()
        XCTAssertTrue(controller.canAdvanceReadStateFromVisiblePresentation())
        XCTAssertEqual(controller.messagesCollectionView.indexPathsForVisibleItems, [IndexPath(item: 0, section: 0)])
        XCTAssertTrue(controller.meaningfullyVisibleRealMessagePrimariesForRead().contains("incoming-last"),
            "\(String(describing: controller.readVisibleRowGeometryDiagnosticsForTesting(at: IndexPath(item: 0, section: 0))))")
        XCTAssertTrue(controller.scrollResidentMetadata.capture(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ).rows.contains { $0.primary == "incoming-last" && $0.isRead })
        drainMainQueue(description: "layout schedules visible read")
        drainMainQueue(description: "layout reconciles visible snapshot head")
        releaseAction.signal()
        queue.sync {}
        drainMainQueue(description: "validate visible presentation")
        queue.sync {}
        realm.refresh()
        XCTAssertEqual(try storedChat().syncUnreadCount, 0)
        XCTAssertEqual(wire.displayedIDs, ["incoming-last"])
    }

    @MainActor
    func testVisibleAlreadyReadOlderMessageDoesNotClearNewerSnapshotUnread() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "read.visible-older"))
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        let newer = makeMessage(primary: "newer", archivedId: "opaque-newer",
            date: Date(timeIntervalSince1970: 300))
        try realm.write {
            realm.add(newer, update: .modified)
            chat.lastMessage = newer
            chat.lastMessageId = newer.messageId
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            chat.syncSnapshotLastArchiveId = "different-opaque-head"
            target.isRead = true
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        XCTAssertFalse(controller.advanceReadBoundaryFromVisibleMessages(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ))
        XCTAssertEqual(try storedChat().syncUnreadCount, 1)
    }

    @MainActor
    func testVisibleAlreadyReadSnapshotHeadSendsDisplayedWithoutSavedStanza() throws {
        let queue = DispatchQueue(label: "read.missing-stanza")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        let sentState = expectation(description: "displayed sent before unread is cleared")
        var unreadWhenSent: Int?
        wire.onSend = {
            let reader = try? WRealm.safe()
            unreadWhenSent = reader?.object(ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: self.jid, owner: self.owner, conversationType: .regular
                ))?.unread
            sentState.fulfill()
        }
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        let earlier = try storedMessage(primary: "incoming-old")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 1
            chat.unread = 2
            chat.syncSnapshotLastArchiveId = nil
            target.isRead = true
            earlier.isRead = true
            earlier.liveUnreadMembershipUnknown = true
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        XCTAssertTrue(controller.advanceReadBoundaryFromVisibleMessages(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ))
        queue.sync {}
        drainMainQueue(description: "validate visible presentation")
        wait(for: [sentState], timeout: 2)
        queue.sync {}
        realm.refresh()
        XCTAssertEqual(unreadWhenSent, 2)
        XCTAssertEqual(try storedChat().syncUnreadCount, 0)
        XCTAssertEqual(try storedChat().runtimeUnreadCount, 0)
        XCTAssertEqual(try storedChat().unread, 0)
        XCTAssertEqual(try storedChat().lastReadId, "200")
        XCTAssertEqual(wire.displayedIDs, ["incoming-last"])
    }

    @MainActor
    func testVisibleLastMessageDoesNotClearUnreadWhenStreamIsDisconnected() throws {
        let queue = DispatchQueue(label: "read.disconnected-last")
        let account = Account(jid: owner, queue: queue)
        account.xmppStream = DisconnectedReadMarkerStream()
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            target.isRead = true
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        XCTAssertTrue(controller.advanceReadBoundaryFromVisibleMessages(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ))
        queue.sync {}
        drainMainQueue(description: "validate disconnected presentation")
        queue.sync {}
        realm.refresh()
        XCTAssertEqual(try storedChat().unread, 1)
    }

    @MainActor
    func testVisibleLastMessageDoesNotSendAfterChatIsCovered() throws {
        let queue = DispatchQueue(label: "read.covered-last")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            target.isRead = true
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        XCTAssertTrue(controller.advanceReadBoundaryFromVisibleMessages(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ))
        queue.sync {}
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: true, hasCoveringPresentation: true
            )
        }
        drainMainQueue(description: "covered presentation revokes displayed")
        queue.sync {}
        realm.refresh()
        XCTAssertTrue(wire.displayedIDs.isEmpty)
        XCTAssertEqual(try storedChat().unread, 1)
    }

    @MainActor
    func testDisplayedMarkerStartsAfterburnOnlyForMatchingConversationType() throws {
        let queue = DispatchQueue(label: "read.afterburn-conversation")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        let realm = try WRealm.safe()
        let regular = makeMessage(primary: "regular-before", archivedId: "100",
            date: Date(timeIntervalSince1970: 100))
        let group = makeMessage(primary: "group-before", archivedId: "101",
            date: Date(timeIntervalSince1970: 101))
        group.conversationType = .group
        let target = makeMessage(primary: "regular-last", archivedId: "200",
            date: Date(timeIntervalSince1970: 200))
        regular.afterburnInterval = 60
        group.afterburnInterval = 60
        try realm.write { realm.add([regular, group, target], update: .modified) }

        XCTAssertTrue(account.chatMarkers.displayed(wire, message: target.primary,
            requireConnected: true, acceptUnresolvedForVisibleLast: true))

        XCTAssertGreaterThan(regular.burnDate, 0)
        XCTAssertLessThan(group.burnDate, 0)
    }

    @MainActor
    func testVisibleLastMessageDoesNotClearMessageArrivingDuringDisplayedSend() throws {
        let queue = DispatchQueue(label: "read.racing-new-message")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        account.sendReadiness.onReadinessChanged = nil
        account.sendReadiness.markStreamManagementEnabled()
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let target = try storedMessage(primary: "incoming-last")
        try realm.write {
            chat.syncUnreadCount = 1
            chat.runtimeUnreadCount = 0
            chat.unread = 1
            target.isRead = true
        }
        wire.onSend = {
            guard let writer = try? WRealm.safe(),
                  let current = writer.object(ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: self.jid, owner: self.owner, conversationType: .regular
                    )) else { return }
            let newer = self.makeMessage(primary: "newer-arrival", archivedId: "300",
                date: Date(timeIntervalSince1970: 300), unreadCounterBucket: .runtime)
            try? writer.write {
                writer.add(newer, update: .modified)
                current.lastMessage = newer
                current.lastMessageId = newer.messageId
                current.runtimeUnreadCount = 1
                current.unread = 2
            }
        }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        controller.datasource[0].isRead = true
        controller.rebuildScrollResidentMetadata()
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)

        XCTAssertTrue(controller.advanceReadBoundaryFromVisibleMessages(
            indexPaths: [IndexPath(item: 0, section: 0)]
        ))
        queue.sync {}
        drainMainQueue(description: "validate visible presentation")
        queue.sync {}
        realm.refresh()
        XCTAssertEqual(wire.displayedIDs, ["incoming-last"])
        XCTAssertEqual(try storedChat().unread, 2)
        XCTAssertFalse(try storedMessage(primary: "newer-arrival").isRead)
    }

    func testArchiveErrorFallbackCannotFlushDisplayedReadStateDespiteActivePresentationReceipt() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.archive-failure"))
        AccountManager.shared.users.append(account)
        let controller = makeController()
        try seedOutOfOrderDateUnreadChat()
        let unreadBeforeFailure = try storedChat().syncUnreadCount
        controller.datasource = [
            makeDatasource(primary: "incoming-old", archivedId: "100", sentDate: Date(timeIntervalSince1970: 300)),
            makeDatasource(primary: "incoming-new", archivedId: "200", sentDate: Date(timeIntervalSince1970: 100))
        ]
        controller.messagesToReadObserver.accept(["incoming-old", "incoming-new"])
        authorizeReadVisiblePresentation(controller)
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true), target: .latest
        )
        controller.showSkeletonObserver.accept(false)

        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        XCTAssertFalse(controller.flushPendingVisibleReadTarget())
        XCTAssertEqual(controller.messagesToReadObserver.value, ["incoming-old", "incoming-new"])
        let chat = try storedChat()
        XCTAssertNotEqual(chat.lastReadId, "200")
        XCTAssertEqual(chat.syncUnreadCount, unreadBeforeFailure)
    }

    func testArchiveErrorFallbackCannotAdvanceLocalReadBoundaryDespiteActivePresentationReceipt() throws {
        let controller = makeController()
        controller.datasource = [makeDatasource(primary: "incoming-new", archivedId: "200", sentDate: Date(timeIntervalSince1970: 100))]
        authorizeReadVisiblePresentation(controller)
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true), target: .latest
        )
        controller.showSkeletonObserver.accept(false)
        let target = try XCTUnwrap(controller.scrollResidentMetadata.capture(indexPaths: [IndexPath(item: 0, section: 0)]).rows.first)

        XCTAssertFalse(controller.advanceReadBoundary(to: target))
        XCTAssertNil(controller.currentViewportReadBoundaryPosition())
        XCTAssertTrue(controller.messagesToReadObserver.value.isEmpty)
    }

    func testOfflineArchiveCannotFlushReadStateBeforeAcceptedFallbackHasCommitted() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.offline"))
        AccountManager.shared.users.append(account)
        let controller = makeController()
        try seedOutOfOrderDateUnreadChat()
        let unreadBefore = try storedChat().syncUnreadCount
        controller.datasource = [
            makeDatasource(primary: "incoming-old", archivedId: "100", sentDate: Date(timeIntervalSince1970: 300)),
            makeDatasource(primary: "incoming-new", archivedId: "200", sentDate: Date(timeIntervalSince1970: 100))
        ]
        controller.messagesToReadObserver.accept(["incoming-old", "incoming-new"])
        authorizeReadVisiblePresentation(controller)
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
        controller.showSkeletonObserver.accept(true)

        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        XCTAssertFalse(controller.flushPendingVisibleReadTarget())
        XCTAssertEqual(controller.messagesToReadObserver.value, ["incoming-old", "incoming-new"])
        XCTAssertEqual(try storedChat().syncUnreadCount, unreadBefore)
        XCTAssertNotEqual(try storedChat().lastReadId, "200")
    }

    func testPendingFlushWaitsForStructurallyVisiblePresentationReceipt() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.pending"))
        AccountManager.shared.users.append(account)
        let controller = makeController()
        try seedOutOfOrderDateUnreadChat()
        controller.datasource = [
            makeDatasource(primary: "incoming-old", archivedId: "100", sentDate: Date(timeIntervalSince1970: 300)),
            makeDatasource(primary: "incoming-new", archivedId: "200", sentDate: Date(timeIntervalSince1970: 100))
        ]
        controller.messagesToReadObserver.accept(["incoming-old", "incoming-new"])
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(isTopNavigationDestination: true)
        }

        XCTAssertFalse(controller.flushPendingVisibleReadTarget())
        XCTAssertEqual(controller.messagesToReadObserver.value, ["incoming-old", "incoming-new"])

        controller.readVisiblePresentationCoordinator.recordPresentationReceipt()
        XCTAssertTrue(controller.flushPendingVisibleReadTarget())
    }

    func testOrdinaryViewportReadWaitsForActiveAnchorExecutionToFinish() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.anchor-presentation")
        )
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let controller = makeController()
        _ = configureReadGeometry(
            for: controller,
            primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200",
            sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false
        )
        let timelineSession = try openReadTargetInProductionTimelineSession(
            for: controller,
            primary: "incoming-last"
        )
        authorizeReadVisiblePresentation(controller)
        let request = ChatOpenMessageRequest(
            chatJid: jid,
            owner: owner,
            conversationType: .regular,
            anchor: ChatMessageAnchorRef(
                messagePrimary: "incoming-last",
                archivedId: "200",
                messageId: "incoming-last",
                authorId: nil,
                bodyFingerprint: nil,
                sourceDate: Date(timeIntervalSince1970: 200)
            ),
            highlight: false,
            markReadOnVisible: false,
            source: .external
        )
        controller.pendingOpenMessageRequest = request
        controller.activeAnchorExecutionState = ChatAnchorExecutionState(
            request: request
        )

        enqueueOrdinaryViewportRead(on: controller)
        XCTAssertTrue(controller.messagesToReadObserver.value.isEmpty)
        XCTAssertNil(currentViewportReadBoundaryIndex(for: controller))
        try assertUnreadLastMessageRemainsUnchanged()

        controller.pendingOpenMessageRequest = nil
        controller.activeAnchorExecutionState = nil
        enqueueOrdinaryViewportRead(on: controller)
        XCTAssertEqual(controller.messagesToReadObserver.value, ["incoming-last"])
        XCTAssertEqual(
            timelineSession.snapshot.readBoundary?.primary,
            "incoming-last",
            "anchor completion must release the read through the production session"
        )
        XCTAssertTrue(controller.flushPendingVisibleReadTarget())

        let committedChat = try storedChat()
        XCTAssertEqual(committedChat.lastReadId, "200")
        XCTAssertEqual(committedChat.syncUnreadCount, 0)
        XCTAssertEqual(committedChat.unread, 0)
        XCTAssertNil(committedChat.displayedId)

        enqueueOrdinaryViewportRead(on: controller)
        XCTAssertFalse(controller.flushPendingVisibleReadTarget())
    }

    func testExplicitMarkAllRemainsSeparateAllowedProducer() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.account"))
        AccountManager.shared.users.append(account)
        try seedUnreadChat()

        let viewportTarget = ChatViewportReadBoundaryPolicy.nextVisibleIncomingTarget(
            visiblePrimaries: Set<String>(),
            orderedMessages: [
                orderedMessage(primary: "incoming-old", orderIndex: 1),
                orderedMessage(primary: "incoming-last", orderIndex: 2)
            ],
            currentBoundaryIndex: nil
        )
        XCTAssertNil(viewportTarget)

        account.messages.readLastMessage(jid: jid, conversationType: .regular)

        let chat = try storedChat()
        XCTAssertEqual(chat.syncUnreadCount, 0)
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(chat.unread, 0)
        XCTAssertEqual(chat.lastReadId, "200")
    }

    @MainActor
    func testPresentationReceiptHandoffResamplesOrdinaryRowRejectedBeforeReceiptAndReadsOnce()
        throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(
                label: "ChatViewportReadBoundaryTests.ordinary.presentation-handoff"
            )
        )
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let controller = makeController()
        _ = configureReadGeometry(
            for: controller,
            primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200",
            sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false
        )
        _ = try openReadTargetInProductionTimelineSession(
            for: controller,
            primary: "incoming-last"
        )
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: true
            )
        }

        enqueueOrdinaryViewportRead(on: controller)
        XCTAssertTrue(
            controller.messagesToReadObserver.value.isEmpty,
            "a pre-receipt row must not become an authorized read target"
        )
        try assertUnreadLastMessageRemainsUnchanged()

        var committedMutationCount = 0
        account.messages.readMessageDurableMutationObserverForTests = { event in
            guard event.primary == "incoming-last",
                  event.phase == .committed else {
                return
            }
            committedMutationCount += 1
        }
        let handoff = controller.recordReadVisiblePresentationReceiptHandoff()
        controller.enqueuePendingReadStateRetry(for: handoff)
        drainMainQueue(description: "ordinary receipt resample")

        let chat = try storedChat()
        XCTAssertEqual(chat.syncUnreadCount, 0)
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(chat.unread, 0)
        XCTAssertEqual(chat.lastReadId, "200")
        XCTAssertTrue(try storedMessage(primary: "incoming-last").isRead)
        XCTAssertTrue(controller.messagesToReadObserver.value.isEmpty)
        XCTAssertEqual(committedMutationCount, 1)

        controller.enqueuePendingReadStateRetry(for: handoff)
        drainMainQueue(description: "duplicate ordinary receipt resample")
        XCTAssertEqual(committedMutationCount, 1)
    }

    @MainActor
    func testArchiveCommitResamplesVisibleUnreadAfterOpeningRetryWasBlocked() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "read.archive-commit"))
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)
        controller.archiveWindowState = .skeleton(reason: .opening, target: .latest)
        let handoff = controller.recordReadVisiblePresentationReceiptHandoff()
        controller.enqueuePendingReadStateRetry(for: handoff)
        drainMainQueue(description: "opening retry blocked")
        try assertUnreadLastMessageRemainsUnchanged()

        // The committed timeline has become available to the presentation.
        controller.archiveWindowState = nil
        controller.isChatDatasourceStructuralTransactionActive = true
        controller.finishChatDatasourceStructuralTransaction()
        drainMainQueue(description: "verified archive read retry")

        XCTAssertEqual(try storedChat().syncUnreadCount, 0)
        XCTAssertTrue(try storedMessage(primary: "incoming-last").isRead)
    }

    @MainActor
    func testEndingAnchorNavigationResamplesVisibleUnread() throws {
        let account = Account(jid: owner, queue: DispatchQueue(label: "read.anchor-terminal"))
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false)
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)
        controller.pendingOpenMessageRequest = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "100")
        let handoff = controller.recordReadVisiblePresentationReceiptHandoff()
        controller.enqueuePendingReadStateRetry(for: handoff)
        drainMainQueue(description: "anchor retry blocked")
        try assertUnreadLastMessageRemainsUnchanged()

        controller.clearSuppressedOpenMessageRequestState()
        drainMainQueue(description: "anchor terminal read retry")

        XCTAssertEqual(try storedChat().syncUnreadCount, 0)
        XCTAssertTrue(try storedMessage(primary: "incoming-last").isRead)
    }

    @MainActor
    func testNavigationTransitionCompletionResamplesVisibleOrdinaryRowAfterReceipt()
        throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(
                label: "ChatViewportReadBoundaryTests.ordinary.transition-handoff"
            )
        )
        AccountManager.shared.users.append(account)
        try seedUnreadChat()
        let controller = makeController()
        _ = configureReadGeometry(
            for: controller,
            primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200",
            sentDate: Date(timeIntervalSince1970: 200),
            usesDetachedTimeline: false
        )
        _ = try openReadTargetInProductionTimelineSession(
            for: controller,
            primary: "incoming-last"
        )
        controller.isNavigationTransitionActive = true
        controller.readVisiblePresentationSnapshotProvider = { [weak controller] in
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: true,
                isTransitionActive:
                    controller?.isNavigationTransitionActive ?? true
            )
        }

        var committedMutationCount = 0
        account.messages.readMessageDurableMutationObserverForTests = { event in
            guard event.primary == "incoming-last",
                  event.phase == .committed else {
                return
            }
            committedMutationCount += 1
        }
        let handoff = controller.recordReadVisiblePresentationReceiptHandoff()
        controller.enqueuePendingReadStateRetry(for: handoff)
        drainMainQueue(description: "transition-blocked receipt retry")

        try assertUnreadLastMessageRemainsUnchanged()
        XCTAssertEqual(committedMutationCount, 0)
        XCTAssertTrue(controller.messagesToReadObserver.value.isEmpty)

        controller.completeNavigationTransitionDeferral(cancelled: false)
        drainMainQueue(description: "navigation transition read retry")

        let chat = try storedChat()
        XCTAssertEqual(chat.syncUnreadCount, 0)
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(chat.unread, 0)
        XCTAssertEqual(chat.lastReadId, "200")
        XCTAssertTrue(try storedMessage(primary: "incoming-last").isRead)
        XCTAssertEqual(committedMutationCount, 1)

        controller.completeNavigationTransitionDeferral(cancelled: false)
        drainMainQueue(description: "duplicate navigation transition terminal")
        XCTAssertEqual(committedMutationCount, 1)
    }

    @MainActor
    func testPresentationReceiptHandoffReplacesOutstandingMentionWakeupAndCommitsOnce()
        throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(
                label: "ChatViewportReadBoundaryTests.mention.presentation-handoff"
            )
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: true
            )
        }
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        // A pre-receipt attempt may still own this slot while its callback is
        // being consumed or cancelled. The appearance receipt must publish a
        // fresh wakeup instead of treating non-nil as proof of future work.
        let outstandingPreReceiptWakeup = DispatchWorkItem {}
        controller.visibleUnreadMentionReconciliationWorkItem =
            outstandingPreReceiptWakeup

        let committed = expectation(
            description: "presentation handoff commits the pending mention"
        )
        var firstPersistentMutationCount = 0
        var terminalOutcomes: [Bool] = []
        controller.visibleMentionReadAfterFirstPersistentMutationBarrierForTests = {
            firstPersistentMutationCount += 1
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            terminalOutcomes.append(didCommit)
            committed.fulfill()
        }

        let firstHandoff = controller
            .recordReadVisiblePresentationReceiptHandoff()
        let duplicateHandoff = controller
            .recordReadVisiblePresentationReceiptHandoff()

        XCTAssertTrue(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt
        )
        let beforeFreshWakeupRealm = try WRealm.safe()
        XCTAssertFalse(try XCTUnwrap(beforeFreshWakeupRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertFalse(try XCTUnwrap(beforeFreshWakeupRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        XCTAssertEqual(firstPersistentMutationCount, 0)
        XCTAssertFalse(outstandingPreReceiptWakeup.isCancelled)
        XCTAssertTrue(
            controller.visibleUnreadMentionReconciliationWorkItem ===
                outstandingPreReceiptWakeup
        )

        controller.enqueuePendingReadStateRetry(for: firstHandoff)
        controller.enqueuePendingReadStateRetry(for: duplicateHandoff)
        wait(for: [committed], timeout: 2)

        let realm = try WRealm.safe()
        realm.refresh()
        XCTAssertTrue(try XCTUnwrap(realm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertTrue(try XCTUnwrap(realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        XCTAssertTrue(outstandingPreReceiptWakeup.isCancelled)
        XCTAssertEqual(firstPersistentMutationCount, 1)
        XCTAssertEqual(terminalOutcomes, [true])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.inFlightFlushCount,
            0
        )
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)
        XCTAssertNil(controller.readVisibleStableLayoutRetryWorkItem)
    }

    @MainActor
    func testSupersededPresentationReceiptHandoffCannotWakeLaterGeneration()
        throws {
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: true
            )
        }
        let candidate = ChatPendingMentionReadCandidate(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        controller.readVisiblePresentationCoordinator.enqueue([candidate])

        let staleHandoff = controller
            .recordReadVisiblePresentationReceiptHandoff()

        controller.readVisiblePresentationCoordinator.invalidatePresentation()
        controller.readVisiblePresentationCoordinator.enqueue([candidate])
        controller.readVisiblePresentationCoordinator.recordPresentationReceipt()
        let laterGenerationWakeup = DispatchWorkItem {}
        controller.visibleUnreadMentionReconciliationWorkItem =
            laterGenerationWakeup
        controller.enqueuePendingReadStateRetry(for: staleHandoff)

        let staleHandoffTurnDrained = expectation(
            description: "superseded receipt handoff main turn drained"
        )
        DispatchQueue.main.async {
            staleHandoffTurnDrained.fulfill()
        }
        wait(for: [staleHandoffTurnDrained], timeout: 1)

        let realm = try WRealm.safe()
        XCTAssertFalse(try XCTUnwrap(realm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertFalse(try XCTUnwrap(realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        XCTAssertFalse(laterGenerationWakeup.isCancelled)
        XCTAssertTrue(
            controller.visibleUnreadMentionReconciliationWorkItem ===
                laterGenerationWakeup
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.inFlightFlushCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )

        laterGenerationWakeup.cancel()
        controller.visibleUnreadMentionReconciliationWorkItem = nil
        controller.readVisiblePresentationCoordinator.invalidatePresentation()
    }

    func testInvalidationAfterMentionFlushCaptureBeforeRealmCommitProducesZeroReadMutations() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.invalidated")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        let layout = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        _ = layout
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let permitBoundaryEntered = expectation(description: "flush captured before commit permit")
        let staleWorkFinished = expectation(description: "stale mutation rejected")
        let releasePermitBoundary = DispatchSemaphore(value: 0)
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        controller.visibleMentionReadCommitBarrierForTests = {
            permitBoundaryEntered.fulfill()
            XCTAssertEqual(releasePermitBoundary.wait(timeout: .now() + 2), .success)
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            linkedReadMessageCount += 1
        }
        controller.visibleMentionReadUIRefreshForTests = {
            uiRefreshCount += 1
        }
        controller.visibleMentionReadRetryForTests = {
            retryCount += 1
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            XCTAssertFalse(didCommit)
            staleWorkFinished.fulfill()
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [permitBoundaryEntered], timeout: 1)

        controller.readVisiblePresentationCoordinator.invalidatePresentation()
        releasePermitBoundary.signal()
        wait(for: [staleWorkFinished], timeout: 2)

        let realm = try WRealm.safe()
        let notification = try XCTUnwrap(
            realm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            )
        )
        let message = try XCTUnwrap(
            realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            )
        )
        let chat = try XCTUnwrap(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .group
                )
            )
        )

        XCTAssertFalse(notification.isRead)
        XCTAssertTrue(notification.shouldShow)
        XCTAssertEqual(notification.mentionLinkStatus, .resolved)
        XCTAssertFalse(message.isRead)
        XCTAssertEqual(message.state, .deliver)
        XCTAssertLessThanOrEqual(message.readDate, 1)
        XCTAssertEqual(chat.syncUnreadCount, 1)
        XCTAssertEqual(chat.unread, 1)
        XCTAssertEqual(chat.lastReadId, "100")
        XCTAssertEqual(chat.mentionId, "200")
        XCTAssertNil(chat.displayedId)
        XCTAssertEqual(linkedReadMessageCount, 0)
        XCTAssertEqual(uiRefreshCount, 0)
        XCTAssertEqual(retryCount, 0)
        XCTAssertEqual(controller.readVisiblePresentationCoordinator.successfulFlushCount, 0)
        XCTAssertEqual(controller.readVisiblePresentationCoordinator.pendingCandidateCount, 0)
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)
    }

    func testBackgroundAfterMentionFlushCaptureSuspendsWithoutMutationAndCommitsOnceAfterForegroundReceipt() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.background")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let firstPermitBoundaryEntered = expectation(
            description: "captured flush reaches pre-permit boundary"
        )
        let suspendedFlushRejected = expectation(
            description: "background-revoked flush is rejected"
        )
        let foregroundFlushCommitted = expectation(
            description: "preserved candidate commits after foreground receipt"
        )
        let releaseFirstPermitBoundary = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var barrierVisitCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadCommitBarrierForTests = {
            observationLock.lock()
            barrierVisitCount += 1
            let shouldSuspendAtThisBoundary = barrierVisitCount == 1
            observationLock.unlock()
            guard shouldSuspendAtThisBoundary else {
                return
            }
            firstPermitBoundaryEntered.fulfill()
            XCTAssertEqual(
                releaseFirstPermitBoundary.wait(timeout: .now() + 2),
                .success
            )
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadRetryForTests = {
            observationLock.lock()
            retryCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                foregroundFlushCommitted.fulfill()
            } else {
                suspendedFlushRejected.fulfill()
            }
        }

        let generationBeforeBackground =
            controller.readVisiblePresentationCoordinator.generation
        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [firstPermitBoundaryEntered], timeout: 1)

        controller.handleApplicationDidEnterBackground()
        let suspendedGeneration =
            controller.readVisiblePresentationCoordinator.generation
        XCTAssertEqual(suspendedGeneration, generationBeforeBackground &+ 1)
        XCTAssertFalse(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1,
            "background suspension must requeue the captured candidate"
        )

        controller.handleApplicationDidEnterBackground()
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.generation,
            suspendedGeneration,
            "repeated background notifications must be idempotent"
        )
        controller.readVisiblePresentationCoordinator.recordPresentationReceipt()
        XCTAssertFalse(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt,
            "viewDidAppear-style receipt recording must not bypass suspension"
        )

        releaseFirstPermitBoundary.signal()
        wait(for: [suspendedFlushRejected], timeout: 2)

        do {
            let realm = try WRealm.safe()
            let notification = try XCTUnwrap(
                realm.object(
                    ofType: NotificationStorageItem.self,
                    forPrimaryKey: "mention-notification"
                )
            )
            let message = try XCTUnwrap(
                realm.object(
                    ofType: MessageStorageItem.self,
                    forPrimaryKey: "mention-message"
                )
            )
            let chat = try XCTUnwrap(
                realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: jid,
                        owner: owner,
                        conversationType: .group
                    )
                )
            )

            XCTAssertFalse(notification.isRead)
            XCTAssertTrue(notification.shouldShow)
            XCTAssertEqual(notification.mentionLinkStatus, .resolved)
            XCTAssertFalse(message.isRead)
            XCTAssertEqual(message.state, .deliver)
            XCTAssertLessThanOrEqual(message.readDate, 1)
            XCTAssertEqual(chat.syncUnreadCount, 1)
            XCTAssertEqual(chat.unread, 1)
            XCTAssertEqual(chat.lastReadId, "100")
            XCTAssertEqual(chat.mentionId, "200")
            XCTAssertNil(chat.displayedId)
        }

        observationLock.lock()
        let suspendedLinkedReadCount = linkedReadMessageCount
        let suspendedUIRefreshCount = uiRefreshCount
        let suspendedRetryCount = retryCount
        let suspendedTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(suspendedLinkedReadCount, 0)
        XCTAssertEqual(suspendedUIRefreshCount, 0)
        XCTAssertEqual(suspendedRetryCount, 0)
        XCTAssertEqual(suspendedTerminalOutcomes, [false])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )

        let structurallyRejectedResumeProcessed = expectation(
            description: "foreground without structural destination stays suspended"
        )
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: false
            )
        }
        controller.didBecomeActive()
        DispatchQueue.main.async {
            structurallyRejectedResumeProcessed.fulfill()
        }
        wait(for: [structurallyRejectedResumeProcessed], timeout: 1)
        XCTAssertFalse(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )

        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(
                isTopNavigationDestination: true
            )
        }
        controller.didBecomeActive()
        wait(for: [foregroundFlushCommitted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        let finalNotification = try XCTUnwrap(
            finalRealm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            )
        )
        let finalMessage = try XCTUnwrap(
            finalRealm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            )
        )
        let finalChat = try XCTUnwrap(
            finalRealm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .group
                )
            )
        )

        XCTAssertTrue(finalNotification.isRead)
        XCTAssertTrue(finalMessage.isRead)
        XCTAssertEqual(finalMessage.state, .read)
        XCTAssertGreaterThan(finalMessage.readDate, 1)
        XCTAssertEqual(finalChat.syncUnreadCount, 0)
        XCTAssertEqual(finalChat.unread, 0)
        XCTAssertEqual(finalChat.lastReadId, "200")
        XCTAssertNil(finalChat.mentionId)

        observationLock.lock()
        let finalBarrierVisitCount = barrierVisitCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalRetryCount = retryCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalBarrierVisitCount, 2)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalRetryCount, 0)
        XCTAssertEqual(finalTerminalOutcomes, [false, true])
        XCTAssertTrue(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)
    }

    func testBackgroundAfterMentionPermitClaimBeforeFirstRealmMutationRevokesWithoutEffectsAndReplaysOnce() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.post-claim")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let claimedPermitBoundaryEntered = expectation(
            description: "permit claimed before first Realm mutation"
        )
        let revokedFlushRejected = expectation(
            description: "post-claim flush rejected before mutation"
        )
        let foregroundFlushCommitted = expectation(
            description: "post-claim candidate replays once in foreground"
        )
        let releaseClaimedPermitBoundary = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var postClaimVisitCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadPostClaimBarrierForTests = {
            observationLock.lock()
            postClaimVisitCount += 1
            let shouldSuspendAtThisBoundary = postClaimVisitCount == 1
            observationLock.unlock()
            guard shouldSuspendAtThisBoundary else {
                return
            }
            claimedPermitBoundaryEntered.fulfill()
            XCTAssertEqual(
                releaseClaimedPermitBoundary.wait(timeout: .now() + 2),
                .success
            )
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadRetryForTests = {
            observationLock.lock()
            retryCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                foregroundFlushCommitted.fulfill()
            } else {
                revokedFlushRejected.fulfill()
            }
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [claimedPermitBoundaryEntered], timeout: 1)

        controller.handleApplicationDidEnterBackground()
        XCTAssertFalse(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )
        releaseClaimedPermitBoundary.signal()
        wait(for: [revokedFlushRejected], timeout: 2)

        do {
            let realm = try WRealm.safe()
            let notification = try XCTUnwrap(
                realm.object(
                    ofType: NotificationStorageItem.self,
                    forPrimaryKey: "mention-notification"
                )
            )
            let message = try XCTUnwrap(
                realm.object(
                    ofType: MessageStorageItem.self,
                    forPrimaryKey: "mention-message"
                )
            )
            XCTAssertFalse(notification.isRead)
            XCTAssertTrue(notification.shouldShow)
            XCTAssertFalse(message.isRead)
            XCTAssertEqual(message.state, .deliver)
            XCTAssertLessThanOrEqual(message.readDate, 1)
        }

        observationLock.lock()
        let suspendedLinkedReadCount = linkedReadMessageCount
        let suspendedUIRefreshCount = uiRefreshCount
        let suspendedRetryCount = retryCount
        let suspendedTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(suspendedLinkedReadCount, 0)
        XCTAssertEqual(suspendedUIRefreshCount, 0)
        XCTAssertEqual(suspendedRetryCount, 0)
        XCTAssertEqual(suspendedTerminalOutcomes, [false])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )

        controller.didBecomeActive()
        wait(for: [foregroundFlushCommitted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        let finalNotification = try XCTUnwrap(
            finalRealm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            )
        )
        let finalMessage = try XCTUnwrap(
            finalRealm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            )
        )
        XCTAssertTrue(finalNotification.isRead)
        XCTAssertTrue(finalMessage.isRead)
        XCTAssertEqual(finalMessage.state, .read)

        observationLock.lock()
        let finalPostClaimVisitCount = postClaimVisitCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalRetryCount = retryCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalPostClaimVisitCount, 2)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalRetryCount, 0)
        XCTAssertEqual(finalTerminalOutcomes, [false, true])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
    }

    func testBackgroundAfterFirstRealmMutationCompletesOnceWithoutForegroundReplay() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.started")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let firstRealmMutationApplied = expectation(
            description: "first Realm mutation wins linearization"
        )
        let startedFlushFinished = expectation(
            description: "started transaction completes while presentation is suspended"
        )
        let foregroundResumeProcessed = expectation(
            description: "foreground resume processed without replay"
        )
        let releaseStartedTransaction = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var firstMutationBarrierCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadAfterFirstPersistentMutationBarrierForTests = {
            observationLock.lock()
            firstMutationBarrierCount += 1
            observationLock.unlock()
            firstRealmMutationApplied.fulfill()
            XCTAssertEqual(
                releaseStartedTransaction.wait(timeout: .now() + 2),
                .success
            )
        }
        controller.visibleMentionReadBackgroundSuspendedForTests = {
            releaseStartedTransaction.signal()
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadRetryForTests = {
            observationLock.lock()
            retryCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            startedFlushFinished.fulfill()
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [firstRealmMutationApplied], timeout: 1)

        controller.handleApplicationDidEnterBackground()
        wait(for: [startedFlushFinished], timeout: 2)

        let backgroundRealm = try WRealm.safe()
        backgroundRealm.refresh()
        let backgroundNotification = try XCTUnwrap(
            backgroundRealm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            )
        )
        let backgroundMessage = try XCTUnwrap(
            backgroundRealm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            )
        )
        XCTAssertTrue(backgroundNotification.isRead)
        XCTAssertTrue(backgroundMessage.isRead)
        XCTAssertEqual(backgroundMessage.state, .read)
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0,
            "a flush that won the first-mutation boundary must not be requeued"
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )

        controller.didBecomeActive()
        DispatchQueue.main.async {
            foregroundResumeProcessed.fulfill()
        }
        wait(for: [foregroundResumeProcessed], timeout: 1)
        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        controller.retryPendingVisibleUnreadMentionReconciliation()

        observationLock.lock()
        let finalFirstMutationBarrierCount = firstMutationBarrierCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalRetryCount = retryCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalFirstMutationBarrierCount, 1)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 0)
        XCTAssertEqual(finalRetryCount, 0)
        XCTAssertEqual(finalTerminalOutcomes, [true])
        XCTAssertTrue(
            controller.readVisiblePresentationCoordinator.hasPresentationReceipt
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)
    }

    func testMissingMentionNotificationCompletesAsNoOpWithoutDeclaringPersistentMutation() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.no-op")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        let seedRealm = try WRealm.safe()
        try seedRealm.write {
            if let notification = seedRealm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            ) {
                seedRealm.delete(notification)
            }
        }
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let noOpCompleted = expectation(
            description: "missing notification resolves as terminal no-op"
        )
        var firstPersistentMutationCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        controller.visibleMentionReadAfterFirstPersistentMutationBarrierForTests = {
            firstPersistentMutationCount += 1
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            linkedReadMessageCount += 1
        }
        controller.visibleMentionReadUIRefreshForTests = {
            uiRefreshCount += 1
        }
        controller.visibleMentionReadTerminalForTests = { succeeded in
            XCTAssertTrue(succeeded)
            noOpCompleted.fulfill()
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [noOpCompleted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        let message = try XCTUnwrap(
            finalRealm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            )
        )
        let chat = try XCTUnwrap(
            finalRealm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .group
                )
            )
        )
        XCTAssertFalse(message.isRead)
        XCTAssertEqual(message.state, .deliver)
        XCTAssertEqual(chat.syncUnreadCount, 1)
        XCTAssertEqual(chat.unread, 1)
        XCTAssertEqual(chat.lastReadId, "100")
        XCTAssertEqual(chat.mentionId, "200")
        XCTAssertEqual(firstPersistentMutationCount, 0)
        XCTAssertEqual(linkedReadMessageCount, 0)
        XCTAssertEqual(uiRefreshCount, 0)
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0,
            "a provably absent stale notification is consumed as a terminal no-op"
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
    }

    func testMentionTargetLeavesMeaningfulViewportAfterFlushCaptureBeforeRealmMutationProducesZeroReadEffects() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.geometry")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        let layout = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let capturedBeforeGeometryAdmission = expectation(
            description: "mention flush captured before current geometry admission"
        )
        let offscreenFlushRejected = expectation(
            description: "offscreen captured flush is rejected without mutation"
        )
        let visibleRetryCommitted = expectation(
            description: "later genuinely visible sample commits once"
        )
        let releaseCapturedFlush = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var captureCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadCommitBarrierForTests = {
            observationLock.lock()
            captureCount += 1
            let shouldPause = captureCount == 1
            observationLock.unlock()
            guard shouldPause else {
                return
            }
            capturedBeforeGeometryAdmission.fulfill()
            XCTAssertEqual(releaseCapturedFlush.wait(timeout: .now() + 2), .success)
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadRetryForTests = {
            observationLock.lock()
            retryCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                visibleRetryCommitted.fulfill()
            } else {
                offscreenFlushRejected.fulfill()
            }
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [capturedBeforeGeometryAdmission], timeout: 1)

        let targetIndexPath = IndexPath(item: 0, section: 0)
        layout.frames[targetIndexPath] = CGRect(x: 0, y: 95, width: 320, height: 80)
        layout.invalidateLayout()
        releaseCapturedFlush.signal()
        wait(for: [offscreenFlushRejected], timeout: 2)

        do {
            let realm = try WRealm.safe()
            let notification = try XCTUnwrap(
                realm.object(
                    ofType: NotificationStorageItem.self,
                    forPrimaryKey: "mention-notification"
                )
            )
            let message = try XCTUnwrap(
                realm.object(
                    ofType: MessageStorageItem.self,
                    forPrimaryKey: "mention-message"
                )
            )
            let chat = try XCTUnwrap(
                realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: jid,
                        owner: owner,
                        conversationType: .group
                    )
                )
            )
            XCTAssertFalse(notification.isRead)
            XCTAssertTrue(notification.shouldShow)
            XCTAssertFalse(message.isRead)
            XCTAssertEqual(message.state, .deliver)
            XCTAssertLessThanOrEqual(message.readDate, 1)
            XCTAssertEqual(chat.syncUnreadCount, 1)
            XCTAssertEqual(chat.unread, 1)
            XCTAssertEqual(chat.lastReadId, "100")
            XCTAssertEqual(chat.mentionId, "200")
            XCTAssertNil(chat.displayedId)
        }

        observationLock.lock()
        let rejectedCaptureCount = captureCount
        let rejectedLinkedReadCount = linkedReadMessageCount
        let rejectedUIRefreshCount = uiRefreshCount
        let rejectedRetryCount = retryCount
        let rejectedTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(rejectedCaptureCount, 1)
        XCTAssertEqual(rejectedLinkedReadCount, 0)
        XCTAssertEqual(rejectedUIRefreshCount, 0)
        XCTAssertEqual(rejectedRetryCount, 0, "geometry rejection must not busy-retry")
        XCTAssertEqual(rejectedTerminalOutcomes, [false])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1,
            "the unread mention remains eligible for a later visible sample"
        )
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)

        layout.frames[targetIndexPath] = CGRect(x: 0, y: 20, width: 320, height: 80)
        layout.invalidateLayout()
        controller.retryPendingVisibleUnreadMentionReconciliation()
        wait(for: [visibleRetryCommitted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)

        observationLock.lock()
        let finalCaptureCount = captureCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalRetryCount = retryCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalCaptureCount, 2)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalRetryCount, 0)
        XCTAssertEqual(finalTerminalOutcomes, [false, true])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
    }

    func testSamePrimaryReplacementAfterMentionFlushCaptureCannotAuthorizeOldFlush() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.identity")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        _ = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        let originalRow = try XCTUnwrap(controller.datasource.first)
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let capturedBeforeIdentityAdmission = expectation(
            description: "mention flush captured with original row identity"
        )
        let replacementRejected = expectation(
            description: "same-primary replacement cannot authorize old flush"
        )
        let restoredOriginalCommitted = expectation(
            description: "restored original logical row commits once"
        )
        let releaseCapturedFlush = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var captureCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadCommitBarrierForTests = {
            observationLock.lock()
            captureCount += 1
            let shouldPause = captureCount == 1
            observationLock.unlock()
            guard shouldPause else {
                return
            }
            capturedBeforeIdentityAdmission.fulfill()
            XCTAssertEqual(releaseCapturedFlush.wait(timeout: .now() + 2), .success)
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                restoredOriginalCommitted.fulfill()
            } else {
                replacementRejected.fulfill()
            }
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [capturedBeforeIdentityAdmission], timeout: 1)

        var replacementRow = originalRow
        replacementRow.messageId = "same-primary-replacement-message-id"
        replacementRow.sentDate = Date(timeIntervalSince1970: 200)
        controller.datasource = [replacementRow]
        releaseCapturedFlush.signal()
        wait(for: [replacementRejected], timeout: 2)

        let rejectedRealm = try WRealm.safe()
        XCTAssertFalse(try XCTUnwrap(rejectedRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertFalse(try XCTUnwrap(rejectedRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        observationLock.lock()
        let rejectedLinkedReadCount = linkedReadMessageCount
        let rejectedUIRefreshCount = uiRefreshCount
        let rejectedTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(rejectedLinkedReadCount, 0)
        XCTAssertEqual(rejectedUIRefreshCount, 0)
        XCTAssertEqual(rejectedTerminalOutcomes, [false])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )

        controller.datasource = [originalRow]
        controller.retryPendingVisibleUnreadMentionReconciliation()
        wait(for: [restoredOriginalCommitted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        observationLock.lock()
        let finalCaptureCount = captureCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalCaptureCount, 2)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalTerminalOutcomes, [false, true])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
    }

    func testMentionTargetLeavesMeaningfulViewportAfterPermitClaimBeforeFirstRealmMutationProducesZeroReadEffects() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.post-claim-geometry")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        let layout = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let permitClaimedBeforeFirstMutation = expectation(
            description: "permit claimed before first Realm mutation"
        )
        let staleClaimRejected = expectation(
            description: "geometry epoch revokes unstarted claimed permit"
        )
        let visibleRetryCommitted = expectation(
            description: "later visible geometry commits exactly once"
        )
        let releaseClaimedPermit = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var postClaimCount = 0
        var firstPersistentMutationCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadPostClaimBarrierForTests = {
            observationLock.lock()
            postClaimCount += 1
            let shouldPause = postClaimCount == 1
            observationLock.unlock()
            guard shouldPause else {
                return
            }
            permitClaimedBeforeFirstMutation.fulfill()
            XCTAssertEqual(releaseClaimedPermit.wait(timeout: .now() + 2), .success)
        }
        controller.visibleMentionReadAfterFirstPersistentMutationBarrierForTests = {
            observationLock.lock()
            firstPersistentMutationCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadRetryForTests = {
            observationLock.lock()
            retryCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                visibleRetryCommitted.fulfill()
            } else {
                staleClaimRejected.fulfill()
            }
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [permitClaimedBeforeFirstMutation], timeout: 1)

        let targetIndexPath = IndexPath(item: 0, section: 0)
        layout.frames[targetIndexPath] = CGRect(x: 0, y: 95, width: 320, height: 80)
        layout.invalidateLayout()
        synchronizeDetachedReadLayout(controller)
        releaseClaimedPermit.signal()
        wait(for: [staleClaimRejected], timeout: 2)

        do {
            let realm = try WRealm.safe()
            let notification = try XCTUnwrap(realm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            ))
            let message = try XCTUnwrap(realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            ))
            let chat = try XCTUnwrap(realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .group
                )
            ))
            XCTAssertFalse(notification.isRead)
            XCTAssertTrue(notification.shouldShow)
            XCTAssertFalse(message.isRead)
            XCTAssertEqual(message.state, .deliver)
            XCTAssertLessThanOrEqual(message.readDate, 1)
            XCTAssertEqual(chat.syncUnreadCount, 1)
            XCTAssertEqual(chat.unread, 1)
            XCTAssertEqual(chat.lastReadId, "100")
            XCTAssertEqual(chat.mentionId, "200")
            XCTAssertNil(chat.displayedId)
        }

        observationLock.lock()
        let rejectedPostClaimCount = postClaimCount
        let rejectedFirstMutationCount = firstPersistentMutationCount
        let rejectedLinkedReadCount = linkedReadMessageCount
        let rejectedUIRefreshCount = uiRefreshCount
        let rejectedRetryCount = retryCount
        let rejectedTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(rejectedPostClaimCount, 1)
        XCTAssertEqual(rejectedFirstMutationCount, 0)
        XCTAssertEqual(rejectedLinkedReadCount, 0)
        XCTAssertEqual(rejectedUIRefreshCount, 0)
        XCTAssertEqual(rejectedRetryCount, 0, "geometry revocation must not busy-retry")
        XCTAssertEqual(rejectedTerminalOutcomes, [false])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)

        layout.frames[targetIndexPath] = CGRect(x: 0, y: 20, width: 320, height: 80)
        layout.invalidateLayout()
        synchronizeDetachedReadLayout(controller)
        controller.retryPendingVisibleUnreadMentionReconciliation()
        wait(for: [visibleRetryCommitted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        observationLock.lock()
        let finalPostClaimCount = postClaimCount
        let finalFirstMutationCount = firstPersistentMutationCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalRetryCount = retryCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalPostClaimCount, 2)
        XCTAssertEqual(finalFirstMutationCount, 1)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalRetryCount, 0)
        XCTAssertEqual(finalTerminalOutcomes, [false, true])
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
    }

    func testPostClaimGeometryChangeThatKeepsTargetMeaningfullyVisibleRetriesOnceAfterStableLayoutReceipt() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.stable-layout")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        let layout = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let firstPermitClaimed = expectation(
            description: "first geometry owns a revocable permit"
        )
        let revokedWorkerFinished = expectation(
            description: "old geometry worker terminates without mutation"
        )
        let stableLayoutCommitted = expectation(
            description: "stable meaningful layout receipt retries exactly once"
        )
        let releaseFirstPermit = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var postClaimCount = 0
        var firstPersistentMutationCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadPostClaimBarrierForTests = {
            observationLock.lock()
            postClaimCount += 1
            let shouldPause = postClaimCount == 1
            observationLock.unlock()
            guard shouldPause else {
                return
            }
            firstPermitClaimed.fulfill()
            XCTAssertEqual(releaseFirstPermit.wait(timeout: .now() + 2), .success)
        }
        controller.visibleMentionReadAfterFirstPersistentMutationBarrierForTests = {
            observationLock.lock()
            firstPersistentMutationCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadRetryForTests = {
            observationLock.lock()
            retryCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                stableLayoutCommitted.fulfill()
            } else {
                revokedWorkerFinished.fulfill()
            }
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [firstPermitClaimed], timeout: 1)

        let targetIndexPath = IndexPath(item: 0, section: 0)
        layout.frames[targetIndexPath] = CGRect(x: 0, y: 10, width: 320, height: 90)
        layout.invalidateLayout()
        synchronizeDetachedReadLayout(controller)
        releaseFirstPermit.signal()
        wait(
            for: [revokedWorkerFinished, stableLayoutCommitted],
            timeout: 2,
            enforceOrder: false
        )

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        observationLock.lock()
        let finalPostClaimCount = postClaimCount
        let finalFirstMutationCount = firstPersistentMutationCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalRetryCount = retryCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalPostClaimCount, 2)
        XCTAssertEqual(finalFirstMutationCount, 1)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalRetryCount, 0, "stable-layout receipt is not a timer retry")
        XCTAssertEqual(finalTerminalOutcomes.filter { !$0 }.count, 1)
        XCTAssertEqual(finalTerminalOutcomes.filter { $0 }.count, 1)
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
        XCTAssertNil(controller.visibleUnreadMentionReconciliationWorkItem)
        XCTAssertNil(controller.readVisibleStableLayoutRetryWorkItem)
    }

    func testPostClaimGeometryRevocationDuringStructuralTransactionRetriesAtStableTerminalWithSameGeometry() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.structural-terminal")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        let layout = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let firstPermitClaimed = expectation(
            description: "first permit claimed before structural geometry change"
        )
        let revokedWorkerFinished = expectation(
            description: "structurally revoked worker terminates"
        )
        let structuralTerminalCommitted = expectation(
            description: "real structural terminal resamples unchanged geometry once"
        )
        let releaseFirstPermit = DispatchSemaphore(value: 0)
        let observationLock = NSLock()
        var postClaimCount = 0
        var firstPersistentMutationCount = 0
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var terminalOutcomes: [Bool] = []

        controller.visibleMentionReadPostClaimBarrierForTests = {
            observationLock.lock()
            postClaimCount += 1
            let shouldPause = postClaimCount == 1
            observationLock.unlock()
            guard shouldPause else {
                return
            }
            firstPermitClaimed.fulfill()
            XCTAssertEqual(releaseFirstPermit.wait(timeout: .now() + 2), .success)
        }
        controller.visibleMentionReadAfterFirstPersistentMutationBarrierForTests = {
            observationLock.lock()
            firstPersistentMutationCount += 1
            observationLock.unlock()
        }
        // Both the ordinary resample and the mention can own the read
        // after a structural commit. Count the durable effect across both.
        account.messages.readMessageDurableMutationObserverForTests = { event in
            guard event.primary == "mention-message", event.phase == .committed else { return }
            observationLock.lock()
            linkedReadMessageCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadUIRefreshForTests = {
            observationLock.lock()
            uiRefreshCount += 1
            observationLock.unlock()
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            observationLock.lock()
            terminalOutcomes.append(didCommit)
            observationLock.unlock()
            if didCommit {
                structuralTerminalCommitted.fulfill()
            } else {
                revokedWorkerFinished.fulfill()
            }
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [firstPermitClaimed], timeout: 1)

        controller.isChatDatasourceStructuralTransactionActive = true
        let targetIndexPath = IndexPath(item: 0, section: 0)
        layout.frames[targetIndexPath] = CGRect(x: 0, y: 10, width: 320, height: 90)
        layout.invalidateLayout()
        synchronizeDetachedReadLayout(controller)
        XCTAssertNil(
            controller.readVisibleStableLayoutRetryWorkItem,
            "a structurally blocked layout must not schedule a retry"
        )
        releaseFirstPermit.signal()
        wait(for: [revokedWorkerFinished], timeout: 2)

        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            0
        )
        controller.finishChatDatasourceStructuralTransaction()
        wait(for: [structuralTerminalCommitted], timeout: 2)

        let finalRealm = try WRealm.safe()
        finalRealm.refresh()
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: "mention-notification"
        )).isRead)
        XCTAssertTrue(try XCTUnwrap(finalRealm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "mention-message"
        )).isRead)
        observationLock.lock()
        let finalPostClaimCount = postClaimCount
        let finalFirstMutationCount = firstPersistentMutationCount
        let finalLinkedReadCount = linkedReadMessageCount
        let finalUIRefreshCount = uiRefreshCount
        let finalTerminalOutcomes = terminalOutcomes
        observationLock.unlock()
        XCTAssertEqual(finalPostClaimCount, 2)
        XCTAssertEqual(finalFirstMutationCount, 1)
        XCTAssertEqual(finalLinkedReadCount, 1)
        XCTAssertEqual(finalUIRefreshCount, 1)
        XCTAssertEqual(finalTerminalOutcomes.filter { !$0 }.count, 1)
        XCTAssertEqual(finalTerminalOutcomes.filter { $0 }.count, 1)
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.successfulFlushCount,
            1
        )
        XCTAssertEqual(
            controller.readVisiblePresentationCoordinator.pendingCandidateCount,
            0
        )
        XCTAssertNil(controller.readVisibleStableLayoutRetryWorkItem)
    }

    func testCurrentVisibleMentionFlushCommitsExactlyOnceAcrossCompletionCallbacks() throws {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ChatViewportReadBoundaryTests.mention.current")
        )
        AccountManager.shared.users.append(account)
        let controller = makeController(conversationType: .group)
        let layout = configureReadGeometry(
            for: controller,
            primary: "mention-message",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        _ = layout
        try seedUnreadMention(
            notificationPrimary: "mention-notification",
            messagePrimary: "mention-message"
        )
        authorizeReadVisiblePresentation(controller)
        controller.readVisiblePresentationCoordinator.enqueue([
            ChatPendingMentionReadCandidate(
                notificationPrimary: "mention-notification",
                messagePrimary: "mention-message"
            )
        ])

        let committed = expectation(description: "current mention committed")
        var linkedReadMessageCount = 0
        var uiRefreshCount = 0
        var retryCount = 0
        var terminalCount = 0
        controller.visibleMentionReadMessageWillExecuteForTests = { _ in
            linkedReadMessageCount += 1
        }
        controller.visibleMentionReadUIRefreshForTests = {
            uiRefreshCount += 1
        }
        controller.visibleMentionReadRetryForTests = {
            retryCount += 1
        }
        controller.visibleMentionReadTerminalForTests = { didCommit in
            XCTAssertTrue(didCommit)
            terminalCount += 1
            committed.fulfill()
        }

        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        wait(for: [committed], timeout: 2)
        controller.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        controller.retryPendingVisibleUnreadMentionReconciliation()

        let realm = try WRealm.safe()
        realm.refresh()
        let notification = try XCTUnwrap(
            realm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: "mention-notification"
            )
        )
        let message = try XCTUnwrap(
            realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: "mention-message"
            )
        )
        let chat = try XCTUnwrap(
            realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: .group
                )
            )
        )

        XCTAssertTrue(notification.isRead)
        XCTAssertTrue(message.isRead)
        XCTAssertEqual(message.state, .read)
        XCTAssertGreaterThan(message.readDate, 1)
        XCTAssertEqual(chat.syncUnreadCount, 0)
        XCTAssertEqual(chat.unread, 0)
        XCTAssertEqual(chat.lastReadId, "200")
        XCTAssertNil(chat.mentionId)
        XCTAssertEqual(linkedReadMessageCount, 1)
        XCTAssertEqual(uiRefreshCount, 1)
        XCTAssertEqual(retryCount, 0)
        XCTAssertEqual(terminalCount, 1)
        XCTAssertEqual(controller.readVisiblePresentationCoordinator.successfulFlushCount, 1)
        XCTAssertEqual(controller.readVisiblePresentationCoordinator.pendingCandidateCount, 0)
    }

    func testViewportReadBoundaryRejectsSliverUntilTargetIsMeaningfullyVisible() throws {
        let controller = makeController()
        let layout = configureReadGeometry(
            for: controller,
            primary: "incoming-visible",
            frame: CGRect(x: 0, y: 90, width: 320, height: 80)
        )
        authorizeReadVisiblePresentation(controller)
        let targetIndexPath = IndexPath(item: 0, section: 0)
        let sliverGeometry = try XCTUnwrap(
            controller.readVisibleRowGeometryDiagnosticsForTesting(
                at: targetIndexPath
            )
        )

        XCTAssertEqual(sliverGeometry.itemFrame, CGRect(x: 0, y: 90, width: 320, height: 80))
        XCTAssertEqual(sliverGeometry.viewport, CGRect(x: 0, y: 0, width: 320, height: 100))
        XCTAssertEqual(sliverGeometry.intersection, CGRect(x: 0, y: 90, width: 320, height: 10))
        XCTAssertEqual(sliverGeometry.requiredWidth, 44)
        XCTAssertEqual(sliverGeometry.requiredHeight, 44)
        XCTAssertFalse(sliverGeometry.isMeaningfullyVisible)
        XCTAssertEqual(sliverGeometry.messageIdentity?.primary, "incoming-visible")

        XCTAssertFalse(
            controller.advanceReadBoundaryFromVisibleMessages(
                indexPaths: [targetIndexPath]
            )
        )
        XCTAssertTrue(controller.messagesToReadObserver.value.isEmpty)

        layout.frames[targetIndexPath] = CGRect(x: 0, y: 40, width: 320, height: 80)
        layout.invalidateLayout()
        controller.messagesCollectionView.layoutIfNeeded()
        let meaningfulGeometry = try XCTUnwrap(
            controller.readVisibleRowGeometryDiagnosticsForTesting(
                at: targetIndexPath
            )
        )

        XCTAssertEqual(meaningfulGeometry.itemFrame, CGRect(x: 0, y: 40, width: 320, height: 80))
        XCTAssertEqual(meaningfulGeometry.viewport, sliverGeometry.viewport)
        XCTAssertEqual(meaningfulGeometry.intersection, CGRect(x: 0, y: 40, width: 320, height: 60))
        XCTAssertEqual(meaningfulGeometry.requiredHeight, 44)
        XCTAssertTrue(meaningfulGeometry.isMeaningfullyVisible)
        XCTAssertEqual(
            meaningfulGeometry.messageIdentity,
            sliverGeometry.messageIdentity,
            "the same realized presentation identity must cross the threshold"
        )

        XCTAssertTrue(
            controller.advanceReadBoundaryFromVisibleMessages(
                indexPaths: [targetIndexPath]
            )
        )
        XCTAssertEqual(controller.messagesToReadObserver.value, ["incoming-visible"])
        XCTAssertFalse(
            controller.advanceReadBoundaryFromVisibleMessages(
                indexPaths: [targetIndexPath]
            ),
            "the already-advanced target must remain idempotent"
        )
    }

    func testViewportReadBoundaryRevalidatesTargetThatLeavesMeaningfulViewportBeforeMutation() {
        let controller = makeController()
        let targetIndexPath = IndexPath(item: 0, section: 0)
        let layout = configureReadGeometry(
            for: controller,
            primary: "incoming-delayed",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80)
        )
        authorizeReadVisiblePresentation(controller)
        var precommitCount = 0
        controller.readBoundaryPrecommitBarrierForTests = { target in
            XCTAssertEqual(target.primary, "incoming-delayed")
            precommitCount += 1
            layout.frames[targetIndexPath] = CGRect(x: 0, y: 95, width: 320, height: 80)
            layout.invalidateLayout()
        }

        XCTAssertFalse(
            controller.advanceReadBoundaryFromVisibleMessages(
                indexPaths: [targetIndexPath]
            )
        )

        XCTAssertEqual(precommitCount, 1)
        XCTAssertTrue(controller.messagesToReadObserver.value.isEmpty)
    }

    private func orderedMessage(
        primary: String,
        orderIndex: Int,
        outgoing: Bool = false,
        isRead: Bool = false,
        isFakeMessage: Bool = false,
        rowKind: ChatVisiblePositionPolicy.RowKind = .message
    ) -> ChatViewportReadBoundaryPolicy.OrderedMessage {
        ChatViewportReadBoundaryPolicy.OrderedMessage(
            primary: primary,
            orderIndex: orderIndex,
            isOutgoing: outgoing,
            isRead: isRead,
            rowKind: rowKind,
            isFakeMessage: isFakeMessage
        )
    }

    private func currentViewportReadBoundaryIndex(
        for controller: ChatViewController
    ) -> Int? {
        let orderedMessages = controller.orderedViewportReadMessages()
        return controller.currentViewportReadBoundaryIndex(in: orderedMessages)
    }

    private func enqueueOrdinaryViewportRead(on controller: ChatViewController) {
        let indexPath = IndexPath(item: 0, section: 0)
        controller.collectionView(
            controller.messagesCollectionView,
            willDisplay: UICollectionViewCell(),
            forItemAt: indexPath
        )
        controller.flushPendingScrollWork()
    }

    func testLiveReceiverRetainsDirectAndForwardedCarbonProvenance() throws {
        let receiver = MessageManager(withOwner: owner, activeStream: false)
        receiver.unsubscribeReceiver()
        defer { receiver.clearQueue(); receiver.unsubscribeReceiver() }
        let inner = try XMPPMessage(xmlString: "<message xmlns='jabber:client' from='\(jid)/ios' to='\(owner)' id='late-origin' type='chat'><body>hello</body><delay xmlns='urn:xmpp:delay' stamp='2026-11-17T09:00:00Z'/></message>")
        receiver.receiveRuntime(inner, liveIncomingConnectionGeneration: 42)
        let direct = try XCTUnwrap(receiver.performMessageQueueSync { receiver.queuedMessages.first })
        XCTAssertEqual(direct.liveIncomingIngressKind, "direct")
        XCTAssertEqual(direct.liveIncomingConnectionGeneration, 42)
        receiver.clearQueue()
        let carbon = try XMPPMessage(xmlString: "<message xmlns='jabber:client' from='\(owner)' to='\(owner)/ios'><received xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='2026-11-17T09:00:00Z'/>\(inner.xmlString)</forwarded></received></message>")
        receiver.receiveCarbonForwarded(carbon, liveIncomingConnectionGeneration: 42)
        let forwarded = try XCTUnwrap(receiver.performMessageQueueSync { receiver.queuedMessages.first })
        XCTAssertEqual(forwarded.liveIncomingIngressKind, "carbon")
        XCTAssertEqual(forwarded.liveIncomingConnectionGeneration, 42)
    }

    func testLateLiveIngressWithUnknownSnapshotMembershipDoesNotGuessCounter() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let prior = try storedMessage(primary: "incoming-last")
        let now = Date()
        let late = makeMessage(primary: "unknown-membership", archivedId: "other-id", date: now.addingTimeInterval(-5))
        late.countsAsRuntimeUnread = true
        late.isLiveIncomingForTimeline = true
        late.liveIncomingConnectionGeneration = 42
        late.liveIncomingIngressKind = "direct"
        try realm.write {
            prior.date = now
            prior.sentDate = now
            prior.isRead = true
            prior.unreadCounterBucket = .none
            chat.syncUnreadCount = 0
            chat.syncSnapshotLastArchiveId = prior.archivedId
            chat.runtimeUnreadCount = 0
            chat.unread = 0
            _ = late.applyMessagePersistence(in: realm, silentNotifications: true)
        }
        let stored = try storedMessage(primary: late.primary)
        XCTAssertFalse(stored.isRead)
        XCTAssertEqual(stored.liveUnreadIngressKind_, "direct")
        XCTAssertTrue(stored.liveUnreadMembershipUnknown)
        XCTAssertEqual(stored.unreadCounterBucket, .none)
        XCTAssertEqual(chat.syncUnreadCount, 0)
        XCTAssertEqual(chat.runtimeUnreadCount, 0)
        XCTAssertEqual(chat.unread, 0)
    }

    func testNewerDirectLiveRowPersistsSourceWithoutInventingUnknownMembership() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let prior = try storedMessage(primary: "incoming-last")
        let now = Date()
        let live = makeMessage(primary: "newer-live-source", archivedId: "source-id", date: now)
        live.countsAsRuntimeUnread = true
        live.isLiveIncomingForTimeline = true
        live.liveIncomingConnectionGeneration = 42
        live.liveIncomingIngressKind = "direct"
        try realm.write {
            prior.date = now.addingTimeInterval(-5)
            prior.sentDate = prior.date
            prior.unreadCounterBucket = .none
            chat.syncUnreadCount = 0
            chat.runtimeUnreadCount = 0
            chat.unread = 0
            _ = live.applyMessagePersistence(in: realm, silentNotifications: true)
        }
        let stored = try storedMessage(primary: live.primary)
        XCTAssertEqual(stored.liveUnreadIngressKind_, "direct")
        XCTAssertFalse(stored.liveUnreadMembershipUnknown)
        XCTAssertEqual(stored.unreadCounterBucket, .runtime)
        XCTAssertEqual(chat.runtimeUnreadCount, 1)
    }

    func testLateIngressWithoutConnectionGenerationDoesNotInventProvenance() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let prior = try storedMessage(primary: "incoming-last")
        let now = Date()
        let late = makeMessage(primary: "unscoped-late", archivedId: "", date: now.addingTimeInterval(-5))
        late.countsAsRuntimeUnread = true
        late.isLiveIncomingForTimeline = true
        late.liveIncomingIngressKind = "direct"
        try realm.write {
            prior.date = now
            prior.sentDate = now
            _ = late.applyMessagePersistence(in: realm, silentNotifications: true)
        }
        let stored = try storedMessage(primary: late.primary)
        XCTAssertFalse(stored.isRead)
        XCTAssertTrue(stored.liveUnreadIngressKind_.isEmpty)
        XCTAssertTrue(stored.liveUnreadMembershipUnknown)
    }

    func testLateLiveRawSnapshotIDCollisionRemainsUnknown() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let chat = try storedChat()
        let prior = try storedMessage(primary: "incoming-last")
        let now = Date()
        let late = makeMessage(primary: "unproven-id-collision", archivedId: "snapshot-last",
                               date: now.addingTimeInterval(-5))
        late.countsAsRuntimeUnread = true
        late.isLiveIncomingForTimeline = true
        late.liveIncomingConnectionGeneration = 42
        late.liveIncomingIngressKind = "carbon"
        try realm.write {
            prior.date = now
            prior.sentDate = now
            chat.syncUnreadCount = 0
            chat.syncSnapshotLastArchiveId = "snapshot-last"
            chat.runtimeUnreadCount = 0
            chat.unread = 0
            _ = late.applyMessagePersistence(in: realm, silentNotifications: true)
        }
        let stored = try storedMessage(primary: late.primary)
        XCTAssertFalse(stored.isRead, "Matching opaque raw IDs without issuer proof do not prove a read")
        XCTAssertEqual(stored.liveUnreadIngressKind_, "carbon")
        XCTAssertTrue(stored.liveUnreadMembershipUnknown)
        XCTAssertEqual(stored.unreadCounterBucket, .none)
        XCTAssertEqual(chat.unread, 0)
    }

    func testRangeReadDoesNotAcknowledgeUnresolvedRowOutsideVisibleTarget() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let unseen = try storedMessage(primary: "incoming-old")
        let target = try storedMessage(primary: "incoming-last")
        let chat = try storedChat()
        try realm.write {
            unseen.liveUnreadIngressKind_ = "direct"
            unseen.liveUnreadMembershipUnknown = true
            unseen.unreadCounterBucket = .none
            unseen.isRead = false
        }
        let syncBefore = chat.syncUnreadCount
        let runtimeBefore = chat.runtimeUnreadCount
        let queue = DispatchQueue(label: "ChatViewportReadBoundaryTests.blocked-range")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        defer { account.messages.updateSendingMessagesTimer?.invalidate() }
        account.messages.readMessage(target.primary, last: false)
        queue.sync {}
        realm.refresh()
        XCTAssertFalse(unseen.isRead)
        XCTAssertFalse(target.isRead)
        XCTAssertEqual(chat.syncUnreadCount, syncBefore)
        XCTAssertEqual(chat.runtimeUnreadCount, runtimeBefore)
        XCTAssertTrue(wire.displayedIDs.isEmpty, "Unseen unresolved rows must not be acknowledged indirectly")
    }

    func testUnresolvedRowInAnotherConversationDoesNotBlockNormalRead() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let target = try storedMessage(primary: "incoming-last")
        let other = makeMessage(primary: "other-peer-unknown", archivedId: "other", date: target.date)
        other.opponent = "other@example.test"
        other.liveUnreadIngressKind_ = "direct"
        other.liveUnreadMembershipUnknown = true
        try realm.write { realm.add(other) }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        manager.readMessage(target.primary, last: false)
        realm.refresh()
        XCTAssertTrue(target.isRead)
        XCTAssertFalse(other.isRead)
    }

    func testOtherConversationTypesKeepTheirNormalRangeRead() throws {
        let realm = try WRealm.safe()
        let unknown = makeMessage(primary: "regular-unknown", archivedId: "regular", date: Date())
        unknown.liveUnreadMembershipUnknown = true
        unknown.liveUnreadIngressKind_ = "direct"
        let types: [ClientSynchronizationManager.ConversationType] = [.group, .omemo]
        let messages = types.enumerated().map { index, type in
            let message = makeMessage(primary: "other-type-\(index)", archivedId: "other-\(index)", date: Date())
            message.conversationType = type
            return message
        }
        try realm.write {
            realm.add(unknown)
            realm.add(messages)
        }
        let manager = MessageManager(withOwner: owner, activeStream: false)
        defer { manager.updateSendingMessagesTimer?.invalidate() }
        for message in messages {
            XCTAssertEqual(manager.readMessage(message.primary, last: false), .committed)
            XCTAssertTrue(message.isRead)
            XCTAssertFalse(message.pendingDeferredDisplayed)
        }
        XCTAssertFalse(unknown.isRead)
    }

    @MainActor
    func testBlockedRangeReadStillReadsOnlyVisibleTargetExactly() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let unseen = try storedMessage(primary: "incoming-old")
        try realm.write {
            unseen.liveUnreadIngressKind_ = "direct"
            unseen.liveUnreadMembershipUnknown = true
            unseen.unreadCounterBucket = .none
            unseen.isRead = false
        }
        let queue = DispatchQueue(label: "ChatViewportReadBoundaryTests.exact-fallback")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        defer { account.messages.updateSendingMessagesTimer?.invalidate() }
        let controller = makeController()
        _ = configureReadGeometry(for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "200", sentDate: Date(timeIntervalSince1970: 200), usesDetachedTimeline: false)
        _ = try openReadTargetInProductionTimelineSession(for: controller, primary: "incoming-last")
        authorizeReadVisiblePresentation(controller)
        let exactCommitted = expectation(description: "visible target committed exactly")
        controller.lateVisibleReadTerminalForTests = { changed in
            if changed { exactCommitted.fulfill() }
        }
        enqueueOrdinaryViewportRead(on: controller)
        XCTAssertTrue(controller.flushPendingVisibleReadTarget())
        wait(for: [exactCommitted], timeout: 5)
        realm.refresh()
        XCTAssertFalse(unseen.isRead)
        let target = try storedMessage(primary: "incoming-last")
        XCTAssertTrue(target.isRead)
        XCTAssertTrue(target.pendingDeferredDisplayed)
        XCTAssertEqual(try storedChat().syncUnreadCount, 1)
        XCTAssertEqual(try storedChat().runtimeUnreadCount, 0)
        queue.sync {}
        XCTAssertTrue(wire.displayedIDs.isEmpty)
    }

    @MainActor
    func testDatasourceMappingPreservesUnknownLiveUnreadForPlanner() throws {
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let item = try storedMessage(primary: "incoming-last")
        try realm.write {
            item.liveUnreadIngressKind_ = "direct"
            item.liveUnreadMembershipUnknown = true
        }
        let controller = makeController()
        controller.loadViewIfNeeded()
        let mapped = controller.mapDataset(dataset: [item.freeze()])
        let row = try XCTUnwrap(mapped.first { $0.primary == item.primary })
        XCTAssertTrue(row.isUnresolvedLiveUnread)
        XCTAssertFalse(row.isRead)
    }

    @MainActor
    func testVisibleLateProvisionalIncomingMarksReadWithoutRegressiveDisplayed() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .normal)
    }

    @MainActor
    func testLateVisibleReadDoesNotCommitAfterPresentationBecomesCovered() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .coverWhileWaitingForWriter)
    }

    @MainActor
    func testLateVisibleReadRetriesAfterBackgroundWithoutScroll() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .backgroundWhileWaitingForWriter)
    }

    @MainActor
    func testLateVisibleReadRetriesAfterOpenErrorOnNextStableEvent() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .openFailureThenStableEvent)
    }

    @MainActor
    func testLateVisibleReadRetriesSkippedRowAfterItBecomesVisible() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .mixedVisibility)
    }

    @MainActor
    func testLateVisibleReadDoesNotSpinWhenMoreThanBatchLimitRemainStale() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .overCapacity)
    }

    @MainActor
    func testLateVisibleReadReplacesHiddenPendingRowsWhileRealmOpens() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .pendingReplacedDuringOpen)
    }

    @MainActor
    func testLateReadDoesNotStartQueuedRetryAfterBackground() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .backgroundBeforeDeferredRetry)
    }

    @MainActor
    func testVisibleUnknownLiveRowIsReadWithoutGuessingSnapshotCount() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .unknownMembership)
    }

    @MainActor
    func testVisibleOverlappingUnreadStaysAccountedUntilProvenAndReadIsIdempotent() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .unresolvedOverlap)
    }

    @MainActor
    func testVisibleUnknownLiveRowWithNoBoundaryUsesExactRead() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .unknownWithoutBoundary)
    }

    @MainActor
    func testUnknownAfterburnWithoutReadTimestampStaysUnread() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .unknownAfterburn)
    }

    @MainActor
    func testUnknownAfterburnWithKnownReadTimestampDoesNotExtendDeadline() throws {
        try exerciseVisibleLateProvisionalIncoming(mode: .unknownKnownAfterburn)
    }

    private enum LateReadMode {
        case normal, coverWhileWaitingForWriter, backgroundWhileWaitingForWriter, openFailureThenStableEvent, mixedVisibility, overCapacity, pendingReplacedDuringOpen, backgroundBeforeDeferredRetry, unknownMembership, unresolvedOverlap, unknownWithoutBoundary, unknownAfterburn, unknownKnownAfterburn
    }

    @MainActor
    private func exerciseVisibleLateProvisionalIncoming(mode: LateReadMode) throws {
        let queue = DispatchQueue(label: "ChatViewportReadBoundaryTests.late-visible")
        let account = Account(jid: owner, queue: queue)
        let wire = ReadMarkerCapturingStream()
        account.xmppStream = wire
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        defer {
            account.messages.updateSendingMessagesTimer?.invalidate()
            account.messages.updateSendingMessagesTimer = nil
        }
        try seedUnreadChat()
        let realm = try WRealm.safe()
        let knownReadTime = Date().timeIntervalSince1970 - 15
        try realm.write {
            let prior = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "incoming-old")!
            prior.date = Date(timeIntervalSince1970: 200)
            prior.sentDate = prior.date
            prior.isRead = true
            prior.state = .read
            let late = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "incoming-last")!
            late.date = Date(timeIntervalSince1970: 100)
            late.sentDate = late.date
            late.archivedId = ""
            late.mamArchiveId = ""
            late.isRead = false
            late.state = .deliver
            if mode == .unknownMembership || mode == .unresolvedOverlap || mode == .unknownWithoutBoundary || mode == .unknownAfterburn || mode == .unknownKnownAfterburn {
                late.unreadCounterBucket = mode == .unresolvedOverlap ? .unresolvedSnapshotOverlap : .none
                late.liveUnreadIngressKind_ = "direct"
                late.liveUnreadMembershipUnknown = true
                if mode == .unknownAfterburn {
                    late.afterburnInterval = 60
                    late.readDate = 0
                    late.burnDate = -1
                    late.autoDeleteExpiresAt = 0
                } else if mode == .unknownKnownAfterburn {
                    late.afterburnInterval = 60
                    late.readDate = knownReadTime
                    late.burnDate = -1
                    late.autoDeleteExpiresAt = 0
                }
                let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey:
                    LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular))!
                chat.runtimeUnreadCount = 0
                chat.unread = chat.syncUnreadCount
            }
            if mode == .mixedVisibility {
                let second = makeMessage(
                    primary: "incoming-second", archivedId: "",
                    date: Date(timeIntervalSince1970: 90), unreadCounterBucket: .runtime
                )
                realm.add(second)
                let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey:
                    LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular))!
                chat.runtimeUnreadCount = 2
                chat.unread = chat.syncUnreadCount + 2
            } else if mode == .overCapacity || mode == .pendingReplacedDuringOpen || mode == .backgroundBeforeDeferredRetry {
                for index in 0..<16 {
                    let message = makeMessage(
                        primary: "incoming-extra-\(index)", archivedId: "",
                        date: Date(timeIntervalSince1970: 80 - Double(index)),
                        unreadCounterBucket: .runtime
                    )
                    realm.add(message)
                }
                let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey:
                    LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular))!
                chat.runtimeUnreadCount = 17
                chat.unread = chat.syncUnreadCount + 17
            }
        }

        let controller = makeController()
        let layout = configureReadGeometry(
            for: controller, primary: "incoming-last",
            frame: CGRect(x: 0, y: 20, width: 320, height: 80),
            archivedId: "", sentDate: Date(timeIntervalSince1970: 100),
            usesDetachedTimeline: false
        )
        let session = try XCTUnwrap(controller.timelineSession)
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "100"))
        let segment = try XCTUnwrap(ArchiveCoverageSegment(
            oldest: cursor, newest: cursor, reachesArchiveStart: true,
            reachesLiveEdge: true, fingerprint: "session:1", isVerified: true
        ))
        _ = try XCTUnwrap(session.installArchiveEngineVerifiedWindow(ArchiveWindowSnapshot(
            messagePrimaryIDs: ["incoming-old"], target: .latest,
            verifiedSegment: segment, coverageGeneration: 1,
            freshnessToken: .sessionMAM(connectionGeneration: 1, queryID: "late-read")
        )))
        if mode != .unknownWithoutBoundary {
            XCTAssertTrue(session.advanceReadBoundary(toPrimary: "incoming-old"))
        }
        let incomingIDs = ["incoming-last"] + (mode == .mixedVisibility ? ["incoming-second"] :
            (mode == .overCapacity || mode == .pendingReplacedDuringOpen || mode == .backgroundBeforeDeferredRetry) ?
                (0..<16).map { "incoming-extra-\($0)" } : [])
        let incoming = try XCTUnwrap(session.admitLiveIncoming(.init(
            conversation: ArchiveConversationKey(owner: owner, jid: jid, conversationType: .regular),
            primaryIDs: incomingIDs, connectionGeneration: 1
        )))
        XCTAssertTrue(incoming.provisionalLiveIncomingPrimaryIDs.contains("incoming-last"))
        XCTAssertFalse(try storedMessage(primary: "incoming-last").isRead)

        controller.datasource = incoming.items.map { item in
            var row = makeDatasource(primary: item.primary, archivedId: item.archivedId, sentDate: item.sentDate)
            row.isUnresolvedLiveUnread = item.liveUnreadMembershipUnknown
            return row
        }
        let lateSection = try XCTUnwrap(incoming.items.firstIndex { $0.primary == "incoming-last" })
        controller.syncCurrentPage(with: ChatDatasetWindow(minIndex: 0, maxIndex: incoming.items.count))
        controller.rebuildScrollResidentMetadata()
        let latePath = IndexPath(item: 0, section: lateSection)
        let secondPath = incoming.items.firstIndex { $0.primary == "incoming-second" }
            .map { IndexPath(item: 0, section: $0) }
        var frames = [latePath: CGRect(x: 0, y: 20, width: 320, height: 80)]
        if let secondPath { frames[secondPath] = CGRect(x: 0, y: 110, width: 320, height: 80) }
        if mode == .overCapacity || mode == .pendingReplacedDuringOpen || mode == .backgroundBeforeDeferredRetry {
            frames.removeAll()
            for (offset, item) in incoming.items.enumerated() where incomingIDs.contains(item.primary) {
                frames[IndexPath(item: 0, section: offset)] = CGRect(
                    x: 0, y: CGFloat(45 * (frames.count + 1)), width: 320, height: 44
                )
            }
        }
        layout.frames = frames
        layout.invalidateLayout()
        controller.messagesCollectionView.reloadData()
        controller.messagesCollectionView.layoutIfNeeded()
        controller.messagesCollectionView.bounds = CGRect(x: 0, y: 0, width: 320,
            height: (mode == .overCapacity || mode == .pendingReplacedDuringOpen || mode == .backgroundBeforeDeferredRetry) ?
                900 : (mode == .mixedVisibility ? 210 : 100))
        controller.messagesCollectionView.contentInset = .zero
        controller.messagesCollectionView.setContentOffset(.zero, animated: false)
        authorizeReadVisiblePresentation(controller)
        XCTAssertTrue(try XCTUnwrap(controller.readVisibleRowGeometryDiagnosticsForTesting(at: latePath)).isMeaningfullyVisible)

        if mode == .backgroundBeforeDeferredRetry {
            controller.readVisibleItemFrameProviderForTests = { frames[$0] }
            controller.messagesCollectionView.layoutIfNeeded()
            let firstCommit = expectation(description: "first batch committed")
            let unexpectedRetry = expectation(description: "no queued retry while backgrounded")
            unexpectedRetry.isInverted = true
            var begins = 0
            controller.lateVisibleReadDidQueueForTests = {
                begins += 1
                if begins == 2 { unexpectedRetry.fulfill() }
            }
            controller.lateVisibleReadTerminalForTests = { [weak controller] changed in
                guard changed else { return }
                _ = controller?.readVisiblePresentationCoordinator.suspendForApplicationBackground()
                firstCommit.fulfill()
            }
            _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: Array(frames.keys))
            wait(for: [firstCommit], timeout: 5)
            wait(for: [unexpectedRetry], timeout: 0.25)
            XCTAssertEqual(begins, 1)
            return
        }

        if mode == .pendingReplacedDuringOpen {
            controller.messagesCollectionView.layoutIfNeeded()
            let paths = frames.keys.sorted { $0.section < $1.section }
            XCTAssertEqual(paths.count, 17)
            let replacementPath = try XCTUnwrap(paths.last)
            let replacementPrimary = try XCTUnwrap(controller.datasourceItem(at: replacementPath)?.primary)
            var visible = Set(paths.prefix(16))
            controller.readVisibleItemFrameProviderForTests = { path in
                visible.contains(path) ? frames[path] : CGRect(x: 0, y: 1200, width: 320, height: 44)
            }
            var pendingOpen: ((Result<Realm, Error>) -> Void)?
            controller.lateVisibleReadOpenForTests = { pendingOpen = $0 }
            _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: Array(paths.prefix(16)))
            XCTAssertEqual(controller.lateVisibleReadPendingPrimariesForTests.count, 16)
            let finishOpen = try XCTUnwrap(pendingOpen)
            visible = [replacementPath]
            controller.synchronizeReadVisibleGeometryEpoch(scheduleStableRetry: false)
            _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: [replacementPath])
            XCTAssertEqual(controller.lateVisibleReadPendingPrimariesForTests, [replacementPrimary])
            let committed = expectation(description: "newly visible row is not starved")
            controller.lateVisibleReadTerminalForTests = { changed in
                if changed { committed.fulfill() }
            }
            finishOpen(.success(realm))
            wait(for: [committed], timeout: 5)
            realm.refresh()
            XCTAssertTrue(try storedMessage(primary: replacementPrimary).isRead)
            XCTAssertEqual(try storedChat().runtimeUnreadCount, 16)
            return
        }

        if mode == .overCapacity {
            controller.readVisibleItemFrameProviderForTests = { frames[$0] }
            controller.messagesCollectionView.layoutIfNeeded()
            let firstTwo = expectation(description: "initial batch and one bounded resample")
            let unexpectedThird = expectation(description: "no endless begin/cancel loop")
            unexpectedThird.isInverted = true
            var terminals = 0
            var begins = 0
            controller.lateVisibleReadDidQueueForTests = { begins += 1 }
            controller.lateVisibleReadTerminalForTests = { [weak controller] _ in
                terminals += 1
                if terminals == 2 { firstTwo.fulfill() }
                if terminals == 3 {
                    controller?.readVisiblePresentationSnapshotProvider = {
                        self.readVisiblePresentationSnapshot(
                            isTopNavigationDestination: true, hasCoveringPresentation: true
                        )
                    }
                    unexpectedThird.fulfill()
                }
            }
            _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: Array(frames.keys))
            wait(for: [firstTwo], timeout: 5)
            wait(for: [unexpectedThird], timeout: 0.25)
            XCTAssertLessThanOrEqual(begins, 2)
            return
        }

        // A second Realm holds the actual writer lock. beginAsyncWrite must not
        // block main, and must revalidate UI only after this writer releases it.
        let waitingForWriter = mode == .coverWhileWaitingForWriter ||
            mode == .backgroundWhileWaitingForWriter || mode == .mixedVisibility
        let releaseWriter = DispatchSemaphore(value: 0)
        var queued: XCTestExpectation?
        if waitingForWriter {
            let writerAcquired = expectation(description: "another Realm holds writer")
            queued = expectation(description: "async write is queued")
            let configuration = Realm.Configuration.defaultConfiguration
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let writer = try Realm(configuration: configuration)
                    writer.beginWrite()
                    writerAcquired.fulfill()
                    _ = releaseWriter.wait(timeout: .now() + 10)
                    writer.cancelWrite()
                } catch {
                    XCTFail("Unable to establish writer barrier: \(error)")
                }
            }
            wait(for: [writerAcquired], timeout: 5)
        }
        let cancelledOrCommitted = expectation(description: "first exact read finished")
        var firstChanged: Bool?
        controller.lateVisibleReadTerminalForTests = { changed in
            firstChanged = changed
            cancelledOrCommitted.fulfill()
        }
        var openAttempts = 0
        if mode == .openFailureThenStableEvent {
            controller.lateVisibleReadOpenForTests = { completion in
                openAttempts += 1
                completion(.failure(NSError(domain: "LateReadOpenTest", code: 1)))
            }
        }
        controller.lateVisibleReadDidQueueForTests = { queued?.fulfill() }
        let schedulingStarted = Date()
        let readPaths = [latePath] + (secondPath.map { [$0] } ?? [])
        _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: readPaths)
        if waitingForWriter {
            XCTAssertLessThan(Date().timeIntervalSince(schedulingStarted), 1,
                              "Scheduling must not wait for the other Realm writer on main")
        }
        if let queued {
            wait(for: [queued], timeout: 5)
            controller.lateVisibleReadDidQueueForTests = nil
        }
        if mode == .coverWhileWaitingForWriter {
            controller.readVisiblePresentationSnapshotProvider = {
                self.readVisiblePresentationSnapshot(
                    isTopNavigationDestination: true, hasCoveringPresentation: true
                )
            }
        } else if mode == .backgroundWhileWaitingForWriter {
            _ = controller.readVisiblePresentationCoordinator.suspendForApplicationBackground()
        } else if mode == .mixedVisibility, let secondPath {
            controller.readVisibleItemFrameProviderForTests = { path in
                path == secondPath ? CGRect(x: 0, y: 400, width: 320, height: 80) : frames[path]
            }
            controller.synchronizeReadVisibleGeometryEpoch(scheduleStableRetry: false)
        }
        if waitingForWriter { releaseWriter.signal() }
        wait(for: [cancelledOrCommitted], timeout: 5)
        realm.refresh()
        if mode == .unknownAfterburn {
            XCTAssertEqual(firstChanged, false)
            let message = try storedMessage(primary: "incoming-last")
            XCTAssertFalse(message.isRead)
            XCTAssertFalse(message.pendingDeferredDisplayed)
            XCTAssertTrue(message.liveUnreadMembershipUnknown)
            XCTAssertEqual(try storedChat().syncUnreadCount, 1)
            XCTAssertEqual(try storedChat().runtimeUnreadCount, 0)
            return
        }
        if mode == .mixedVisibility, let secondPath {
            XCTAssertEqual(firstChanged, true)
            XCTAssertTrue(try storedMessage(primary: "incoming-last").isRead)
            XCTAssertFalse(try storedMessage(primary: "incoming-second").isRead)
            XCTAssertEqual(try storedChat().runtimeUnreadCount, 1)
            controller.datasource[lateSection].isRead = true
            controller.readVisibleItemFrameProviderForTests = { frames[$0] }
            let secondCommitted = expectation(description: "skipped row becomes visible and is read")
            controller.lateVisibleReadTerminalForTests = { changed in
                if changed { secondCommitted.fulfill() }
            }
            _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: [secondPath])
            wait(for: [secondCommitted], timeout: 5)
            realm.refresh()
            XCTAssertTrue(try storedMessage(primary: "incoming-second").isRead)
            XCTAssertEqual(try storedChat().runtimeUnreadCount, 0)
            XCTAssertEqual(try storedChat().syncUnreadCount, 1)
            XCTAssertFalse(wire.displayedIDs.contains("incoming-second"))
            return
        }
        if waitingForWriter || mode == .openFailureThenStableEvent {
            XCTAssertEqual(firstChanged, false)
            XCTAssertFalse(try storedMessage(primary: "incoming-last").isRead)
            XCTAssertEqual(try storedChat().runtimeUnreadCount, 1)
            if mode == .coverWhileWaitingForWriter { return }

            let committed = expectation(description: "foreground retry committed once")
            var commits = 0
            controller.lateVisibleReadTerminalForTests = { changed in
                if changed { commits += 1; committed.fulfill() }
            }
            if mode == .openFailureThenStableEvent {
                drainMainQueue(description: "no retry before a new event")
                XCTAssertEqual(openAttempts, 1)
                controller.lateVisibleReadOpenForTests = nil
                _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: [latePath])
            } else {
                controller.didBecomeActive()
            }
            wait(for: [committed], timeout: 5)
            XCTAssertEqual(commits, 1)
            realm.refresh()
        }
        queue.sync {}
        XCTAssertTrue(try storedMessage(primary: "incoming-last").isRead,
                      "A newly received row that is genuinely visible must not remain unread just because its date predates the frontier")
        if mode == .unknownMembership || mode == .unresolvedOverlap || mode == .unknownWithoutBoundary || mode == .unknownKnownAfterburn {
            let message = try storedMessage(primary: "incoming-last")
            XCTAssertTrue(message.pendingDeferredDisplayed)
            XCTAssertTrue(message.liveUnreadMembershipUnknown)
            XCTAssertEqual(try storedChat().syncUnreadCount, 1)
            XCTAssertEqual(try storedChat().runtimeUnreadCount, 0)
            if mode == .unresolvedOverlap {
                XCTAssertEqual(message.unreadCounterBucket, .unresolvedSnapshotOverlap)
                let unchangedReadDate = message.readDate
                let unchangedStanzaID = message.deferredDisplayedStanzaID
                controller.datasource[lateSection].isRead = false
                controller.datasource[lateSection].isUnresolvedLiveUnread = true
                controller.rebuildScrollResidentMetadata()
                let retryFinished = expectation(description: "duplicate exact read leaves unresolved accounting unchanged")
                controller.lateVisibleReadTerminalForTests = { changed in
                    XCTAssertFalse(changed)
                    retryFinished.fulfill()
                }
                _ = controller.advanceReadBoundaryFromVisibleMessages(indexPaths: [latePath])
                wait(for: [retryFinished], timeout: 5)
                realm.refresh()
                XCTAssertEqual(message.unreadCounterBucket, .unresolvedSnapshotOverlap)
                XCTAssertEqual(message.readDate, unchangedReadDate)
                XCTAssertEqual(message.deferredDisplayedStanzaID, unchangedStanzaID)
                XCTAssertEqual(try storedChat().syncUnreadCount, 1)
                XCTAssertEqual(try storedChat().runtimeUnreadCount, 0)
            }
            if mode == .unknownKnownAfterburn {
                XCTAssertEqual(message.readDate, knownReadTime)
                XCTAssertEqual(message.burnDate, knownReadTime + 60)
            }
        }
        XCTAssertEqual(session.snapshot.readBoundary?.primary,
                       mode == .unknownWithoutBoundary ? nil : "incoming-old",
                       "Do not regress or invent a monotonic boundary")
        XCTAssertFalse(wire.displayedIDs.contains("incoming-last"), "Do not send a regressive displayed marker")
    }

    func testLateGroupLivePersistenceKeepsExistingBehavior() throws {
        let realm = try WRealm.safe()
        let now = Date()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .group
        chat.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .group)
        let prior = makeMessage(primary: "group-prior", archivedId: "group-prior-id", date: now)
        prior.conversationType = .group
        let late = makeMessage(primary: "group-late", archivedId: "", date: now.addingTimeInterval(-5))
        late.conversationType = .group
        late.countsAsRuntimeUnread = true
        chat.lastMessage = prior
        try realm.write {
            realm.add(prior)
            realm.add(chat)
            _ = late.applyMessagePersistence(in: realm, silentNotifications: true)
        }
        let stored = try storedMessage(primary: late.primary)
        XCTAssertTrue(stored.isRead)
        XCTAssertEqual(stored.unreadCounterBucket, .none)
    }

    @MainActor
    func testExactReadNotificationCleanupSurvivesControllerDeallocation() {
        weak var weakController: ChatViewController? = nil
        var calls: [(String, String, String, Set<String>)] = []
        var markerKicks: [(String, String, String)] = []
        var completion: ((Error?) -> Void)!
        autoreleasepool {
            let controller = ChatViewController()
            weakController = controller
            completion = controller.makeExactVisibleReadCommitCompletion(
                owner: owner, jid: jid,
                conversationType: ClientSynchronizationManager.ConversationType.regular.rawValue,
                stanzaIds: ["late"],
                clearNotifications: { calls.append(($0, $1, $2, $3)) },
                kickDeferredMarker: { markerKicks.append(($0, $1, $2)) }
            )
        }
        drainMainQueue(description: "release autoreleased controller")
        XCTAssertNil(weakController)
        completion(NSError(domain: "ExactReadCommitTest", code: 1))
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(markerKicks.isEmpty)
        completion(nil)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, owner)
        XCTAssertEqual(calls.first?.1, jid)
        XCTAssertEqual(calls.first?.2, ClientSynchronizationManager.ConversationType.regular.rawValue)
        XCTAssertEqual(calls.first?.3, ["late"])
        XCTAssertEqual(markerKicks.count, 1)
        XCTAssertEqual(markerKicks.first?.0, owner)
        XCTAssertEqual(markerKicks.first?.1, jid)
        XCTAssertEqual(markerKicks.first?.2, ClientSynchronizationManager.ConversationType.regular.rawValue)
    }

    @MainActor
    func testExactReadKicksDeferredMarkerEvenWithoutNotificationID() {
        let controller = ChatViewController()
        var kickCount = 0
        var notificationCount = 0
        let completion = controller.makeExactVisibleReadCommitCompletion(
            owner: owner, jid: jid,
            conversationType: ClientSynchronizationManager.ConversationType.regular.rawValue,
            stanzaIds: [],
            clearNotifications: { _, _, _, _ in notificationCount += 1 },
            kickDeferredMarker: { _, _, _ in kickCount += 1 }
        )
        completion(nil)
        XCTAssertEqual(kickCount, 1)
        XCTAssertEqual(notificationCount, 0)
    }

    func testExactReadNotificationRemovalPreservesOtherOwnersChatsAndMessages() {
        let preview = LocalMessageNotificationPreviewFactory.make(
            originalStanzaXML: nil, owner: owner, routeJid: jid,
            conversationType: ClientSynchronizationManager.ConversationType.regular.rawValue,
            archivedId: "late", messageId: "message", sentAt: Date(),
            fallbackBody: "hello", senderJid: nil, senderNickname: nil, senderUserId: nil
        )
        let records: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("match", preview.route.userInfo()),
            ("other-owner", ["owner": "other", "jid": jid, "stanzaId": "late", "conversation_type": "regular"]),
            ("other-chat", ["owner": owner, "jid": "other", "stanzaId": "late", "conversation_type": "regular"]),
            ("other-message", ["owner": owner, "jid": jid, "stanzaId": "older", "timestamp": 1, "conversation_type": "regular"]),
            ("other-type", ["owner": owner, "jid": jid, "stanzaId": "late", "conversation_type": "omemo"]),
            ("unknown-type", ["owner": owner, "jid": jid, "stanzaId": "late"]),
            ("missing-id", ["owner": owner, "jid": jid])
        ]
        XCTAssertEqual(
            NotifyManager.exactMessageNotificationIdentifiers(
                records, owner: owner, jid: jid,
                conversationType: ClientSynchronizationManager.ConversationType.regular.rawValue,
                stanzaIds: ["late"]
            ), ["match"]
        )
        XCTAssertTrue(NotifyManager.exactMessageNotificationIdentifiers(
            records, owner: owner, jid: jid, conversationType: "regular", stanzaIds: [""]
        ).isEmpty)
        let opaqueRecords: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("normalized-other", ["owner": owner, "jid": jid, "stanzaId": "e\u{301}", "conversation_type": "regular"]),
            ("exact", ["owner": owner, "jid": jid, "stanzaId": "\u{e9}", "conversation_type": "regular"])
        ]
        XCTAssertEqual(NotifyManager.exactMessageNotificationIdentifiers(
            opaqueRecords, owner: owner, jid: jid,
            conversationType: ClientSynchronizationManager.ConversationType.regular.rawValue,
            stanzaIds: ["\u{e9}"]
        ), ["exact"])
    }

    func testExactVisibleReadIdentityUsesOpaqueBytes() {
        let date = Date(timeIntervalSince1970: 10)
        let original = ChatReadVisibleMessageIdentity(primary: "p-\u{e9}", owner: owner, jid: jid,
                                                       messageId: "m-\u{e9}", sentDate: date)
        let replacement = ChatReadVisibleMessageIdentity(primary: "p-e\u{301}", owner: owner, jid: jid,
                                                          messageId: "m-e\u{301}", sentDate: date)
        XCTAssertFalse(original.matchesByteExact(replacement))
        XCTAssertTrue(original.matchesByteExact(original))
    }

    private func makeController(
        conversationType: ClientSynchronizationManager.ConversationType = .regular
    ) -> ChatViewController {
        let controller = ChatViewController()
        controller.owner = owner
        controller.jid = jid
        controller.conversationType = conversationType
        controller.ownerSender = Sender(id: owner, displayName: owner)
        controller.opponentSender = Sender(id: jid, displayName: jid)
        return controller
    }

    @discardableResult
    private func configureReadGeometry(
        for controller: ChatViewController,
        primary: String,
        frame: CGRect,
        archivedId: String? = nil,
        sentDate: Date = Date(timeIntervalSince1970: 100),
        usesDetachedTimeline: Bool = true
    ) -> ChatReadGeometryLayout {
        controller.loadViewIfNeeded()
        // This helper exercises detached viewport geometry. Loading the view
        // installs a real (empty) timeline session whose identity must not be
        // mixed with the synthetic row below; otherwise read-boundary
        // admission correctly rejects a row the session does not own.
        controller.cancelStackedNavigationPresentationPreparation()
        if usesDetachedTimeline {
            controller.timelineSession = nil
        }
        controller.isStackedNavigationPresentationPreparationCancelled = false
        controller.messagesCollectionView.contentInsetAdjustmentBehavior = .never
        controller.messagesCollectionView.frame = CGRect(x: 0, y: 0, width: 320, height: 100)
        controller.messagesCollectionView.contentInset = .zero
        controller.messagesCollectionView.contentOffset = .zero
        controller.datasource = [
            makeDatasource(
                primary: primary,
                archivedId: archivedId ??
                    (primary == "mention-message" ? "200" : "100"),
                sentDate: sentDate
            )
        ]
        controller.showSkeletonObserver.accept(false)
        controller.loadDatasourceObserver.accept(true)
        let indexPath = IndexPath(item: 0, section: 0)
        let layout = ChatReadGeometryLayout(frames: [indexPath: frame])
        controller.messagesCollectionView.setCollectionViewLayout(layout, animated: false)
        layout.invalidateLayout()
        controller.messagesCollectionView.layoutIfNeeded()
        // Installing a layout is allowed to restore production-owned bounds
        // or clamp the previous offset. This detached geometry fixture owns
        // an explicit 320x100 top-origin viewport, so establish the complete
        // bounds only after UIKit has accepted the layout/content-size change.
        controller.messagesCollectionView.frame = CGRect(
            x: 0,
            y: 0,
            width: 320,
            height: 100
        )
        controller.messagesCollectionView.bounds = CGRect(
            x: 0,
            y: 0,
            width: 320,
            height: 100
        )
        controller.messagesCollectionView.setContentOffset(.zero, animated: false)
        controller.messagesCollectionView.layoutIfNeeded()
        controller.readVisibleItemFrameProviderForTests = { [weak layout] indexPath in
            layout?.layoutAttributesForItem(at: indexPath)?.frame
        }
        return layout
    }

    /// Deliver the same geometry change as viewDidLayoutSubviews without
    /// applying the full-screen composer insets to the detached 100 pt viewport.
    private func synchronizeDetachedReadLayout(_ controller: ChatViewController) {
        let collection = controller.messagesCollectionView
        collection.layoutIfNeeded()
        XCTAssertEqual(collection.bounds.inset(by: collection.adjustedContentInset),
                       CGRect(x: 0, y: 0, width: 320, height: 100))
        controller.synchronizeReadVisibleGeometryEpoch()
    }

    private func authorizeReadVisiblePresentation(_ controller: ChatViewController) {
        controller.readVisiblePresentationSnapshotProvider = {
            self.readVisiblePresentationSnapshot(isTopNavigationDestination: true)
        }
        controller.readVisiblePresentationCoordinator.recordPresentationReceipt()
    }

    /// `loadViewIfNeeded()` configures the same real timeline session used by
    /// production. A fixture that publishes only `datasource` rows leaves that
    /// session empty, so install the same verified archive-engine window that
    /// authorizes a production presentation and keep visual/session identities
    /// in lockstep.
    @discardableResult
    private func openReadTargetInProductionTimelineSession(
        for controller: ChatViewController,
        primary: String
    ) throws -> ChatTimelineSession {
        let session = try XCTUnwrap(controller.timelineSession)
        let archivedID = try XCTUnwrap(storedMessage(primary: primary).mamArchiveId)
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: archivedID))
        let segment = try XCTUnwrap(ArchiveCoverageSegment(
            oldest: cursor,
            newest: cursor,
            reachesArchiveStart: true,
            reachesLiveEdge: true,
            fingerprint: "session:1",
            isVerified: true
        ))
        let snapshot = try XCTUnwrap(
            session.installArchiveEngineVerifiedWindow(
                ArchiveWindowSnapshot(
                    messagePrimaryIDs: [primary],
                    target: .latest,
                    verifiedSegment: segment,
                    coverageGeneration: 1,
                    freshnessToken: .sessionMAM(
                        connectionGeneration: 1,
                        queryID: "read-boundary-test"
                    )
                )
            )
        )
        let target = try XCTUnwrap(snapshot.item(primary: primary))
        let targetIndex = try XCTUnwrap(snapshot.residentIndex.index(primary: primary))
        let visible = try XCTUnwrap(
            controller.datasource.first(where: { $0.primary == primary })
        )
        let visibleWindow = ChatDatasetWindow(
            minIndex: targetIndex,
            maxIndex: targetIndex + 1
        )

        controller.syncCurrentPage(with: visibleWindow)
        // Production publishes the datasource after committing the session.
        // Rebuild metadata in that order so its position is derived from the
        // committed target rather than from a detached visual surrogate.
        controller.rebuildScrollResidentMetadata()

        XCTAssertTrue(controller.timelineSession === session)
        XCTAssertTrue(target.isFrozen)
        XCTAssertEqual(controller.visibleWindow(), visibleWindow)
        XCTAssertEqual(visible.owner, target.owner)
        XCTAssertEqual(visible.jid, target.opponent)
        XCTAssertEqual(visible.messageId, target.messageId)
        XCTAssertEqual(visible.archivedId, target.archivedId)
        XCTAssertEqual(visible.sentDate, target.sentDate)
        XCTAssertEqual(
            controller.scrollResidentMetadata.position(primary: primary),
            ChatTimelinePositionKey(message: target),
            "the visible row and timeline target must share one position identity"
        )
        return session
    }

    private func readVisiblePresentationSnapshot(
        isTopNavigationDestination: Bool,
        isTransitionActive: Bool = false,
        hasCoveringPresentation: Bool = false
    ) -> ChatReadVisiblePresentationSnapshot {
        ChatReadVisiblePresentationSnapshot(
            isApplicationActive: true,
            isWindowAttached: true,
            isWindowSceneForegroundActive: true,
            isKeyWindow: true,
            isTopNavigationDestination: isTopNavigationDestination,
            isVisibleSplitSecondary: false,
            hasCoveringPresentation: hasCoveringPresentation,
            isTransitionActive: isTransitionActive
        )
    }

    private func drainMainQueue(description: String) {
        let drained = expectation(description: description)
        DispatchQueue.main.async {
            drained.fulfill()
        }
        wait(for: [drained], timeout: 1)
    }

    private func makeDatasource(
        primary: String,
        archivedId: String,
        sentDate: Date
    ) -> ChatViewController.Datasource {
        ChatViewController.Datasource(
            primary: primary,
            jid: jid,
            owner: owner,
            outgoing: false,
            sender: Sender(id: jid, displayName: jid),
            messageId: primary,
            sentDate: sentDate,
            editDate: nil,
            kind: .attributedText(NSAttributedString(string: "Hello")),
            withAuthor: false,
            withAvatar: false,
            error: false,
            errorType: "",
            canPinMessage: true,
            canEditMessage: false,
            canDeleteMessage: true,
            forwards: [],
            isOutgoing: false,
            isEdited: false,
            groupchatAuthorRole: "",
            groupchatAuthorId: "",
            groupchatAuthorNickname: "",
            groupchatAuthorBadge: "",
            isHasAttachedMessages: false,
            isDownloaded: true,
            state: .deliver,
            searchString: nil,
            errorMetadata: nil,
            burnDate: -1,
            afterburnInterval: -1,
            archivedId: archivedId,
            queryIds: nil,
            isRead: false,
            selectedSearchResultId: nil,
            isHadHistoryGap: false,
            tailed: false,
            isFakeMessage: false,
            images: [],
            videos: [],
            files: [],
            audios: [],
            timeMarkerText: NSAttributedString(string: "12:00"),
            indicator: .none,
            avatarUrl: nil,
            attributedAuthor: nil
        )
    }

    private func seedUnreadChat() throws {
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        chat.syncUnreadCount = 1
        chat.syncUnreadAfterId = "100"
        chat.syncSnapshotLastArchiveId = "100"
        chat.lastReadId = "100"
        chat.runtimeUnreadCount = 1
        chat.unread = 2

        let old = makeMessage(primary: "incoming-old", archivedId: "100", date: Date(timeIntervalSince1970: 100))
        let last = makeMessage(
            primary: "incoming-last",
            archivedId: "200",
            date: Date(timeIntervalSince1970: 200),
            unreadCounterBucket: .runtime
        )
        chat.lastMessage = last
        chat.lastMessageId = last.messageId
        chat.messageDate = last.sentDate

        try realm.write {
            realm.add([old, last], update: .modified)
            realm.add(chat, update: .modified)
        }
    }

    private func seedOutOfOrderDateUnreadChat() throws {
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .regular
        chat.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        chat.syncUnreadCount = 1
        chat.syncUnreadAfterId = "50"
        chat.syncSnapshotLastArchiveId = "200"
        chat.lastReadId = "50"
        chat.runtimeUnreadCount = 0
        chat.unread = 1

        let old = makeMessage(primary: "incoming-old", archivedId: "100", date: Date(timeIntervalSince1970: 300))
        let newestByOrder = makeMessage(primary: "incoming-new", archivedId: "200", date: Date(timeIntervalSince1970: 100))
        chat.lastMessage = newestByOrder
        chat.lastMessageId = newestByOrder.messageId
        chat.messageDate = newestByOrder.sentDate

        try realm.write {
            realm.add([old, newestByOrder], update: .modified)
            realm.add(chat, update: .modified)
        }
    }

    private func seedUnreadMention(
        notificationPrimary: String,
        messagePrimary: String
    ) throws {
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = .group
        chat.primary = LastChatsStorageItem.genPrimary(
            jid: jid,
            owner: owner,
            conversationType: .group
        )
        chat.syncUnreadCount = 1
        chat.syncUnreadAfterId = "100"
        chat.syncSnapshotLastArchiveId = "200"
        chat.lastReadId = "100"
        chat.unread = 1
        chat.mentionId = "200"

        let message = MessageStorageItem()
        message.primary = messagePrimary
        message.owner = owner
        message.opponent = jid
        message.conversationType = .group
        message.body = "Hello @current-member"
        message.legacyBody = message.body
        message.displayAs = .text
        message.messageId = "mention-message-id"
        message.archivedId = "200"
        message.date = Date(timeIntervalSince1970: 100)
        message.sentDate = message.date
        message.outgoing = false
        message.isRead = false
        message.state = .deliver
        message.unreadCounterBucket = .none
        let mentionReference = MessageReferenceStorageItem()
        mentionReference.kind = .mention
        mentionReference.metadata = [
            "memberId": "current-member",
            "groupchatJid": jid,
            "uri": "xmpp:\(jid)?members;id=current-member"
        ]
        message.references.append(mentionReference)

        let notification = NotificationStorageItem()
        notification.primary = notificationPrimary
        notification.owner = owner
        notification.category = .mention
        notification.isRead = false
        notification.shouldShow = true
        notification.sourceConversationType = .group
        notification.sourceChatJid = jid
        notification.sourceArchivedId = message.archivedId
        notification.sourceMessageId = message.messageId
        notification.sourceMessageDate = message.date
        notification.mentionTargetUserId = "current-member"
        notification.mentionLinkStatus = .resolved

        chat.lastMessage = message
        chat.lastMessageId = message.messageId
        chat.messageDate = message.sentDate

        try realm.write {
            realm.add(message, update: .modified)
            realm.add(notification, update: .modified)
            realm.add(chat, update: .modified)
        }
    }

    private func makeMessage(
        primary: String,
        archivedId: String,
        date: Date,
        unreadCounterBucket: MessageStorageItem.UnreadCounterBucket = .none
    ) -> MessageStorageItem {
        let message = MessageStorageItem()
        message.primary = primary
        message.owner = owner
        message.opponent = jid
        message.conversationType = .regular
        message.body = "hello"
        message.legacyBody = "hello"
        message.displayAs = .text
        message.messageId = primary
        message.archivedId = archivedId
        message.mamArchiveId = archivedId
        message.date = date
        message.sentDate = date
        message.outgoing = false
        message.isRead = false
        message.state = .deliver
        message.unreadCounterBucket = unreadCounterBucket
        return message
    }

    private func storedChat() throws -> LastChatsStorageItem {
        try XCTUnwrap(try WRealm.safe().object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: .regular)
        ))
    }

    private func storedMessage(primary: String) throws -> MessageStorageItem {
        try XCTUnwrap(try WRealm.safe().object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: primary
        ))
    }

    private func assertUnreadLastMessageRemainsUnchanged() throws {
        let realm = try WRealm.safe()
        let chat = try XCTUnwrap(realm.object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(
                jid: jid,
                owner: owner,
                conversationType: .regular
            )
        ))
        let message = try XCTUnwrap(realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: "incoming-last"
        ))
        XCTAssertEqual(chat.lastReadId, "100")
        XCTAssertEqual(chat.syncUnreadCount, 1)
        XCTAssertEqual(chat.unread, 2)
        XCTAssertNil(chat.displayedId)
        XCTAssertFalse(message.isRead)
        XCTAssertEqual(message.state, .deliver)
        XCTAssertLessThanOrEqual(message.readDate, 1)
    }
}

private final class ChatReadGeometryLayout: UICollectionViewLayout {
    var frames: [IndexPath: CGRect]

    init(frames: [IndexPath: CGRect]) {
        self.frames = frames
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var collectionViewContentSize: CGSize {
        CGSize(
            width: frames.values.map(\.maxX).max() ?? 0,
            height: frames.values.map(\.maxY).max() ?? 0
        )
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.compactMap { indexPath, frame in
            guard frame.intersects(rect) else {
                return nil
            }
            return attributes(indexPath: indexPath, frame: frame)
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let frame = frames[indexPath] else {
            return nil
        }
        return attributes(indexPath: indexPath, frame: frame)
    }

    private func attributes(
        indexPath: IndexPath,
        frame: CGRect
    ) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = frame
        return attributes
    }
}

private final class ReadMarkerCapturingStream: XMPPStream {
    private let lock = NSLock()
    private var storedDisplayedIDs: [String] = []
    var onSend: (() -> Void)?
    override var isAuthenticated: Bool { true }
    override var isConnected: Bool { true }
    override func send(_ element: DDXMLElement) {
        guard let marker = element.element(forName: "displayed", xmlns: "urn:xmpp:chat-markers:0"),
              let id = marker.attributeStringValue(forName: "id") else { return }
        lock.lock(); storedDisplayedIDs.append(id); lock.unlock()
        onSend?()
    }
    var displayedIDs: [String] {
        lock.lock(); defer { lock.unlock() }; return storedDisplayedIDs
    }
}

private final class DisconnectedReadMarkerStream: XMPPStream {
    override var isAuthenticated: Bool { false }
    override var isConnected: Bool { false }
}
