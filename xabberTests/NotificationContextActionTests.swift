import RealmSwift
import UIKit
import XCTest
@testable import xabber

@MainActor
final class NotificationContextActionTests: XCTestCase {
    typealias ListController = NotificationsListViewController
    private let owner = "viewer@example.test"
    private let account = AccountStorageItem()
    private let service = XMPPNotificationsManagerStorageItem()
    private let row = NotificationStorageItem()
    private var saved: Realm.Configuration!
    private var realm: Realm!
    private var list: ListController!
    private let first = IndexPath(row: 0, section: 0)

    override func setUpWithError() throws {
        saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        realm = try WRealm.safe()
        account.jid = owner
        service.owner = owner
        service.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: owner)
        service.node = "notifications.example.test"
        row.owner = owner
        row.jid = MentionDetailFixture.group
        row.sourceChatJid = row.jid
        row.sourceArchivedId = "target"
        row.primary = "one"
        row.uniqueId = "common"
        row.shouldShow = true
        row.category = .mention
        row.isRead = false
        try realm.write { realm.add(account); realm.add(service); realm.add(row) }
        list = ListController()
        list.loadViewIfNeeded()
        reload()
    }

    override func tearDown() {
        list.unsubscribe()
        list = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = saved
    }

    private func reload() {
        list.applyMentionOpenDatasourceForTests(list.buildDatasourceSnapshot(
            filter: list.filter.value, filterAccount: list.filterAccount.value).datasource)
    }

    private func menu(_ path: IndexPath) -> UIContextMenuConfiguration? {
        list.tableView(list.tableView, contextMenuConfigurationForRowAt: path, point: .zero)
    }

    private func actions(_ path: IndexPath) -> [UIAccessibilityCustomAction] {
        list.tableView(list.tableView, cellForRowAt: path).accessibilityCustomActions ?? []
    }

    private func invoke(_ action: UIAccessibilityCustomAction) throws -> Bool {
        try XCTUnwrap(action.actionHandler)(action)
    }

    func testPlaceholderHasRowMenuAndVoiceOverSelectionWithoutTextActions() throws {
        let item = try XCTUnwrap(list.datasource.first?.childs.first)
        let key = try XCTUnwrap(item.notificationKey)
        XCTAssertNil(item.copyTarget)
        XCTAssertNotNil(menu(first))
        let accessible = actions(first)
        XCTAssertFalse(accessible.contains { $0.name == NotificationCopyAction.copy.title })
        XCTAssertFalse(accessible.contains { $0.name == NotificationCopyAction.selectText.title })
        let select = try XCTUnwrap(accessible.first { $0.name == L10n.text("common__action__select", fallback: "Select") })
        XCTAssertTrue(try invoke(select))
        XCTAssertEqual(list.orderedNotificationSelection, [key])
        XCTAssertNil(menu(first))
        XCTAssertFalse(try invoke(select))
        XCTAssertFalse(row.isRead)
        XCTAssertTrue(list.claimedMentionOpenNotificationPrimariesForTests.isEmpty)
    }
}

extension NotificationContextActionTests {
    private func accessible(_ action: NotificationContextAction, at path: IndexPath) throws -> UIAccessibilityCustomAction {
        try XCTUnwrap(actions(path).first { $0.name == action.title })
    }

    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let until = Date().addingTimeInterval(4)
        while !condition() && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testMenuUsesVisibleKeyAfterReorderingAndNeverMarksItRead() throws {
        try realm.write { row.text = "Café" }
        reload()
        XCTAssertNotNil(menu(first))
        let target = try XCTUnwrap(list.activeContextTarget)
        let entries = try XCTUnwrap(list.notificationMenu(for: target)).children.compactMap { $0 as? UIAction }
        XCTAssertEqual(entries.map(\.title), [
            NotificationContextAction.select.title, NotificationCopyAction.copy.title,
            NotificationCopyAction.selectText.title, NotificationContextAction.delete.title
        ])
        XCTAssertTrue(entries.allSatisfy { $0.image != nil })
        XCTAssertTrue(try XCTUnwrap(entries.last).attributes.contains(.destructive))
        let other = AccountStorageItem()
        other.jid = "other@example.test"
        let second = NotificationStorageItem()
        second.primary = "other-row"
        second.owner = other.jid
        second.jid = row.jid
        second.uniqueId = row.uniqueId
        second.category = .info
        second.text = "Another"
        second.shouldShow = true
        second.date = row.date.addingTimeInterval(1)
        second.isRead = false
        try realm.write { realm.add(other); realm.add(second) }
        reload()
        XCTAssertEqual(list.datasource.first?.childs.first?.primary, second.primary)
        let button = UIButton(primaryAction: try XCTUnwrap(entries.first))
        button.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(list.orderedNotificationSelection, [target.key])
        XCTAssertNil(list.activeContextTarget)
        XCTAssertFalse(row.isRead)
        XCTAssertFalse(second.isRead)
        reload()
        XCTAssertEqual(list.orderedNotificationSelection, [target.key])
        list.cancelNotificationSelection()
        list.beginNotificationSelection()
        XCTAssertTrue(list.selectedNotificationKeys.isEmpty)
    }

    func testPlaceholderVersionServiceAndAccountAreRecheckedEvenWithoutListReload() throws {
        XCTAssertNotNil(menu(first))
        let target = try XCTUnwrap(list.activeContextTarget)
        XCTAssertNil(target.copyTarget)
        XCTAssertEqual(target.actions, [.select, .delete])
        let preview = target.preview()
        XCTAssertFalse(preview.view is UITextView)
        let staleSelect = try accessible(.select, at: first)
        let staleDelete = try accessible(.delete, at: first)
        try realm.write { row.text = "New revision" }
        waitUntil { self.list.activeContextTarget == nil }
        XCTAssertFalse(try invoke(staleSelect))
        XCTAssertFalse(try invoke(staleDelete))
        XCTAssertNil(list.notificationMenu(for: target))
        reload()
        let previousService = try accessible(.select, at: first)
        try realm.write { service.node = "different.example.test" }
        XCTAssertNil(menu(first))
        XCTAssertFalse(try invoke(previousService))
        reload()
        let disabled = try accessible(.select, at: first)
        try realm.write { account.enabled = false }
        XCTAssertFalse(try invoke(disabled))
        XCTAssertNil(menu(first))
        XCTAssertFalse(list.isSelectingNotifications)
        XCTAssertFalse(row.isRead)
    }

    func testHeaderContactMissingRowAndDelayedActionCannotTargetANeighbour() throws {
        list.filter.accept(.mentions)
        list.filterAccount.accept(owner)
        reload()
        XCTAssertTrue(try XCTUnwrap(list.datasource.first?.childs.first).isHeader)
        XCTAssertNil(menu(first))
        let path = IndexPath(row: 0, section: 1)
        let action = try accessible(.select, at: path)
        XCTAssertNotNil(menu(path))
        try realm.write { realm.delete(row) }
        reload()
        XCTAssertNil(menu(path))
        XCTAssertFalse(try invoke(action))
        XCTAssertFalse(list.isSelectingNotifications)
        XCTAssertNil(list.activeContextTarget)
        let contact = NotificationStorageItem()
        contact.owner = owner
        contact.primary = "request"
        contact.shouldShow = true
        contact.category = .contact
        XCTAssertNil(NotificationContextTarget(contact, key: NotificationSelectionKey(contact, in: realm),
                                               card: nil, body: "Request"))
    }

    func testFilteredSelectionKeepsFiltersAndOnlyLiveActions() throws {
        list.filter.accept(.mentions)
        list.filterAccount.accept(owner)
        reload()
        let index = IndexPath(row: 0, section: 1)
        let select = try accessible(.select, at: index)
        let delete = try accessible(.delete, at: index)
        XCTAssertTrue(try invoke(select))
        XCTAssertFalse(try invoke(delete))
        XCTAssertTrue(list.isSelectingNotifications)
        XCTAssertEqual(list.filter.value, .mentions)
        XCTAssertEqual(list.filterAccount.value, owner)
        XCTAssertEqual(list.orderedNotificationSelection.map(\.primary), [row.primary])
        XCTAssertNil(menu(index))
        XCTAssertNil(list.tableView(list.tableView, trailingSwipeActionsConfigurationForRowAt: index))
        let cell = list.tableView(list.tableView, cellForRowAt: index)
        XCTAssertTrue(cell.accessibilityTraits.contains(.selected))
        XCTAssertFalse(actions(index).contains { $0.name == NotificationContextAction.delete.title })
        XCTAssertFalse(row.isRead)
    }

    func testInfoDeletionPresentsLocalChoiceOnceAndDoesNotDeleteBeforeConfirmation() throws {
        try realm.write {
            row.category = .info
            row.text = "Example"
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 360, height: 720))
        let nav = UINavigationController(rootViewController: list)
        window.rootViewController = nav
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        reload()
        window.layoutIfNeeded()
        let deletion = try accessible(.delete, at: first)
        XCTAssertTrue(try invoke(deletion))
        XCTAssertFalse(try invoke(deletion))
        waitUntil { nav.presentedViewController is UIAlertController }
        let alert = try XCTUnwrap(nav.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.actions.map(\.style), [.cancel, .destructive])
        XCTAssertEqual(alert.actions.last?.title,
                       L10n.text("notifications__archive_local", fallback: "Delete on this device only"))
        XCTAssertNil(menu(first))
        XCTAssertFalse(row.isInvalidated)
        XCTAssertFalse(row.isRead)
        waitUntil { alert.transitionCoordinator == nil }
        try realm.write { row.text = "Updated after opening" }
        waitUntil { nav.presentedViewController == nil }
        XCTAssertFalse(row.isInvalidated)
        XCTAssertFalse(row.isRead)
    }

    func testRevokingGroupAccessClosesPlaceholderActionsWithoutWaitingForDatasource() throws {
        let group = GroupSnapshotStorageItem()
        group.owner = row.owner
        group.groupJID = row.jid
        group.primary = GroupStorageKey.groupPrimary(owner: row.owner, groupJID: row.jid)
        try realm.write {
            realm.add(group)
            row.metadata?["mentionLocalSource"] = "previous"
        }
        reload()
        XCTAssertNotNil(menu(first))
        XCTAssertNil(list.contextCopyTarget)
        let select = try accessible(.select, at: first)
        try realm.write { group.lifecycleStateRaw = GroupLifecycleState.inactive.rawValue }
        waitUntil { self.list.activeContextTarget == nil }
        XCTAssertFalse(try invoke(select))
        XCTAssertNil(menu(first))
        XCTAssertFalse(row.isRead)
    }

    func testExpiredDeleteActionRejectsReplacementWithSameWrapperAndText() throws {
        try realm.write {
            row.category = .info
            row.text = "Same"
            row.stanzaId = "original"
        }
        reload()
        XCTAssertNotNil(menu(first))
        let delete = try accessible(.delete, at: first)
        try realm.write { row.stanzaId = "replacement" }
        XCTAssertFalse(try invoke(delete))
        XCTAssertNil(menu(first))
        XCTAssertFalse(row.isInvalidated)
        XCTAssertFalse(row.isRead)
    }
}

extension NotificationContextActionTests {
    func testGlobalHitInOtherAccountPreservesCalendarAndCountersUntilConfirmedRemoval() throws {
        let other = AccountStorageItem()
        other.jid = "other@example.test"
        let node = XMPPNotificationsManagerStorageItem()
        node.owner = other.jid
        node.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: other.jid)
        node.node = service.node
        func item(_ jid: String, _ id: String, _ category: XMPPNotificationsManager.Category) -> NotificationStorageItem {
            let item = NotificationStorageItem()
            item.primary = jid + id
            item.owner = jid
            item.jid = row.jid
            item.category = category
            item.uniqueId = id
            item.shouldShow = true
            item.isRead = false
            return item
        }
        let match = item(other.jid, row.uniqueId, .mention)
        match.text = "Café by the river"
        try realm.write {
            realm.add(other)
            realm.add(node)
            realm.add([match, item(owner, "another", .mention)])
            for jid in [owner, other.jid] {
                realm.add([item(jid, "news", .info), item(jid, "login", .device)])
            }
        }
        let owners = [owner, other.jid]
        func counts() -> [Int] {
            let values = NotificationsSupport.accountUnreadCounts(in: realm, owners: owners)
            return [values.mentionCount(for: nil), values.mentionCount(for: owner), values.mentionCount(for: other.jid),
                    values.total[owner] ?? -1, values.total[other.jid] ?? -1]
        }
        let key = NotificationSelectionKey(match, in: realm)
        let request = LastChatsSearchPageRequest(generation: 1, provider: .localNotifications, query: "cafe",
                                                cursor: nil, ordinal: 0, limit: 50)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UINavigationController(rootViewController: list)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        list.filterAccount.accept(owner)
        XCTAssertEqual(counts(), [3, 2, 1, 4, 3])
        let results = GlobalNotificationSearch.local(request, owners: owners, in: realm).items
        XCTAssertEqual(results.map(\.owner), [other.jid])
        let hit = try XCTUnwrap(results.first?.notification)
        XCTAssertTrue(list.openSearchNotification(hit))
        waitUntil { self.list.highlightedNotificationKey == key }
        XCTAssertNil(list.filterAccount.value)
        list.applyMentionOpenDatasourceForTests(list.buildDatasourceSnapshot(
            filter: .all, filterAccount: nil, searchQuery: hit.searchQuery).datasource)
        XCTAssertEqual(list.notificationDates, [match.date])
        XCTAssertTrue(try invoke(accessible(.select, at: first)))
        XCTAssertEqual(list.orderedNotificationSelection, [key])
        XCTAssertEqual(list.notificationDates, [match.date])
        XCTAssertEqual(counts(), [3, 2, 1, 4, 3])
        XCTAssertFalse(match.mentionConsumed)
        var confirmations: [NotificationSelectionKey] = []
        let failures = NotificationSelectionActions.delete(list.orderedNotificationSelection, in: realm) { key, _ in
            confirmations.append(key)
            return true
        }
        XCTAssertEqual(confirmations, [key])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(GlobalNotificationSearch.local(request, owners: owners, in: realm).items.isEmpty)
        XCTAssertEqual(counts(), [2, 2, 0, 4, 2])
        XCTAssertFalse(row.isRead)
        XCTAssertFalse(row.mentionConsumed)
    }
}
