import RealmSwift
import XCTest
@testable import xabber

final class GroupChatCanonicalMembersUITests: XCTestCase {
    @MainActor
    private func mentionChat(_ members: [GroupMember], role: GroupMemberRole = .admin) -> ChatViewController {
        let chat = ChatViewController()
        chat.owner = "Me@example.com/mobile"
        chat.jid = "stage@example.com"
        chat.conversationType = .group
        chat.canonicalGroupProjectionState = ChatGroupProjectionState(
            pinnedMessageIDs: nil, selfMemberID: "me",
            members: [GroupMember(id: "me", role: role, nickname: "Alex")] + members,
            memberCount: members.count + 1,
            capabilities: .derive(role: role, permissionSet: nil),
            isActive: true, isDeleted: false,
            groupPrimary: GroupStorageKey.groupPrimary(owner: chat.owner, groupJID: chat.jid),
            privacy: .incognito
        )
        return chat
    }

    @MainActor
    func testMentionSnapshotExcludesSelfByIDAndBareJIDAndPreservesNamesakes() throws {
        let chat = mentionChat([
            GroupMember(id: "old-self", jid: "me@example.com/desktop", role: .member, nickname: "Alex"),
            GroupMember(id: "b", jid: "hidden@example.com", role: .member, nickname: "Alex"),
            GroupMember(id: "a", role: .member, nickname: "Alex"),
            GroupMember(id: "a", role: .member, nickname: "Other"),
            GroupMember(id: "left", role: .some(.none), nickname: "Alex")
        ])
        let snapshot = try XCTUnwrap(chat.mentionSnapshot)
        let candidates = snapshot.candidates(for: "Alex")
        XCTAssertEqual(candidates.map(\.memberId), ["a", "b"])
        XCTAssertTrue(candidates.allSatisfy { $0.jid == nil })
        XCTAssertTrue(snapshot.candidates(for: "hidden").isEmpty)
        XCTAssertEqual(snapshot.memberCount, 6)
        chat.owner = "other@example.com"
        XCTAssertNil(chat.mentionSnapshot)
        XCTAssertEqual(snapshot.candidates(for: "Alex"), candidates)
    }

    @MainActor
    func testMentionSessionsKeepSeparateCursorsAndSelectionFollowsMemberAcrossRefresh() throws {
        var chat = mentionChat([
            GroupMember(id: "a", nickname: "Alice"), GroupMember(id: "b", nickname: "Bob")
        ])
        let first = ComposerMentionSuggestions()
        let second = ComposerMentionSuggestions()
        first.snapshotProvider = { chat.mentionSnapshot }
        second.snapshotProvider = { chat.mentionSnapshot }
        let composer = UITextView()
        composer.text = "Hi @"
        composer.selectedRange = NSRange(location: 4, length: 0)
        let caption = UITextView()
        caption.text = "@B"
        caption.selectedRange = NSRange(location: 2, length: 0)
        first.update(in: composer)
        second.update(in: caption)
        first.panel.moveSelection(offset: 1)
        chat = mentionChat([GroupMember(id: "b", nickname: "Bob")])
        first.update(in: composer)
        XCTAssertEqual(first.panel.highlightedIndex, 0)
        var pickedRange: NSRange?
        first.onSelect = { _, range in pickedRange = range }
        XCTAssertEqual(first.panel.selectHighlightedItem()?.memberId, "b")
        XCTAssertEqual(pickedRange, NSRange(location: 3, length: 1))
        XCTAssertTrue(first.panel.isHidden)
        XCTAssertFalse(second.panel.isHidden)
        XCTAssertEqual(caption.text, "@B")
        XCTAssertEqual(caption.selectedRange, NSRange(location: 2, length: 0))
        XCTAssertEqual(second.panel.items.map(\.memberId), ["b"])
    }

    @MainActor
    func testMissingHighlightedIDOrRevokedAllDoesNotSelectAnotherRecipient() throws {
        let session = ComposerMentionSuggestions()
        let editor = UITextView()
        editor.text = "@"
        editor.selectedRange = NSRange(location: 1, length: 0)
        let alex = GroupMember(id: "a", nickname: "Alex")
        var snapshot = ComposerMentionSnapshot(
            owner: "owner@example.com", groupJID: "room@example.com", selfMemberID: "me",
            senderRole: .owner, members: [alex]
        )
        session.snapshotProvider = { snapshot }
        session.update(in: editor)
        XCTAssertEqual(session.panel.items.first?.memberId, "a")
        snapshot = ComposerMentionSnapshot(
            owner: "owner@example.com", groupJID: "room@example.com", selfMemberID: "me",
            senderRole: .owner, members: [GroupMember(id: "b", nickname: "Alex")]
        )
        session.update(in: editor)
        XCTAssertNil(session.panel.selectHighlightedItem())
        session.panel.moveSelection(offset: -1)
        XCTAssertEqual(session.panel.highlightedIndex, 1)
        XCTAssertTrue(session.panel.items[1].isMentionAll)
        snapshot = ComposerMentionSnapshot(
            owner: "owner@example.com", groupJID: "room@example.com", selfMemberID: "me",
            senderRole: .member, members: [alex]
        )
        session.update(in: editor)
        session.update(in: editor)
        XCTAssertNil(session.panel.selectHighlightedItem())
        editor.text = "@A"
        editor.selectedRange = NSRange(location: 2, length: 0)
        session.update(in: editor)
        XCTAssertEqual(session.panel.selectHighlightedItem()?.memberId, "a")
    }

    @MainActor
    func testRestoredMentionQueryOnlyShowsInFocusedEditor() throws {
        let scene = try requireHostedForegroundWindowScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = HostedTestWindowRootController()
        window.rootViewController = host
        let chat = mentionChat([GroupMember(id: "b", nickname: "Bob")])
        let input = ModernXabberInputView(frame: CGRect(x: 0, y: 240, width: 360, height: 50))
        input.changeState(to: .normal)
        input.mentionConversationType = .group
        input.mentionSnapshotProvider = { chat.mentionSnapshot }
        host.view.addSubview(input)
        window.makeKeyAndVisible()
        defer {
            input.textField.resignFirstResponder()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        host.waitForAppearance()
        input.setComposerText("@B")
        input.textViewDidChange(force: true)
        XCTAssertTrue(input.mentionPanel.isHidden)
        XCTAssertTrue(input.textField.becomeFirstResponder())
        XCTAssertEqual(input.mentionPanel.items.map(\.memberId), ["b"])
        XCTAssertTrue(input.textField.resignFirstResponder())
        input.textViewDidChangeSelection(input.textField)
        XCTAssertNil(input.mentionPanel.superview)
        XCTAssertTrue(input.mentionPanel.isHidden)
    }

    @MainActor
    func testMentionSelectionCannotCrossAccountOrRoleChangeAndPanelClosesOnSearchAndRecording() throws {
        var chat = mentionChat([GroupMember(id: "a", nickname: "Alex")])
        let input = ModernXabberInputView(frame: .zero)
        input.changeState(to: .normal)
        input.mentionConversationType = .group
        input.mentionSnapshotProvider = { chat.mentionSnapshot }
        input.setComposerText("@A")
        input.textViewDidChange(force: true)
        let old = try XCTUnwrap(input.mentionPanel.items.first)
        chat.owner = "second@example.com"
        input.mentionPanel.onSelect?(old)
        XCTAssertEqual(input.currentPayload().body, "@A")
        XCTAssertTrue(input.mentionPanel.isHidden)
        chat = mentionChat([])
        input.textViewDidChange(force: true)
        let all = try XCTUnwrap(input.mentionPanel.items.first)
        chat = mentionChat([], role: .member)
        input.mentionPanel.onSelect?(all)
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .absent)
        chat = mentionChat([])
        for state in [ModernXabberInputView.InputBarState.search, .record] {
            input.changeState(to: .normal)
            input.textViewDidChange(force: true)
            XCTAssertFalse(input.mentionPanel.isHidden)
            input.changeState(to: state)
            XCTAssertTrue(input.mentionPanel.isHidden)
        }
    }

    @MainActor
    func testMentionSelectionRechecksTheMemberIDWhenAnotherPersonNowHasTheSameName() throws {
        let input = ModernXabberInputView(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
        input.changeState(to: .normal)
        input.mentionConversationType = .group
        var current = mentionChat([GroupMember(id: "old", nickname: "Alex")])
        input.mentionSnapshotProvider = { current.mentionSnapshot }
        input.setComposerText("@Al")
        input.textViewDidChange(force: true)
        let stale = try XCTUnwrap(input.mentionPanel.items.first)

        current = mentionChat([GroupMember(id: "new", nickname: "Alex")])
        input.mentionPanel.onSelect?(stale)
        XCTAssertEqual(input.currentPayload().body, "@Al")
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .absent)

        input.textViewDidChange(force: true)
        input.mentionPanel.onSelect?(try XCTUnwrap(input.mentionPanel.items.first))
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["new"]))
    }

    @MainActor
    func testMemberCellUpdatesAndClearsRoleIndicatorOnReuse() throws {
        let cell = CommonMemberTableCell(style: .default, reuseIdentifier: nil)
        func configure(_ role: GroupMemberRole) {
            cell.configure(avatarUrl: "", jid: "room@example.test", owner: "me@example.test", userId: "me",
                           title: "Alex", badge: "", isMe: true, subtitle: "", status: .online,
                           entity: .groupchat, role: role)
        }

        configure(.owner)
        XCTAssertEqual(cell.roleIndicator.image, try XCTUnwrap(imageLiteral("star.fill")))
        configure(.member)
        XCTAssertNil(cell.roleIndicator.image)
        configure(.admin)
        XCTAssertEqual(cell.roleIndicator.image, try XCTUnwrap(imageLiteral("star")))
        configure(.none)
        XCTAssertNil(cell.roleIndicator.image)
    }

    @MainActor
    func testGroupCopyPreservesMessageAuthorAfterSelfRename() throws {
        try withRenamedGroupAuthor { chat, message in
            let copy = try XCTUnwrap(chat.formatSelectedMessagesBodyForCopy(forwardedIdsManual: [message.primary]))
            XCTAssertTrue(copy.contains("Former name"))
            XCTAssertTrue(copy.contains(message.body))
            XCTAssertFalse(copy.contains("Alex"))
        }
    }

    @MainActor
    func testGroupEditPreviewUsesCurrentSelfNicknameAfterRename() throws {
        try withRenamedGroupAuthor { chat, message in
            let input = ModernXabberInputView(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
            input.changeState(to: .normal)
            chat.xabberInputView = input
            chat.lowPrioritySubscribtions()
            defer { chat.bag = .init() }
            let preview = input.contextPreviewPanel
            let updated = expectation(for: NSPredicate(format: "text == %@", "Alex"), evaluatedWith: preview.titleLabel)

            chat.editMessageId.accept(message.primary)

            wait(for: [updated], timeout: 2)
            XCTAssertFalse(preview.isHidden)
            XCTAssertEqual(preview.titleLabel.text, "Alex")
            XCTAssertEqual(input.currentPayload().body, message.body)
        }
    }

    @MainActor
    private func withRenamedGroupAuthor(_ check: (ChatViewController, MessageStorageItem) throws -> Void) throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let chat = mentionChat([])
        chat.ownerSender = Sender(id: chat.owner, displayName: "Account name")
        let message = MessageStorageItem()
        message.primary = "group-message"
        message.owner = chat.owner
        message.opponent = chat.jid
        message.conversationType = .group
        message.outgoing = true
        message.state = .sended
        message.body = "Group text"
        message.legacyBody = message.body
        let author = MessageReferenceStorageItem()
        author.primary = "group-author"
        author.kind = .groupchat
        author.metadata = ["id": "me", "nickname": "Former name"]
        message.references.append(author)
        try realm.write { realm.add(message) }
        try check(chat, message)
    }
}
