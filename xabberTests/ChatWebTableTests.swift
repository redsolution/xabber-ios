import UIKit
import XCTest
import XMPPFramework
@testable import xabber

@MainActor
final class ChatWebTableTests: XCTestCase {
    // Web markdownToReferences.test.js, describe('tables'). There is no table element.
    private let table = "| table | header |\n| ----- | ------ |\n| cell  | cell   |"

    private func receive(_ source: String, prefix: String = "", suffix: String = "",
                         language: String = "", extra: String = "") throws -> NSAttributedString {
        let start = prefix.xmlEscaping(reverse: false).utf16.count
        let end = start + source.xmlEscaping(reverse: false).utf16.count
        let body = prefix + source + suffix
        let lang = language.isEmpty ? "" : " lang='\(language)'"
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' type='chat' from='a@example.test/xabber-web.0123456789abcdef'>
          <body>\(body.xmlEscaping(reverse: false))</body>
          \(extra)
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='\(start)' end='\(end)'>
            <pre xmlns='https://xabber.com/protocol/markup'\(lang)/>
          </reference>
        </message>
        """)
        let item = MessageStorageItem()
        item.owner = "b@example.test"
        item.opponent = "a@example.test"
        item.conversationType = .regular
        item.references.append(objectsIn: parseReferences(stanza, primary: "table", jid: item.opponent, owner: item.owner))
        item.body = item.normalizedIncomingTextBody(from: stanza, alignReferences: true)
        XCTAssertEqual(item.body, body)
        let presentation = SavedMessageDisplayPolicy.presentation(for: item, currentUserJid: item.owner)
        return ChatMessageDisplaySnapshot(item: item, presentation: presentation)
            .attributedBody(attributes: [.font: UIFont.systemFont(ofSize: 17)])
    }

    private func render(_ text: NSAttributedString, width: CGFloat = 300) throws -> MessageLabel {
        let layout = try XCTUnwrap(ChatCodeLayout(text, width: width))
        let label = MessageLabel(frame: CGRect(origin: .zero, size: layout.size))
        label.bindMessage(text, primary: "table", reveals: nil)
        label.layoutIfNeeded()
        XCTAssertEqual(label.subviews.compactMap { $0 as? ChatCodeBlockView }.count, 1)
        return label
    }

    private func find(_ name: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == "chat.code." + name { return view }
        return view.subviews.lazy.compactMap { self.find(name, in: $0) }.first
    }

    func testWebTableStaysMonospacedWithoutLanguageOrSyntaxColors() throws {
        for source in [table, "Name | Price\n:--- | ---:\nTea  | 120"] {
            let label = try render(receive(source))
            let title = try XCTUnwrap(find("language", in: label) as? UILabel)
            XCTAssertTrue(title.text?.isEmpty ?? true)
            let text = try XCTUnwrap((find("source", in: label) as? UILabel)?.attributedText)
            XCTAssertEqual(text.string, source)
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
                XCTAssertTrue((attributes[.font] as? UIFont)?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
                XCTAssertEqual(attributes[.foregroundColor] as? UIColor, UIColor.label)
            }
        }
    }

    func testWideTableScrollsAndCopiesOnlyVerbatimRange() throws {
        let source = "  | Позиция | Описание |\n  | :------ | -------: |\n  | А & Б   | **чай**\t<1> https://example.org/ |  "
        let prefix = "📦 A & B\n"
        // Web also emits an overlapping URI (99..<119) inside pre (13..<123).
        let uri = """
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='99' end='119'>
          <link xmlns='https://xabber.com/protocol/markup'>https://example.org/</link>
        </reference>
        """
        let text = try receive(source, prefix: prefix, suffix: "\nПосле", extra: uri)
        XCTAssertEqual(ChatCodeLayout.blocks(in: text), [NSRange(location: prefix.utf16.count, length: source.utf16.count)])
        let label = try render(text, width: 240)
        let card = try XCTUnwrap(label.subviews.compactMap { $0 as? ChatCodeBlockView }.first)
        let scroll = try XCTUnwrap(find("scroll", in: card) as? UIScrollView)
        XCTAssertGreaterThan(scroll.contentSize.width, scroll.bounds.width)
        let visible = try XCTUnwrap(card.sourceLabel.attributedText)
        XCTAssertEqual(visible.string, source)
        XCTAssertNil(visible.attribute(.link, at: (source as NSString).range(of: "https").location, effectiveRange: nil))
        var copied: String?
        card.copyText = { copied = $0 }
        try XCTUnwrap(find("copy", in: card) as? UIButton).sendActions(for: .touchUpInside)
        XCTAssertEqual(copied, source)
    }

    func testPipelinesAndExplicitLanguageKeepCodePresentation() throws {
        for (source, language) in [("cat x | grep y\ncat a | sort", ""), (table, "swift")] {
            let label = try render(receive(source, language: language))
            let title = try XCTUnwrap(find("language", in: label) as? UILabel)
            XCTAssertFalse(title.text?.isEmpty ?? true)
        }
    }
}
