import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MentionNotificationExpansionTests: XCTestCase {
    func testCompactLimitCountsBytesAndKeepsComposedCharacters() {
        let message = MessageStorageItem()
        for bytes in [4095, 4096, 4097] {
            message.body = String(repeating: "a", count: bytes)
            let preview = MentionNotificationPreview.local(message)
            XCTAssertEqual(preview.isTruncated, bytes > 4096)
            XCTAssertEqual(preview.body.utf8.count, min(bytes, 4096))
        }
        let prefix = String(repeating: "я", count: 2045)
        message.body = prefix + "👨‍👩‍👧‍👧 конец"
        XCTAssertEqual(MentionNotificationPreview.local(message).body, prefix + "…")
        XCTAssertEqual(MentionExpandedBody(message, limit: 2046).text, prefix)
        XCTAssertEqual(MentionExpandedBody(message, limit: 8192).text, message.body)
    }

    func testExpansionMasksBeforeSlicingAndRebuildsFullRanges() throws {
        let message = MessageStorageItem()
        let prefix = String(repeating: "я", count: 2045)
        message.body = prefix + "secret" + String(repeating: "б", count: 9000) + " конец"
        let hidden = MessageReferenceStorageItem()
        hidden.kind = .markup
        hidden.metadata = ["structure": ["spoiler": "1"]]
        hidden.begin = 2045
        hidden.end = 2051
        let formatted = MessageReferenceStorageItem()
        formatted.kind = .markup
        formatted.metadata = ["styles": ["bold"]]
        formatted.begin = 2044
        formatted.end = message.body.utf16.count
        message.references.append(objectsIn: [hidden, formatted])
        let preview = MentionNotificationPreview.local(message)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(preview).count, 16384)
        XCTAssertFalse(preview.body.contains("s"))
        let first = MentionExpandedBody(message, limit: 8192)
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.text.utf16.count, 8192)
        let full = MentionExpandedBody(message, limit: 16384)
        XCTAssertFalse(full.hasMore)
        XCTAssertFalse(full.text.contains("secret"))
        XCTAssertTrue(full.text.hasSuffix(" конец"))
        XCTAssertEqual(full.runs.last?.end, full.text.utf16.count)
        XCTAssertEqual(full.runs.last?.styles, ["bold"])
    }

    func testVisibleCardCanReachLastPageAndCollapseWithoutExposingSpoilersOrReading() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let row = NotificationStorageItem()
        row.primary = "notification"
        row.owner = "viewer@example.test"
        row.jid = "room@example.test"
        row.sourceChatJid = row.jid
        row.sourceArchivedId = "stanza"
        row.shouldShow = true
        row.category = .mention
        row.isRead = false
        let message = MessageStorageItem()
        message.primary = "message"
        message.owner = row.owner
        message.opponent = row.jid
        message.conversationType = .group
        message.archivedId = "stanza"
        message.body = "secret " + String(repeating: "слово ", count: 1600) + "конец"
        let ref = MessageReferenceStorageItem()
        ref.kind = .markup
        ref.begin = 0
        ref.end = 6
        ref.metadata = ["structure": ["spoiler": "1"]]
        message.references.append(ref)
        try realm.write { realm.add(row); realm.add(message) }
        let card = try XCTUnwrap(MentionNotificationCard.resolve([row], in: realm, rosterMap: [:])[row.primary])
        let cell = NotificationsListViewController.NotificationItemCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 360, height: 300)
        cell.configure(jid: row.jid, owner: row.owner, avatarUrl: nil, icon: "at",
            title: card.formattedTitle(), message: card.formattedBody(), date: row.date,
            isRead: false, mentionCard: card, searchQuery: "слово")
        cell.layoutIfNeeded()
        let page = expectation(description: "Initial portion")
        let hidden = expectation(description: "Source no longer available")
        let tail = expectation(description: "Final portion")
        var waitingForRemoval = false
        cell.observeMentionDetails { [weak cell] changed in
            guard let cell else { return }
            if changed && cell.messageLabel.text == nil { hidden.fulfill() }
            if !waitingForRemoval && !cell.moreTextButton.isHidden { page.fulfill() }
            if cell.messageLabel.text?.hasSuffix("конец") == true { tail.fulfill() }
        }
        defer { cell.prepareForReuse() }
        XCTAssertEqual(cell.messageLabel.numberOfLines, 4)
        cell.mentionExpansionButton.sendActions(for: .touchUpInside)
        wait(for: [page], timeout: 4)
        XCTAssertEqual(cell.messageLabel.numberOfLines, 0)
        XCTAssertFalse(cell.messageLabel.text?.contains("secret") ?? true)
        cell.moreTextButton.sendActions(for: .touchUpInside)
        wait(for: [tail], timeout: 4)
        XCTAssertTrue(cell.moreTextButton.isHidden)
        XCTAssertFalse(cell.messageLabel.accessibilityLabel?.contains("secret") ?? false)
        XCTAssertNotNil(cell.messageLabel.attributedText?.attribute(.backgroundColor, at: 7, effectiveRange: nil))
        cell.mentionExpansionButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(cell.messageLabel.numberOfLines, 4)
        waitingForRemoval = true
        XCTAssertEqual(cell.messageLabel.text, card.body)
        cell.mentionExpansionButton.sendActions(for: .touchUpInside)
        try realm.write { message.isDeleted = true }
        wait(for: [hidden], timeout: 4)
        XCTAssertTrue(cell.mentionExpansionButton.isHidden)
        cell.mentionExpansionButton.sendActions(for: .touchUpInside)
        XCTAssertNil(cell.messageLabel.text)
        XCTAssertFalse(row.isRead)
    }

    func testExpandedObservationFollowsHistoryEditAndDeletionWithoutReading() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let row = NotificationStorageItem()
        row.primary = "xen"
        row.owner = "a@example.test"
        row.jid = "room@example.test"
        row.sourceChatJid = row.jid
        row.sourceArchivedId = "original"
        row.shouldShow = true
        row.category = .mention
        row.isRead = false
        try realm.write { realm.add(row) }
        let source = try XCTUnwrap(MentionCardSource(row, in: realm))
        let missing = expectation(description: "Waiting for history")
        let loaded = expectation(description: "Tail visible")
        let edited = expectation(description: "Edited")
        let removed = expectation(description: "Deleted")
        let observer = MentionCardDetails.observe(source, expandedLimit: 8192) { detail, changed in
            if !changed { missing.fulfill() }
            else if detail?.expandedBody?.text.hasSuffix("конец") == true { loaded.fulfill() }
            else if detail?.expandedBody?.text == "правка" { edited.fulfill() }
            else if detail == nil { removed.fulfill() }
        }
        defer { observer?.invalidate() }
        wait(for: [missing], timeout: 3)
        let message = MessageStorageItem()
        message.primary = "msg"
        message.owner = row.owner
        message.opponent = row.jid
        message.conversationType = .group
        message.archivedId = "original"
        message.body = String(repeating: "я", count: 4097) + "конец"
        try realm.write { realm.add(message) }
        wait(for: [loaded], timeout: 3)
        try realm.write { message.body = "правка"; message.editDate = Date() }
        wait(for: [edited], timeout: 3)
        try realm.write { realm.delete(message) }
        wait(for: [removed], timeout: 3)
        XCTAssertFalse(row.isRead)
    }
}
