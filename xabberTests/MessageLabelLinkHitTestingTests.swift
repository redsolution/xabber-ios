import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MessageLabelLinkHitTestingTests: XCTestCase {
    func testInlineHandleRejectsRecreatedReferenceAndChangedActionWithSameLabel() throws {
        let original = BotKeyboard.Button(id: nil, label: "Same", action: .send("old"), documentIndex: 0)
        let changed = BotKeyboard.Button(id: nil, label: "Same", action: .send("new"), documentIndex: 0)
        let handle = try XCTUnwrap(BotKeyboardInlineHandle.make(sourcePrimary: "message", revision: 1,
            referenceIndex: 0, referencePrimary: "reference-one", button: original))
        XCTAssertTrue(handle.matches(referencePrimary: "reference-one", button: original))
        XCTAssertFalse(handle.matches(referencePrimary: "reference-one", button: changed))
        XCTAssertFalse(handle.matches(referencePrimary: "reference-two", button: original))
    }

    func testInlineSelectionRefreshesRealmAndRejectsHiddenOrExpiredSource() throws {
        let configuration = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let realm = try Realm(configuration: configuration)
        let owner = "owner@example.test", peer = "bot@example.test"
        let source = MessageStorageItem()
        source.primary = "source"; source.owner = owner; source.opponent = peer
        source.conversationType = .regular; source.outgoing = false; source.botKeyboardRevision = 1
        let reference = MessageReferenceStorageItem()
        reference.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: "Send", action: .send("hello"), documentIndex: 0)
        try reference.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 1, language: nil,
            oneTime: false, placeholder: nil, rows: [[button]], hasRejectedButtons: false))
        BotKeyboardReferenceAdmission.markValidated(reference)
        source.references.append(reference)
        let handle = try XCTUnwrap(BotKeyboardInlineHandle.make(sourcePrimary: source.primary, revision: 1,
            referenceIndex: 0, referencePrimary: reference.primary, button: button))
        let catalog = BotCatalogStorageItem()
        catalog.primary = [peer, owner].prp(); catalog.owner = owner; catalog.jid = peer; catalog.isBot = true
        try realm.write { realm.add(source); realm.add(catalog) }
        XCTAssertNotNil(BotKeyboardInlineSelection.read(handle, owner: owner, peer: peer, in: realm))

        let replacement = MessageReferenceStorageItem()
        replacement.kind = .keyboard
        let altered = BotKeyboard.Button(id: nil, label: "Send", action: .send("different"), documentIndex: 0)
        try replacement.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 1, language: nil,
            oneTime: false, placeholder: nil, rows: [[altered]], hasRejectedButtons: false))
        BotKeyboardReferenceAdmission.markValidated(replacement)
        try realm.write { source.references.removeAll(); source.references.append(replacement) }
        XCTAssertNil(BotKeyboardInlineSelection.read(handle, owner: owner, peer: peer, in: realm))
        try realm.write { source.references.removeAll(); source.references.append(reference) }

        try realm.write { source.isLocallyHiddenByReport = true }
        XCTAssertNil(BotKeyboardInlineSelection.read(handle, owner: owner, peer: peer, in: realm))
        try realm.write { source.isLocallyHiddenByReport = false; source.burnDate = Date().timeIntervalSince1970 - 1 }
        XCTAssertNil(BotKeyboardInlineSelection.read(handle, owner: owner, peer: peer, in: realm))
        try realm.write { source.burnDate = -1 }

        let started = expectation(description: "background read")
        let finished = expectation(description: "refreshed background read")
        let proceed = DispatchSemaphore(value: 0)
        DispatchQueue(label: "bot.keyboard.realm-refresh").async {
            do {
                let background = try Realm(configuration: configuration)
                _ = background.object(ofType: MessageStorageItem.self, forPrimaryKey: "source")?.botKeyboardRevision
                started.fulfill()
                guard proceed.wait(timeout: .now() + 5) == .success else { finished.fulfill(); return }
                XCTAssertNil(BotKeyboardInlineSelection.read(handle, owner: owner, peer: peer, in: background))
            } catch { XCTFail("\(error)") }
            finished.fulfill()
        }
        wait(for: [started], timeout: 5)
        try realm.write { source.botKeyboardRevision = 2 }
        proceed.signal()
        wait(for: [finished], timeout: 5)
    }
    func testBotInlineLeaseInvalidatesOnSceneChangeAndCanBeReused() {
        let lease = BotInlineScopeLease()
        let first = lease.begin(sceneID: "first")
        XCTAssertTrue(lease.isCurrent(first))
        XCTAssertEqual(lease.begin(sceneID: "first"), first)
        let second = lease.begin(sceneID: "second")
        XCTAssertFalse(lease.isCurrent(first))
        XCTAssertTrue(lease.isCurrent(second))
        lease.invalidate()
        XCTAssertFalse(lease.isCurrent(second))
        let third = lease.begin(sceneID: "second")
        XCTAssertTrue(lease.isCurrent(third))
        XCTAssertNotEqual(second, third)
    }

    func testBotButtonURLPolicyAcceptsOnlyAbsoluteHTTPSWithoutCredentials() {
        XCTAssertEqual(BotButtonURLPolicy.validatedURL("https://example.org:8443/a%20b?q=1")?.host, "example.org")
        for value in ["http://example.org", "//example.org", "javascript:alert(1)",
                      "https://user:password@example.org", "https:///path", "https://example.org/\nnext"] {
            XCTAssertNil(BotButtonURLPolicy.validatedURL(value), value)
        }
    }

    func testAttributedLinkInvokesExactlyOneURLCallback() {
        let (label, delegate) = makeLinkedLabel(destination: "https://one.example")

        XCTAssertTrue(label.handleGesture(CGPoint(x: 4, y: 10)))
        XCTAssertEqual(delegate.urls, [URL(string: "https://one.example")!])
    }

    func testReplacingContentClearsOldInteractionRange() {
        let (label, delegate) = makeLinkedLabel(destination: "https://old.example")
        XCTAssertTrue(label.handleGesture(CGPoint(x: 4, y: 10)))

        label.attributedText = NSAttributedString(
            string: "Plain",
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        )

        XCTAssertFalse(label.handleGesture(CGPoint(x: 4, y: 10)))
        XCTAssertEqual(delegate.urls, [URL(string: "https://old.example")!])
    }

    func testTextMessageCellConvertsMessageContainerPointThroughNestedLabelHierarchy() {
        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 160))
        let delegate = LinkDelegateSpy()
        cell.messageLabel.delegate = delegate
        cell.messageContainerView.frame = CGRect(x: 80, y: 10, width: 260, height: 120)
        cell.containerView.frame = CGRect(x: 24, y: 14, width: 220, height: 96)
        cell.labelContainer.frame = CGRect(x: 18, y: 38, width: 190, height: 42)
        cell.messageLabel.frame = CGRect(x: 12, y: 8, width: 170, height: 24)
        cell.messageLabel.attributedText = linkedText(destination: "xmpp:alex@example.com")
        let pointInMessageContainer = cell.messageLabel.convert(
            CGPoint(x: 4, y: 10),
            to: cell.messageContainerView
        )

        XCTAssertTrue(cell.cellContentView(canHandle: pointInMessageContainer))
        XCTAssertEqual(delegate.urls, [URL(string: "xmpp:alex@example.com")!])
    }

    func testTextCellReuseClearsLinkInteractionState() {
        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 160))
        let delegate = LinkDelegateSpy()
        cell.messageLabel.delegate = delegate
        cell.messageLabel.frame = CGRect(x: 0, y: 0, width: 170, height: 24)
        cell.messageLabel.attributedText = linkedText(destination: "https://reuse.example")
        XCTAssertTrue(cell.messageLabel.handleGesture(CGPoint(x: 4, y: 10)))

        cell.prepareForReuse()

        XCTAssertFalse(cell.messageLabel.handleGesture(CGPoint(x: 4, y: 10)))
        XCTAssertEqual(delegate.urls.count, 1)
    }

    func testForwardedMessageConvertsPointThroughNestedLabelHierarchy() {
        let view = InlineMessageAttachmentView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        view.setupSubviews()
        let delegate = LinkDelegateSpy()
        view.messageLabel.delegate = delegate
        view.containerView.frame = CGRect(x: 18, y: 12, width: 210, height: 96)
        view.labelContainer.frame = CGRect(x: 14, y: 42, width: 180, height: 36)
        view.messageLabel.frame = CGRect(x: 10, y: 6, width: 160, height: 24)
        view.messageLabel.attributedText = linkedText(destination: "https://forward.example")
        let point = view.messageLabel.convert(CGPoint(x: 4, y: 10), to: view)

        XCTAssertTrue(view.handleTouch(at: point))
        XCTAssertEqual(delegate.urls, [URL(string: "https://forward.example")!])
    }

    func testHandledForwardedLinkDoesNotFallThroughToMainMessageLink() {
        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 160))
        let delegate = LinkDelegateSpy()
        cell.messageLabel.delegate = delegate
        cell.messageContainerView.frame = CGRect(x: 0, y: 0, width: 300, height: 120)
        cell.containerView.frame = cell.messageContainerView.bounds
        cell.labelContainer.frame = CGRect(x: 0, y: 0, width: 180, height: 40)
        cell.messageLabel.frame = cell.labelContainer.bounds
        cell.messageLabel.attributedText = linkedText(destination: "https://main.example")

        cell.forwardsContainer.frame = CGRect(x: 0, y: 0, width: 180, height: 40)
        let forward = InlineMessageAttachmentView(frame: cell.forwardsContainer.bounds)
        forward.setupSubviews()
        forward.messageLabel.delegate = delegate
        forward.messageLabel.frame = forward.bounds
        forward.messageLabel.attributedText = linkedText(destination: "https://forward.example")
        cell.forwardsContainer.inlineViews = [forward]
        cell.forwardsContainer.addSubview(forward)

        XCTAssertTrue(cell.cellContentView(canHandle: CGPoint(x: 4, y: 10)))
        XCTAssertEqual(delegate.urls, [URL(string: "https://forward.example")!])
    }

    private func makeLinkedLabel(destination: String) -> (MessageLabel, LinkDelegateSpy) {
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 220, height: 40))
        let delegate = LinkDelegateSpy()
        label.delegate = delegate
        label.attributedText = linkedText(destination: destination)
        return (label, delegate)
    }

    private func linkedText(destination: String) -> NSAttributedString {
        NSAttributedString(
            string: "Open",
            attributes: [
                .font: UIFont.systemFont(ofSize: 17),
                .link: destination
            ]
        )
    }
}

private final class LinkDelegateSpy: MessageLabelDelegate {
    var urls: [URL] = []

    func didSelectURL(_ url: URL) {
        urls.append(url)
    }
}

extension MessageLabelLinkHitTestingTests {
    func testHiddenLinkRequiresSeparateRevealTap() {
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
        let spy = LinkDelegateSpy()
        label.delegate = spy
        let text = ChatAttributedBodyFormatter.format(body: "Open", references: [
            .markup(begin: 0, end: 4, styles: ["uri"], structure: ["spoiler": "1"], destination: "https://example.test")
        ], attributes: [.font: UIFont.systemFont(ofSize: 17)], spoilerMode: .timeline)
        label.bindMessage(text, primary: "test", reveals: ChatSpoilerReveals())
        let point = CGPoint(x: 5, y: 10)
        XCTAssertTrue(label.handleGesture(point))
        XCTAssertTrue(spy.urls.isEmpty)
        XCTAssertTrue(label.handleGesture(point))
        XCTAssertEqual(spy.urls, [URL(string: "https://example.test")!])
    }
}
