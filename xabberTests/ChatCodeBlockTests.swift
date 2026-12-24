import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatCodeBlockTests: XCTestCase {
    private let swift = "let name = \"Мир\"\nlet text = \"Привет, \" + name\nprint(text)"
    private let python = "def greet(name):\n    return \"Привет, \" + name\n\nprint(greet(\"Мир\"))"

    private func render(_ code: String, language: String = "", hidden: Bool = false) -> MessageLabel {
        var refs = [ChatAttributedBodyReference.markup(begin: 0, end: code.utf16.count, styles: [], structure: ["pre": language])]
        if hidden { refs.append(.markup(begin: 0, end: 3, styles: [], structure: ["spoiler": "1"])) }
        let text = ChatAttributedBodyFormatter.format(body: code, references: refs,
            attributes: [.font: UIFont.systemFont(ofSize: 17)], spoilerMode: .timeline)
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 300, height: 240))
        label.bindMessage(text, primary: "code", reveals: ChatSpoilerReveals())
        label.layoutIfNeeded()
        return label
    }

    private func find(_ name: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == "chat.code." + name { return view }
        return view.subviews.lazy.compactMap { self.find(name, in: $0) }.first
    }

    func testLanguageHeaderAndSyntax() throws {
        for (code, language, title) in [(swift, "swift", "Swift"), (python, "", "Python")] {
            let label = render(code, language: language)
            XCTAssertEqual((find("language", in: label) as? UILabel)?.text, title)
            let source = try XCTUnwrap((find("source", in: label) as? UILabel)?.attributedText)
            XCTAssertEqual(source.string, code)
            let keyword = try XCTUnwrap(source.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            XCTAssertNotEqual(keyword, source.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? UIColor)
        }
    }

    func testLongLineScrollsWithoutIncreasingHeight() throws {
        let short = render(swift, language: "swift")
        let long = render(swift + String(repeating: "x", count: 160), language: "swift")
        let scroll = try XCTUnwrap(find("scroll", in: long) as? UIScrollView)
        XCTAssertGreaterThan(scroll.contentSize.width, scroll.bounds.width)
        XCTAssertEqual(scroll.bounds.height, find("scroll", in: short)?.bounds.height)
    }

    func testInlineCodeAndReuseDoNotShowHeader() {
        let label = render(swift)
        XCTAssertNotNil(find("copy", in: label))
        label.bindMessage(nil, primary: "", reveals: nil)
        XCTAssertNil(find("copy", in: label))
        XCTAssertNil(find("copy", in: render("pwd")))
    }

    func testCardReuseClearsCopyTextConfirmationAndHorizontalScroll() throws {
        let label = render(String(repeating: swift, count: 6), language: "swift")
        let card = try XCTUnwrap(label.subviews.compactMap { $0 as? ChatCodeBlockView }.first)
        let button = try XCTUnwrap(find("copy", in: label) as? UIButton)
        let scroll = try XCTUnwrap(find("scroll", in: label) as? UIScrollView)
        scroll.contentOffset.x = 24
        let caption = button.accessibilityLabel
        card.copyText = { _ in }
        button.sendActions(for: .touchUpInside)
        label.bindMessage(nil, primary: "", reveals: nil)
        XCTAssertNil(card.superview)
        XCTAssertFalse(button.isEnabled)
        XCTAssertNil(card.sourceLabel.attributedText)

        label.bindMessage(render(python, language: "py").attributedText, primary: "next", reveals: nil)
        label.layoutIfNeeded()
        XCTAssertTrue(card.superview === label)
        XCTAssertEqual(scroll.contentOffset.x, 0)
        XCTAssertEqual(button.accessibilityLabel, caption)
        XCTAssertEqual(card.sourceLabel.attributedText?.string, python)
        var copied: String?
        card.copyText = { copied = $0 }
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(copied, python)
    }

    func testCopyRequiresRevealingSpoiler() throws {
        let label = render(swift, language: "swift", hidden: true)
        XCTAssertFalse(try XCTUnwrap(find("copy", in: label) as? UIButton).isEnabled)
        XCTAssertTrue(label.accessibilityActivate())
        label.layoutIfNeeded()
        XCTAssertTrue(try XCTUnwrap(find("copy", in: label) as? UIButton).isEnabled)
    }
}

extension ChatCodeBlockTests {
    func testCopyUsesOnlySourceAndResetsConfirmation() async throws {
        let label = render(python, language: "py")
        let card = try XCTUnwrap(label.subviews.compactMap { $0 as? ChatCodeBlockView }.first)
        let button = try XCTUnwrap(find("copy", in: label) as? UIButton)
        var copied: String?
        card.copyText = { copied = $0 }
        let initial = button.accessibilityLabel
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(copied, python)
        XCTAssertNotEqual(initial, button.accessibilityLabel)
        try await Task.sleep(nanoseconds: 2_300_000_000)
        XCTAssertEqual(initial, button.accessibilityLabel)
    }

    func testTwoCardsAndTextInBothAppearances() throws {
        let body = "Вот пример на Swift\n" + swift + "\nМожно так\n" + python
        let refs = [swift, python].map { source -> ChatAttributedBodyReference in
            let range = (body as NSString).range(of: source)
            return .markup(begin: range.location, end: NSMaxRange(range), styles: [], structure: ["pre": source == swift ? "swift" : "py"])
        }
        let text = ChatAttributedBodyFormatter.format(body: body, references: refs,
            attributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label], spoilerMode: .timeline)
        let layout = try XCTUnwrap(ChatCodeLayout(text, width: 308))
        XCTAssertEqual(layout.parts.count, 4)
        let previous = LocalizationRuntime.shared.context
        LocalizationRuntime.shared.replaceContext(selection: .fixed(.russian))
        defer { LocalizationRuntime.shared.replaceContext(previous) }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(frame: CGRect(origin: .zero, size: layout.size))
            window.overrideUserInterfaceStyle = style
            let label = MessageLabel(frame: window.bounds)
            window.addSubview(label)
            label.backgroundColor = style == .light ? UIColor(red: 0.84, green: 1, blue: 0.73, alpha: 1) : .black
            window.isHidden = false
            defer { window.isHidden = true }
            label.bindMessage(text, primary: "two", reveals: nil)
            label.layoutIfNeeded()
            let cards = label.subviews.compactMap { $0 as? ChatCodeBlockView }
            XCTAssertEqual(cards.count, 2)
            let first = try XCTUnwrap(cards.first)
            let last = try XCTUnwrap(cards.last)
            XCTAssertEqual(last.traitCollection.userInterfaceStyle, style)
            let button = try XCTUnwrap(find("copy", in: last) as? UIButton)
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: label)
            XCTAssertTrue(label.hitTest(center, with: nil) === button)
            last.copyText = { _ in }
            button.sendActions(for: .touchUpInside)
            label.layoutIfNeeded()
            XCTAssertEqual(find("copy", in: first)?.accessibilityLabel, "Копировать")
            XCTAssertEqual(button.accessibilityLabel, "Скопировано")
            XCTAssertEqual(button.titleLabel?.text?.trimmingCharacters(in: .whitespaces), "Скопировано")
            label.traitCollection.performAsCurrent {
                let image = UIGraphicsImageRenderer(size: layout.size).image { context in
                    label.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = style == .light ? "Code-Light" : "Code-Dark"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            XCTAssertEqual(last.frame.maxY, layout.size.height)
        }
    }
}

extension ChatCodeBlockTests {
    func testCollectionRoutesCodeButtonAndHorizontalScroll() throws {
        let collection = MessagesCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 190),
                                                collectionViewLayout: MessagesCollectionViewFlowLayout())
        let cell = TextMessageCell(frame: collection.bounds)
        collection.addSubview(cell)
        let text = try XCTUnwrap(render(swift + String(repeating: "x", count: 100), language: "swift").attributedText)
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.frame = collection.bounds
        attributes.messageContainerSize = CGSize(width: 332, height: 170)
        attributes.textInlineViewSize = try XCTUnwrap(ChatCodeLayout(text, width: 300)).size
        attributes.messageLabelInsets = UIEdgeInsets(top: 0, left: 6, bottom: 2, right: 6)
        cell.messageLabel.bindMessage(text, primary: "code", reveals: nil)
        cell.apply(attributes)
        cell.messageLabel.layoutIfNeeded()
        let button = try XCTUnwrap(find("copy", in: cell.messageLabel) as? UIButton)
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: collection)
        let hit = collection.hitTest(point, with: nil)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true)
        XCTAssertFalse(collection.shouldReceiveMessageGestureTouch(from: hit))
        let scroll = try XCTUnwrap(find("scroll", in: cell.messageLabel) as? UIScrollView)
        let middle = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: collection)
        XCTAssertTrue(collection.hitTest(middle, with: nil) === scroll)
        scroll.contentOffset.x = 100
        let source = try XCTUnwrap(find("source", in: cell.messageLabel) as? MessageLabel)
        XCTAssertEqual(source.textInsets.left, -100)
        XCTAssertEqual(source.frame, scroll.bounds)
    }
}
