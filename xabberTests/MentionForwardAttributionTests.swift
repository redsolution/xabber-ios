import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MentionForwardAttributionTests: XCTestCase {
    let owner = MentionDetailFixture.owner
    let a = "one@groups.example.test"
    let b = "two@groups.example.test"
    let stamp = Date(timeIntervalSince1970: 1_700_000_000)

    func source(_ jid: String, _ name: String?, _ privacy: GroupPrivacy = .publicGroup) -> GroupSnapshotStorageItem {
        let row = GroupSnapshotStorageItem()
        row.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: jid)
        row.owner = owner
        row.groupJID = jid
        row.privacyRaw = privacy.rawValue
        row.name = name
        return row
    }

    func forward(_ jid: String, date: Date?, id: String = "alice") -> MessageForwardsInlineStorageItem {
        let f = MessageForwardsInlineStorageItem()
        f.owner = owner
        f.primary = UUID().uuidString
        f.forwardJid = jid
        f.forwardNickname = "Private roster name"
        f.body = "Text"
        f.originalDate = date
        if !id.isEmpty {
            f.references.append(MentionDetailFixture.reference(.groupchat, [
                "id": id, "nickname": "Leaf", "jid": "private@example.test"
            ]))
        }
        return f
    }

    func history(_ items: [MessageForwardsInlineStorageItem], groups: [GroupSnapshotStorageItem]) throws -> MessageStorageItem {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let message = MessageStorageItem()
        message.primary = UUID().uuidString
        message.owner = owner
        message.inlineForwards.append(objectsIn: items)
        try realm.write {
            realm.add(groups)
            realm.add(message)
        }
        return message
    }

    func labels(_ view: UIView) -> [String] {
        if let label = view as? UILabel { return [label.text ?? ""] }
        return view.subviews.flatMap { labels($0) }
    }

    func testAdjacentHeadersRequireSameGroupAndAuthorButEachTimeSurvives() throws {
        let message = try history([forward(a, date: stamp), forward(a, date: stamp.addingTimeInterval(60)),
                                   forward(b, date: stamp.addingTimeInterval(120))],
                                  groups: [source(a, "Garden"), source(b, "Sailing")])
        let stack = MentionForwardStack()
        stack.show(MentionForwardBlock.blocks(in: message), expanded: true) { true }
        let text = labels(stack)
        XCTAssertEqual(text.filter { $0 == "Leaf" }.count, 2)
        XCTAssertTrue(text.contains("Garden"))
        XCTAssertTrue(text.contains("Sailing"))
        let formatter = L10n.formatters.dateFormatter(dateStyle: .short, timeStyle: .short)
        for offset in [0.0, 60.0, 120.0] {
            XCTAssertTrue(text.contains(formatter.string(from: stamp.addingTimeInterval(offset))))
        }
        XCTAssertFalse(text.joined().contains("@"))
        XCTAssertFalse(text.joined().contains("Private"))
    }
}

extension MentionForwardAttributionTests {
    func testUnavailableGroupMissingDateAndDirectChatCannotBorrowAttribution() throws {
        let inactive = source(b, "Departed")
        inactive.lifecycleStateRaw = GroupLifecycleState.inactive.rawValue
        let message = try history([
            forward(a, date: nil), forward(b, date: stamp), forward("friend@example.test", date: nil, id: ""),
            forward("unknown@groups.example.test", date: stamp)
        ], groups: [source(a, a, .incognito), inactive])
        let cards = MentionForwardBlock.blocks(in: message)
        XCTAssertEqual(cards.count, 4)
        guard cards.count == 4 else { return }
        XCTAssertEqual(cards[0].attribution.privacy, .incognito)
        XCTAssertNil(cards[0].attribution.date)
        XCTAssertFalse(try XCTUnwrap(cards[0].attribution.sourceTitle).contains("@"))
        XCTAssertNil(cards[1].attribution.sourceTitle)
        XCTAssertEqual(cards[1].attribution.date, stamp)
        XCTAssertNil(cards[2].attribution.sourceTitle)
        XCTAssertNil(cards[2].attribution.date)
        XCTAssertNil(cards[3].attribution.sourceTitle)
        let stack = MentionForwardStack()
        stack.show(cards, expanded: true) { true }
        XCTAssertFalse(labels(stack).joined().contains("Departed"))
        XCTAssertFalse(labels(stack).joined().contains("@"))
    }

    func testXENUsesNestedDelayAndRechecksAccessInTheOwnersRealm() throws {
        let copy = try MentionDetailFixture.copy("""
        <body>fallback</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='8'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <delay xmlns='urn:xmpp:delay' stamp='2023-11-14T22:13:20Z'/>
            <message xmlns='jabber:client' from='\(a)' to='\(owner)' type='chat'>
              <body>Inside</body>
              <x xmlns='https://xabber.com/protocol/groups'><user id='alice'><nickname>Leaf</nickname></user></x>
            </message>
          </forwarded>
        </reference>
        """)
        let block = try XCTUnwrap(copy.forwards.first)
        XCTAssertEqual(block.attribution.date, stamp)
        XCTAssertEqual(block.author, "Leaf")
        let group = source(a, "Garden")
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let other = source(a, "Wrong account")
        other.owner = "other@example.test"
        other.primary = GroupStorageKey.groupPrimary(owner: other.owner, groupJID: a)
        try realm.write { realm.add(other) }
        XCTAssertNil(block.resolved(in: realm).attribution.sourceTitle)
        try realm.write { realm.add(group) }
        XCTAssertEqual(block.resolved(in: realm).attribution.sourceTitle, "Garden")
        let membership = GroupSelfMembershipStorageItem()
        membership.primary = group.primary
        membership.owner = owner
        membership.groupJID = a
        membership.stateRaw = GroupSelfMembershipState.none.rawValue
        try realm.write { realm.add(membership) }
        XCTAssertNil(block.resolved(in: realm).attribution.sourceTitle)
    }
}

extension MentionForwardAttributionTests {
    func testDayBoundaryDifferentMemberAndKnownRemainder() throws {
        var items = [forward(a, date: stamp), forward(a, date: stamp.addingTimeInterval(86400)),
                     forward(a, date: stamp.addingTimeInterval(86400), id: "another")]
        for _ in 3..<18 { items.append(forward(a, date: nil)) }
        let message = try history(items, groups: [source(a, "Garden")])
        let blocks = MentionForwardBlock.blocks(in: message)
        XCTAssertEqual(blocks.count, 16)
        XCTAssertEqual(blocks.last?.remaining, 2)
        let stack = MentionForwardStack()
        stack.show(blocks, expanded: true) { true }
        XCTAssertEqual(labels(stack).filter { $0 == "Text" }.count, 16)
        XCTAssertGreaterThanOrEqual(labels(stack).filter { $0 == "Leaf" }.count, 3)
        XCTAssertTrue(labels(stack).contains { $0.contains("+2") })
        stack.show(blocks, expanded: false) { true }
        XCTAssertEqual(labels(stack).filter { $0 == "Text" }.count, 1)
        XCTAssertTrue(labels(stack).contains { $0.contains("+17") })
        XCTAssertFalse(stack.isUserInteractionEnabled)
    }
}

extension MentionForwardAttributionTests {
    func testXENWithoutOriginalTimeOmitsTheReceiptTimeAndOnlyRetainsFirstLevel() throws {
        let copy = try MentionDetailFixture.copy("""
        <body>fallback</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='8'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <message xmlns='jabber:client' from='friend@example.test' to='\(owner)' type='chat'>
              <body>Inside</body>
            </message>
          </forwarded>
        </reference>
        """)
        let block = try XCTUnwrap(copy.forwards.first)
        XCTAssertNil(block.attribution.date)
        XCTAssertNil(block.attribution.sourceTitle)
        let view = MentionForwardStack()
        view.show(copy.forwards, expanded: false) { true }
        XCTAssertFalse(labels(view).joined().contains("@"))
        XCTAssertFalse(labels(view).joined().contains("2026"))
        view.show([], expanded: false) { false }
        XCTAssertTrue(view.arrangedSubviews.isEmpty)
    }

    func testSameNameFromTwoSourcesAndDynamicTypeDoNotMergeAcrossGroups() throws {
        let message = try history([forward(a, date: stamp), forward(b, date: stamp)],
                                  groups: [source(a, "الحديقة"), source(b, "الحديقة")])
        let stack = MentionForwardStack()
        stack.semanticContentAttribute = .forceRightToLeft
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        traits.performAsCurrent {
            stack.show(MentionForwardBlock.blocks(in: message), expanded: true) { true }
        }
        XCTAssertEqual(labels(stack).filter { $0 == "Leaf" }.count, 2)
        XCTAssertEqual(labels(stack).filter { $0 == "الحديقة" }.count, 2)
        let size = stack.systemLayoutSizeFitting(CGSize(width: 190, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        XCTAssertGreaterThan(size.height, 0)
        XCTAssertTrue(size.height.isFinite)
    }
}
