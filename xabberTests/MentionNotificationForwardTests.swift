import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MentionNotificationForwardTests: XCTestCase {
    let owner = "viewer@example.test"

    private func forward(_ body: String, name: String = "Ada") -> MessageForwardsInlineStorageItem {
        let f = MessageForwardsInlineStorageItem()
        f.owner = owner
        f.body = body
        f.forwardNickname = name
        f.forwardJid = "unlisted@example.test"
        f.primary = UUID().uuidString
        return f
    }

    func testForwardsPreserveOrderAndDoNotEnterTheExportedPreview() {
        let message = MessageStorageItem()
        message.owner = owner
        message.body = "Comment"
        let first = forward("Top secret")
        let spoiler = MessageReferenceStorageItem()
        spoiler.kind = .markup
        spoiler.begin = 4
        spoiler.end = 10
        spoiler.metadata = ["structure": ["spoiler": "1"]]
        first.references.append(spoiler)
        first.subforwards.append(forward("Private nested content"))
        message.inlineForwards.append(objectsIn: [first, forward("Second", name: "Ben")])
        let cards = MentionForwardBlock.blocks(in: message)
        XCTAssertEqual(cards.map(\.author), ["Ada", "Ben"])
        XCTAssertEqual(cards.map(\.body), ["Top ██████", "Second"])
        XCTAssertEqual(cards.first?.nestedCount, 1)
        XCTAssertFalse(MentionNotificationPreview.local(message).body.contains("Second"))
        message.isLocallyHiddenByReport = true
        XCTAssertTrue(MentionForwardBlock.blocks(in: message).isEmpty)
    }

    func testForeignAndHiddenForwardsDoNotExposeDataAndIncognitoUsesMemberAlias() {
        let message = MessageStorageItem()
        message.owner = owner
        let member = MessageReferenceStorageItem()
        member.kind = .groupchat
        member.metadata = ["nickname": "Leaf", "id": "member-7", "jid": "secret@example.test"]
        let incognito = forward("Visible", name: "Local address book name")
        incognito.references.append(member)
        let foreign = forward("Other account")
        foreign.owner = "other@example.test"
        let hidden = forward("Concealed")
        let ref = MessageReferenceStorageItem()
        ref.isLocallyHiddenByReport = true
        hidden.references.append(ref)
        message.inlineForwards.append(objectsIn: [foreign, incognito, hidden])
        let cards = MentionForwardBlock.blocks(in: message)
        XCTAssertEqual(cards.map(\.author), ["Leaf"])
        XCTAssertEqual(cards.map(\.body), ["Visible"])
        incognito.body = "Edited"
        XCTAssertEqual(MentionForwardBlock.blocks(in: message).first?.body, "Edited")
    }
}
