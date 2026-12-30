import XCTest
@testable import xabber

final class ChatGroupMessageChromePolicyTests: XCTestCase {
    private let owner = "owner@example.com"
    private let groupJid = "room@example.com"

    @MainActor
    private func enableMentionEditor(_ controller: ChatViewController) {
        controller.canonicalGroupProjectionState = ChatGroupProjectionState(
            pinnedMessageIDs: nil, selfMemberID: "self",
            members: [
                GroupMember(id: "self", role: .owner, nickname: "Alex"),
                GroupMember(id: "other", role: .member, nickname: "Alex"),
                GroupMember(id: "namesake", role: .member, nickname: "Alex")
            ],
            memberCount: 3, capabilities: .derive(role: .owner, permissionSet: nil),
            isActive: true, isDeleted: false,
            groupPrimary: GroupStorageKey.groupPrimary(owner: owner, groupJID: groupJid)
        )
        controller.xabberInputView = ModernXabberInputView(frame: .zero)
        controller.xabberInputView.mentionConversationType = .group
        controller.xabberInputView.delegate = controller
        controller.xabberInputView.changeState(to: .normal)
        controller.xabberInputView.isSendButtonEnabled = true
        controller.messagesCollectionView.messagesDataSource = controller
        controller.messagesCollectionView.messageCellDelegate = controller
    }

    @MainActor
    func testAuthorHitUsesCurrentMemberNotHistoricalNameAndPreservesReply() throws {
        let chat = makeController()
        let item = makeMessage(primary: "a1", userId: "other", nickname: "Old name")
        var row = mappedRows(chat, messages: [item]).row("a1")
        row.withAvatar = false
        row.avatarUrl = nil
        chat.datasource = [row]
        enableMentionEditor(chat)
        chat.attachedMessagesIds.accept(["reply-id"])
        let input = try XCTUnwrap(chat.xabberInputView)
        input.setComposerText("Hey there")
        input.textField.selectedRange = NSRange(location: 4, length: 5)

        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: 340, height: 160))
        cell.configure(with: row, at: IndexPath(item: 0, section: 0), and: chat.messagesCollectionView)
        cell.messageContainerView.frame = CGRect(x: 40, y: 0, width: 230, height: 100)
        cell.containerView.frame = CGRect(x: 10, y: 8, width: 210, height: 80)
        cell.authorView.frame = CGRect(x: 4, y: 0, width: 90, height: 24)
        input.isSendButtonEnabled = false
        XCTAssertNil(cell.authorView.accessibilityCustomActions)
        XCTAssertFalse(chat.didTapGroupAuthor(try XCTUnwrap(ChatGroupAuthorMention(message: row))))
        input.isSendButtonEnabled = true
        XCTAssertEqual(cell.authorView.accessibilityCustomActions?.count, 1)
        _ = cell.cellContentView(canHandle: CGPoint(x: 170, y: 65))
        XCTAssertEqual(input.currentPayload().body, "Hey there")
        XCTAssertTrue(cell.cellContentView(canHandle: CGPoint(x: 27, y: 14)))
        XCTAssertEqual(input.currentPayload().body, "Hey Alex ")
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["other"]))
        XCTAssertEqual(chat.draftMessageText.value, "Hey Alex")
        XCTAssertEqual(chat.attachedMessagesIds.value, ["reply-id"])
        cell.prepareForReuse()
        XCTAssertNil(cell.authorView.accessibilityCustomActions)
    }

    @MainActor
    func testAuthorMentionRequiresActiveRowGroupMemberAndWritableEditor() throws {
        let chat = makeController()
        let row = mappedRows(chat, messages: [
            makeMessage(primary: "a1", userId: "other", nickname: "Alex")
        ]).row("a1")
        chat.datasource = [row]
        enableMentionEditor(chat)
        let source = try XCTUnwrap(ChatGroupAuthorMention(message: row))
        XCTAssertTrue(chat.canMentionGroupAuthor(source))
        chat.xabberInputView.setComposerText("Draft")
        chat.isInSelectionMode.accept(true)
        XCTAssertFalse(chat.didTapGroupAuthor(source))
        chat.isInSelectionMode.accept(false)
        chat.xabberInputView.textField.isEditable = false
        XCTAssertFalse(chat.didTapGroupAuthor(source))
        chat.xabberInputView.textField.isEditable = true
        for id in ["self", "removed", ""] {
            var changed = row
            changed.groupchatAuthorId = id
            chat.datasource = [changed]
            XCTAssertFalse(chat.didTapGroupAuthor(source))
            if let changedSource = ChatGroupAuthorMention(message: changed) {
                XCTAssertFalse(chat.didTapGroupAuthor(changedSource))
            }
        }
        var foreign = row
        foreign.jid = "elsewhere@example.com"
        chat.datasource = [foreign]
        XCTAssertFalse(chat.didTapGroupAuthor(try XCTUnwrap(ChatGroupAuthorMention(message: foreign))))
        var outgoing = row
        outgoing.isOutgoing = true
        XCTAssertNil(ChatGroupAuthorMention(message: outgoing))
        var missingAuthor = row
        missingAuthor.withAuthor = false
        XCTAssertNil(ChatGroupAuthorMention(message: missingAuthor))
        chat.datasource = [row]
        chat.canonicalGroupProjectionState?.parentJID = "parent@example.com"
        XCTAssertFalse(chat.didTapGroupAuthor(source))
        XCTAssertEqual(chat.xabberInputView.currentPayload().body, "Draft")
    }

    func testSingleIncomingGroupMessageDrawsAuthorAvatarAndReservesAvatarSpace() throws {
        let controller = makeController()
        let message = makeMessage(primary: "a1", userId: "user-a", nickname: "Alexey")

        let row = mappedRows(controller, messages: [message]).row("a1")

        XCTAssertTrue(row.withAuthor)
        XCTAssertTrue(row.withAvatar)
        XCTAssertTrue(row.reservesAvatarSpace)
        XCTAssertEqual(row.avatarUrl, "https://avatars.example.com/user-a.png")
    }

    func testIncomingSameAuthorSeriesDrawsAuthorOnOldestAndAvatarOnNewest() throws {
        let controller = makeController()
        let messages = [
            makeMessage(primary: "a1", userId: "user-a", nickname: "Alexey", timestamp: 100),
            makeMessage(primary: "a2", userId: "user-a", nickname: "Alexey", timestamp: 110),
            makeMessage(primary: "a3", userId: "user-a", nickname: "Alexey", timestamp: 120)
        ]

        let rows = mappedRows(controller, messages: messages)

        XCTAssertEqual(rows.realRows.map(\.primary), ["a1", "a2", "a3"])
        XCTAssertEqual(rows.realRows.map(\.withAuthor), [true, false, false])
        XCTAssertEqual(rows.realRows.map(\.withAvatar), [false, false, true])
        XCTAssertEqual(rows.realRows.map(\.reservesAvatarSpace), [true, true, true])
        XCTAssertNil(rows.row("a1").avatarUrl)
        XCTAssertNil(rows.row("a2").avatarUrl)
        XCTAssertEqual(rows.row("a3").avatarUrl, "https://avatars.example.com/user-a.png")
    }

    func testSkeletonPreservesReservedSpaceWithoutDrawingExtraAvatars() throws {
        let controller = makeController()
        let items = [
            makeMessage(primary: "a1", userId: "a", nickname: "A", timestamp: 100),
            makeMessage(primary: "a2", userId: "a", nickname: "A", timestamp: 101)
        ]
        let context = controller.captureDatasourceMappingContext(layoutWidthOverride: 390)
        let mapped = controller.mapDataset(dataset: items, context: context)
        let rows = ChatSkeletonRow.local(mapped)
        let bubbles = rows.filter { $0.kind == .bubble }
        XCTAssertEqual(bubbles.map(\.showsAvatar), [false, true])
        XCTAssertEqual(bubbles.map(\.avatarWidth), [44, 44])
        for (row, item) in zip(bubbles, items) {
            let layout = try XCTUnwrap(mapped.layoutSnapshot.layout(forPrimary: item.primary))
            XCTAssertEqual(row.containerSize, layout.messageContainerSize)
            XCTAssertEqual(row.tail, layout.tail)
        }
    }

    func testWideBubblesKeepTheDirectionOfTheMappedMessage() throws {
        let controller = makeController()
        let context = controller.captureDatasourceMappingContext(layoutWidthOverride: 320)
        for outgoing in [false, true] {
            let item = makeMessage(primary: "wide", userId: outgoing ? owner : "peer",
                                   nickname: "A", outgoing: outgoing)
            item.body = String(repeating: "wide message ", count: 8)
            item.legacyBody = item.body
            let mapped = controller.mapDataset(dataset: [item], context: context)
            let message = try XCTUnwrap(mapped.datasource.first { $0.primary == item.primary })
            let row = try XCTUnwrap(ChatSkeletonRow.local(mapped).first { $0.kind == .bubble })
            let shapes = ChatSkeletonRow.shapes(rows: [row], size: CGSize(width: 320, height: row.height), section: .zero)
            XCTAssertEqual(row.side, message.isOutgoing ? .right : .left)
            XCTAssertFalse(shapes.isEmpty)
            XCTAssertTrue(shapes.allSatisfy { $0.tone == (message.isOutgoing ? .outgoing : .incoming) })
        }
    }

    func testNarrowingMeasuredSkeletonPreservesUnreadRowAndAvatarGutter() throws {
        let controller = makeController()
        let context = controller.captureDatasourceMappingContext(layoutWidthOverride: 768)
        let items = (0..<6).map { index in
            let item = makeMessage(primary: "row-\(index)", userId: "a", nickname: "A",
                                   timestamp: TimeInterval(100 + index))
            item.body = String(repeating: "wide text ", count: 15)
            item.legacyBody = item.body
            return item
        }
        let mapped = controller.mapDataset(dataset: items, context: context)
        let window = ChatSkeletonRow.localWindow(mapped, target: items[1].primary)
        let original = ChatSkeletonComposition(local: window.rows, context: context, height: 320,
            section: .zero, targetIndex: window.index, alignment: .top)
        let narrow = controller.captureDatasourceMappingContext(layoutWidthOverride: 320)
        let resized = original.resized(context: narrow, height: 320, section: .zero, alignment: .top)
        let index = try XCTUnwrap(window.index)
        XCTAssertGreaterThan(original.local[index].containerSize.width, 320)
        XCTAssertEqual(resized.local[index].avatarWidth, 44)
        XCTAssertFalse(resized.local[index].showsAvatar)
        XCTAssertEqual(resized.bottom - resized.local[index...].reduce(0) { $0 + $1.height }, 0, accuracy: 0.5)
        let shapes = ChatSkeletonRow.shapes(rows: resized.rows, size: CGSize(square: 320),
                                             section: .zero, alignedBottom: resized.bottom)
        XCTAssertFalse(shapes.isEmpty)
        XCTAssertTrue(shapes.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= 320 })
    }

    func testOpeningSkeletonAlignsMeasuredUnreadAndExactAnchors() throws {
        let controller = makeController()
        let context = controller.captureDatasourceMappingContext(layoutWidthOverride: 360)
        let items = (0..<20).map { makeMessage(primary: "a" + String($0), userId: "a",
            nickname: "A", timestamp: TimeInterval(100 + $0)) }
        let local = ChatSkeletonRow.local(controller.mapDataset(dataset: items, context: context))
        let index = 4
        let below = local[index...].reduce(CGFloat.zero) { $0 + $1.height }
        let top = ChatSkeletonComposition(local: local, context: context, height: 360,
            section: .zero, targetIndex: index, alignment: .top)
        XCTAssertEqual(top.bottom - below, 0, accuracy: 0.5)
        let centered = ChatSkeletonComposition(local: local, context: context, height: 360,
            section: .zero, targetIndex: index, alignment: .center)
        XCTAssertEqual(centered.bottom - below + local[index].height / 2, 180, accuracy: 0.5)
        let short = ChatSkeletonComposition(local: local, context: context, height: 360,
            section: .zero, targetIndex: local.count - 1, alignment: .top)
        XCTAssertEqual(short.bottom, 360)
    }

    func testShortHistoryAddsStableOlderRunsWithoutMovingMeasuredShapes() throws {
        let controller = makeController()
        let items = [
            makeMessage(primary: "a1", userId: "a", nickname: "A", timestamp: 100),
            makeMessage(primary: "a2", userId: "a", nickname: "A", timestamp: 101)
        ]
        for width: CGFloat in [320, 390, 768] {
            let context = controller.captureDatasourceMappingContext(layoutWidthOverride: width)
            let local = ChatSkeletonRow.local(controller.mapDataset(dataset: items, context: context))
            let section = UIEdgeInsets(top: 2, left: 0, bottom: 3, right: 0)
            let size = CGSize(width: width, height: 980)
            let measured = ChatSkeletonRow.shapes(rows: local, size: size, section: section)
            let composition = ChatSkeletonComposition(local: local, context: context, height: size.height, section: section)
            let filled = ChatSkeletonRow.shapes(rows: composition.rows, size: size, section: section)
            let extra = filled.dropFirst(measured.count)
            XCTAssertTrue(extra.contains { $0.avatar == .message })
            XCTAssertTrue(extra.contains { $0.tone == .incoming })
            XCTAssertTrue(extra.contains { $0.tone == .outgoing })
            XCTAssertLessThanOrEqual(extra.map(\.frame.minY).min() ?? .infinity, 8)
            XCTAssertLessThanOrEqual(extra.map(\.frame.maxY).max() ?? .infinity,
                                     measured.map(\.frame.minY).min() ?? 0)
            XCTAssertEqual(filled.prefix(measured.count).map(\.frame), measured.map(\.frame))
            let repeated = ChatSkeletonComposition(local: local, context: context, height: size.height, section: section)
            XCTAssertEqual(filled.map(\.frame), ChatSkeletonRow.shapes(
                rows: repeated.rows, size: size, section: section).map(\.frame))

            let exact = local.reduce(CGFloat.zero) { $0 + $1.height + section.vertical }
            let full = ChatSkeletonComposition(local: local, context: context, height: exact, section: section)
            XCTAssertEqual(full.rows.count, local.count)
        }
    }

    func testOutgoingGroupMessageDoesNotDrawAuthorAvatarOrReserveAvatarSpace() throws {
        let controller = makeController()
        let message = makeMessage(
            primary: "outgoing",
            userId: "owner-user",
            nickname: "Me",
            outgoing: true
        )

        let row = mappedRows(controller, messages: [message]).row("outgoing")

        XCTAssertFalse(row.withAuthor)
        XCTAssertFalse(row.withAvatar)
        XCTAssertFalse(row.reservesAvatarSpace)
        XCTAssertNil(row.avatarUrl)
    }

    func testIncomingSeriesRestartsAfterOutgoingAndDifferentParticipant() throws {
        let controller = makeController()
        let messages = [
            makeMessage(primary: "a1", userId: "user-a", nickname: "Alexey", timestamp: 100),
            makeMessage(primary: "outgoing", userId: "owner-user", nickname: "Me", outgoing: true, timestamp: 110),
            makeMessage(primary: "a2", userId: "user-a", nickname: "Alexey", timestamp: 120),
            makeMessage(primary: "b1", userId: "user-b", nickname: "Boris", timestamp: 130),
            makeMessage(primary: "a3", userId: "user-a", nickname: "Alexey", timestamp: 140)
        ]

        let rows = mappedRows(controller, messages: messages)

        XCTAssertEqual(rows.row("a1").withAuthor, true)
        XCTAssertEqual(rows.row("a1").withAvatar, true)
        XCTAssertEqual(rows.row("a2").withAuthor, true)
        XCTAssertEqual(rows.row("a2").withAvatar, true)
        XCTAssertEqual(rows.row("b1").withAuthor, true)
        XCTAssertEqual(rows.row("b1").withAvatar, true)
        XCTAssertEqual(rows.row("a3").withAuthor, true)
        XCTAssertEqual(rows.row("a3").withAvatar, true)
        XCTAssertEqual(["a1", "a2", "b1", "a3"].map { rows.row($0).reservesAvatarSpace }, [true, true, true, true])
        XCTAssertFalse(rows.row("outgoing").reservesAvatarSpace)
    }

    func testDateChangeBreaksIncomingSameAuthorSeries() throws {
        let controller = makeController()
        let dayOne = Date(timeIntervalSince1970: 1_700_000_000)
        let dayTwo = dayOne.addingTimeInterval(24 * 60 * 60)
        let messages = [
            makeMessage(primary: "a1", userId: "user-a", nickname: "Alexey", date: dayOne),
            makeMessage(primary: "a2", userId: "user-a", nickname: "Alexey", date: dayTwo)
        ]

        let rows = mappedRows(controller, messages: messages)

        XCTAssertTrue(rows.row("a1").withAuthor)
        XCTAssertTrue(rows.row("a1").withAvatar)
        XCTAssertTrue(rows.row("a2").withAuthor)
        XCTAssertTrue(rows.row("a2").withAvatar)
        XCTAssertEqual(rows.realRows.map(\.reservesAvatarSpace), [true, true])
    }

    private func makeController() -> ChatViewController {
        let controller = ChatViewController()
        controller.owner = owner
        controller.jid = groupJid
        controller.conversationType = .group
        controller.ownerSender = Sender(id: owner, displayName: "Owner")
        controller.opponentSender = Sender(id: groupJid, displayName: groupJid)
        controller.showSkeletonObserver.accept(false)
        return controller
    }

    private func makeMessage(
        primary: String,
        userId: String,
        nickname: String,
        outgoing: Bool = false,
        timestamp: TimeInterval = 100,
        date: Date? = nil
    ) -> MessageStorageItem {
        let sentDate = date ?? Date(timeIntervalSince1970: timestamp)
        let message = MessageStorageItem()
        message.primary = primary
        message.owner = owner
        message.opponent = groupJid
        message.conversationType = .group
        message.messageId = primary
        message.archivedId = "archive-\(primary)"
        message.body = "Message \(primary)"
        message.legacyBody = message.body
        message.date = sentDate
        message.sentDate = sentDate
        message.outgoing = outgoing
        message.state = outgoing ? .sended : .read
        message.isRead = true

        let author = MessageReferenceStorageItem()
        author.primary = "\(primary)-author"
        author.owner = owner
        author.jid = groupJid
        author.messageId = primary
        author.kind = .groupchat
        author.metadata = [
            "id": userId,
            "jid": outgoing ? owner : "\(userId)@example.com",
            "nickname": nickname,
            "role": "member",
            "badge": "",
            "avatar_uri": "https://avatars.example.com/\(userId).png"
        ]
        message.references.append(author)

        return message
    }

    private func mappedRows(
        _ controller: ChatViewController,
        messages: [MessageStorageItem]
    ) -> MappedRows {
        MappedRows(rows: controller.mapDataset(dataset: messages))
    }
}

private struct MappedRows {
    let rows: [ChatViewController.Datasource]

    var realRows: [ChatViewController.Datasource] {
        rows.filter { !$0.isFakeMessage }
    }

    func row(
        _ primary: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> ChatViewController.Datasource {
        guard let row = realRows.first(where: { $0.primary == primary }) else {
            XCTFail("Expected mapped row \(primary)", file: file, line: line)
            fatalError("Missing mapped row \(primary)")
        }
        return row
    }
}
