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
