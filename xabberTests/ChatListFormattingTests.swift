import UIKit
import XCTest
import XMPPFramework
@testable import xabber

@MainActor
final class ChatListFormattingTests: XCTestCase {
    private func message(_ body: String) -> MessageStorageItem {
        let message = MessageStorageItem()
        message.body = body
        return message
    }

    private func mark(_ part: String, in message: MessageStorageItem, styles: [String] = [],
                      structure: [String: String] = [:], quote: Bool = false) {
        let range = (message.body as NSString).range(of: part)
        XCTAssertNotEqual(range.location, NSNotFound)
        let ref = MessageReferenceStorageItem()
        ref.kind = quote ? .quote : .markup
        ref.begin = range.location
        ref.end = NSMaxRange(range)
        ref.metadata = ["styles": styles, "structure": structure]
        message.references.append(ref)
    }

    private func preview(_ message: MessageStorageItem) -> LastChatMessagePreviewPolicy.Preview {
        LastChatMessagePreviewPolicy.preview(for: message, blankMessageText: "Empty")
    }

    func testLeadingQuoteExcludesReplyAndPreservesComparisons() {
        let item = message("a > b\nпоезд в 21:40\nответ")
        mark("a > b\nпоезд в 21:40", in: item, quote: true)
        XCTAssertEqual(preview(item).text, "» a > b поезд в 21:40")
    }

    func testLaterQuoteDoesNotHideOriginalMessage() {
        let item = message("Ответ\nцитата")
        mark("цитата", in: item, quote: true)
        XCTAssertEqual(preview(item).text, "Ответ цитата")
    }

    func testSyncQuoteStripsOnlyOneLegacyMarkerAndHidesReply() throws {
        let xml = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" type="chat"><body>&gt; Hello&#10;Reply</body>
        <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="0" end="10">
          <quote xmlns="https://xabber.com/protocol/markup"/>
        </reference></message>
        """)
        let row = try XCTUnwrap(LastChatListSyncPreviewParser.projection(owner: "me@example.org",
            conversationPrimary: "chat", lastMessageID: "1", messageElement: xml))
        XCTAssertEqual(row.text, "» Hello")
    }
}

extension ChatListFormattingTests {
    private func row(_ value: LastChatMessagePreviewPolicy.Preview, group: Bool = false, name: String = "Room") -> LastChatsViewController.Datasource {
        .init(jid: "room@example.org", owner: "me@example.org", username: name, attributedUsername: nil,
              message: value.text, formatting: value.formatting, date: nil, state: nil, isMute: false, isSynced: true,
              status: .offline, entity: group ? .groupchat : .contact, conversationType: group ? .group : .regular,
              unread: 0, unreadString: nil, hasUnreadMention: false, color: .clear, isDraft: false, hasAttachment: false,
              userNickname: group ? "Саша" : nil, isSystemMessage: value.isItalic, isPinned: false, subRequest: false,
              isEncrypted: false, avatarUrl: nil, hasErrorInChat: false, updateTS: 0, isVerificationActionRequired: false,
              specialMessageKind: .none, avatars: [])
    }

    private func traits(_ label: UILabel, _ token: String) throws -> UIFontDescriptor.SymbolicTraits {
        let text = try XCTUnwrap(label.attributedText)
        let index = (text.string as NSString).range(of: token).location
        guard index != NSNotFound else { XCTFail(token); return [] }
        return try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? UIFont).fontDescriptor.symbolicTraits
    }

    func testNestedTraitsSurviveWhitespaceEmojiAndGroupReuse() throws {
        let item = message("  🎒 a@b.org\n\n  готов финальный макет  ")
        mark("готов финальный", in: item, styles: ["bold"])
        mark("финальный макет", in: item, styles: ["italic"])
        let formatted = row(preview(item), group: true)
        let controller = LastChatsViewController()
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        controller.configureChatCell(cell, with: formatted)
        let label = cell.messageLabel
        XCTAssertEqual(label.text, "🎒 a@b.org готов финальный макет")
        XCTAssertEqual(cell.subtitleLabel.text, "Саша")
        XCTAssertEqual(label.numberOfLines, 1)
        XCTAssertTrue(try traits(label, "готов").contains(.traitBold))
        XCTAssertTrue(try traits(label, "финальный").contains([.traitBold, .traitItalic]))
        XCTAssertTrue(try traits(label, "макет").contains(.traitItalic))
        let plain = row(preview(message(formatted.message)), group: true)
        XCTAssertFalse(LastChatsViewController.Datasource.compareContent(formatted, plain))
        controller.configureChatCell(cell, with: plain)
        XCTAssertTrue(try traits(label, "финальный").intersection([.traitBold, .traitItalic]).isEmpty)
    }

    func testQuoteTintAndMaskAreRemovedOnReuse() throws {
        let item = message("Код 1234\nответ")
        mark("Код 1234", in: item, structure: ["quote":"1"])
        mark("1234", in: item, structure: ["spoiler":"1"])
        mark("Код", in: item, styles: ["bold"])
        let controller = LastChatsViewController()
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        controller.configureChatCell(cell, with: row(preview(item)))
        let label = cell.messageLabel
        XCTAssertEqual(label.text, "» Код ████")
        XCTAssertEqual(label.numberOfLines, 2)
        XCTAssertTrue(try traits(label, "Код").contains([.traitItalic, .traitBold]))
        let text = try XCTUnwrap(label.attributedText)
        XCTAssertNotNil(text.attribute(.foregroundColor, at: 0, effectiveRange: nil))
        XCTAssertEqual(item.body, "Код 1234\nответ")
        cell.prepareForReuse()
        controller.configureChatCell(cell, with: row(preview(message("Привет"))))
        XCTAssertFalse(try traits(label, "Привет").contains(.traitItalic))
        XCTAssertEqual(label.textColor, .secondaryLabel)
    }

    func testSourceBlocksAndUnsupportedStylesRemainPlain() {
        let item = message("code site")
        mark("code", in: item, structure: ["pre":"swift"])
        mark("code", in: item, styles: ["bold"])
        mark("site", in: item, styles: ["uri", "strike", "underline"])
        XCTAssertNil(preview(item).formatting)
    }

    func testLegacyCacheAndClippedSyncRange() throws {
        let legacy = Data(#"{"owner":"a","conversationPrimary":"c","lastMessageID":"1","text":"Hi","isSystemMessage":false,"isAttachment":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LastChatListSyncPreviewProjection.self, from: legacy).formatting)
        let xml = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" type="chat"><body>\(String(repeating: "x", count: 4100))</body>
        <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="4090" end="4100">
          <italic xmlns="https://xabber.com/protocol/markup"/>
        </reference></message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(owner: "me@example.org",
            conversationPrimary: "chat", lastMessageID: "3", messageElement: xml))
        XCTAssertEqual(projection.text.count, 4096)
        XCTAssertEqual(projection.formatting?.italic, IndexSet(integersIn: 4090..<4096))
    }

    func testMaskedQuoteInSyncKeepsOnlyQuotedText() throws {
        let xml = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" type="chat"><body>&gt; Hi 1234&#10;reply</body>
        <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="0" end="12">
          <quote xmlns="https://xabber.com/protocol/markup"/>
        </reference>
        <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="8" end="12">
          <spoiler xmlns="https://xabber.com/protocol/markup"/>
        </reference></message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(owner: "me@example.org",
            conversationPrimary: "chat", lastMessageID: "4", messageElement: xml))
        XCTAssertEqual(projection.text, "» Hi ████")
    }

    func testSyncCacheRetainsFormattingWithoutStoringSpoilerText() throws {
        let xml = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" type="chat"><body>Hi secret</body>
        <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="0" end="2">
          <bold xmlns="https://xabber.com/protocol/markup"/>
        </reference>
        <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="3" end="9">
          <spoiler xmlns="https://xabber.com/protocol/markup"/>
        </reference></message>
        """)
        let projection = try XCTUnwrap(LastChatListSyncPreviewParser.projection(owner: "me@example.org",
            conversationPrimary: "chat", lastMessageID: "2", messageElement: xml))
        let data = try JSONEncoder().encode(projection)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"))
        let cached = try JSONDecoder().decode(LastChatListSyncPreviewProjection.self, from: data)
        let value = LastChatMessagePreviewPolicy.preview(for: nil, synchronizedProjection: cached, blankMessageText: "")
        XCTAssertEqual(value.text, "Hi ██████")
        XCTAssertEqual(value.formatting?.bold, IndexSet(integersIn: 0..<2))
    }
}

extension ChatListFormattingTests {
    func testPreviewRowsFitStandardHeightInBothThemes() throws {
        let meeting = message("Встречаемся в субботу у главного входа в парк.")
        mark("в субботу", in: meeting, styles: ["bold"])
        mark("у главного входа", in: meeting, styles: ["italic"])
        let group = message("Готов финальный макет")
        mark("финальный", in: group, styles: ["bold", "italic"])
        let train = message("Последняя электричка уходит в 21:40")
        mark(train.body, in: train, quote: true)
        mark("21:40", in: train, styles: ["bold"])
        let code = message("Код от двери 1234. Позвони, когда приедешь.")
        mark("1234", in: code, structure: ["spoiler":"1"])
        let rows = [row(preview(meeting), name: "Аня Волкова"),
                    row(preview(group), group: true, name: "Дизайн Xabber"),
                    row(preview(train), name: "Илья Соколов"),
                    row(preview(code), name: "Мария Лебедева"),
                    row(preview(message("Спасибо, до встречи!")), name: "Алексей Орлов")]
        let controller = LastChatsViewController()
        for theme in [UIUserInterfaceStyle.light, .dark] {
            let list = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: rows.count * 84))
            let window = UIWindow(frame: list.bounds)
            window.overrideUserInterfaceStyle = theme
            window.addSubview(list)
            XCTAssertEqual(list.traitCollection.userInterfaceStyle, theme)
            list.backgroundColor = .systemBackground
            for (index, item) in rows.enumerated() {
                let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
                cell.frame = CGRect(x: 0, y: index * 84, width: 390, height: 84)
                list.addSubview(cell)
                controller.configureChatCell(cell, with: item)
                cell.layoutIfNeeded()
                let rect = cell.messageLabel.convert(cell.messageLabel.bounds, to: cell)
                let naturalWidth = cell.messageLabel.intrinsicContentSize.width
                XCTAssertGreaterThanOrEqual(rect.width + 1, min(naturalWidth, 200))
                XCTAssertLessThanOrEqual(rect.maxX, cell.bounds.width)
                XCTAssertGreaterThan(rect.height, 0)
                XCTAssertLessThanOrEqual(rect.maxY, 84)
                XCTAssertEqual(cell.messageLabel.text, item.message)
            }
            list.layoutIfNeeded()
            list.traitCollection.performAsCurrent {
                let image = UIGraphicsImageRenderer(bounds: list.bounds).image { context in
                    list.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = theme == .light ? "ChatList-Light" : "ChatList-Dark"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
