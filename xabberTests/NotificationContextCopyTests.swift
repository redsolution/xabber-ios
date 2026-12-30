import RealmSwift
import UIKit
import XCTest
@testable import xabber

@MainActor
final class NotificationContextCopyTests: XCTestCase {
    private let account = AccountStorageItem()
    private let service = XMPPNotificationsManagerStorageItem()
    private let row = NotificationStorageItem()
    private let message = MessageStorageItem()
    private var saved: Realm.Configuration!
    private var realm: Realm!
    private var board: UIPasteboard!

    override func setUpWithError() throws {
        saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        realm = try WRealm.safe()
        board = UIPasteboard.withUniqueName()
        board.string = "sentinel"
        account.jid = "viewer@example.test"
        service.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: account.jid)
        service.owner = account.jid
        service.node = "notifications.example.test"
        row.owner = account.jid
        row.jid = "room@example.test"
        row.uniqueId = "external"
        row.primary = "notification"
        row.sourceChatJid = row.jid
        row.sourceArchivedId = "stanza"
        row.shouldShow = true
        row.isRead = false
        row.category = .mention
        row.text = "unsafe fallback"
        message.primary = "original"
        message.owner = account.jid
        message.opponent = row.jid
        message.conversationType = .group
        message.archivedId = "stanza"
        message.body = "secret person@example.test 👩🏽‍💻 кофе\u{301}"
        let spoiler = MessageReferenceStorageItem()
        spoiler.primary = "spoiler"
        spoiler.kind = .markup
        spoiler.metadata = ["structure": ["spoiler": "1"]]
        spoiler.begin = 0
        spoiler.end = 6
        message.references.append(spoiler)
        try realm.write {
            realm.add(account)
            realm.add(service)
            realm.add(row)
            realm.add(message)
        }
    }

    override func tearDown() {
        if let board { UIPasteboard.remove(withName: board.name) }
        board = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = saved
    }

    private func snapshot(expanded: Bool = false) throws -> NotificationCopySnapshot {
        let key = NotificationSelectionKey(row, in: realm)
        return try XCTUnwrap(NotificationCopySnapshot.resolve([key], in: realm,
            expandedPrimaries: expanded ? [key.primary] : []).first)
    }

    @discardableResult
    private func copy(_ snapshot: NotificationCopySnapshot, range: NSRange? = nil) -> Bool {
        guard let payload = NotificationCopyPayload.prepare([snapshot.target], in: realm,
            expandedPrimaries: snapshot.expanded ? [snapshot.target.key.primary] : [],
            selection: range.map { (snapshot, [$0]) }) else { return false }
        return payload.write(to: board, in: realm)
    }

    func testSingleAndBatchUseSameSafeTextInDisplayOrder() throws {
        let file = MessageReferenceStorageItem()
        file.primary = "file"
        file.kind = .media
        file.url = "https://example.test/hidden.jpg"
        file.metadata = ["media-type": "image/jpeg"]
        let author = MessageReferenceStorageItem()
        author.primary = "author"
        author.kind = .groupchat
        author.metadata = ["nickname": "Author", "id": "member"]
        let forward = MessageForwardsInlineStorageItem()
        forward.primary = "forward"
        forward.owner = row.owner
        forward.body = "private forward"
        let other = NotificationStorageItem()
        other.primary = "other"
        other.owner = row.owner
        other.category = .info
        other.shouldShow = true
        other.text = "Info"
        try realm.write {
            message.references.append(objectsIn: [file, author])
            message.inlineForwards.append(forward)
            realm.add(other)
        }
        let one = try snapshot()
        let key = one.target.key
        XCTAssertTrue(copy(one))
        XCTAssertEqual(board.string, NotificationSelectionActions.copyText([key], in: realm))
        XCTAssertTrue(one.text.hasPrefix("██████ … 👩🏽‍💻 кофе\u{301}"))
        for hidden in ["secret", "person@", "Author", "private forward", "https:", "unsafe fallback"] {
            XCTAssertFalse(one.text.contains(hidden))
        }
        let keys = [NotificationSelectionKey(other, in: realm), key]
        XCTAssertEqual(NotificationSelectionActions.copyText(keys, in: realm), "Info\n" + one.text)
        let targets = NotificationCopySnapshot.resolve(keys, in: realm).map(\.target)
        let payload = try XCTUnwrap(NotificationCopyPayload.prepare(targets, in: realm))
        XCTAssertTrue(payload.write(to: board, in: realm))
        XCTAssertEqual(board.string, "Info\n" + one.text)
        XCTAssertFalse(row.isRead)
    }

    func testIncognitoFragmentUsesMaskedUTF16AndRejectsBrokenCharactersAndInvalidRanges() throws {
        let group = GroupSnapshotStorageItem()
        group.owner = row.owner
        group.groupJID = row.jid
        group.primary = GroupStorageKey.groupPrimary(owner: row.owner, groupJID: row.jid)
        group.privacyRaw = GroupPrivacy.incognito.rawValue
        try realm.write { realm.add(group) }
        let one = try snapshot()
        XCTAssertEqual(one.text, "██████ … 👩🏽‍💻 кофе\u{301}")
        let emoji = (one.text as NSString).range(of: "👩🏽‍💻")
        let end = one.text.utf16.count
        for bad in [NSRange(location: emoji.location, length: 2), NSRange(location: end - 1, length: 1),
                    NSRange(location: -1, length: 1), NSRange(location: 0, length: 0),
                    NSRange(location: NSNotFound, length: 1), NSRange(location: 1, length: Int.max)] {
            XCTAssertFalse(copy(one, range: bad))
            XCTAssertEqual(board.string, "sentinel")
        }
        XCTAssertTrue(copy(one, range: emoji))
        XCTAssertEqual(board.string, "👩🏽‍💻")
        try realm.write { group.privacyRaw = GroupPrivacy.publicGroup.rawValue }
        XCTAssertFalse(copy(one, range: emoji))
        XCTAssertTrue(try snapshot().text.contains("person@example.test"))
        XCTAssertEqual(board.string, "👩🏽‍💻")
    }

    func testDiscontiguousSelectionNeverIncludesTheGapOrOverlappingText() throws {
        let one = try snapshot()
        let left = NSRange(location: 0, length: 1)
        let right = (one.text as NSString).range(of: "👩🏽‍💻")
        func prepare(_ ranges: [NSRange]) -> NotificationCopyPayload? {
            NotificationCopyPayload.prepare([one.target], in: realm, selection: (one, ranges))
        }
        XCTAssertNil(prepare([right, left]))
        XCTAssertNil(prepare([left, left]))
        XCTAssertNil(prepare([]))
        XCTAssertEqual(board.string, "sentinel")
        XCTAssertTrue(try XCTUnwrap(prepare([left, right])).write(to: board, in: realm))
        XCTAssertEqual(board.string, "█👩🏽‍💻")
    }

    func testExpandedTextIsSelectablePastCompactLimitAndChecksEvenAnEditOutsidePreview() throws {
        try realm.write { message.body += String(repeating: "я", count: 10000) + " финиш" }
        let compact = try snapshot()
        let full = try snapshot(expanded: true)
        XCTAssertFalse(compact.text.contains("финиш"))
        XCTAssertTrue(full.text.hasSuffix("финиш"))
        XCTAssertFalse(full.text.contains("secret"))
        XCTAssertEqual(NotificationSelectionActions.copyText([full.target.key], in: realm,
            expandedPrimaries: [row.primary]), full.text)
        let range = (full.text as NSString).range(of: "финиш")
        XCTAssertTrue(copy(full, range: range))
        XCTAssertEqual(board.string, "финиш")
        try realm.write { message.body += "!" }
        XCTAssertFalse(copy(full, range: range))
        try realm.write { message.editDate = Date() }
        XCTAssertFalse(copy(compact))
        XCTAssertEqual(board.string, "финиш")
    }

    func testRevocationAtMenuAndAfterPreparationNeverTouchesClipboard() throws {
        let one = try snapshot()
        let pending = try XCTUnwrap(NotificationCopyPayload.prepare([one.target], in: realm))
        func denied() {
            XCTAssertFalse(copy(one))
            XCTAssertFalse(pending.write(to: board, in: realm))
            XCTAssertEqual(board.string, "sentinel")
        }
        try realm.write { account.enabled = false }
        denied()
        try realm.write { account.enabled = true; service.node = "replacement.example.test" }
        denied()
        try realm.write { service.node = "notifications.example.test"; row.shouldShow = false }
        denied()
        try realm.write { row.shouldShow = true; message.isLocallyHiddenByReport = true }
        denied()
        try realm.write {
            message.isLocallyHiddenByReport = false
            row.metadata?["mentionExpiresAt"] = Date().timeIntervalSince1970 - 1
        }
        denied()
        try realm.write { row.metadata?["mentionExpiresAt"] = nil; message.editDate = Date() }
        denied()
        try realm.write { message.editDate = nil; realm.delete(row) }
        denied()
    }

    func testPreparedCopyRejectsContentAndSpoilerChangesEvenWithoutEditTimestamp() throws {
        let target = try snapshot().target
        let payload = try XCTUnwrap(NotificationCopyPayload.prepare([target], in: realm))
        let initial = message.body
        try realm.write { message.body = "Changed without a timestamp" }
        XCTAssertFalse(payload.write(to: board, in: realm))
        try realm.write {
            message.body = initial
            message.references[0].end = initial.utf16.count
        }
        XCTAssertFalse(payload.write(to: board, in: realm))
        XCTAssertEqual(board.string, "sentinel")
    }

    func testStoredPreviewIsAvailableWithoutHistoryButStopsOnRevisionOrInvalidation() throws {
        let preview = try XCTUnwrap(MentionNotificationPreview.local(message).dictionary)
        try realm.write {
            row.metadata?["mentionPreview"] = preview
            realm.delete(message)
        }
        let stored = try snapshot(expanded: true)
        XCTAssertFalse(stored.expanded)
        XCTAssertEqual(stored.text, "██████ … 👩🏽‍💻 кофе\u{301}")
        let payload = try XCTUnwrap(NotificationCopyPayload.prepare([stored.target], in: realm))
        try realm.write { row.metadata?["mentionPreview"] = nil }
        XCTAssertFalse(payload.write(to: board, in: realm))
        try realm.write { row.mentionLinkStatus = .invalidated }
        XCTAssertFalse(copy(stored))
        XCTAssertEqual(board.string, "sentinel")
    }

    func testPresentedSelectionClearsImmediatelyWhenAccountDisabled() throws {
        let reader = try NotificationTextSelectionViewController(snapshot: snapshot())
        reader.loadViewIfNeeded()
        let closed = expectation(description: "Selection revoked")
        reader.onInvalidated = { [weak reader] in
            reader?.invalidate()
            closed.fulfill()
        }
        reader.beginAppearanceTransition(true, animated: false)
        reader.endAppearanceTransition()
        XCTAssertFalse(reader.textView.text.isEmpty)
        try realm.write { account.enabled = false }
        wait(for: [closed], timeout: 2)
        XCTAssertTrue(reader.textView.text.isEmpty)
        XCTAssertNil(reader.snapshot)
        XCTAssertEqual(board.string, "sentinel")
    }

    func testMenuAndVoiceOverFollowVisibleRowAndDoNotEnterSelection() throws {
        let list = NotificationsListViewController()
        list.loadViewIfNeeded()
        let table = list.tableView
        let path = IndexPath(row: 0, section: 1)
        func reload() {
            list.applyMentionOpenDatasourceForTests(list.buildDatasourceSnapshot(
                filter: .mentions, filterAccount: account.jid).datasource)
        }
        func menu() -> UIContextMenuConfiguration? {
            list.tableView(table, contextMenuConfigurationForRowAt: path, point: .zero)
        }
        reload()
        XCTAssertNotNil(menu())
        XCTAssertFalse(list.isSelectingNotifications)
        XCTAssertFalse(row.isRead)
        let cell = list.tableView(table, cellForRowAt: path)
        XCTAssertTrue(cell.accessibilityCustomActions?.contains { $0.name == NotificationCopyAction.copy.title } == true)
        XCTAssertTrue(cell.accessibilityCustomActions?.contains { $0.name == NotificationCopyAction.selectText.title } == true)
        let visible = try XCTUnwrap(cell as? NotificationsListViewController.NotificationItemCell)
        XCTAssertFalse(try XCTUnwrap(visible.messageLabel.accessibilityLabel).contains("person@"))
        cell.prepareForReuse()
        XCTAssertNil(cell.accessibilityCustomActions)
        list.beginNotificationSelection()
        XCTAssertNil(menu())
        list.cancelNotificationSelection()
        XCTAssertTrue(try XCTUnwrap(list.datasource.first?.childs.first).isHeader)
        XCTAssertNil(list.tableView(table, contextMenuConfigurationForRowAt: .init(row: 0, section: 0), point: .zero))
        XCTAssertNotNil(menu())
        XCTAssertNotNil(list.contextCopyTarget)
        try realm.write { realm.delete(row) }
        reload()
        XCTAssertNil(list.contextCopyTarget)
        XCTAssertNil(menu())
        XCTAssertFalse(list.isSelectingNotifications)
    }

    func testEmptyPlaceholderAndWrongServiceCannotBeCopied() throws {
        let key = NotificationSelectionKey(row, in: realm)
        try realm.write { row.metadata?["xenService"] = "foreign.example.test" }
        XCTAssertEqual(NotificationSelectionActions.copyText([key], in: realm), "")
        try realm.write {
            row.metadata?["xenService"] = nil
            message.references.removeAll()
            message.body = ""
        }
        XCTAssertEqual(NotificationSelectionActions.copyText([key], in: realm), "")
        let list = NotificationsListViewController()
        list.loadViewIfNeeded()
        list.applyMentionOpenDatasourceForTests(list.buildDatasourceSnapshot(
            filter: .mentions, filterAccount: account.jid).datasource)
        XCTAssertEqual(list.datasource.last?.childs.first?.primary, row.primary)
        XCTAssertNotNil(list.tableView(list.tableView, contextMenuConfigurationForRowAt: .init(row: 0, section: 1), point: .zero))
        XCTAssertNil(list.contextCopyTarget)
    }

    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let until = Date().addingTimeInterval(4)
        while !condition() && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testGroupPrivacyChangeRefreshesTheCopyTargetWithoutChangingTheNotification() throws {
        let group = GroupSnapshotStorageItem()
        group.owner = row.owner
        group.groupJID = row.jid
        group.primary = GroupStorageKey.groupPrimary(owner: row.owner, groupJID: row.jid)
        group.privacyRaw = GroupPrivacy.publicGroup.rawValue
        try realm.write { realm.add(group) }
        let list = NotificationsListViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 900))
        window.rootViewController = UIViewController()
        window.isHidden = false
        window.rootViewController?.view.addSubview(list.view)
        list.subscribe()
        defer { list.unsubscribe(); window.isHidden = true }
        func target() -> NotificationCopyTarget? { list.datasource.first?.childs.first?.copyTarget }
        waitUntil { target()?.compact.contains("person@") == true }
        let initial = try XCTUnwrap(target())
        let index = IndexPath(row: 0, section: 0)
        // Exercise the transition after both debounced initial subscriptions
        // have delivered, without depending on an arbitrary sleep.
        for privacy in [GroupPrivacy.incognito, .publicGroup, .incognito] {
            XCTAssertNotNil(list.tableView(list.tableView, contextMenuConfigurationForRowAt: index, point: .zero))
            try realm.write { group.privacyRaw = privacy.rawValue }
            XCTAssertEqual(initial.isCurrent(in: realm), privacy == .publicGroup)
            waitUntil {
                list.contextCopyTarget == nil && target()?.compact.contains("person@") == (privacy == .publicGroup)
            }
        }
        XCTAssertEqual(board.string, "sentinel")
        XCTAssertFalse(row.isRead)
    }

    func testListActionsCopySingleThenSelectedFragmentThroughThePresentedSheet() throws {
        let list = NotificationsListViewController()
        list.notificationPasteboard = board
        let navigation = UINavigationController(rootViewController: list)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        list.loadViewIfNeeded()
        list.applyMentionOpenDatasourceForTests(list.buildDatasourceSnapshot(filter: .all,
            filterAccount: account.jid).datasource)
        window.layoutIfNeeded()

        func invoke(_ action: NotificationCopyAction) throws {
            let cell = list.tableView(list.tableView, cellForRowAt: .init(row: 0, section: 0))
            let accessible = try XCTUnwrap(cell.accessibilityCustomActions?.first { $0.name == action.title })
            XCTAssertTrue(try XCTUnwrap(accessible.actionHandler)(accessible))
        }
        let expected = try snapshot().text
        try invoke(.copy)
        waitUntil { self.board.string == expected }
        try invoke(.selectText)
        func presented() -> NotificationTextSelectionViewController? {
            (navigation.presentedViewController as? UINavigationController)?.topViewController
                as? NotificationTextSelectionViewController
        }
        waitUntil { presented()?.viewIfLoaded?.window != nil && presented()?.transitionCoordinator == nil }
        let sheet = try XCTUnwrap(presented())
        XCTAssertEqual(sheet.textView.text, expected)
        sheet.textView.selectedRange = (expected as NSString).range(of: "👩🏽‍💻")
        sheet.textView.copy(nil)
        waitUntil { self.board.string == "👩🏽‍💻" && presented() == nil }
        XCTAssertFalse(list.isSelectingNotifications)
        XCTAssertFalse(row.isRead)
        XCTAssertTrue(list.claimedMentionOpenNotificationPrimariesForTests.isEmpty)
    }

    func testSelectionViewAndKeyboardUseCheckedRangeAndNeverOfferRawData() throws {
        let one = try snapshot()
        let reader = NotificationTextSelectionViewController(snapshot: one)
        reader.loadViewIfNeeded()
        let text = reader.textView
        XCTAssertEqual(text.text, one.text)
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.canPerformAction(#selector(UIResponderStandardEditActions.cut(_:)), withSender: nil))
        var count = 0
        reader.onCopy = { ranges in
            count += 1
            XCTAssertEqual(ranges.count, 1)
            self.copy(one, range: ranges.first)
        }
        text.selectedRange = (one.text as NSString).range(of: "👩🏽‍💻")
        text.copy(nil)
        XCTAssertEqual(board.string, "👩🏽‍💻")
        try realm.write { message.body = "changed" }
        text.copy(nil)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(board.string, "👩🏽‍💻")
        reader.invalidate()
        XCTAssertTrue(text.text.isEmpty)
        text.copy(nil)
        XCTAssertEqual(count, 2)
    }
}
