import XCTest
import CoreLocation
@testable import xabber

@MainActor
final class TextMessageCellReuseTests: XCTestCase {
    func testAvatarReusesMaskUntilAppearanceOrMaskChanges() throws {
        let view = AvatarView()
        let manager = AccountMasksManager.shared
        let previous = String(manager.mask32pt.dropLast("_32pt".count))
        defer { manager.update(mask: previous) }
        manager.update(mask: "circle")
        view.frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        let mask = try XCTUnwrap(view.mask)
        view.frame.origin.y = 25
        view.bounds.origin.x = 1
        XCTAssertTrue(view.mask === mask)
        manager.update(mask: "square")
        view.frame.origin.y = 30
        XCTAssertNil(view.mask)
        manager.update(mask: "circle")
        view.frame.origin.y = 35
        XCTAssertNotNil(view.mask)
    }

    func testEarlyLayoutForReplacementMessageIsAppliedWhenItsContentArrives() throws {
        let cell = makeCell(loader: FakeAvatarLoader())
        var old = makeMessage(primary: "old")
        old.forwards = [makeForward(primary: "old-forward", text: "Old text")]
        var replacement = makeMessage(primary: "replacement")
        replacement.forwards = [
            makeForward(primary: "new-forward-1", text: "First quote"),
            makeForward(primary: "new-forward-2", text: "Second quote")
        ]
        let oldAttributes = makeForwardAttributes(for: old)
        let replacementAttributes = makeForwardAttributes(for: replacement)
        configure(cell, with: old)
        cell.apply(oldAttributes)

        cell.apply(replacementAttributes)
        XCTAssertEqual(cell.forwardsContainer.inlineViews.map(\.messagePrimary), ["old-forward"])
        configure(cell, with: replacement)

        let children = cell.forwardsContainer.inlineViews
        XCTAssertEqual(children.compactMap { $0.messageLabel.attributedText?.string }, ["First quote", "Second quote"])
        XCTAssertEqual(cell.forwardsContainer.frame.height, replacementAttributes.forwardsContainerViewSize.height - 4)
        XCTAssertTrue(children.allSatisfy { $0.bounds.height > 0 && $0.messageLabel.bounds.height > 0 })
    }

    func testTemporaryLayoutWithoutForwardsDoesNotShrinkVisibleBubble() throws {
        let cell = makeCell(loader: FakeAvatarLoader())
        var message = makeMessage(primary: "message")
        message.forwards = [makeForward(primary: "forward", text: "Visible quote")]
        let attributes = makeForwardAttributes(for: message)
        configure(cell, with: message)
        cell.apply(attributes)
        let bubbleFrame = cell.messageContainerView.frame
        let forwardFrame = cell.forwardsContainer.frame
        let quoted = try XCTUnwrap(cell.forwardsContainer.inlineViews.first)

        cell.cancelOffscreenWork()
        let fallback = attributes.copy() as! MessagesCollectionViewLayoutAttributes
        fallback.messageContainerSize.height = 38
        fallback.forwardsContainerViewSize = .zero
        fallback.forwardsInlineViewSize = []
        cell.apply(fallback)
        cell.resumeOnscreenWork()

        XCTAssertEqual(cell.messageContainerView.frame, bubbleFrame)
        XCTAssertEqual(cell.forwardsContainer.frame, forwardFrame)
        XCTAssertTrue(cell.forwardsContainer.inlineViews.first === quoted)
        XCTAssertEqual(quoted.messageLabel.attributedText?.string, "Visible quote")
    }

    func testReusedCellRestoresAllQuotesWhenUIKitAppliesLayoutBeforeBinding() throws {
        let cell = makeCell(loader: FakeAvatarLoader())
        var old = makeMessage(primary: "old")
        old.forwards = [makeForward(primary: "old-forward", text: "Old text")]
        configure(cell, with: old)
        cell.apply(makeForwardAttributes(for: old))
        let oldView = try XCTUnwrap(cell.forwardsContainer.inlineViews.first)

        cell.cancelOffscreenWork()
        cell.prepareForReuse()
        var next = makeMessage(primary: "next")
        next.forwards = [makeForward(primary: "next-a", text: "A"), makeForward(primary: "next-b", text: "B")]
        cell.apply(makeForwardAttributes(for: next))
        configure(cell, with: next)
        cell.resumeOnscreenWork()

        let children = cell.forwardsContainer.inlineViews
        XCTAssertNil(oldView.superview)
        XCTAssertEqual(children.compactMap { $0.messageLabel.attributedText?.string }, ["A", "B"])
        XCTAssertTrue(children.allSatisfy { $0.messageLabel.bounds.height > 0 })
    }

    func testStaleAvatarCallbackDoesNotUpdateReusedCell() {
        let loader = FakeAvatarLoader()
        let cell = makeCell(loader: loader)
        let oldImage = image(color: .red)
        let currentImage = image(color: .blue)

        configure(
            cell,
            with: makeMessage(primary: "old-message", avatarUrl: "https://avatars.example.com/old.png")
        )
        configure(
            cell,
            with: makeMessage(primary: "current-message", avatarUrl: "https://avatars.example.com/current.png")
        )

        XCTAssertEqual(loader.requests.map { $0.request.remoteURL?.absoluteString }, [
            "https://avatars.example.com/old.png",
            "https://avatars.example.com/current.png"
        ])

        loader.completeRequest(at: 0, image: oldImage)
        XCTAssertFalse(cell.avatarView.image === oldImage)

        loader.completeRequest(at: 1, image: currentImage)
        XCTAssertTrue(cell.avatarView.image === currentImage)
    }

    func testCurrentAvatarCallbackUpdatesCurrentCell() {
        let loader = FakeAvatarLoader()
        let cell = makeCell(loader: loader)
        let currentImage = image(color: .green)

        configure(
            cell,
            with: makeMessage(primary: "message", avatarUrl: "https://avatars.example.com/current.png")
        )
        loader.completeRequest(at: 0, image: currentImage)

        XCTAssertTrue(cell.avatarView.image === currentImage)
    }

    func testPrepareForReuseClearsRepresentedAvatarIdentity() {
        let loader = FakeAvatarLoader()
        let cell = makeCell(loader: loader)

        configure(
            cell,
            with: makeMessage(primary: "message", avatarUrl: "https://avatars.example.com/current.png")
        )
        XCTAssertNotNil(cell.representedAvatarIdentity)

        cell.prepareForReuse()

        XCTAssertNil(cell.representedAvatarIdentity)
    }

    func testKeyboardPreviewIsDisabledAndClearedOnReuse() {
        let cell = makeCell(loader: FakeAvatarLoader())
        var message = makeMessage(primary: "keyboard-preview")
        message.botKeyboardPreviewRows = [["Choose"]]
        configure(cell, with: message)
        XCTAssertEqual(cell.botKeyboardGrid.buttons.count, 1)
        XCTAssertFalse(cell.botKeyboardGrid.buttons[0].isEnabled)
        cell.prepareForReuse()
        XCTAssertTrue(cell.botKeyboardGrid.buttons.isEmpty)
        XCTAssertTrue(cell.botKeyboardGrid.isHidden)
    }

    func testKeyboardTapUsesCurrentHandleAfterCellReuse() {
        let cell = makeCell(loader: FakeAvatarLoader())
        let spy = KeyboardTapDelegateSpy()
        var message = makeMessage(primary: "first")
        let first = BotKeyboardInlineHandle(sourcePrimary: "first", revision: 2, referenceIndex: 1, buttonIndex: 4)
        message.botKeyboardInlinePreviewRows = [[.init(label: "Same", handle: first)]]
        configure(cell, with: message, delegate: spy)
        let stale = cell.botKeyboardGrid.buttons[0]
        var next = makeMessage(primary: "second")
        let second = BotKeyboardInlineHandle(sourcePrimary: "second", revision: 3, referenceIndex: 0, buttonIndex: 7)
        next.botKeyboardInlinePreviewRows = [[.init(label: "Same", handle: second)]]
        configure(cell, with: next, delegate: spy)
        stale.sendActions(for: .touchUpInside)
        cell.botKeyboardGrid.buttons[0].sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.handles, [second])
        cell.prepareForReuse()
        stale.sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.handles, [second])
    }

    func testKeyboardTapForWrongRepresentedMessageIsDropped() {
        let cell = makeCell(loader: FakeAvatarLoader())
        let spy = KeyboardTapDelegateSpy()
        var message = makeMessage(primary: "current")
        let stale = BotKeyboardInlineHandle(sourcePrimary: "other", revision: 1, referenceIndex: 0, buttonIndex: 0)
        message.botKeyboardInlinePreviewRows = [[.init(label: "A", handle: stale)]]
        configure(cell, with: message, delegate: spy)
        cell.botKeyboardGrid.buttons[0].sendActions(for: .touchUpInside)
        XCTAssertTrue(spy.handles.isEmpty)
    }

    func testKeyboardReuseDoesNotForwardOldButtonWhenPrimaryAndLabelMatch() throws {
        let cell = makeCell(loader: FakeAvatarLoader())
        let spy = KeyboardTapDelegateSpy()
        var first = makeMessage(primary: "same")
        let oldButton = BotKeyboard.Button(id: nil, label: "Same", action: .send("old"), documentIndex: 0)
        let oldHandle = try XCTUnwrap(BotKeyboardInlineHandle.make(sourcePrimary: "same", revision: 1,
            referenceIndex: 0, referencePrimary: "old-reference", button: oldButton))
        first.botKeyboardInlinePreviewRows = [[.init(label: "Same", handle: oldHandle)]]
        configure(cell, with: first, delegate: spy)
        let staleView = cell.botKeyboardGrid.buttons[0]

        let newButton = BotKeyboard.Button(id: nil, label: "Same", action: .send("new"), documentIndex: 0)
        let newHandle = try XCTUnwrap(BotKeyboardInlineHandle.make(sourcePrimary: "same", revision: 1,
            referenceIndex: 0, referencePrimary: "new-reference", button: newButton))
        var second = makeMessage(primary: "same")
        second.botKeyboardInlinePreviewRows = [[.init(label: "Same", handle: newHandle)]]
        configure(cell, with: second, delegate: spy)
        staleView.sendActions(for: .touchUpInside)
        cell.botKeyboardGrid.buttons[0].sendActions(for: .touchUpInside)
        XCTAssertEqual(spy.handles, [newHandle])
        XCTAssertFalse(oldHandle.matches(referencePrimary: "new-reference", button: newButton))
    }

    func testOrdinaryMessageDoesNotAllocateGlassForAbsentKeyboard() throws {
        let cell = makeCell(loader: FakeAvatarLoader())
        configure(cell, with: makeMessage(primary: "plain"))
        XCTAssertFalse(cell.botKeyboardGrid.subviews.contains { $0 is UIVisualEffectView })
        cell.prepareForReuse()
        var keyboard = makeMessage(primary: "keyboard")
        keyboard.botKeyboardPreviewRows = [["Open"]]
        configure(cell, with: keyboard)
        let surface = try XCTUnwrap(cell.botKeyboardGrid.subviews.first { $0 is UIVisualEffectView })
        cell.prepareForReuse()
        configure(cell, with: keyboard)
        XCTAssertTrue(cell.botKeyboardGrid.subviews.first { $0 is UIVisualEffectView } === surface)
    }

    func testEmptyAttachmentFramesStayZeroAfterMixedRowWithAuthor() {
        let cell = makeCell(loader: FakeAvatarLoader())
        let message = makeMessage(primary: "content")
        configure(cell, with: message)
        let attributes = makeForwardAttributes(for: message)
        attributes.authorInlineSize = CGSize(width: 120, height: 22)
        attributes.forwardsContainerViewSize = .zero
        attributes.contactsInlineViewSize = CGSize(width: 140, height: 48)
        attributes.audioInlineViewSize = CGSize(width: 140, height: 44)
        attributes.filesInlineViewSize = CGSize(width: 140, height: 32)
        cell.apply(attributes)
        XCTAssertEqual(cell.audiosView.frame.minY, 70)
        XCTAssertEqual(cell.filesView.frame.minY, 114)
        XCTAssertEqual(cell.labelContainer.frame.minY, 146)
        attributes.contactsInlineViewSize = .zero
        attributes.audioInlineViewSize = .zero
        attributes.filesInlineViewSize = .zero
        cell.apply(attributes)
        XCTAssertEqual(cell.contactsView.frame, .zero)
        XCTAssertEqual(cell.audiosView.frame, .zero)
        XCTAssertEqual(cell.filesView.frame, .zero)
        XCTAssertEqual(cell.forwardsContainer.frame, .zero)
        XCTAssertEqual(cell.labelContainer.frame.minY, 22)
    }

    func testTextOnlyLayoutClearsMediaGeometryAndRestoresItWhenRebound() {
        let cell = makeCell(loader: FakeAvatarLoader())
        let message = makeMessage(primary: "row")
        configure(cell, with: message)
        let media = makeForwardAttributes(for: message)
        media.forwardsContainerViewSize = .zero
        media.imagesInlineViewSize = CGSize(width: 120, height: 100)
        cell.apply(media)
        XCTAssertFalse(cell.imagesView.frame.isEmpty)
        let text = makeForwardAttributes(for: message)
        text.forwardsContainerViewSize = .zero
        text.authorInlineSize = CGSize(width: 120, height: 22)
        cell.apply(text)
        XCTAssertEqual(cell.imagesView.frame, .zero)
        XCTAssertEqual(cell.videosView.frame, .zero)
        XCTAssertEqual(cell.locationsView.frame, .zero)
        cell.apply(media)
        XCTAssertFalse(cell.imagesView.frame.isEmpty)
    }

    func testAttachmentReconfigurationReusesFileViewWhenIdentityMatches() throws {
        let loader = FakeAvatarLoader()
        let cell = makeCell(loader: loader)
        cell.filesView.frame = CGRect(x: 0, y: 0, width: 220, height: 44)
        let fileURL = try XCTUnwrap(URL(string: "file:///tmp/report.pdf"))

        configure(
            cell,
            with: makeMessage(
                primary: "message",
                files: [FileAttachment(primary: "file-1", url: fileURL, size: 1024, name: "report.pdf", downloaded: true)]
            )
        )
        let firstView = try XCTUnwrap(cell.filesView.views.first)

        configure(
            cell,
            with: makeMessage(
                primary: "message",
                files: [FileAttachment(primary: "file-1", url: fileURL, size: 2048, name: "updated.pdf", downloaded: true)]
            )
        )

        let reusedView = try XCTUnwrap(cell.filesView.views.first)
        XCTAssertTrue(firstView === reusedView)
        XCTAssertEqual(reusedView.primary, "file-1")
        XCTAssertEqual(reusedView.filenameLabel.text, "updated.pdf")
        XCTAssertEqual(reusedView.sizeLabel.text, "2 KB")
    }

    func testLiveEditRemovingLastAttachmentClearsViewsWithoutPrepareForReuse() {
        let cell = makeCell(loader: FakeAvatarLoader())
        cell.filesView.frame = CGRect(x: 0, y: 0, width: 220, height: 44)
        let file = FileAttachment(primary: "file", url: URL(fileURLWithPath: "/tmp/example.pdf"),
                                  size: 1024, name: "example.pdf", downloaded: true)
        let attached = makeMessage(primary: "row", files: [file])
        configure(cell, with: attached)
        XCTAssertEqual(cell.filesView.views.count, 1)
        configure(cell, with: makeMessage(primary: "row"))
        XCTAssertTrue(cell.filesView.views.isEmpty)
        configure(cell, with: attached)
        XCTAssertEqual(cell.filesView.views.first?.primary, "file")
    }

    func testPrepareForReuseRemovesFileViewBeforeNextRepresentation() throws {
        let loader = FakeAvatarLoader()
        let cell = makeCell(loader: loader)
        cell.filesView.frame = CGRect(x: 0, y: 0, width: 220, height: 44)
        let fileURL = try XCTUnwrap(URL(string: "file:///tmp/report.pdf"))
        configure(
            cell,
            with: makeMessage(
                primary: "message-a",
                files: [FileAttachment(primary: "file-1", url: fileURL, size: 1_024, name: "report.pdf", downloaded: true)]
            )
        )
        let oldView = try XCTUnwrap(cell.filesView.views.first)

        cell.prepareForReuse()

        XCTAssertTrue(cell.filesView.views.isEmpty)
        XCTAssertTrue(cell.filesView.subviews.isEmpty)
        XCTAssertNil(oldView.superview)

        configure(
            cell,
            with: makeMessage(
                primary: "message-b",
                files: [FileAttachment(primary: "file-1", url: fileURL, size: 2_048, name: "next.pdf", downloaded: true)]
            )
        )
        XCTAssertFalse(cell.filesView.views.first === oldView)
    }

    func testTapsNearMixedTileEdgesUseTheGridCoordinatesIncludingForwardInsets() throws {
        let cell = makeCell(loader: FakeAvatarLoader())
        let spy = KeyboardTapDelegateSpy()
        let size = CGSize(width: 720, height: 1280)
        let clip = VideoAttachment(primary: "clip", url: URL(fileURLWithPath: "/clip.mp4"),
                                   size: size, duration: 10, downloaded: true, mediaIndex: 0)
        let photo = ImageAttachment(primary: "photo", url: URL(fileURLWithPath: "/photo.jpg"),
                                    size: size, mediaIndex: 1)
        let forward = makeForward(primary: "quote", text: "caption")
        forward.images = [photo]
        forward.videos = [clip]
        var message = makeMessage(primary: "album", images: [photo], videos: [clip])
        message.forwards = [forward]
        configure(cell, with: message, delegate: spy)
        let context = ChatMessageLayoutContext(width: 390, contentSizeCategory: UIContentSizeCategory.large.rawValue,
            localeIdentifier: "en_US", interfaceStyleRawValue: 1, messageStyle: "bubble",
            cornerRadius: "16", avatarMode: "bottom")
        let layout = ChatMessageLayoutCalculator.measure(message, context: context)
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        layout.apply(to: attributes)
        attributes.frame = CGRect(origin: .zero, size: layout.cellSize)
        cell.frame = attributes.frame
        cell.apply(attributes)
        let quoted = try XCTUnwrap(cell.forwardsContainer.inlineViews.first)

        for mosaic in [cell.mediaView, quoted.mediaView] {
            let first = try XCTUnwrap(mosaic.videosView.views.first)
            let point = first.convert(CGPoint(x: first.bounds.maxX - 1, y: first.bounds.midY), to: cell.messageContainerView)
            XCTAssertTrue(cell.cellContentView(canHandle: point))
            let second = try XCTUnwrap(mosaic.imagesView.views.first)
            let center = second.convert(CGPoint(x: second.bounds.midX, y: second.bounds.midY), to: cell.messageContainerView)
            XCTAssertTrue(cell.cellContentView(canHandle: center))
        }
        XCTAssertEqual(spy.openedMedia, ["album/clip", "album/photo", "quote/clip", "quote/photo"])
    }

    func testPrepareForReuseClearsInlineMediaViews() throws {
        let loader = FakeAvatarLoader()
        let cell = makeCell(loader: loader)
        let imageURL = URL(fileURLWithPath: "/tmp/old-image.jpg")
        let videoURL = URL(fileURLWithPath: "/tmp/old-video.mov")
        let previewURL = URL(fileURLWithPath: "/tmp/old-video-preview.jpg")
        cell.imagesView.frame = CGRect(x: 0, y: 0, width: 220, height: 220)
        cell.videosView.frame = CGRect(x: 0, y: 0, width: 220, height: 220)

        configure(
            cell,
            with: makeMessage(
                primary: "message",
                images: [ImageAttachment(primary: "image-1", url: imageURL, size: CGSize(width: 1024, height: 768))],
                videos: [VideoAttachment(primary: "video-1", url: videoURL, size: CGSize(width: 1024, height: 768), previewUrl: previewURL, duration: 1, downloaded: true)]
            )
        )

        XCTAssertEqual(cell.imagesView.views.map(\.primary), ["image-1"])
        XCTAssertEqual(cell.videosView.views.map(\.primary), ["video-1"])

        cell.prepareForReuse()

        XCTAssertTrue(cell.imagesView.views.isEmpty)
        XCTAssertTrue(cell.videosView.views.isEmpty)
    }

    private func makeCell(loader: FakeAvatarLoader) -> TextMessageCell {
        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 180))
        cell.avatarPipeline = loader
        return cell
    }

    private func makeForward(primary: String, text: String) -> MessageAttachment {
        MessageAttachment(
            primary: primary, author: "Author", jid: "author@example.com", outgoing: false,
            textMessage: NSAttributedString(string: text), images: [], videos: [], files: [],
            audios: [], timeMarker: NSAttributedString(string: "12:30"), subforwards: []
        )
    }

    private func makeForwardAttributes(for message: ReuseTestMessage) -> MessagesCollectionViewLayoutAttributes {
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.messagePrimary = message.primary
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 180)
        attributes.messageContainerSize = CGSize(width: 260, height: 180)
        attributes.forwardsContainerViewSize = CGSize(width: 188, height: 52 * message.forwards.count)
        attributes.forwardsInlineViewSize = message.forwards.map { _ in
            MessageAttachmentSizes(
                textLabelSize: CGSize(width: 110, height: 18), imagesContainerSize: .zero,
                videosContainerSize: .zero, locationsContainerSize: .zero, contactsContainerSize: .zero,
                filesContainerSize: .zero, audiosContainerSize: .zero, containerSize: CGSize(width: 180, height: 48),
                authorSize: CGSize(width: 64, height: 16), messageContainer: CGSize(width: 184, height: 52),
                timeMarker: CGSize(width: 30, height: 12)
            )
        }
        return attributes
    }

    private func configure(_ cell: TextMessageCell, with message: ReuseTestMessage, delegate: MessageCellDelegate? = nil) {
        let messagesCollectionView = MessagesCollectionView()
        messagesCollectionView.messageCellDelegate = delegate
        let dataSource = ReuseMessagesDataSource(message: message)
        messagesCollectionView.messagesDataSource = dataSource
        cell.configure(with: message, at: IndexPath(item: 0, section: 0), and: messagesCollectionView)
    }

    private func makeMessage(
        primary: String,
        avatarUrl: String? = nil,
        images: [ImageAttachment] = [],
        videos: [VideoAttachment] = [],
        files: [FileAttachment] = []
    ) -> ReuseTestMessage {
        ReuseTestMessage(
            primary: primary,
            jid: "room@example.com",
            owner: "owner@example.com",
            withAvatar: avatarUrl != nil,
            groupchatAuthorNickname: "Alexey",
            groupchatAuthorId: "alexey@example.com",
            imageAttachments: images,
            videoAttachments: videos,
            files: files,
            avatarUrl: avatarUrl
        )
    }

    private func image(color: UIColor) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        return renderer.image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
    }
}

private final class KeyboardTapDelegateSpy: MessageCellDelegate {
    var handles: [BotKeyboardInlineHandle] = []
    func didTapBotKeyboard(_ handle: BotKeyboardInlineHandle) { handles.append(handle) }
    func didTap(in cell: MessageCollectionViewCell) {}
    func didTapMessage(in cell: MessageCollectionViewCell) {}
    func didTapAvatar(in cell: MessageCollectionViewCell) {}
    func didTapCellTopLabel(in cell: MessageCollectionViewCell) {}
    func didTapMessageTopLabel(in cell: MessageCollectionViewCell) {}
    func didTapMessageBottomLabel(in cell: MessageCollectionViewCell) {}
    func onTapAttachment(cell: MessageCollectionViewCell, inlineItem: Bool, messageId: String?, index: Int, isSubforward: Bool) {}
    func onTapVoiceCall(cell: MessageCollectionViewCell) {}
    func onLongTap(cell: MessageCollectionViewCell) {}
    func onLongTapMessage(cell: MessageCollectionViewCell) {}
    func onSwipe(cell: MessageCollectionViewCell) {}
    func didTapErrorButton(cell: MessageCollectionViewCell) {}
    func didTapOnInitialFooterLabel(in cell: MessageCollectionViewCell) {}
    func isInSelection() -> Bool { false }
    func didTapOnFile(url: URL) {}
    var openedMedia: [String] = []
    func didTapOnPhoto(message messagePrimary: String, urls: [URL], url: URL, referencePrimary: String, isSensitive: Bool) {
        openedMedia.append("\(messagePrimary)/\(referencePrimary)")
    }
    func didTapOnVideo(message messagePrimary: String, url: URL?, referencePrimary: String, isSensitive: Bool) {
        openedMedia.append("\(messagePrimary)/\(referencePrimary)")
    }
    func didTapOnLocation(message messagePrimary: String, referencePrimary: String, coordinate: CLLocationCoordinate2D, address: String?, geoURI: String) {}
    func didTapOnContact(message messagePrimary: String, contact: ContactAttachment) {}
    func didTapOnAudio(_ audioView: InlineAudiosGridView.AudioView?, url: URL?) {}
    func didStopPlayingAudioCell() {}
    func canChangeAudioPosition(for referencePrimary: String) -> Bool { false }
    func didSetAudioPosition(_ audioView: InlineAudiosGridView.AudioView?, percentage: Float) -> TimeInterval { 0 }
    func isSelected(primary: String) -> Bool { false }
}

private final class FakeAvatarLoader: ChatAvatarServing {
    struct Request {
        let request: ChatAvatarRequest
        let consumer: ChatAvatarConsumer
        let completion: ((Result<ChatAvatarDelivery, ChatAvatarPipelineError>) -> Void)?
    }

    private(set) var requests: [Request] = []

    func acquire(
        _ request: ChatAvatarRequest,
        consumer: ChatAvatarConsumer,
        completion: ((Result<ChatAvatarDelivery, ChatAvatarPipelineError>) -> Void)?
    ) -> ChatAvatarSubscription {
        requests.append(Request(
            request: request,
            consumer: consumer,
            completion: completion
        ))
        return FakeAvatarSubscription()
    }

    func completeRequest(at index: Int, image: UIImage?) {
        if let image {
            requests[index].completion?(.success(ChatAvatarDelivery(image: image, source: .remote)))
        } else {
            requests[index].completion?(.failure(.unavailable))
        }
    }
}

private final class FakeAvatarSubscription: ChatAvatarSubscription {
    func cancel() {}
}

private final class ReuseMessagesDataSource: MessagesDataSource {
    let message: MessageType

    init(message: MessageType) {
        self.message = message
    }

    func currentSender() -> Sender {
        Sender(id: "owner@example.com", displayName: "Owner")
    }

    func isFromCurrentSender(message: MessageType) -> Bool {
        message.owner == currentSender().id
    }

    func messageBottomPadding(at indexPath: IndexPath) -> CGFloat { 0 }
    func showTopLabel(for message: MessageType) -> Bool { false }
    func messageForItem(at indexPath: IndexPath, in messagesCollectionView: MessagesCollectionView) -> MessageType { message }
    func numberOfSections(in messagesCollectionView: MessagesCollectionView) -> Int { 1 }
    func numberOfItems(inSection section: Int, in messagesCollectionView: MessagesCollectionView) -> Int { 1 }
    func cellTopLabelAttributedText(for message: MessageType, at indexPath: IndexPath) -> NSAttributedString? { nil }
    func messageTopLabelAttributedText(for message: MessageType, at indexPath: IndexPath) -> NSAttributedString? { nil }
    func messageBottomLabelAttributedText(for message: MessageType, at indexPath: IndexPath) -> NSAttributedString? { nil }
    func showAvatar() -> Bool { true }
    func audioMessageDurationString(at indexPath: IndexPath, messageId: String?, index: Int?) -> String? { nil }
    func audioMessageCurrentGradientPercentage(at indexPath: IndexPath, messageId: String?, index: Int?) -> Float? { nil }
    func audioMessageDuration(at indexPath: IndexPath, messageId: String?, index: Int?) -> TimeInterval { 0 }
    func audioMessageCurrentDuration(at indexPath: IndexPath, messageId: String?, index: Int?) -> TimeInterval { 0 }
    func showDeliveryIndicator() -> Bool { false }
    func canPerformAction() -> Bool { true }
}

private struct ReuseTestMessage: MessageType {
    let primary: String
    let jid: String
    let owner: String
    var sender: Sender { Sender(id: jid, displayName: groupchatAuthorNickname) }
    var messageId: String { primary }
    var sentDate: Date { Date(timeIntervalSince1970: 1_700_000_000) }
    var editDate: Date? { nil }
    var kind: MessageKind { .attributedText(NSAttributedString(string: "Body")) }
    var withAuthor: Bool { false }
    let withAvatar: Bool
    var error: Bool { false }
    var errorType: String { "" }
    var canPinMessage: Bool { true }
    var canEditMessage: Bool { true }
    var canDeleteMessage: Bool { true }
    var forwards: [MessageAttachment] = []
    var isOutgoing: Bool { false }
    var isEdited: Bool { false }
    let groupchatAuthorNickname: String
    var groupchatAuthorBadge: String { "" }
    let groupchatAuthorId: String
    var isHasAttachedMessages: Bool { false }
    var afterburnInterval: Double { 0 }
    var tailed: Bool { false }
    let imageAttachments: [ImageAttachment]
    let videoAttachments: [VideoAttachment]
    var images: [ImageAttachment] { imageAttachments }
    var videos: [VideoAttachment] { videoAttachments }
    var locations: [LocationAttachment] { [] }
    var contacts: [ContactAttachment] { [] }
    let files: [FileAttachment]
    var audios: [AudioAttachment] { [] }
    var messageWarningText: String? { nil }
    var timeMarkerText: NSAttributedString { NSAttributedString(string: "12:00") }
    var indicator: IndicatorType { .none }
    let avatarUrl: String?
    var botKeyboardPreviewRows: [[String]] = []
    var botKeyboardInlinePreviewRows: [[BotKeyboardInlinePreviewButton]] = []
    var attributedAuthor: NSAttributedString? { nil }
}
