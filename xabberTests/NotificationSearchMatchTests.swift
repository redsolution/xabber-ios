import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class NotificationSearchMatchTests: XCTestCase {
    func testNonOverlappingMatchesUseActualUTF16Lengths() {
        let term = "👩‍💻"
        let text = term + "Cafe\u{301} CAFÉ"
        XCTAssertEqual(NotificationSearchMatch.ranges(in: text, query: " cafe "), [
            NSRange(location: term.utf16.count, length: 5),
            NSRange(location: term.utf16.count + 6, length: 4)
        ])
        XCTAssertEqual(NotificationSearchMatch.ranges(in: text, query: term), [NSRange(location: 0, length: term.utf16.count)])
        XCTAssertEqual(NotificationSearchMatch.ranges(in: "Анна упомянула Анну", query: "аНН").count, 2)
        XCTAssertTrue(NotificationSearchMatch.ranges(in: "Анна", query: "\n ").isEmpty)
    }

    func testQueryChangeClearingAndReusePreserveMentionColorAndFont() throws {
        let ref = ChatAttributedBodyReference.mention(begin: 0, end: 4, destination: nil)
        let run = try XCTUnwrap(MentionNotificationPreview.Run(ref, length: 4))
        let card = MentionNotificationCard(group: "room", participantID: nil, avatar: nil,
            title: "Анна упомянула Анну", body: "Анна упомянула Анну", runs: [run])
        let cell = NotificationsListViewController.NotificationItemCell(style: .default, reuseIdentifier: nil)
        func configure(_ query: String) {
            cell.configure(jid: "room@example.test", owner: "owner@example.test", avatarUrl: nil,
                icon: "at", title: card.formattedTitle(), message: card.formattedBody(), date: Date(),
                isRead: false, mentionCard: card, searchQuery: query)
        }
        configure("Анн")
        let last = (card.body as NSString).range(of: "Анну").location
        for label in [cell.titleLabel, cell.messageLabel] {
            XCTAssertNotNil(label.attributedText?.attribute(.backgroundColor, at: 0, effectiveRange: nil))
            XCTAssertNotNil(label.attributedText?.attribute(.backgroundColor, at: last, effectiveRange: nil))
        }
        configure("АННА")
        let text = try XCTUnwrap(cell.messageLabel.attributedText)
        XCTAssertNotNil(text.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        XCTAssertNil(text.attribute(.backgroundColor, at: last, effectiveRange: nil))
        let font = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        cell.prepareForReuse()
        configure("")
        XCTAssertNil(cell.messageLabel.attributedText?.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        XCTAssertEqual(cell.messageLabel.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .label)
        XCTAssertEqual(card.body, text.string)
    }

    func testGlobalCellHighlightsOnlyTheSanitizedResultAndClearsOnReuse() throws {
        let row = NotificationStorageItem()
        row.primary = "local"
        row.owner = "a@example.test"
        let key = NotificationSelectionKey(row, service: "service.example.test")
        var hit = NotificationSearchHit(target: .local(key), generation: 1, category: .mention,
            title: "Café", body: "cafe\u{301} ███", date: Date(), searchQuery: "cafe")
        let controller = ChatSearchResultsController()
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        controller.configureSearchResultCell(cell, with: .notificationRow(hit))
        XCTAssertNotNil(cell.usernameLabel.attributedText?.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        XCTAssertNotNil(cell.messageLabel.attributedText?.attribute(.backgroundColor, at: 4, effectiveRange: nil))
        hit.searchQuery = ""
        controller.configureSearchResultCell(cell, with: .notificationRow(hit))
        XCTAssertNil(cell.messageLabel.attributedText?.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        XCTAssertEqual(cell.messageLabel.text, hit.body)
    }

    func testCategoryOnlyCanMatchButSpoilersAndPrivateAddressesCannotBeHighlighted() throws {
        let message = MessageStorageItem()
        message.body = "secret Ana"
        let spoiler = MessageReferenceStorageItem()
        spoiler.kind = .markup
        spoiler.begin = 0
        spoiler.end = 6
        spoiler.metadata = ["structure": ["spoiler": "1"]]
        message.references.append(spoiler)
        let card = MentionNotificationCard(group: nil, participantID: nil, avatar: nil,
            title: "Ana", body: message.previewBody, runs: [])
        let row = NotificationStorageItem()
        row.category = .mention
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        func matches(_ query: String) -> Bool {
            NotificationsSupport.notification(row, rosterMap: [:], matchesSearchQuery: query, mentionCard: card, in: realm)
        }
        XCTAssertFalse(matches("secret"))
        XCTAssertTrue(matches("mentions"))
        XCTAssertTrue(matches(" "))
        XCTAssertTrue(NotificationSearchMatch.ranges(in: card.body, query: "mentions").isEmpty)
        let privateText = "ana@example.test Ana" as NSString
        XCTAssertEqual(NotificationSearchMatch.ranges(in: privateText as String, query: "ana", maskAddresses: true),
                       [privateText.range(of: "Ana")])
    }
}
