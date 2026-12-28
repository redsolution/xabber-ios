import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MentionNotificationMarkupTests: XCTestCase {
    let owner = MentionDetailFixture.owner
    let url = "https://trail.example/path"

    private func reference(_ fields: [String: String], _ text: String, in body: String) -> MessageReferenceStorageItem {
        let ref = MentionDetailFixture.reference(.markup, ["structure": fields])
        let range = (body as NSString).range(of: text)
        ref.begin = range.location
        ref.end = NSMaxRange(range)
        return ref
    }

    func testVisibleCardPreservesListsHeadingCodeAndPassiveMentions() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let row = NotificationStorageItem()
        row.primary = "row"
        row.owner = owner
        row.jid = MentionDetailFixture.group
        row.sourceChatJid = row.jid
        row.sourceArchivedId = "id"
        row.shouldShow = true
        row.isRead = false
        row.category = .mention
        let message = MessageStorageItem()
        message.primary = "message"
        message.owner = owner
        message.conversationType = .group
        message.opponent = row.jid
        message.archivedId = "id"
        let body = "Heading\n1. First\n- Second\none\ntwo\n@Ace \(url)"
        message.body = body
        let mention = reference([:], "@Ace", in: body)
        mention.kind = .mention
        mention.url = "xmpp:\(row.jid)?members;id=alice"
        let link = reference([:], url, in: body)
        link.url = url
        link.metadata = ["uri": url, "styles": ["uri"]]
        message.references.append(objectsIn: [
            reference(["heading": "1"], "Heading", in: body),
            reference(["li": "1", "listType": "ordered"], "1. First", in: body),
            reference(["li": "1", "listType": "bullet"], "- Second", in: body),
            reference(["pre": "swift"], "one\ntwo", in: body), mention, link
        ])
        try realm.write { realm.add(row); realm.add(message) }
        let card = try XCTUnwrap(MentionNotificationCard.resolve([row], in: realm, rosterMap: [:])[row.primary])
        let cell = NotificationsListViewController.NotificationItemCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 360, height: 360)
        cell.configure(jid: row.jid, owner: owner, avatarUrl: nil, icon: "at",
            title: card.formattedTitle(), message: card.formattedBody(), date: row.date,
            isRead: false, mentionCard: card, isExpanded: true, searchQuery: "Second")
        defer { cell.prepareForReuse() }
        let shown = expectation(description: "Rich presentation")
        cell.observeMentionDetails { _ in shown.fulfill() }
        wait(for: [shown], timeout: 3)
        cell.layoutIfNeeded()
        let rendered = try XCTUnwrap(cell.messageLabel.attributedText)
        XCTAssertEqual(rendered.string, body)
        func attribute(_ name: NSAttributedString.Key, _ needle: String) -> Any? {
            rendered.attribute(name, at: (body as NSString).range(of: needle).location, effectiveRange: nil)
        }
        let font = try XCTUnwrap(attribute(.font, "Heading") as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertGreaterThan((attribute(.paragraphStyle, "1.") as? NSParagraphStyle)?.headIndent ?? 0, 0)
        XCTAssertNotNil(attribute(ChatAttributedBodyFormatter.listMarker, "- Second"))
        XCTAssertNotNil(attribute(.backgroundColor, "Second"))
        XCTAssertNotNil(attribute(ChatAttributedBodyFormatter.codeBlock, "one"))
        XCTAssertNil(attribute(.link, "@Ace"))
        XCTAssertNil(attribute(.link, url))
        XCTAssertFalse(cell.messageLabel.isUserInteractionEnabled)
        XCTAssertFalse(row.isRead)
    }
}

extension MentionNotificationMarkupTests {
    private func preview(_ url: String, in body: String, title: String = "Sent title") -> MessageReferenceStorageItem {
        let ref = reference([:], url, in: body)
        ref.kind = .ogp
        ref.metadata = ["url": url, "og:title": title, "og:description": "Provided by sender",
                        "og:image": "https://cdn.example/cover.png"]
        return ref
    }

    func testAdmitsOnlyVisibleUniqueMatchingWebLinksInBodyOrder() throws {
        let next = "https://other.example/next"
        let body = "🎒 " + url + " " + next
        let first = preview(url, in: body)
        let second = preview(next, in: body)
        let wrong = preview(url, in: body)
        wrong.metadata = ["url": "https://other.example/", "og:title": "Foreign"]
        let value = MentionMarkup(body: body, references: [second, first, wrong, first], owner: owner)
        XCTAssertEqual(value.cards(through: body.utf16.count).map(\.url.absoluteString), [url, next])
        XCTAssertTrue(value.cards(through: first.end - 1).isEmpty)
        XCTAssertEqual(value.cards(through: first.end).first?.description, "Provided by sender")
        XCTAssertTrue(MentionMarkup(body: body, references: [], owner: owner).cards(through: 500).isEmpty)
        for key in ["pre", "spoiler", "markdown"] {
            let masked = reference([key: "1"], url, in: body)
            XCTAssertTrue(MentionMarkup(body: body, references: [first, masked], owner: owner).cards(through: 500).isEmpty)
        }
        let hidden = preview(url, in: body)
        hidden.isLocallyHiddenByReport = true
        let foreign = preview(url, in: body)
        foreign.owner = "other@example.test"
        let sensitive = preview(url, in: body)
        sensitive.isSensitive = true
        let invalid = MentionMarkup(body: body, references: [hidden, foreign, sensitive, wrong], owner: owner)
        XCTAssertTrue(invalid.cards(through: 500).isEmpty)
        for target in ["ftp://trail.example/path", "https://x:y@trail.example/path", "https://"] {
            let ref = preview(target, in: target)
            XCTAssertTrue(MentionMarkup(body: target, references: [ref], owner: owner).cards(through: 500).isEmpty)
        }
    }

    func testXENMarkupAndSuppliedMetadataAfterRemovedPrefix() throws {
        let copy = try MentionDetailFixture.copy("""
        <body>geo:1,2Heading \(url)</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='7'>
          <geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>1</lat><lon>2</lon></geoloc>
        </reference>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='7' end='14'>
          <heading xmlns='https://xabber.com/protocol/markup' level='1'/>
        </reference>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='0'>
          <ogp xmlns='https://xabber.com/protocol/ogp' url='\(url)'>
            <meta property='og:title' content='Sent title'/>
          </ogp>
        </reference>
        """)
        XCTAssertEqual(copy.body, "Heading \(url)")
        XCTAssertEqual(copy.markup.cards(through: copy.body.utf16.count).first?.title, "Sent title")
        let card = MentionNotificationCard(group: nil, participantID: nil, avatar: nil, title: "", body: copy.body, runs: copy.runs)
        let rendered = card.displayBody(for: .current, markup: copy.markup)
        let heading = try XCTUnwrap(rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(heading.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertEqual(card.formattedBody().string, copy.body)
        XCTAssertFalse(card.formattedBody().string.contains("Sent title"))
    }

    func testBadUTF16OffsetsDoNotAffectPageBoundaryOrCaption() throws {
        let body = "A👨‍👩‍👧‍👦Z"
        let invalid = reference(["heading": "1"], body, in: body)
        invalid.begin = 2
        let valid = reference(["monospace": "1"], body, in: body)
        let splitSequence = reference(["heading": "1"], body, in: body)
        splitSequence.begin = 3
        let markup = MentionMarkup(body: body, references: [invalid, splitSequence, valid], owner: owner)
        XCTAssertEqual(markup.references(through: body.utf16.count).count, 1)
        let page = MentionExpandedBody(body, limit: 3) { _ in [] }
        let card = MentionNotificationCard(group: nil, participantID: nil, avatar: nil, title: "",
            body: body, runs: [], supplement: "File")
        let rendered = card.displayBody(for: .current, expanded: page, markup: markup)
        XCTAssertEqual(rendered.string, "A\nFile")
        func traits(_ text: NSAttributedString, _ offset: Int) throws -> UIFontDescriptor.SymbolicTraits {
            try XCTUnwrap(text.attribute(.font, at: offset, effectiveRange: nil) as? UIFont).fontDescriptor.symbolicTraits
        }
        XCTAssertTrue(try traits(rendered, 0).contains(.traitMonoSpace))
        XCTAssertFalse(try traits(rendered, 2).contains(.traitMonoSpace))
        XCTAssertFalse(try traits(card.displayBody(for: .current, markup: markup), body.utf16.count - 1).contains(.traitBold))
    }
}

extension MentionNotificationMarkupTests {
    func testDeniedImageAndReplacedURLHaveOnlyPassiveCurrentText() throws {
        let stack = MentionLinkStack()
        stack.imagesAllowed = { _ in false }
        let card = try XCTUnwrap(ChatLinkPreview(metadata: preview(url, in: url).metadata))
        let newer = try XCTUnwrap(ChatLinkPreview(metadata: ["url": "https://new.example", "og:title": "Edited"]))
        stack.show([card, newer], owner: owner, expanded: false, valid: { true })
        let first = try XCTUnwrap(stack.arrangedSubviews.first as? ChatLinkPreviewView)
        XCTAssertEqual(stack.arrangedSubviews.count, 1)
        XCTAssertFalse(first.accessibilityActivate())
        XCTAssertFalse(first.accessibilityTraits.contains(.link))
        XCTAssertTrue(first.accessibilityLabel?.contains("trail.example") == true)
        XCTAssertTrue(first.subviews.compactMap { $0 as? UIImageView }.allSatisfy(\.isHidden))
        stack.show([card, newer], owner: owner, expanded: true, valid: { true })
        XCTAssertEqual(stack.arrangedSubviews.count, 2)
        stack.show([newer], owner: owner, expanded: true, valid: { true })
        XCTAssertNil(first.superview)
        XCTAssertEqual(stack.arrangedSubviews.first?.accessibilityLabel, "Edited, new.example")
        stack.reset()
        XCTAssertTrue(stack.isHidden)
    }

    func testProxyFailureKeepsTheTextAndShrinksThePreview() async throws {
        let stack = MentionLinkStack()
        stack.imagesAllowed = { _ in true }
        stack.makeView = { card, owner in
            ChatLinkPreviewView(card: card, outgoing: false, owner: owner) { _, _ in
                throw URLError(.notConnectedToInternet)
            }
        }
        let card = try XCTUnwrap(ChatLinkPreview(metadata: preview(url, in: url).metadata))
        let resized = expectation(description: "Text fallback")
        stack.show([card], owner: owner, expanded: true, valid: { true }) { resized.fulfill() }
        await fulfillment(of: [resized], timeout: 2)
        let first = try XCTUnwrap(stack.arrangedSubviews.first as? ChatLinkPreviewView)
        XCTAssertTrue(first.accessibilityLabel?.contains("Sent title") == true)
        XCTAssertTrue(first.subviews.compactMap { $0 as? UIImageView }.allSatisfy(\.isHidden))
    }
}
