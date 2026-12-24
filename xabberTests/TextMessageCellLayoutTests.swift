import XCTest
@testable import xabber

@MainActor
final class TextMessageCellLayoutTests: XCTestCase {
    func testSingleLineLabelContainerUsesMeasuredTextHeight() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 180, height: 20))

        cell.layoutLabelView(with: attributes)

        XCTAssertEqual(cell.labelContainer.frame.height, 28)
        XCTAssertEqual(cell.messageLabel.frame, CGRect(x: 7, y: 3, width: 180, height: 20))
    }

    func testThirtyLineLabelContainerUsesMeasuredTextHeight() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 240, height: 600))

        cell.layoutLabelView(with: attributes)

        XCTAssertEqual(cell.labelContainer.frame.height, 608)
        XCTAssertEqual(cell.messageLabel.frame.height, 600)
    }

    func testWarningBeginsAfterTextForTextAndMediaMessage() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 210, height: 84))
        attributes.authorInlineSize = CGSize(width: 120, height: 18)
        attributes.imagesInlineViewSize = CGSize(width: 240, height: 180)
        attributes.warningInlineViewSize = CGSize(width: 210, height: 34)

        cell.layoutLabelView(with: attributes)
        cell.layoutWarningLabel(with: attributes)

        XCTAssertEqual(cell.labelContainer.frame.minY, 198)
        XCTAssertEqual(cell.labelContainer.frame.height, 92)
        XCTAssertEqual(cell.warningLabel.frame.minY, cell.labelContainer.frame.maxY)
        XCTAssertFalse(cell.labelContainer.frame.intersects(cell.warningLabel.frame))
    }

    func testKeyboardPreviewIsSeparateFromBubbleAndAlignedToIt() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 210, height: 84))
        attributes.warningInlineViewSize = CGSize(width: 210, height: 34)
        attributes.botKeyboardInlineViewSize = CGSize(width: 232, height: 50)
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 194)
        attributes.messageContainerSize = CGSize(width: 240, height: 140)
        attributes.side = .left
        cell.apply(attributes)

        XCTAssertTrue(cell.botKeyboardGrid.superview === cell.backgroundContentView)
        XCTAssertEqual(cell.botKeyboardGrid.frame.minX, cell.messageContainerView.frame.minX + 8)
        XCTAssertEqual(cell.botKeyboardGrid.frame.maxX, cell.messageContainerView.frame.maxX)
        XCTAssertEqual(cell.botKeyboardGrid.frame.minY, cell.messageContainerView.frame.maxY + 4)
        XCTAssertEqual(cell.botKeyboardGrid.frame.size, attributes.botKeyboardInlineViewSize)
        XCTAssertLessThanOrEqual(cell.botKeyboardGrid.frame.maxY, attributes.frame.height)
    }

    func testKeyboardPreviewFollowsOutgoingBubbleAndResetsWhenAbsent() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 180, height: 20))
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 120)
        attributes.messageContainerSize = CGSize(width: 240, height: 60)
        attributes.botKeyboardInlineViewSize = CGSize(width: 232, height: 50)
        attributes.side = .right

        cell.apply(attributes)
        XCTAssertEqual(cell.botKeyboardGrid.frame.minX, cell.messageContainerView.frame.minX)
        XCTAssertEqual(cell.botKeyboardGrid.frame.maxX, cell.messageContainerView.frame.maxX - 8)
        XCTAssertEqual(cell.botKeyboardGrid.frame.minY, cell.messageContainerView.frame.maxY + 4)

        attributes.botKeyboardInlineViewSize = .zero
        cell.apply(attributes)
        XCTAssertEqual(cell.botKeyboardGrid.frame, .zero)
    }

    func testTransparentTimeMarkerPreservesTextAndIndicatorWhenReusingPhotoMarker() {
        let frame = CGRect(x: 0, y: 0, width: 58, height: 16)
        let text = NSAttributedString(string: "12:45", attributes: [.font: UIFont.systemFont(ofSize: 11)])
        let marker = TimeMarkerView(frame: frame)
        marker.setupSubviews()
        let renderer = UIGraphicsImageRenderer(size: frame.size)
        func pixels() -> Data? {
            marker.layoutIfNeeded()
            return renderer.image { marker.layer.render(in: $0.cgContext) }.pngData()
        }
        for indicator: IndicatorType in [.none, .sending, .sended, .received, .read, .error] {
            marker.update(frame: frame, indicator: indicator, radius: 8)
            marker.configure(text: text, indicator: indicator, withBackplate: true)
            XCTAssertEqual(marker.layer.cornerRadius, 8)
            marker.configure(text: text, indicator: indicator, withBackplate: false)
            XCTAssertEqual(marker.layer.cornerRadius, 0)
            XCTAssertTrue(marker.clipsToBounds)
            let actual = pixels()
            marker.layer.cornerRadius = 8
            XCTAssertNotNil(actual)
            XCTAssertEqual(actual, pixels(), "indicator \(indicator)")
            marker.layer.cornerRadius = 0
        }
    }

    func testDirectBubbleMatchesMaskedPixelsIncludingTranslucentTailOverlap() throws {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 48)
        let view = ModernMessageContainerView(frame: bounds)
        view.setup()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        func pixels(_ surface: UIView) throws -> [UInt8] {
            let image = renderer.image { context in
                surface.layer.render(in: context.cgContext)
            }
            return Array(try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data)
        }
        var palette = AppearanceCoordinator.shared.snapshot(for: view.traitCollection).palette
        for alpha in [1.0, 0.55] {
            palette.outgoingBubble = AppearanceColor(red: 0.18, green: 0.8, blue: 0.48, alpha: alpha)
            view.appearancePaletteOverride = palette
            for tail in ["smooth", "stripes", "bubble", "bubbles", "wedge", "curvy", "none"] {
                view.configure(tail: tail, side: .right)
                XCTAssertNil(view.bubble.layer.mask)
                let old = UIView(frame: bounds)
                old.backgroundColor = palette.outgoingBubble.uiColor
                let geometry = ChatBubbleShape(bounds: bounds, radius1: 8, radius2: 8, radius3: 2,
                                               radius4: 8, paddingr: 8, side: .right, topCorner: false)
                let mask = CAShapeLayer()
                mask.path = geometry.drawPath().cgPath
                if let path = geometry.drawTail(name: tail) {
                    let tip = CAShapeLayer()
                    tip.path = path
                    mask.addSublayer(tip)
                }
                old.layer.mask = mask
                let expected = try pixels(old)
                let actual = try pixels(view.bubble)
                XCTAssertEqual(actual.count, expected.count)
                // Allow rounding at antialiased edges, never an extra opaque fill.
                let mismatch = zip(expected, actual).filter { abs(Int($0) - Int($1)) > 3 }.count
                XCTAssertLessThan(mismatch, 32, "tail \(tail), alpha \(alpha)")
            }
        }
        view.frame = .zero
        view.setupBackground()
        XCTAssertNil((view.bubble.layer as? CAShapeLayer)?.path)
    }

    func testInlineKeyboardMatchesVisibleBubbleBodyForBothSides() throws {
        for side: MessageSide in [.left, .right] {
            let cell = makeCell()
            let attributes = makeAttributes(textSize: CGSize(width: 180, height: 20))
            attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 120)
            attributes.messageContainerSize = CGSize(width: 240, height: 60)
            attributes.botKeyboardInlineViewSize = CGSize(width: 232, height: 50)
            attributes.side = side
            cell.apply(attributes)
            cell.messageContainerView.setNeedsLayout()
            cell.messageContainerView.layoutIfNeeded()

            let bubble = cell.messageContainerView.bubble
            let shape = try XCTUnwrap(bubble.layer as? CAShapeLayer)
            let body = bubble.convert(try XCTUnwrap(shape.path).boundingBoxOfPath, to: cell.backgroundContentView)
            XCTAssertEqual(cell.botKeyboardGrid.frame.minX, body.minX, accuracy: 0.01)
            XCTAssertEqual(cell.botKeyboardGrid.frame.maxX, body.maxX, accuracy: 0.01)
        }
    }

    func testInlineKeyboardUsesVisibleBubbleCornerRadiiAfterMirroring() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 180, height: 20))
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 120)
        attributes.messageContainerSize = CGSize(width: 240, height: 60)
        attributes.botKeyboardInlineViewSize = CGSize(width: 232, height: 50)
        cell.apply(attributes)

        for side: MessageSide in [.left, .right] {
            for topCorner in [false, true] {
                cell.messageContainerView.configure(tail: "no_tail", side: side, radiusLU: 3,
                                                    radiusRU: 5, radiusRB: 7, radiusLB: 9,
                                                    padding: 8, topCorner: topCorner)
                attributes.side = side
                cell.layoutBotKeyboardGrid(with: attributes)
                let radii = cell.botKeyboardGrid.inlineCornerRadii
                var expected: [CGFloat] = [3, 5, 7, 9] // TL, TR, BR, BL
                if side == .left { expected = [expected[1], expected[0], expected[3], expected[2]] }
                if topCorner { expected = [expected[3], expected[2], expected[1], expected[0]] }
                XCTAssertEqual([radii.topLeft, radii.topRight, radii.bottomRight, radii.bottomLeft], expected)
            }
        }
    }

    func testKeyboardButtonRemainsHittableOutsideBubble() throws {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 180, height: 20))
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 120)
        attributes.messageContainerSize = CGSize(width: 240, height: 60)
        attributes.botKeyboardInlineViewSize = CGSize(width: 240, height: 50)
        var tappedID: String?
        cell.botKeyboardGrid.configure(rows: [[.init(id: "button", label: "Choose")]]) { tappedID = $0 }
        cell.apply(attributes)
        cell.botKeyboardGrid.layoutIfNeeded()

        let button = try XCTUnwrap(cell.botKeyboardGrid.buttons.first)
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: cell.backgroundContentView)
        let hit = cell.backgroundContentView.hitTest(point, with: nil)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(tappedID, "button")
    }

    func testCollectionRoutesInlineKeyboardTouchesToControls() throws {
        let collection = MessagesCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 120),
                                                collectionViewLayout: MessagesCollectionViewFlowLayout())
        let cell = TextMessageCell(frame: collection.bounds)
        collection.addSubview(cell)
        let attributes = makeAttributes(textSize: CGSize(width: 180, height: 20))
        attributes.frame = collection.bounds
        attributes.messageContainerSize = CGSize(width: 240, height: 60)
        attributes.botKeyboardInlineViewSize = CGSize(width: 240, height: 50)
        cell.botKeyboardGrid.configure(rows: [[.init(id: "button", label: "Choose")]]) { _ in }
        cell.apply(attributes)
        cell.botKeyboardGrid.layoutIfNeeded()

        let button = try XCTUnwrap(cell.botKeyboardGrid.buttons.first)
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: collection)
        let hit = collection.hitTest(point, with: nil)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true)
        XCTAssertFalse(collection.shouldReceiveMessageGestureTouch(from: hit))
        XCTAssertTrue(collection.shouldReceiveMessageGestureTouch(from: cell.messageLabel))
        let ownedGestures = (collection.gestureRecognizers ?? []).filter { $0.delegate === collection }
        XCTAssertTrue(ownedGestures.contains { $0 is UITapGestureRecognizer })
        XCTAssertTrue(ownedGestures.contains { $0 is UILongPressGestureRecognizer })
    }

    func testRepeatedApplyWithSameAttributesDoesNotMoveFrames() {
        let cell = makeCell()
        let attributes = makeAttributes(textSize: CGSize(width: 180, height: 42))
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 110)
        attributes.messageContainerSize = CGSize(width: 240, height: 96)
        attributes.timeMarkerSize = CGSize(width: 44, height: 16)

        cell.apply(attributes)
        let first = snapshot(cell)
        cell.apply(attributes)

        XCTAssertEqual(snapshot(cell), first)
    }

    func testRepresentedTextCellIgnoresLayoutAttributesForDifferentPrimary() {
        let cell = makeCell()
        cell.messagePrimary = "text-a"

        let textAttributes = makeAttributes(
            textSize: CGSize(width: 120, height: 20)
        )
        textAttributes.messagePrimary = "text-a"
        textAttributes.frame = CGRect(x: 0, y: 0, width: 390, height: 80)
        textAttributes.messageContainerSize = CGSize(width: 280, height: 80)
        cell.apply(textAttributes)
        let representedFrames = textSpecificSnapshot(cell)

        let systemAttributes = MessagesCollectionViewLayoutAttributes(
            forCellWith: IndexPath(item: 0, section: 0)
        )
        systemAttributes.messagePrimary = "date-b"
        systemAttributes.frame = CGRect(x: 0, y: 0, width: 440, height: 64)
        systemAttributes.messageContainerSize = CGSize(width: 440, height: 64)
        systemAttributes.messageLabelInsets = UIEdgeInsets(
            top: 4,
            left: 8,
            bottom: 4,
            right: 8
        )
        systemAttributes.textInlineViewSize = CGSize(width: 112, height: 23)
        cell.apply(systemAttributes)

        XCTAssertEqual(textSpecificSnapshot(cell), representedFrames)
    }

    func testUnrepresentedTextCellAcceptsFirstLayoutAttributes() {
        let cell = makeCell()
        let attributes = makeAttributes(
            textSize: CGSize(width: 120, height: 20)
        )
        attributes.messagePrimary = "text-a"
        attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 80)
        attributes.messageContainerSize = CGSize(width: 280, height: 80)

        cell.apply(attributes)

        XCTAssertEqual(
            cell.labelContainer.frame,
            CGRect(x: 0, y: 0, width: 138, height: 28)
        )
        XCTAssertEqual(
            cell.messageLabel.frame,
            CGRect(x: 7, y: 3, width: 120, height: 20)
        )
    }

    func testGeometryValidatorAcceptsFiniteContainedFrames() {
        let violations = ChatMessageFrameGeometryValidator.violations(
            frames: [
                .init(name: "text", frame: CGRect(x: 8, y: 12, width: 160, height: 42)),
                .init(name: "time", frame: CGRect(x: 170, y: 72, width: 42, height: 16))
            ],
            containerBounds: CGRect(x: 0, y: 0, width: 220, height: 96)
        )

        XCTAssertTrue(violations.isEmpty)
    }

    func testGeometryValidatorReportsNegativeNonFiniteAndOversizedFrames() {
        let violations = ChatMessageFrameGeometryValidator.violations(
            frames: [
                .init(name: "negative", frame: CGRect(x: 0, y: 0, width: -1, height: 10)),
                .init(name: "nan", frame: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)),
                .init(name: "oversized", frame: CGRect(x: 0, y: 0, width: 221, height: 10))
            ],
            containerBounds: CGRect(x: 0, y: 0, width: 220, height: 96)
        )

        XCTAssertEqual(violations, [
            .negativeSize(name: "negative"),
            .nonFinite(name: "nan"),
            .outsideContainer(name: "oversized")
        ])
    }

    func testWidthChangeReappliesGeometryWithoutStaleOrInvalidFrames() {
        let cell = makeCell()
        let portrait = makeAttributes(textSize: CGSize(width: 210, height: 84))
        portrait.frame = CGRect(x: 0, y: 0, width: 390, height: 150)
        portrait.messageContainerSize = CGSize(width: 280, height: 136)
        portrait.timeMarkerSize = CGSize(width: 44, height: 16)
        cell.apply(portrait)
        let portraitLabelFrame = cell.labelContainer.frame

        let landscape = makeAttributes(textSize: CGSize(width: 340, height: 42))
        landscape.frame = CGRect(x: 0, y: 0, width: 844, height: 110)
        landscape.messageContainerSize = CGSize(width: 420, height: 96)
        landscape.timeMarkerSize = CGSize(width: 44, height: 16)
        cell.apply(landscape)

        XCTAssertNotEqual(cell.labelContainer.frame, portraitLabelFrame)
        XCTAssertEqual(cell.labelContainer.frame.size, CGSize(width: 358, height: 50))
        XCTAssertTrue([
            cell.labelContainer.frame,
            cell.messageLabel.frame,
            cell.timeMarker.frame
        ].allSatisfy { frame in
            frame.origin.x.isFinite && frame.origin.y.isFinite &&
            frame.size.width.isFinite && frame.size.height.isFinite
        })
    }

    func testZeroSizedVideoMetadataKeepsVideoAndBackplateTimeInsideContainer() {
        assertVideoAndBackplateTimeStayInsideContainer(size: .zero)
    }

    func testSmallVideoMetadataKeepsBackplateTimeInsideContainer() {
        assertVideoAndBackplateTimeStayInsideContainer(size: CGSize(width: 5, height: 5))
    }

    private func assertVideoAndBackplateTimeStayInsideContainer(
        size: CGSize,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let message = makeVideoMessage(size: size)
        let layout = ChatMessageLayoutCalculator.measure(
            message,
            context: ChatMessageLayoutContext(
                width: 390,
                contentSizeCategory: "UICTContentSizeCategoryL",
                localeIdentifier: "en_US",
                interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
                messageStyle: "no_tail",
                cornerRadius: "16",
                avatarMode: "bottom"
            )
        )
        let attributes = MessagesCollectionViewLayoutAttributes(
            forCellWith: IndexPath(item: 0, section: 0)
        )
        layout.apply(to: attributes)
        let cell = makeCell()

        cell.layoutVideosView(with: attributes)
        cell.layoutTimeMarker(with: attributes)

        XCTAssertTrue(attributes.timeMarkerWithBackplate, file: file, line: line)
        XCTAssertEqual(
            ChatMessageFrameGeometryValidator.violations(
                frames: [
                    .init(name: "videos", frame: cell.videosView.frame),
                    .init(name: "time", frame: cell.timeMarker.frame)
                ],
                containerBounds: CGRect(origin: .zero, size: attributes.messageContainerSize)
            ),
            [],
            file: file,
            line: line
        )
        XCTAssertGreaterThan(cell.videosView.frame.width, 0, file: file, line: line)
        XCTAssertGreaterThan(cell.videosView.frame.height, 0, file: file, line: line)
    }

    private func makeCell() -> TextMessageCell {
        TextMessageCell(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
    }

    private func makeAttributes(textSize: CGSize) -> MessagesCollectionViewLayoutAttributes {
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.textInlineViewSize = textSize
        attributes.messageLabelInsets = UIEdgeInsets(top: 3, left: 7, bottom: 5, right: 11)
        attributes.messageContainerSize = CGSize(width: 280, height: 680)
        return attributes
    }

    private func makeVideoMessage(size: CGSize) -> ChatViewController.Datasource {
        ChatViewController.Datasource(
            primary: "zero-sized-video",
            jid: "romeo@example.com",
            owner: "owner@example.com",
            outgoing: false,
            sender: Sender(id: "romeo@example.com", displayName: "Romeo"),
            messageId: "zero-sized-video-message-id",
            sentDate: Date(timeIntervalSince1970: 1_700_000_000),
            editDate: nil,
            kind: .attributedText(NSAttributedString(
                string: "",
                attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]
            )),
            withAuthor: false,
            withAvatar: false,
            reservesAvatarSpace: false,
            error: false,
            errorType: "",
            canPinMessage: true,
            canEditMessage: true,
            canDeleteMessage: true,
            forwards: [],
            isOutgoing: false,
            isEdited: false,
            groupchatAuthorRole: "",
            groupchatAuthorId: "",
            groupchatAuthorNickname: "",
            groupchatAuthorBadge: "",
            isHasAttachedMessages: false,
            isDownloaded: true,
            state: .deliver,
            searchString: nil,
            errorMetadata: nil,
            burnDate: -1,
            afterburnInterval: -1,
            archivedId: "zero-sized-video-archived",
            queryIds: nil,
            isRead: false,
            selectedSearchResultId: nil,
            isHadHistoryGap: false,
            isFakeMessage: false,
            images: [],
            videos: [VideoAttachment(
                primary: "video-reference",
                url: nil,
                size: size,
                duration: 0,
                downloaded: false
            )],
            files: [],
            audios: [],
            timeMarkerText: NSAttributedString(string: "12:00"),
            indicator: .none,
            avatarUrl: nil,
            attributedAuthor: nil
        )
    }

    private func snapshot(_ cell: TextMessageCell) -> [CGRect] {
        [
            cell.labelContainer.frame,
            cell.messageLabel.frame,
            cell.warningLabel.frame,
            cell.timeMarker.frame,
            cell.containerView.frame
        ]
    }

    private func textSpecificSnapshot(_ cell: TextMessageCell) -> [CGRect] {
        [
            cell.authorView.frame,
            cell.forwardsContainer.frame,
            cell.imagesView.frame,
            cell.videosView.frame,
            cell.locationsView.frame,
            cell.contactsView.frame,
            cell.audiosView.frame,
            cell.filesView.frame,
            cell.labelContainer.frame,
            cell.messageLabel.frame,
            cell.warningLabel.frame,
            cell.timeMarker.frame
        ]
    }
}
