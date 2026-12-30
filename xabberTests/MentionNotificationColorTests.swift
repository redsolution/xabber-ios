import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MentionNotificationColorTests: XCTestCase {
    let owner = "viewer@example.test"
    let group = "room@example.test"

    private func reference(_ id: String?, _ offset: Int, group: String? = nil) -> MessageReferenceStorageItem {
        let ref = MessageReferenceStorageItem()
        ref.kind = .mention
        ref.begin = offset
        ref.end = offset + 3
        ref.metadata = ["uri": "xmpp:\(group ?? self.group)?members" + (id.map { ";id=\($0)" } ?? "")]
        return ref
    }

    private func add(_ id: String, _ address: String?, owner: String, in realm: Realm) {
        let member = GroupMemberStorageItem()
        member.primary = GroupStorageKey.memberPrimary(owner: owner, groupJID: group, memberID: id)
        member.owner = owner
        member.groupJID = group
        member.nickname = "Sam"
        member.memberID = id
        member.jid = address
        realm.add(member)
    }

    func testNamesDoNotIdentifyMembersAndPrivateColorsStayScoped() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let snapshot = GroupSnapshotStorageItem()
        snapshot.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: group)
        snapshot.owner = owner
        snapshot.groupJID = group
        snapshot.privacyRaw = "public"
        let me = GroupSelfMembershipStorageItem()
        me.primary = snapshot.primary
        me.memberID = "self"
        try realm.write {
            realm.add(snapshot)
            realm.add(me)
            add("one", "one@example.test", owner: owner, in: realm)
            add("one", "other@example.test", owner: "b@example.test", in: realm)
            add("two", nil, owner: owner, in: realm)
        }
        let refs = [reference("one", 0), reference("two", 4), reference("self", 8), reference(nil, 12),
                    reference("absent", 16), reference("one", 20, group: "other@example.test")]
        func resolve() -> [Int: MentionCardTint] {
            MentionCardTint.resolve(refs, owner: owner, group: group, in: realm)
        }
        let tints = resolve()
        XCTAssertEqual(tints[0]?.key, "one@example.test")
        XCTAssertEqual(tints[4]?.key, "two")
        XCTAssertEqual(tints[8]?.personal, true)
        XCTAssertEqual(tints.count, 3)
        try realm.write { snapshot.privacyRaw = "incognito" }
        XCTAssertEqual(resolve()[0]?.key, group + "|one")
        XCTAssertEqual(resolve()[4]?.key, group + "|two")
    }

    func testShortAndFullTextUseChatPaletteWithoutLinksAndResetToNeutral() throws {
        let message = MessageStorageItem()
        message.body = "Sam"
        message.references.append(reference("one", 0))
        let preview = MentionNotificationPreview.local(message)
        let card = MentionNotificationCard(group: group, participantID: nil, avatar: nil, title: "", body: "Sam", runs: preview.runs)
        let tint = MentionCardTint(key: "one", personal: false, owner: owner)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for body in [nil, MentionExpandedBody(message, limit: 8192)] {
                let text = card.displayBody(for: traits, expanded: body, tints: [0: tint])
                let expected = GroupMentionAppearance.colors(key: "one")
                XCTAssertEqual((text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)?.resolvedColor(with: traits),
                               expected.text.resolvedColor(with: traits))
                XCTAssertNil(text.attribute(.link, at: 0, effectiveRange: nil))
                XCTAssertEqual(card.displayBody(for: traits).attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .label)
            }
        }
    }

    func testForwardUsesItsOwnGroupAndOwner() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let message = MessageStorageItem()
        message.primary = "parent"
        message.owner = owner
        message.opponent = "other@example.test"
        let forward = MessageForwardsInlineStorageItem()
        forward.primary = "forward"
        forward.owner = owner
        forward.forwardJid = group
        forward.body = "Sam"
        let author = MessageReferenceStorageItem()
        author.primary = "author"
        author.kind = .groupchat
        author.metadata = ["id": "author", "nickname": "A"]
        forward.references.append(objectsIn: [author, reference("one", 0)])
        message.inlineForwards.append(forward)
        try realm.write {
            add("one", nil, owner: owner, in: realm)
            realm.add(message)
        }
        XCTAssertEqual(MentionForwardBlock.blocks(in: message).first?.tints[0]?.key, group + "|one")
    }
}
