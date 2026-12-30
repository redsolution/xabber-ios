import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatMediaCellHitAreaTests: XCTestCase {
    private let width: CGFloat = 765.5
    private let indexPath = IndexPath(item: 0, section: 0)

    func testReusedPhotoRestoresThumbnailWhenUIKitDoesNotReapplyIdenticalAttributes() throws {
        let item = screenshot()
        let source = ChatViewController()
        defer { withExtendedLifetime(source) {} }
        let collection = try collectionWithReadyLayouts([item], source: source)
        let layout = attributes(for: item, width: 390)
        let cell = TextMessageCell(frame: layout.frame)
        cell.configure(with: item, at: indexPath, and: collection)
        cell.apply(layout)
        let frame = cell.mediaView.frame
        let original = try XCTUnwrap(cell.imagesView.views.first)
        XCTAssertFalse(frame.isEmpty)
        XCTAssertNotNil(original.representedThumbnailRequest)

        cell.cancelOffscreenWork()
        cell.prepareForReuse()
        XCTAssertTrue(cell.imagesView.views.isEmpty)
        cell.configure(with: item, at: indexPath, and: collection)
        cell.resumeOnscreenWork()
        cell.layoutIfNeeded()

        let restored = try XCTUnwrap(cell.imagesView.views.first)
        XCTAssertFalse(original === restored)
        XCTAssertEqual(cell.mediaView.frame, frame)
        XCTAssertEqual(restored.frame, layout.mediaGrid.frames.first)
        XCTAssertEqual(restored.representedThumbnailRequest?.displaySize.cgSize, frame.size)
        XCTAssertFalse(restored.fitsWholeImage)
    }

    func testReusedPhotoWaitsForUpdatedGeometryAfterWidthOrCaptionChanges() throws {
        var item = screenshot()
        let source = ChatViewController()
        defer { withExtendedLifetime(source) {} }
        let collection = try collectionWithReadyLayouts([item], source: source)
        let initial = attributes(for: item, width: 390)
        let cell = TextMessageCell(frame: initial.frame)
        cell.configure(with: item, at: indexPath, and: collection)
        cell.apply(initial)
        cell.prepareForReuse()
        collection.frame.size.width = 320
        cell.configure(with: item, at: indexPath, and: collection)
        XCTAssertNil(cell.imagesView.views.first?.representedThumbnailRequest)
        cell.prepareForReuse()
        collection.frame.size.width = 390
        item.kind = .attributedText(NSAttributedString(string: ""))
        cell.configure(with: item, at: indexPath, and: collection)
        XCTAssertNil(cell.imagesView.views.first?.representedThumbnailRequest)
        let updated = attributes(for: item, width: 390)
        cell.apply(updated)
        XCTAssertEqual(cell.imagesView.views.first?.frame, updated.mediaGrid.frames.first)
        XCTAssertTrue(try XCTUnwrap(cell.imagesView.views.first).fitsWholeImage)
    }

    func testForwardedAlbumRestoresBothTilesAfterReuseWithoutAnotherApply() throws {
        var item = message(primary: "quoted-album", image: false)
        let image = screenshot().images[0]
        let video = VideoAttachment(primary: "clip", url: nil, size: image.size, duration: 1, downloaded: false)
        item.forwards = [MessageAttachment(primary: "quote", author: "A", jid: item.jid, outgoing: false,
            textMessage: nil, images: [image], videos: [video], files: [], audios: [],
            timeMarker: NSAttributedString(string: "12:00"), subforwards: [])]
        let source = ChatViewController()
        defer { withExtendedLifetime(source) {} }
        let collection = try collectionWithReadyLayouts([item], source: source)
        let initial = attributes(for: item, width: 390)
        let cell = TextMessageCell(frame: initial.frame)
        cell.configure(with: item, at: indexPath, and: collection)
        cell.apply(initial)
        cell.prepareForReuse()
        cell.configure(with: item, at: indexPath, and: collection)
        let quote = try XCTUnwrap(cell.forwardsContainer.inlineViews.first)
        let expected = try XCTUnwrap(initial.forwardsInlineViewSize.first?.mediaGrid)
        XCTAssertEqual(quote.imagesView.views.first?.frame, expected.frames.first)
        XCTAssertEqual(quote.videosView.views.first?.frame, expected.frames.last)
        XCTAssertFalse(quote.mediaView.frame.isEmpty)
    }

    func testTemporaryLayoutWhileScrollingCannotEraseMediaOrBlockRemoval() throws {
        var item = screenshot()
        let layout = attributes(for: item, width: 390)
        let cell = TextMessageCell(frame: layout.frame)
        cell.configureForAppearancePreview(with: item)
        cell.apply(layout)
        let tile = try XCTUnwrap(cell.imagesView.views.first)
        let frame = cell.mediaView.frame
        let bubble = cell.messageContainerView.frame
        let thumbnail = UIImage()
        tile.showThumbnail(.init(image: thumbnail, pixelSize: .init(width: 1170, height: 2532), source: .loader))

        cell.cancelOffscreenWork()
        let temporary = MessagesCollectionViewLayoutAttributes(forCellWith: indexPath)
        ChatMessageLayout.fallback(for: item, width: 390).apply(to: temporary)
        cell.apply(temporary)
        cell.resumeOnscreenWork()
        XCTAssertEqual(cell.messageContainerView.frame, bubble)
        XCTAssertEqual(cell.mediaView.frame, frame)
        XCTAssertEqual(tile.frame, layout.mediaGrid.frames.first)
        XCTAssertTrue(tile.image === thumbnail)

        item.images = []
        cell.apply(attributes(for: item, width: 390))
        cell.configureForAppearancePreview(with: item)
        XCTAssertTrue(cell.imagesView.views.isEmpty)
        XCTAssertTrue(cell.mediaView.frame.isEmpty)
    }

    func testScrollRoundTripWithOneReusablePhotoCell() throws {
        let source = ChatViewController()
        let renderer = MessagesViewController()
        defer { withExtendedLifetime((source, renderer)) {} }
        let item = screenshot()
        let expected = attributes(for: item, width: 390).mediaGrid
        let rows = (0..<60).map { index in
            var row = message(primary: "system-\(index)", image: false)
            row.kind = .system(NSAttributedString(string: "System message"))
            return row
        }
        let collection = try collectionWithReadyLayouts([item] + rows, source: source)
        collection.dataSource = renderer
        collection.delegate = renderer
        collection.isPrefetchingEnabled = false
        collection.reloadData()
        collection.layoutIfNeeded()
        for _ in 0..<3 {
            let end = collection.contentSize.height - collection.bounds.height
            collection.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            collection.layoutIfNeeded()
            XCTAssertFalse(collection.indexPathsForVisibleItems.contains(indexPath))
            collection.setContentOffset(.zero, animated: false)
            collection.layoutIfNeeded()
            let cell = try XCTUnwrap(collection.cellForItem(at: indexPath) as? TextMessageCell)
            XCTAssertEqual(cell.mediaView.frame.size, expected.size)
            XCTAssertEqual(cell.imagesView.views.first?.representedThumbnailRequest?.displaySize.cgSize, expected.size)
        }
    }

    func testPhotoAndMixedAlbumReturnAfterRepeatedCollectionScrolling() throws {
        let source = ChatViewController()
        let renderer = MessagesViewController()
        var album = message(primary: "album", image: true)
        album.videos = [VideoAttachment(primary: "video", url: nil, size: CGSize(width: 720, height: 1280),
                                         duration: 1, downloaded: false)]
        let items = [screenshot(), album] + (0..<40).map { message(primary: "row-\($0)", image: false) }
        let collection = try collectionWithReadyLayouts(items, source: source)
        collection.dataSource = renderer
        collection.delegate = renderer
        collection.isPrefetchingEnabled = false
        collection.reloadData()
        collection.layoutIfNeeded()
        let end = collection.contentSize.height - collection.bounds.height
        XCTAssertGreaterThan(end, collection.bounds.height)
        for _ in 0..<3 {
            collection.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            collection.layoutIfNeeded()
            XCTAssertFalse(collection.indexPathsForVisibleItems.contains(indexPath))
            collection.setContentOffset(.zero, animated: false)
            collection.layoutIfNeeded()
            for section in 0...1 {
                let path = IndexPath(item: 0, section: section)
                let cell = try XCTUnwrap(collection.cellForItem(at: path) as? TextMessageCell)
                let grid = attributes(for: items[section], width: 390).mediaGrid
                XCTAssertEqual(cell.messagePrimary, items[section].primary)
                XCTAssertEqual(cell.mediaView.frame.size, grid.size)
                XCTAssertEqual(cell.imagesView.views.first?.frame, grid.frames.first)
                if section == 1 {
                    let video = try XCTUnwrap(cell.videosView.views.first)
                    let frame = try XCTUnwrap(grid.frames.last)
                    XCTAssertEqual(video.frame.size, frame.size)
                    XCTAssertEqual(video.frame.minX, frame.minX, accuracy: 0.001)
                    XCTAssertEqual(video.frame.minY, frame.minY, accuracy: 0.001)
                }
            }
        }
        withExtendedLifetime((source, renderer)) {}
    }

    private func screenshot() -> ChatViewController.Datasource {
        var item = message(primary: "scroll-photo", image: true)
        item.images[0].url = URL(fileURLWithPath: "/scroll-photo.jpg")
        item.images[0].size = CGSize(width: 1170, height: 2532)
        return item
    }

    private func collectionWithReadyLayouts(_ items: [ChatViewController.Datasource], source: ChatViewController) throws -> MessagesCollectionView {
        let collection = MessagesCollectionView()
        collection.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        source.owner = "media-layout-owner@example.test"
        source.jid = "media-layout-peer@example.test"
        source.datasource = items
        collection.messagesDataSource = source
        collection.messagesLayoutDelegate = source
        let flow = try XCTUnwrap(collection.collectionViewLayout as? MessagesCollectionViewFlowLayout)
        let context = ChatMessageLayoutContext(width: 390, contentSizeCategory: UIContentSizeCategory.large.rawValue,
            localeIdentifier: "en_US", interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
            messageStyle: "bubble", cornerRadius: "16", avatarMode: "bottom")
        flow.cache.install(ChatMessageLayoutPrewarmer.prewarm(items: items, context: context,
                                                            reuse: .empty, capacity: flow.cache.capacity))
        return collection
    }

    func testCaptionedScreenshotFillsBubbleAndRestoresFitWhenCaptionIsRemoved() throws {
        let screen = CGSize(width: 1170, height: 2532)
        var item = message(primary: "screen", image: true)
        item.images[0].size = screen
        item.kind = .attributedText(NSAttributedString(string: String(repeating: "A screenshot with a long caption. ", count: 4),
                                                       attributes: [.font: UIFont.systemFont(ofSize: 17)]))
        let wide = attributes(for: item, width: 390)
        let cell = TextMessageCell(frame: wide.frame)
        cell.configureForAppearancePreview(with: item)
        cell.apply(wide)
        let tile = try XCTUnwrap(cell.imagesView.views.first)
        XCTAssertEqual(cell.mediaView.frame.minX, 2, accuracy: 0.01)
        XCTAssertEqual(cell.mediaView.frame.maxX, cell.containerView.bounds.maxX - 2, accuracy: 0.01)
        XCTAssertEqual(tile.frame, cell.mediaView.bounds)
        XCTAssertEqual(tile.frame.width, 310, accuracy: 0.01)
        let fractionShown = tile.frame.height / tile.frame.width * screen.width / screen.height
        XCTAssertGreaterThanOrEqual(fractionShown, 0.85)
        XCTAssertLessThan(fractionShown, 1)
        tile.showThumbnail(.init(image: UIImage(), pixelSize: .init(width: 1170, height: 2532), source: .loader))
        XCTAssertEqual(tile.contentMode, .scaleAspectFill)
        XCTAssertTrue(tile.clipsToBounds)
        XCTAssertGreaterThanOrEqual(cell.labelContainer.frame.minY, cell.mediaView.frame.maxY)
        XCTAssertLessThanOrEqual(cell.labelContainer.frame.maxY, cell.containerView.bounds.maxY)

        item.kind = .attributedText(NSAttributedString(string: ""))
        let plain = attributes(for: item, width: 390)
        cell.frame = plain.frame
        cell.apply(plain)
        XCTAssertTrue(tile === cell.imagesView.views.first)
        XCTAssertTrue(tile.fitsWholeImage)
        XCTAssertGreaterThan(tile.frame.width, 210)
        XCTAssertLessThan(tile.frame.width, 310)
        XCTAssertEqual(tile.frame.width / tile.frame.height, screen.width / screen.height, accuracy: 0.001)
        XCTAssertEqual(tile.frame, cell.mediaView.bounds)
    }

    func testCaptionedVideoAndForwardUseTheSamePortraitPolicyWhenBoundAfterLayout() throws {
        var item = message(primary: "video", image: false)
        let size = CGSize(width: 1170, height: 2532)
        item.videos = [VideoAttachment(primary: "clip", url: nil, size: size, duration: 1, downloaded: false)]
        item.forwards = [MessageAttachment(primary: "forward", author: "A", jid: item.jid, outgoing: false,
            textMessage: NSAttributedString(string: String(repeating: "Long caption ", count: 12)),
            images: [ImageAttachment(primary: "screen", size: size)], videos: [], files: [], audios: [],
            timeMarker: NSAttributedString(string: "12:00"), subforwards: [])]
        let layout = attributes(for: item, width: 390)
        let cell = TextMessageCell(frame: layout.frame)
        cell.apply(layout)
        cell.configureForAppearancePreview(with: item)
        let clip = try XCTUnwrap(cell.videosView.views.first)
        XCTAssertEqual(clip.contentMode, .scaleAspectFill)
        XCTAssertEqual(clip.frame.width, cell.containerView.bounds.width - 4, accuracy: 0.01)
        let quote = try XCTUnwrap(cell.forwardsContainer.inlineViews.first)
        let photo = try XCTUnwrap(quote.imagesView.views.first)
        XCTAssertEqual(photo.frame.width, quote.containerView.bounds.width, accuracy: 0.01)
        XCTAssertFalse(photo.fitsWholeImage)
        XCTAssertEqual(photo.frame.height / photo.frame.width, clip.frame.height / clip.frame.width, accuracy: 0.001)
    }

    func testMixedMosaicBindsInMessageOrderAndReflowsWithoutRecreatingTiles() throws {
        var item = message(primary: "mixed", image: false)
        item.images = [1, 3, 5].map { ImageAttachment(primary: "p\($0)", size: CGSize(square: 800), mediaIndex: $0) }
        item.videos = [0, 2, 4, 6].map {
            VideoAttachment(primary: "v\($0)", url: nil, size: CGSize(width: 720, height: 1280),
                            duration: 10, downloaded: false, mediaIndex: $0)
        }
        let attributes = attributes(for: item)
        let cell = TextMessageCell(frame: attributes.frame)
        cell.configureForAppearancePreview(with: item)
        cell.apply(attributes)
        let first = try XCTUnwrap(cell.videosView.views.first)
        let second = try XCTUnwrap(cell.imagesView.views.first)
        XCTAssertEqual(cell.videosView.views.map(\.primary), ["v0", "v2", "v4"])
        XCTAssertEqual(cell.imagesView.views.map(\.primary), ["p1", "p3", "p5"])
        XCTAssertEqual(first.frame, attributes.mediaGrid.frames.first)
        XCTAssertEqual(second.frame, attributes.mediaGrid.frames.dropFirst().first)
        XCTAssertEqual(cell.mediaView.overflowCount, 1)
        XCTAssertFalse(first.frame.intersects(second.frame))
        XCTAssertGreaterThanOrEqual(cell.labelContainer.frame.minY, cell.mediaView.frame.maxY)
        let point = CGPoint(x: second.frame.midX, y: second.frame.midY)
        let hit = try XCTUnwrap(cell.mediaView.hitTest(point, with: nil))
        XCTAssertTrue(hit === cell.imagesView || hit.isDescendant(of: cell.imagesView))

        let smaller = self.attributes(for: item, width: 340)
        let copy = try XCTUnwrap(smaller.copy() as? MessagesCollectionViewLayoutAttributes)
        XCTAssertEqual(copy.mediaGrid, smaller.mediaGrid)
        XCTAssertEqual(ChatMessageLayout(attributes: copy).mediaGrid, smaller.mediaGrid)
        cell.apply(copy)
        XCTAssertTrue(first === cell.videosView.views.first)
        XCTAssertEqual(first.frame, smaller.mediaGrid.frames.first)
        XCTAssertNotEqual(first.frame, attributes.mediaGrid.frames.first)
        cell.prepareForReuse()
        XCTAssertEqual(cell.mediaView.overflowCount, 0)
    }

    func testForwardHasIndependentMixedMosaicWhenLayoutArrivesBeforeContent() throws {
        var item = message(primary: "parent", image: true)
        let clip = VideoAttachment(primary: "clip", url: nil, size: CGSize(width: 1280, height: 720),
                                   duration: 2, downloaded: false, mediaIndex: 0)
        item.forwards = [MessageAttachment(primary: "quoted", author: "Peer", jid: item.jid, outgoing: false,
            textMessage: nil, images: [ImageAttachment(primary: "photo", size: clip.size, mediaIndex: 1)],
            videos: [clip], files: [], audios: [], timeMarker: NSAttributedString(string: "12:00"), subforwards: [])]
        let attributes = attributes(for: item)
        let cell = TextMessageCell(frame: attributes.frame)
        cell.apply(attributes)
        cell.configureForAppearancePreview(with: item)

        let forward = try XCTUnwrap(cell.forwardsContainer.inlineViews.first)
        let grid = try XCTUnwrap(attributes.forwardsInlineViewSize.first?.mediaGrid)
        XCTAssertEqual(grid.frames.count, 2)
        XCTAssertEqual(forward.videosView.views.first?.frame, grid.frames.first)
        XCTAssertEqual(forward.imagesView.views.first?.frame, grid.frames.last)
        XCTAssertEqual(attributes.mediaGrid.frames.count, 1)
        XCTAssertEqual(cell.imagesView.views.first?.frame, attributes.mediaGrid.frames.first)
    }

    func testReusedImageCellKeepsImageAndCaptionHittableAfterFinalContentViewGrowth() throws {
        let controller = ChatViewController()
        controller.owner = "media-layout-owner@example.test"
        controller.jid = "media-layout-peer@example.test"
        let collection = MessagesCollectionView()
        collection.messagesDataSource = controller
        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 57))
        let text = message(primary: "previous-text", image: false)
        cell.configure(with: text, at: indexPath, and: collection)
        cell.apply(attributes(for: text))
        cell.prepareForReuse()
        let media = message(primary: "exact-image", image: true)
        let mediaAttributes = attributes(for: media)
        cell.configure(with: media, at: indexPath, and: collection)

        // UIKit may apply the new media geometry before finalizing the reused
        // contentView's size. The child hierarchy must follow that final size.
        cell.contentView.frame.size.height = 57
        cell.apply(mediaAttributes)
        cell.frame.size = mediaAttributes.frame.size
        cell.contentView.frame = cell.bounds
        cell.setNeedsLayout()
        cell.layoutIfNeeded()

        XCTAssertEqual(cell.imagesView.views.count, 1)
        let image = try XCTUnwrap(cell.imagesView.views.first)
        XCTAssertEqual(image.primary, "exact-image-reference")
        XCTAssertGreaterThan(cell.imagesView.frame.height, 400)
        assertBackgroundFillsContentView(cell)
        try assertHitReaches(cell.imagesView, in: cell)
        try assertHitReaches(cell.labelContainer, in: cell)
    }

    func testBackgroundUsesContentViewBoundsInsteadOfItsSuperviewFrame() {
        let cell = MessageContentCell(frame: CGRect(x: 0, y: 0, width: width, height: 455))
        cell.contentView.frame = CGRect(x: 8, y: 12, width: width - 16, height: 431)
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = cell.frame
        attributes.messageContainerSize = CGSize(width: 432, height: 447)

        cell.apply(attributes)

        assertBackgroundFillsContentView(cell)
    }

    func testBackgroundFollowsFinalWidthAndShrinkWithoutReapplyingMessageGeometry() {
        let cell = MessageContentCell(frame: CGRect(x: 0, y: 0, width: 390, height: 455))
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = cell.frame
        attributes.messageContainerSize = CGSize(width: 432, height: 447)
        cell.apply(attributes)

        cell.frame.size = CGSize(width: width, height: 57)
        cell.contentView.frame = cell.bounds
        cell.setNeedsLayout()
        cell.layoutIfNeeded()

        assertBackgroundFillsContentView(cell)
    }

    func testOrdinaryLayoutPreservesReplySwipeHorizontalDisplacement() {
        let cell = MessageContentCell(frame: CGRect(x: 0, y: 0, width: width, height: 455))
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = cell.frame
        attributes.messageContainerSize = CGSize(width: 432, height: 447)
        cell.apply(attributes)
        cell.backgroundContentView.frame.origin.x = -35

        cell.setNeedsLayout()
        cell.layoutIfNeeded()

        XCTAssertEqual(cell.backgroundContentView.frame.minX, -35,
            "Reply-pan calls layoutIfNeeded while moving this container")
    }

    func testRealReplyPanUsesTheSameLocalOriginAsTheAppliedBackground() {
        let cell = MessageContentCell(frame: CGRect(x: 0, y: 0, width: width, height: 455))
        cell.contentView.frame = CGRect(x: 8, y: 12, width: width - 16, height: 431)
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = cell.frame
        attributes.messageContainerSize = CGSize(width: 432, height: 447)
        cell.apply(attributes)
        let pan = ControlledReplyPan()
        cell.contentView.addGestureRecognizer(pan)
        cell.panGesture = pan

        pan.controlledState = .changed
        cell.panGestureObserver()
        XCTAssertEqual(cell.backgroundContentView.frame.minX, -35)
        XCTAssertEqual(cell.backgroundContentView.frame.minY, 0)
        pan.controlledState = .ended
        cell.panGestureObserver()
        XCTAssertEqual(cell.backgroundContentView.frame.minX, 0)
        XCTAssertEqual(cell.backgroundContentView.frame.minY, 0)
    }

    func testRealReplyPanKeepsConfiguredImageAndCaptionHittableAfterFinishing() throws {
        let controller = ChatViewController()
        controller.owner = "media-layout-owner@example.test"
        controller.jid = "media-layout-peer@example.test"
        let collection = MessagesCollectionView()
        collection.messagesDataSource = controller
        let cell = TextMessageCell(frame: CGRect(x: 0, y: 0, width: width, height: 455))
        let media = message(primary: "reply-image", image: true)
        let attributes = attributes(for: media)
        cell.configure(with: media, at: indexPath, and: collection)
        cell.apply(attributes)
        cell.frame.size = attributes.frame.size
        cell.contentView.frame = cell.bounds
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
        assertBackgroundFillsContentView(cell)
        try assertHitReaches(cell.imagesView, in: cell)
        try assertHitReaches(cell.labelContainer, in: cell)
        let pan = ControlledReplyPan()
        cell.contentView.addGestureRecognizer(pan)
        cell.panGesture = pan

        pan.controlledState = .changed
        cell.panGestureObserver()
        pan.controlledState = .ended
        cell.panGestureObserver()

        assertBackgroundFillsContentView(cell)
        try assertHitReaches(cell.imagesView, in: cell)
        try assertHitReaches(cell.labelContainer, in: cell)
    }

    private func assertHitReaches(_ target: UIView, in cell: TextMessageCell,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: cell)
        XCTAssertTrue(cell.bounds.contains(point), file: file, line: line)
        let hit = try XCTUnwrap(cell.hitTest(point, with: nil), file: file, line: line)
        XCTAssertTrue(hit === target || hit.isDescendant(of: target),
            "A rendered media/caption control must remain inside its ancestor hit area", file: file, line: line)
    }

    private func assertBackgroundFillsContentView(_ cell: MessageContentCell,
                                                 file: StaticString = #filePath, line: UInt = #line) {
        let actual = cell.backgroundContentView.frame
        let expected = cell.contentView.bounds
        // Autoresizing aligns frames to physical pixels (the iPad fixture has
        // half-point width while this hosted simulator uses a 3x display).
        let pixel = 1 / UIScreen.main.scale
        XCTAssertEqual(actual.minX, expected.minX, accuracy: pixel, file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: pixel, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: pixel, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: pixel, file: file, line: line)
    }

    private func attributes(for message: ChatViewController.Datasource, width: CGFloat? = nil) -> MessagesCollectionViewLayoutAttributes {
        let context = ChatMessageLayoutContext(width: width ?? self.width,
            contentSizeCategory: UIContentSizeCategory.large.rawValue, localeIdentifier: "en_US",
            interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
            messageStyle: "bubble", cornerRadius: "16", avatarMode: "bottom")
        let layout = ChatMessageLayoutCalculator.measure(message, context)
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: indexPath)
        layout.apply(to: attributes)
        attributes.frame = CGRect(origin: .zero, size: layout.cellSize)
        return attributes
    }

    private func message(primary: String, image: Bool) -> ChatViewController.Datasource {
        .init(primary: primary, jid: "media-layout-peer@example.test", owner: "media-layout-owner@example.test",
              outgoing: true, sender: Sender(id: "media-layout-owner@example.test", displayName: "Owner"),
              messageId: primary, sentDate: Date(timeIntervalSince1970: 100), editDate: nil,
              kind: .attributedText(NSAttributedString(string: image ? "QA3 exact image caption" : "Previous text",
                  attributes: [.font: UIFont.preferredFont(forTextStyle: .body)])),
              withAuthor: false, withAvatar: false, error: false, errorType: "", canPinMessage: false,
              canEditMessage: false, canDeleteMessage: true, forwards: [], isOutgoing: true, isEdited: false,
              groupchatAuthorRole: "", groupchatAuthorId: "", groupchatAuthorNickname: "", groupchatAuthorBadge: "",
              isHasAttachedMessages: false, isDownloaded: true, state: .read, searchString: nil, errorMetadata: nil,
              burnDate: -1, afterburnInterval: -1, archivedId: "archive-" + primary, queryIds: nil, isRead: true,
              selectedSearchResultId: nil, isHadHistoryGap: false, tailed: false, isFakeMessage: false,
              images: image ? [.init(primary: "exact-image-reference", url: nil, size: .init(width: 64, height: 64))] : [],
              videos: [], locations: [], contacts: [], files: [], audios: [],
              timeMarkerText: NSAttributedString(string: "12:00"), indicator: .none, avatarUrl: nil, attributedAuthor: nil)
    }
}

private final class ControlledReplyPan: UIPanGestureRecognizer {
    var controlledState: UIGestureRecognizer.State = .possible
    override var state: UIGestureRecognizer.State {
        get { controlledState }
        set { controlledState = newValue }
    }
    override func translation(in view: UIView?) -> CGPoint { CGPoint(x: -35, y: 0) }
}

