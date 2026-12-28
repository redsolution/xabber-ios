import RealmSwift
import XCTest
@testable import xabber

@MainActor
final class MentionCardSearchHighlightTests: XCTestCase {
    typealias Cell = NotificationsListViewController.NotificationItemCell
    private let owner = MentionDetailFixture.owner
    private let group = MentionDetailFixture.group
    private let source = "origin@groups.example.test"
    private let url = "https://trail.example/article"

    private func labels(in view: UIView) -> [UILabel] {
        guard !view.isHidden else { return [] }
        if let label = view as? UILabel { return [label] }
        return view.subviews.flatMap { labels(in: $0) }
    }

    private func presented(_ cell: Cell, contains value: String) throws -> UILabel {
        try XCTUnwrap(labels(in: cell).first { $0.text?.contains(value) == true }, value)
    }

    private func highlighted(_ label: UILabel, _ text: String) -> Bool {
        guard let value = label.attributedText else { return false }
        let range = (value.string as NSString).range(of: text)
        guard range.location != NSNotFound else { return false }
        return value.attribute(.backgroundColor, at: range.location, effectiveRange: nil) != nil
    }

    private func makeRow(_ id: String, rich: Bool, in realm: Realm) throws -> NotificationStorageItem {
        let row = NotificationStorageItem()
        row.primary = id
        row.owner = owner
        row.jid = group
        row.sourceChatJid = group
        row.sourceArchivedId = id
        row.shouldShow = true
        row.isRead = false
        row.category = .mention
        let message = MessageStorageItem()
        message.primary = "message-" + id
        message.archivedId = id
        message.owner = owner
        message.opponent = group
        message.conversationType = .group
        message.body = rich ? "Café body \(url)" : "Unrelated"
        if rich {
            let ogp = MentionDetailFixture.reference(.ogp, ["url": url, "og:title": "Café page",
                "og:description": "Review CAFÉ"])
            ogp.begin = (message.body as NSString).range(of: url).location
            ogp.end = message.body.utf16.count
            let file = MentionDetailFixture.reference(.media, ["name": "Café.pdf", "media-type": "application/pdf"])
            message.references.append(objectsIn: [file, ogp])
        }
        for index in 0..<2 {
            let item = MessageForwardsInlineStorageItem()
            item.primary = "\(id)-\(index)"
            item.owner = owner
            item.forwardJid = source
            item.body = index == 0 ? "Cafe\u{301} then CAFÉ" : "Café second"
            item.references.append(MentionDetailFixture.reference(.groupchat, ["id": "member", "nickname": "Café author"]))
            message.inlineForwards.append(item)
        }
        try realm.write { realm.add(row); realm.add(message) }
        return row
    }

    private func configure(_ cell: Cell, row: NotificationStorageItem, card: MentionNotificationCard,
                           query: String, expanded: Bool = false) {
        cell.configure(jid: group, owner: owner, avatarUrl: nil, icon: "at",
            title: card.formattedTitle(), message: card.formattedBody(), date: row.date,
            isRead: false, mentionCard: card, isExpanded: expanded, searchQuery: query)
        let ready = expectation(description: "Visible details")
        ready.assertForOverFulfill = false
        cell.observeMentionDetails { _ in ready.fulfill() }
        wait(for: [ready], timeout: 4)
    }

    func testVisibleBlocksShareQueryWithoutExpandingResultsOrLeakingOnReuse() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let origin = GroupSnapshotStorageItem()
        origin.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: source)
        origin.owner = owner
        origin.groupJID = source
        origin.name = "Café origin"
        origin.privacyRaw = GroupPrivacy.publicGroup.rawValue
        try realm.write { realm.add(origin) }
        let row = try makeRow("shown", rich: true, in: realm)
        let other = try makeRow("excluded", rich: false, in: realm)
        let cards = MentionNotificationCard.resolve([row, other], in: realm, rosterMap: [:])
        let card = try XCTUnwrap(cards[row.primary])
        func resultIDs() -> [String] {
            [row, other].filter {
                NotificationsSupport.notification($0, rosterMap: [:], matchesSearchQuery: "cafe",
                    mentionCard: cards[$0.primary], in: realm)
            }.map(\.primary)
        }
        XCTAssertEqual(resultIDs(), ["shown"])
        let cell = Cell(style: .default, reuseIdentifier: nil)
        defer { cell.prepareForReuse() }
        configure(cell, row: row, card: card, query: " cafe ")
        for (text, match) in [("Café body", "Café"), ("Café author", "Café"), ("Café origin", "Café"),
                              ("then", "Cafe\u{301}"), ("then", "CAFÉ"), ("Café.pdf", "Café"),
                              ("Café page", "Café"), ("Review", "CAFÉ")] {
            XCTAssertTrue(try highlighted(presented(cell, contains: text), match), text)
        }
        XCTAssertFalse(labels(in: cell).contains { $0.text == "Café second" })
        let original = try presented(cell, contains: "Café page").accessibilityLabel
        configure(cell, row: row, card: card, query: "CAFE", expanded: true)
        XCTAssertTrue(try highlighted(presented(cell, contains: "Café second"), "Café"))
        configure(cell, row: row, card: card, query: "")
        XCTAssertFalse(try highlighted(presented(cell, contains: "Café page"), "Café"))
        XCTAssertEqual(try presented(cell, contains: "Café page").accessibilityLabel, original)
        cell.prepareForReuse()
        configure(cell, row: other, card: try XCTUnwrap(cards[other.primary]), query: "Unrelated")
        XCTAssertFalse(try highlighted(presented(cell, contains: "then"), "CAFÉ"))
        XCTAssertEqual(resultIDs(), ["shown"])
        XCTAssertFalse(row.isRead)
        XCTAssertFalse(other.isRead)
    }
}

extension MentionCardSearchHighlightTests {
    func testAddressHighlightUsesForwardSourcePolicyAndNeverFindsSpoiler() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let row = try makeRow("private", rich: false, in: realm)
        let message = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "message-private"))
        let origin = GroupSnapshotStorageItem()
        origin.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: source)
        origin.owner = owner
        origin.groupJID = source
        let outer = GroupSnapshotStorageItem()
        outer.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: group)
        outer.owner = owner
        outer.groupJID = group
        let spoiler = MentionDetailFixture.reference(.markup, ["structure": ["spoiler": "1"]])
        spoiler.begin = 0
        spoiler.end = 6
        try realm.write {
            realm.add(origin)
            realm.add(outer)
            message.inlineForwards[0].body = "secret person@example.test PERSON"
            message.inlineForwards[0].references.append(spoiler)
        }
        let cell = Cell(style: .default, reuseIdentifier: nil)
        defer { cell.prepareForReuse() }
        for privacy in [GroupPrivacy.incognito, .publicGroup] {
            try realm.write {
                origin.privacyRaw = privacy.rawValue
                outer.privacyRaw = (privacy == .incognito ? GroupPrivacy.publicGroup : .incognito).rawValue
            }
            let card = try XCTUnwrap(MentionNotificationCard.resolve([row], in: realm, rosterMap: [:])[row.primary])
            configure(cell, row: row, card: card, query: "person")
            let text = try presented(cell, contains: "PERSON")
            XCTAssertEqual(highlighted(text, "person@"), privacy == .publicGroup)
            XCTAssertTrue(highlighted(text, "PERSON"))
            XCTAssertFalse(text.text?.contains("secret") == true)
            XCTAssertFalse(highlighted(text, "█"))
        }
    }

    func testQueryOverlayRetainsParticipantContrastInBothThemesAndDoesNotMutateInput() throws {
        let colors = GroupMentionAppearance.colors(key: "member-2")
        let input = NSAttributedString(string: "@Кофе", attributes: [
            .foregroundColor: colors.text, .backgroundColor: colors.fill
        ])
        let result = NotificationSearchMatch.highlighted(input, query: "КОФЕ")
        let fg = try XCTUnwrap(result.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? UIColor)
        let bg = try XCTUnwrap(result.attribute(.backgroundColor, at: 1, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(fg, colors.text)
        XCTAssertEqual(bg, colors.fill)
        XCTAssertNotNil(result.attribute(.underlineStyle, at: 1, effectiveRange: nil))
        XCTAssertNil(input.attribute(.underlineStyle, at: 1, effectiveRange: nil))
        for style in [UIUserInterfaceStyle.dark, .light] {
            XCTAssertTrue(ChatSearchContrastPolicy.passesBodyText(foreground: fg, background: bg,
                compatibleWith: UITraitCollection(userInterfaceStyle: style)))
        }
        XCTAssertEqual(input.string, result.string)
    }

    func testRTLAndComposedEmojiHighlightOnlyDisplayedPreviewText() throws {
        let stack = MentionLinkStack()
        stack.imagesAllowed = { _ in false }
        let emoji = "👩🏽‍💻"
        let card = try XCTUnwrap(ChatLinkPreview(metadata: ["url": url, "og:title": "مرحبا\u{202E}\(emoji)",
            "og:description": "person@example.test مرحبا", "og:image": "https://hidden.example/image"]))
        XCTAssertEqual(card.title, "مرحبا \(emoji)")
        for query in ["مرحبا", emoji, "trail", "hidden"] {
            stack.show([card], owner: owner, expanded: true, maskAddresses: true,
                       searchQuery: query, valid: { true })
            let view = try XCTUnwrap(stack.arrangedSubviews.first)
            XCTAssertFalse(view.accessibilityLabel?.contains("person@") == true)
            let hits = labels(in: view).filter { highlighted($0, query) }
            XCTAssertEqual(hits.count, query == "مرحبا" ? 2 : (query == "hidden" ? 0 : 1))
            if query == emoji {
                let text = try XCTUnwrap(hits.first?.attributedText)
                var range = NSRange()
                _ = text.attribute(.backgroundColor, at: text.length - 1, effectiveRange: &range)
                XCTAssertEqual(range.length, emoji.utf16.count)
            }
        }
    }
}
