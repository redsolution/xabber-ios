import XCTest
@testable import xabber

final class GroupChatCanonicalMembersUITests: XCTestCase {
    @MainActor
    func testMentionSelectionRechecksTheMemberIDWhenAnotherPersonNowHasTheSameName() throws {
        let input = ModernXabberInputView(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
        input.changeState(to: .normal)
        input.mentionConversationType = .group
        func candidate(_ id: String) -> ComposerMentionCandidate {
            ComposerMentionCandidate(
                memberId: id, nickname: "Alex", uri: "xmpp:stage@example.com?members;id=\(id)",
                node: nil, jid: nil, secondaryText: id
            )
        }
        var current = candidate("old")
        input.mentionCandidatesProvider = { _ in [current] }
        input.setComposerText("@Al")
        input.textViewDidChange(force: true)
        let stale = try XCTUnwrap(input.mentionPanel.items.first)

        current = candidate("new")
        input.mentionPanel.onSelect?(stale)
        XCTAssertEqual(input.currentPayload().body, "@Al")
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .absent)

        input.textViewDidChange(force: true)
        input.mentionPanel.onSelect?(try XCTUnwrap(input.mentionPanel.items.first))
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["new"]))
    }

    func testCommonMemberCellUsesCanonicalRoleAndHasNoLegacyRightsDelegateSurface() throws {
        let root = repositoryRoot()
        let cell = try source(
            root,
            "xabber/controllers/chats/info_screens/cells/CommonMemberTableCell.swift"
        )
        let legacyRights = root.appendingPathComponent(
            "xabber/xmpp/groupchat/GroupchatRightsDelegateProtocol.swift"
        )

        XCTAssertTrue(cell.contains("role: GroupMemberRole"))
        XCTAssertFalse(cell.contains("GroupchatUserStorageItem"))
        XCTAssertFalse(cell.contains("GroupchatPermission"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyRights.path))
    }

    func testMentionCandidatesUseCanonicalMemberStorageAndTypedRefresh() throws {
        let root = repositoryRoot()
        let chat = try source(
            root,
            "xabber/controllers/chats/chat/ChatViewController.swift"
        )
        let subscriptions = try source(
            root,
            "xabber/controllers/chats/chat/rx/ChatViewController+HighPrioritySubscribtions.swift"
        )

        XCTAssertTrue(chat.contains("let state = mentionGroupState"))
        XCTAssertTrue(subscriptions.contains("self.canonicalGroupProjectionState = state"))
        XCTAssertTrue(chat.contains("groupchatService.refreshMembers"))
        XCTAssertTrue(chat.contains("GroupRepository(realm: WRealm.safe()).replaceMembers"))
        XCTAssertFalse(chat.contains("Results<GroupchatUserStorageItem>"))
        XCTAssertTrue(subscriptions.contains("previousState?.members != state.members"))
        XCTAssertFalse(subscriptions.contains("groupchats.requestMyPermissions"))
        XCTAssertFalse(subscriptions.contains("groupchats.getDefaultPermissions"))
    }

    func testGroupCopyAndEditPresentationNeverReadsMutableLegacyMemberCards() throws {
        let root = repositoryRoot()
        let copy = try source(
            root,
            "xabber/controllers/chats/chat/extension/ChatViewController+SelectionPanel.swift"
        )
        let edit = try source(
            root,
            "xabber/controllers/chats/chat/rx/ChatViewController+LowPrioritySubscribtions.swift"
        )

        XCTAssertFalse(copy.contains("GroupchatUserStorageItem"))
        XCTAssertTrue(copy.contains("groupchatAuthorNickname"))
        XCTAssertFalse(edit.contains("GroupchatUserStorageItem"))
        XCTAssertTrue(edit.contains("canonicalGroupProjectionState"))
        XCTAssertTrue(edit.contains(".selfMember?"))
    }

    private func repositoryRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ root: URL, _ relativePath: String) throws -> String {
        try String(
            contentsOf: root.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }
}
