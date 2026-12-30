import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatMarkdownTests: XCTestCase {
    let source = "# План похода\n**В субботу** идём к озеру.\n[Карта маршрута](https://example.org)\n\n## Что взять\n- Воду\n- Палатку\n> Встречаемся в 8:00\n```json\n{ \"lat\": 61.72 }\n```"
    func render(_ input: String, extra: [ChatAttributedBodyReference] = [],
                mode: ChatSpoilers.Mode = .timeline) -> NSAttributedString {
        ChatAttributedBodyFormatter.format(body: input, references: [
            .markup(begin: 0, end: input.utf16.count, styles: [], structure: ["markdown":"1"])
        ] + extra, attributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label], spoilerMode: mode)
    }

    func testDocument() throws {
        let text = render(source)
        XCTAssertEqual(ChatMarkdown.source(in: text), source)
        XCTAssertTrue(text.string.hasPrefix("План похода\nВ субботу идём к озеру."))
        XCTAssertFalse(text.string.contains("```"))
        guard text.string.hasPrefix("План похода") else { return }
        func attr(_ key: NSAttributedString.Key, _ token: String) -> Any? {
            let at = (text.string as NSString).range(of: token).location
            return at == NSNotFound ? nil : text.attribute(key, at: at, effectiveRange: nil)
        }
        XCTAssertGreaterThan(try XCTUnwrap(attr(.font, "План") as? UIFont).pointSize, 17)
        XCTAssertTrue(try XCTUnwrap(attr(.font, "субботу") as? UIFont).fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertEqual(attr(.link, "Карта") as? String, "https://example.org")
        XCTAssertNotNil(attr(ChatAttributedBodyFormatter.quote, "Встречаемся"))
        XCTAssertEqual(attr(ChatAttributedBodyFormatter.codeBlock, "lat") as? String, "json")
        XCTAssertEqual(ChatCodeLayout.blocks(in: text).count, 1)
    }

    func testOnlyMarkedSourceAndNoEditingProjection() {
        XCTAssertEqual(render(source, mode: .editing).string, source)
        XCTAssertEqual(ChatAttributedBodyFormatter.format(body: source, references: [], attributes: [:]).string, source)
        XCTAssertEqual(render("**Жирный** + `**код**`").string, "Жирный + **код**")
    }
}

extension ChatMarkdownTests {
    func testCopyPreservesOriginalWhileOtherRangesMove() throws {
        let md = "**👩‍💻**\r\n\r\n```\r\nx\r\n```"
        let body = "A " + md + "\nB"
        let end = 2 + md.utf16.count
        let text = ChatAttributedBodyFormatter.format(body: body, references: [
            .markup(begin: 2, end: end, styles: [], structure: ["markdown":"1"]),
            .markup(begin: end + 1, end: end + 2, styles: ["italic"])
        ], attributes: [.font: UIFont.systemFont(ofSize: 17)], spoilerMode: .timeline)
        XCTAssertEqual(ChatMarkdown.source(in: text), md)
        XCTAssertTrue(text.string.hasPrefix("A 👩‍💻"))
        XCTAssertEqual(ChatCodeLayout.blocks(in: text).count, 1)
        let font = try XCTUnwrap(text.attribute(.font, at: text.length - 1, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitItalic))
    }

    func testSpoilerNeverExposesMarkdownSource() {
        for end in [5, source.utf16.count] {
            let ref = ChatAttributedBodyReference.markup(begin: 0, end: end, styles: [], structure: ["spoiler":"1"])
            let text = render(source, extra: [ref])
            XCTAssertNil(ChatMarkdown.source(in: text))
            XCTAssertFalse(ChatSpoilers.markedRanges(in: text).isEmpty)
            XCTAssertFalse(render(source, extra: [ref], mode: .preview).string.contains("План"))
        }
    }

    func testOnlyExplicitMarkdownLinks() {
        let text = render("https://bare.test [сайт](https://link.test) <https://auto.test>")
        XCTAssertNil(text.attribute(.link, at: 0, effectiveRange: nil))
        for (label, url) in [("сайт", "https://link.test"), ("https://auto.test", "https://auto.test")] {
            let at = (text.string as NSString).range(of: label).location
            XCTAssertNotEqual(at, NSNotFound)
            if at != NSNotFound { XCTAssertEqual(text.attribute(.link, at: at, effectiveRange: nil) as? String, url) }
        }
    }

    func testInertContentAndIsolatedFence() {
        let input = "[bad](javascript:alert) ![image](https://example.org) <b>HTML</b>"
        let text = render(input)
        XCTAssertFalse(ChatAttributedBodyFormatter.containsLinkAttribute(in: NSRange(location: 0, length: text.length), string: text))
        XCTAssertTrue(text.string.contains("<b>"))
        let code = render("```swift\n**raw**\n```")
        XCTAssertEqual(code.string, "**raw**")
        XCTAssertEqual(ChatAttributedBodyFormatter.codeForCopy(in: code, at: 0), "**raw**")
        XCTAssertNil(ChatMarkdown.source(in: code))
    }

    func testSeparateSourcesAndFollowingCode() throws {
        let body = "**A** **B** x"
        let refs = [0,6].map { ChatAttributedBodyReference.markup(begin: $0, end: $0 + 5, styles: [], structure: ["markdown":"1"]) }
        let text = ChatAttributedBodyFormatter.format(body: body, references: refs + [
            .markup(begin: 12, end: 13, styles: [], structure: ["pre":""])
        ], attributes: [.font: UIFont.systemFont(ofSize: 17)], spoilerMode: .timeline)
        XCTAssertEqual(ChatMarkdown.source(in: text), "**A**\n\n**B**")
        XCTAssertEqual(text.string, "A B x")
        XCTAssertEqual(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 4), "x")
    }

    private func settle(_ delay: TimeInterval = 0.1) {
        let presented = expectation(description: "UI presentation")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { presented.fulfill() }
        wait(for: [presented], timeout: 2)
    }

    func testLongPressInChat() throws {
        try showMenu(source, name: "Archive", outgoing: false)
    }

    func testShortIncomingMessage() throws {
        try showMenu("**План похода**\nВстреча в 8:00", name: "Incoming", outgoing: false)
    }

    func testShortOutgoingMessage() throws {
        try showMenu("**План похода**\nВстреча в 8:00", name: "Outgoing", outgoing: true)
    }

    private func showMenu(_ input: String, name: String, outgoing: Bool) throws {
        let previous = LocalizationRuntime.shared.context
        LocalizationRuntime.shared.replaceContext(selection: .fixed(.russian))
        defer { LocalizationRuntime.shared.replaceContext(previous) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        let previousKey = scene.windows.first(where: { $0.isKeyWindow })
        window.windowLevel = .normal + 1
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousKey?.makeKey()
        }
        let controller = ChatViewController()
        let owner = "owner@example.org"
        let jid = "friend@example.org"
        controller.owner = owner
        controller.jid = jid
        controller.conversationType = .regular
        controller.ownerSender = Sender(id: owner, displayName: "Игорь")
        controller.opponentSender = Sender(id: jid, displayName: "Алексей")
        controller.loadViewIfNeeded()
        controller.stopArchiveEnginePresentationSubscription()
        controller.cancelStackedNavigationPresentationPreparation()
        controller.isStackedNavigationPresentationPreparationCancelled = false
        controller.view.frame = window.bounds
        host.view.backgroundColor = .systemGroupedBackground
        host.view.addSubview(controller.view)
        window.layoutIfNeeded()
        settle()
        let text = render(input)
        let item = ChatViewController.Datasource(
            primary: "archive-test", jid: jid, owner: owner, outgoing: outgoing, sender: outgoing ? controller.ownerSender : controller.opponentSender,
            messageId: "archive-test", sentDate: Date(), editDate: nil, kind: .attributedText(text),
            withAuthor: false, withAvatar: false, error: false, errorType: "", canPinMessage: false,
            canEditMessage: false, canDeleteMessage: true, forwards: [], isOutgoing: outgoing, isEdited: false,
            groupchatAuthorRole: "", groupchatAuthorId: "", groupchatAuthorNickname: "", groupchatAuthorBadge: "",
            isHasAttachedMessages: false, isDownloaded: true, state: .deliver, searchString: nil, burnDate: -1,
            afterburnInterval: -1, archivedId: "200", queryIds: nil, isRead: true, images: [], videos: [],
            files: [], audios: [], timeMarkerText: NSAttributedString(string: "11:23"), indicator: .none, avatarUrl: nil)
        controller.datasource = [item]
        controller.datasourceSnapshot = ChatDatasourceCoordinator.makeSnapshot(items: controller.datasource)
        controller.showSkeletonObserver.accept(false)
        controller.loadDatasourceObserver.accept(true)
        controller.syncCurrentPage(with: ChatDatasetWindow(minIndex: 0, maxIndex: 1))
        let flow = try XCTUnwrap(controller.messagesCollectionView.collectionViewLayout as? MessagesCollectionViewFlowLayout)
        let context = ChatMessageLayoutContext(width: controller.messagesCollectionView.bounds.width,
            contentSizeCategory: UIContentSizeCategory.large.rawValue, localeIdentifier: "ru_RU",
            interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
            messageStyle: "bubble", cornerRadius: "16", avatarMode: "bottom")
        flow.cache.install(ChatMessageLayoutPrewarmer.prewarm(items: [item], context: context,
                                                              reuse: .empty, capacity: flow.cache.capacity))
        controller.messagesCollectionView.reloadData()
        window.layoutIfNeeded()
        controller.messagesCollectionView.layoutIfNeeded()
        settle()
        let cell = try XCTUnwrap(controller.messagesCollectionView.visibleCells.compactMap { $0 as? TextMessageCell }.first)
        XCTAssertEqual(cell.messageLabel.attributedText?.string, text.string)
        if name == "Archive" { XCTAssertGreaterThan(cell.messageContainerView.bounds.height, 200) }
        let label = cell.messageLabel.convert(cell.messageLabel.bounds, to: cell.messageContainerView)
        XCTAssertGreaterThanOrEqual(label.minX, 8)
        XCTAssertGreaterThanOrEqual(cell.messageContainerView.bounds.maxX - label.maxX, 8)
        XCTAssertGreaterThanOrEqual(label.minY, 2)
        XCTAssertGreaterThanOrEqual(cell.messageContainerView.bounds.maxY - label.maxY, 2)
        let viewport = window.bounds.inset(by: window.safeAreaInsets)
        let container = cell.messageContainerView
        let actual = container.convert(container.bounds, to: window)
        // The isolated controller has no archive observer to perform its first scroll.
        // Leave the outgoing row partially offscreen to exercise the edge clamp.
        let top = outgoing ? viewport.maxY - actual.height / 2 : viewport.minY + 92
        controller.messagesCollectionView.contentOffset.y += actual.minY - top
        controller.messagesCollectionView.layoutIfNeeded()
        settle()
        if name == "Archive" {
            XCTAssertTrue(viewport.contains(container.convert(container.bounds, to: window)))
            capture(window, name: "Document")
        }
        let original = CM
        CM = ContextMenu(window: window)
        defer {
            CM.removeAllViewsFromSuperView()
            CM = original
        }
        let shown = expectation(description: "Long press presented message actions")
        CM.onViewAppear = { _ in shown.fulfill() }
        controller.onLongTapMessage(cell: cell)
        wait(for: [shown], timeout: 2)
        XCTAssertEqual(Array(CM.items.first?.map(\.value).prefix(4) ?? []), ["reply", "forward", "copy", "copy_markdown"])
        settle(0.35)
        let preview = try XCTUnwrap(window.subviews.compactMap { $0 as? UIImageView }.last)
        let anchor = preview.convert(cell.messageContainerView.convert(cell.messageContainerView.bounds, to: cell.contentView), to: window)
        let frame = CM.tableView.convert(CM.tableView.bounds, to: window)
        let dx = max(0, frame.minX - anchor.maxX, anchor.minX - frame.maxX)
        let dy = max(0, frame.minY - anchor.maxY, anchor.minY - frame.maxY)
        XCTAssertEqual(hypot(dx, dy), 8, accuracy: 1)
        XCTAssertTrue(window.bounds.inset(by: window.safeAreaInsets).contains(frame))
        XCTAssertFalse(anchor.intersects(frame))
        XCTAssertTrue(viewport.contains(anchor), "Bubble \(anchor) must fit within \(viewport)")
        XCTAssertEqual(CM.items.first?[3].title, "Копировать Markdown")
        capture(window, name: name)
    }

    private func capture(_ window: UIWindow, name: String) {
        // Optional hold for a separate, full-device screen capture.
        if ProcessInfo.processInfo.environment["XABBER_CAPTURE_MESSAGE_MENU"] == "1" {
            print("Message menu ready: " + name)
            let hold = expectation(description: "Device screenshot")
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { hold.fulfill() }
            wait(for: [hold], timeout: 8)
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = "Menu-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
