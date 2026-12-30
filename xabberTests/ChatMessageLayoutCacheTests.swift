import XCTest
@testable import xabber

final class ChatMessageLayoutCacheTests: XCTestCase {
    func testMediaOrderAndDimensionsInvalidateLayoutEvenWithUnchangedReferenceIDs() {
        var original = makeDatasource(text: "")
        let size = CGSize(width: 1920, height: 1080)
        original.images = [ImageAttachment(primary: "p", size: size, mediaIndex: 1)]
        original.videos = [VideoAttachment(primary: "v", url: nil, size: size, duration: 1,
                                           downloaded: false, mediaIndex: 0)]
        var changed = original
        changed.videos = [VideoAttachment(primary: "v", url: nil, size: size, duration: 1,
                                          downloaded: false, mediaIndex: 2)]
        let context = context(width: 390)
        XCTAssertNotEqual(ChatMessageLayoutKey(message: original, context: context),
                          ChatMessageLayoutKey(message: changed, context: context))
        XCTAssertNotEqual(ChatMessageLayoutSignature(original), ChatMessageLayoutSignature(changed))

        changed = original
        changed.images = [ImageAttachment(primary: "p", size: CGSize(square: 300), mediaIndex: 1)]
        XCTAssertNotEqual(ChatMessageLayoutSignature(original), ChatMessageLayoutSignature(changed))
    }

    func testLandscapePairUsesOneCompactMediaBlockRegardlessOfType() {
        let size = CGSize(width: 1920, height: 1080)
        let photos = (0..<2).map { ImageAttachment(primary: "p\($0)", size: size) }
        let clips = (0..<2).map {
            VideoAttachment(primary: "v\($0)", url: nil, size: size, duration: 10, downloaded: false)
        }
        var message = makeDatasource(text: "")
        message.images = photos
        let pictures = ChatMessageLayoutCalculator.measure(message, context(width: 376))
        message.images = [photos[0]]
        message.videos = [clips[0]]
        let mixed = ChatMessageLayoutCalculator.measure(message, context(width: 376))
        message.images = []
        message.videos = clips
        let videos = ChatMessageLayoutCalculator.measure(message, context(width: 376))

        XCTAssertEqual(pictures.cellSize, mixed.cellSize)
        XCTAssertEqual(mixed.cellSize, videos.cellSize)
        XCTAssertLessThanOrEqual(videos.cellSize.height, 312)
    }

    func testDirectIncomingBubbleBodyAlignsWithComposerButton() {
        for width: CGFloat in [320, 390, 768] {
            let frame = ChatMessageBubbleGeometry.containerFrame(
                width: width, size: CGSize(width: 90, height: 48),
                margin: UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4),
                side: .left, avatarWidth: 0)
            let body = ChatMessageBubbleGeometry.bodyFrame(in: frame, side: .left)
            XCTAssertEqual(body.minX, NativeGlassBarStyle.horizontalInset)
        }
    }

    func testOutgoingBubbleBodyAlignsWithComposerButton() {
        for width: CGFloat in [320, 390, 768] {
            let frame = ChatMessageBubbleGeometry.containerFrame(
                width: width, size: CGSize(width: 90, height: 48),
                margin: UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4),
                side: .right, avatarWidth: 0)
            let body = ChatMessageBubbleGeometry.bodyFrame(in: frame, side: .right)
            XCTAssertEqual(width - body.maxX, NativeGlassBarStyle.horizontalInset)
        }
    }

    func testGroupAvatarAlignsWithComposerAndLeavesRoomForBubble() {
        let message = makeDatasource(primary: "group", text: "+", withAvatar: true)
        let layout = ChatMessageLayoutCalculator.measure(message, context(width: 390))
        let bubble = ChatMessageBubbleGeometry.containerFrame(
            width: 390, size: layout.messageContainerSize, margin: layout.messageContainerMargin,
            side: .left, avatarWidth: layout.avatarSize.width)
        let avatar = ChatMessageBubbleGeometry.avatarFrame(
            cellSize: layout.cellSize, size: layout.avatarSize, position: layout.avatarPosition, bubble: bubble)
        XCTAssertEqual(avatar.size, CGSize(square: NativeGlassBarStyle.buttonSize))
        XCTAssertEqual(avatar.minX, NativeGlassBarStyle.horizontalInset)
        XCTAssertGreaterThanOrEqual(avatar.minY, 0)
        XCTAssertEqual(bubble.minX, avatar.maxX)
    }

    @MainActor
    func testViewDidAppearPreservesInstalledSnapshotForTerminalNavigationFrame() throws {
        let width: CGFloat = 390
        let message = makeDatasource(
            primary: "navigation-terminal-message",
            text: "Prepared text must survive terminal navigation appearance"
        )
        let controller = MessagesViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 844)
        controller.view.layoutIfNeeded()
        let flowLayout = try XCTUnwrap(
            controller.messagesCollectionView.collectionViewLayout
                as? MessagesCollectionViewFlowLayout
        )
        let snapshot = ChatMessageLayoutPrewarmer.prewarm(
            items: [message],
            context: context(width: width),
            reuse: .empty,
            capacity: flowLayout.cache.capacity
        )
        let expectedKey = try XCTUnwrap(snapshot.key(forPrimary: message.primary))
        let expectedLayout = try XCTUnwrap(snapshot.layout(forPrimary: message.primary))
        XCTAssertGreaterThan(expectedLayout.textInlineViewSize.width, 0)
        XCTAssertGreaterThan(expectedLayout.textInlineViewSize.height, 0)
        XCTAssertGreaterThan(expectedLayout.timeMarkerSize.width, 0)
        XCTAssertGreaterThan(expectedLayout.timeMarkerSize.height, 0)
        flowLayout.cache.install(snapshot)
        let readyMissesBeforeAppearance = flowLayout.cache.operationCounter
            .snapshot.readyMisses

        controller.viewDidAppear(false)

        let retainedSnapshot = flowLayout.cache.reuseSnapshot()
        let resolvedLayout = flowLayout.cache.layout(forPrimary: message.primary)
            ?? ChatMessageLayout.fallback(for: message, width: width)
        XCTAssertEqual(flowLayout.cache.count, 1)
        XCTAssertEqual(retainedSnapshot.key(forPrimary: message.primary), expectedKey)
        XCTAssertEqual(retainedSnapshot.layout(forPrimary: message.primary), expectedLayout)
        XCTAssertEqual(resolvedLayout, expectedLayout)
        XCTAssertGreaterThan(resolvedLayout.textInlineViewSize.width, 0)
        XCTAssertGreaterThan(resolvedLayout.textInlineViewSize.height, 0)
        XCTAssertGreaterThan(resolvedLayout.timeMarkerSize.width, 0)
        XCTAssertGreaterThan(resolvedLayout.timeMarkerSize.height, 0)
        XCTAssertNotEqual(
            resolvedLayout,
            ChatMessageLayout.fallback(for: message, width: width)
        )
        XCTAssertEqual(
            flowLayout.cache.operationCounter.snapshot.readyMisses,
            readyMissesBeforeAppearance
        )
    }

    func testCooperativePrewarmStopsAtSixteenItemBatchBoundary() {
        let items = (0..<100).map { makeDatasource(primary: "cancel-\($0)") }
        var continuationChecks = 0
        var measurements = 0

        let snapshot = ChatMessageLayoutPrewarmer.prewarm(
            items: items,
            context: context(width: 390),
            reuse: .empty,
            capacity: 128,
            shouldContinue: {
                continuationChecks += 1
                return continuationChecks == 1
            },
            measure: { message, context in
                measurements += 1
                return self.measuredFixture(message: message, context: context)
            }
        )

        XCTAssertEqual(continuationChecks, 2)
        XCTAssertEqual(measurements, 16)
        XCTAssertEqual(snapshot.count, 16)
    }

    func testDuplicateLayoutKeyIsMeasuredOnce() {
        let message = makeDatasource(primary: "same", text: "same")
        let counter = ChatMessageLayoutOperationCounter()

        let snapshot = ChatMessageLayoutPrewarmer.prewarm(
            items: [message, message],
            context: context(width: 390),
            reuse: .empty,
            capacity: 32,
            operationCounter: counter,
            measure: measuredFixture
        )

        XCTAssertEqual(snapshot.count, 1)
        XCTAssertEqual(counter.snapshot.measurements, 1)
        XCTAssertEqual(counter.snapshot.misses, 1)
        XCTAssertEqual(counter.snapshot.hits, 1)
    }

    func testUnchangedSecondSnapshotHasOneHundredPercentHits() {
        let items = (0..<1_500).map {
            makeDatasource(primary: "message-\($0)", text: "row \($0)")
        }
        let firstCounter = ChatMessageLayoutOperationCounter()
        let first = ChatMessageLayoutPrewarmer.prewarm(
            items: items,
            context: context(width: 390),
            reuse: .empty,
            capacity: 2_048,
            operationCounter: firstCounter,
            measure: measuredFixture
        )
        let secondCounter = ChatMessageLayoutOperationCounter()
        let second = ChatMessageLayoutPrewarmer.prewarm(
            items: items,
            context: context(width: 390),
            reuse: first,
            capacity: 2_048,
            operationCounter: secondCounter,
            measure: measuredFixture
        )

        XCTAssertEqual(first.count, 1_500)
        XCTAssertEqual(firstCounter.snapshot.measurements, 1_500)
        XCTAssertEqual(second.count, 1_500)
        XCTAssertEqual(secondCounter.snapshot.hits, 1_500)
        XCTAssertEqual(secondCounter.snapshot.misses, 0)
        XCTAssertEqual(secondCounter.snapshot.measurements, 0)
    }

    func testWidthDynamicTypeLocaleStyleAndAvatarModeArePartOfKey() {
        let message = makeDatasource()
        let contexts = [
            context(width: 320),
            context(width: 390),
            context(width: 430),
            context(width: 390, category: "UICTContentSizeCategoryAccessibilityXXXL"),
            context(width: 390, locale: "ar_SA"),
            context(width: 390, style: "smooth"),
            context(width: 390, avatarMode: "top")
        ]

        XCTAssertEqual(Set(contexts.map { ChatMessageLayoutKey(message: message, context: $0) }).count, contexts.count)
    }

    func testReplacementWithSamePrimaryAndNewRevisionDoesNotReuseStaleLayout() {
        let old = makeDatasource(primary: "same", text: "short")
        let edited = makeDatasource(
            primary: "same",
            text: "a much longer edited body that changes wrapping and height",
            editDate: Date(timeIntervalSince1970: 2_000)
        )
        let oldKey = ChatMessageLayoutKey(message: old, context: context(width: 390))
        let editedKey = ChatMessageLayoutKey(message: edited, context: context(width: 390))

        XCTAssertNotEqual(oldKey.revision, editedKey.revision)
        XCTAssertNotEqual(oldKey, editedKey)
    }

    func testKeyboardSnapshotChangeInvalidatesLayoutAndContent() {
        var first = makeDatasource(primary: "same", text: "Fallback")
        let button = BotKeyboard.Button(id: nil, label: "Choose", action: .send("one"), documentIndex: 0)
        let keyboard = BotKeyboard(kind: .inline, begin: 0, end: 8, language: nil, oneTime: false,
                                   placeholder: nil, rows: [[button]], hasRejectedButtons: false)
        first.botKeyboards = [keyboard]
        var second = first
        let changedButton = BotKeyboard.Button(id: nil, label: "Choose", action: .send("two"), documentIndex: 0)
        second.botKeyboards = [BotKeyboard(kind: .inline, begin: 0, end: 8, language: nil, oneTime: false,
                                          placeholder: nil, rows: [[changedButton]], hasRejectedButtons: false)]
        XCTAssertFalse(ChatViewController.Datasource.compareContent(first, second))
        XCTAssertNotEqual(ChatMessageLayoutKey(message: first, context: context(width: 390)),
                          ChatMessageLayoutKey(message: second, context: context(width: 390)))
        XCTAssertNotEqual(ChatMessageLayoutSignature(first), ChatMessageLayoutSignature(second))
    }

    func testInlineKeyboardPreviewRequiresExplicitFlagAndReservesHeight() {
        var message = makeDatasource(primary: "keyboard-preview", text: "Pick")
        let button = BotKeyboard.Button(id: nil, label: "Choose", action: .send("value"), documentIndex: 0)
        message.botKeyboards = [BotKeyboard(kind: .inline, begin: 0, end: 4, language: nil,
                                            oneTime: false, placeholder: nil, rows: [[button]], hasRejectedButtons: false)]
        let hidden = ChatMessageLayoutCalculator.measure(message, context(width: 390))
        XCTAssertEqual(hidden.botKeyboardInlineViewSize, .zero)
        message.botKeyboardPreviewEnabled = true
        let shown = ChatMessageLayoutCalculator.measure(message, context(width: 390))
        XCTAssertGreaterThanOrEqual(shown.botKeyboardInlineViewSize.height, 44)
        XCTAssertEqual(shown.botKeyboardInlineViewSize.width, shown.messageContainerSize.width - 8)
        XCTAssertEqual(shown.cellSize.height, shown.messageContainerSize.height + 4 + shown.botKeyboardInlineViewSize.height)
        XCTAssertLessThan(shown.messageContainerSize.height, hidden.messageContainerSize.height + shown.botKeyboardInlineViewSize.height)
        XCTAssertNotEqual(ChatMessageLayoutKey(message: message, context: context(width: 390)),
                          ChatMessageLayoutKey(message: { var copy = message; copy.botKeyboardPreviewEnabled = false; return copy }(), context: context(width: 390)))
    }

    func testInlineKeyboardWidensShortMessageOnlyAsMuchAsItsLabelsRequire() {
        func message(_ labels: [[String]], text: String = "Hi") -> ChatViewController.Datasource {
            var item = makeDatasource(primary: "keyboard-width", text: text)
            let rows = labels.map { row in row.enumerated().map { index, label in
                BotKeyboard.Button(id: nil, label: label, action: .send(label), documentIndex: index)
            } }
            item.botKeyboards = [BotKeyboard(kind: .inline, begin: 0, end: 2, language: nil,
                                             oneTime: false, placeholder: nil, rows: rows, hasRejectedButtons: false)]
            item.botKeyboardPreviewEnabled = true
            return item
        }

        let noKeyboard = ChatMessageLayoutCalculator.measure(makeDatasource(primary: "plain", text: "Hi"), context(width: 390))
        let short = ChatMessageLayoutCalculator.measure(message([["OK"]]), context(width: 390))
        let longer = ChatMessageLayoutCalculator.measure(message([["Open profile"]]), context(width: 390))
        let pair = ChatMessageLayoutCalculator.measure(message([["OK", "Open profile"]]), context(width: 390))
        let wideMessage = ChatMessageLayoutCalculator.measure(message([["OK"]], text: String(repeating: "Long message ", count: 8)), context(width: 390))

        XCTAssertGreaterThan(short.messageContainerSize.width, noKeyboard.messageContainerSize.width)
        XCTAssertLessThan(short.messageContainerSize.width, 200)
        XCTAssertGreaterThan(longer.messageContainerSize.width, short.messageContainerSize.width)
        XCTAssertGreaterThan(pair.messageContainerSize.width, longer.messageContainerSize.width)
        XCTAssertEqual(short.botKeyboardInlineViewSize.width, short.messageContainerSize.width - 8)
        XCTAssertEqual(pair.botKeyboardInlineViewSize.width, pair.messageContainerSize.width - 8)
        XCTAssertGreaterThan(wideMessage.messageContainerSize.width, short.messageContainerSize.width)
        XCTAssertEqual(wideMessage.botKeyboardInlineViewSize.width, wideMessage.messageContainerSize.width - 8)
    }

    func testInlineKeyboardClampsAndWrapsOnNarrowScreen() {
        var item = makeDatasource(primary: "narrow-keyboard", text: "Hi")
        let labels = ["A very long button label that needs to wrap", "Second long button"]
        let buttons = labels.enumerated().map { index, label in
            BotKeyboard.Button(id: nil, label: label, action: .send(label), documentIndex: index)
        }
        item.botKeyboards = [BotKeyboard(kind: .inline, begin: 0, end: 2, language: nil,
                                         oneTime: false, placeholder: nil, rows: [buttons], hasRejectedButtons: false)]
        item.botKeyboardPreviewEnabled = true
        let layout = ChatMessageLayoutCalculator.measure(item, context(width: 220))
        XCTAssertLessThan(layout.messageContainerSize.width, 220)
        XCTAssertEqual(layout.botKeyboardInlineViewSize.width, layout.messageContainerSize.width - 8)
        XCTAssertGreaterThan(layout.botKeyboardInlineViewSize.height, 2 * BotKeyboardGridGeometry.minimumHeight)
        XCTAssertEqual(layout.cellSize.height, layout.messageContainerSize.height + 4 + layout.botKeyboardInlineViewSize.height)
    }

    func testInlinePreviewCarriesOriginalReferenceAndDocumentIndices() {
        var message = makeDatasource(primary: "source", text: "Fallback")
        let button = BotKeyboard.Button(id: nil, label: "Go", action: .send("data"), documentIndex: 7)
        let reply = BotKeyboard(kind: .reply, begin: 0, end: 8, language: nil, oneTime: false,
                                placeholder: nil, rows: [[button]], hasRejectedButtons: false)
        let inline = BotKeyboard(kind: .inline, begin: 0, end: 8, language: nil, oneTime: false,
                                 placeholder: nil, rows: [[button]], hasRejectedButtons: false)
        message.botKeyboards = [reply, inline]
        message.botKeyboardReferencePrimaries = ["reply-reference", "inline-reference"]
        message.botKeyboardRevision = 4
        XCTAssertTrue(message.botKeyboardInlinePreviewRows.isEmpty)
        message.botKeyboardPreviewEnabled = true
        XCTAssertTrue(message.botKeyboardInlinePreviewRows.isEmpty)
        message.botKeyboardPreviewTapEnabled = true
        XCTAssertEqual(message.botKeyboardInlinePreviewRows.first?.first?.handle,
                       BotKeyboardInlineHandle.make(sourcePrimary: "source", revision: 4, referenceIndex: 1,
                                                    referencePrimary: "inline-reference", button: button))
        if case .attributedText(let body) = message.kind { XCTAssertEqual(body.string, "Fallback") }
        else { XCTFail("expected fallback") }
    }

    func testExactPrimaryRevisionInvalidationLeavesOtherResidentLayout() throws {
        let first = makeDatasource(primary: "first")
        let second = makeDatasource(primary: "second")
        let snapshot = ChatMessageLayoutPrewarmer.prewarm(
            items: [first, second],
            context: context(width: 390),
            reuse: .empty,
            capacity: 32,
            measure: measuredFixture
        )
        let firstKey = try XCTUnwrap(snapshot.key(forPrimary: "first"))
        let cache = ChatMessageLayoutCache(capacity: 32)
        cache.install(snapshot)

        XCTAssertTrue(cache.invalidate(primary: "first", revision: firstKey.revision))
        XCTAssertNil(cache.layout(forPrimary: "first"))
        XCTAssertNotNil(cache.layout(forPrimary: "second"))
        XCTAssertEqual(cache.count, 1)
    }

    func testMemoryLimitAndWarningCleanupAreDeterministic() {
        let items = (0..<2_500).map { makeDatasource(primary: "message-\($0)") }
        let snapshot = ChatMessageLayoutPrewarmer.prewarm(
            items: items,
            context: context(width: 390),
            reuse: .empty,
            capacity: 2_048,
            measure: measuredFixture
        )
        let cache = ChatMessageLayoutCache(capacity: 2_048)
        cache.install(snapshot)

        XCTAssertEqual(snapshot.count, 2_048)
        XCTAssertEqual(cache.count, 2_048)
        cache.handleMemoryWarning()
        XCTAssertEqual(cache.count, 0)
    }

    func testFifteenHundredMixedRowsPrewarmOffMainWithNoMainMeasurements() {
        let finished = expectation(description: "off-main prewarm")
        let counter = ChatMessageLayoutOperationCounter()
        let items = (0..<1_500).map { index in
            makeDatasource(
                primary: "message-\(index)",
                text: String(repeating: "mixed \(index) ", count: (index % 7) + 1),
                withAvatar: index % 3 == 0
            )
        }
        var result: ChatMessageLayoutSnapshot?

        DispatchQueue(label: "chat-layout-test", qos: .userInitiated).async {
            result = ChatMessageLayoutPrewarmer.prewarm(
                items: items,
                context: self.context(width: 430),
                reuse: .empty,
                capacity: 2_048,
                operationCounter: counter,
                measure: self.measuredFixture
            )
            finished.fulfill()
        }

        wait(for: [finished], timeout: 5)
        XCTAssertEqual(result?.count, 1_500)
        XCTAssertEqual(counter.snapshot.measurements, 1_500)
        XCTAssertEqual(counter.snapshot.mainThreadMeasurements, 0)
    }

    func testProductionCalculatorPrewarmsFifteenHundredRowsAtRequiredWidthsOffMain() {
        let finished = expectation(description: "production layout prewarm")
        let counter = ChatMessageLayoutOperationCounter()
        let items = (0..<1_500).map { index in
            makeDatasource(
                primary: "production-\(index)",
                text: String(repeating: "message \(index) ", count: (index % 9) + 1),
                withAvatar: index % 4 == 0
            )
        }
        var snapshots: [(snapshot: ChatMessageLayoutSnapshot, width: CGFloat)] = []

        DispatchQueue(label: "chat-layout-production-test", qos: .userInitiated).async {
            let contexts = [
                self.context(width: 320),
                self.context(width: 390),
                self.context(width: 430),
                self.context(
                    width: 390,
                    category: "UICTContentSizeCategoryAccessibilityXXXL"
                )
            ]
            snapshots = contexts.map { context in
                (
                    ChatMessageLayoutPrewarmer.prewarm(
                        items: items,
                        context: context,
                        reuse: .empty,
                        capacity: 2_048,
                        operationCounter: counter
                    ),
                    context.width
                )
            }
            finished.fulfill()
        }

        wait(for: [finished], timeout: 15)
        XCTAssertEqual(snapshots.map { $0.snapshot.count }, [1_500, 1_500, 1_500, 1_500])
        XCTAssertEqual(counter.snapshot.measurements, 6_000)
        XCTAssertEqual(counter.snapshot.mainThreadMeasurements, 0)
        for (snapshot, width) in snapshots {
            XCTAssertEqual(snapshot.layout(forPrimary: "production-1499")?.cellSize.width, width)
            XCTAssertGreaterThan(snapshot.layout(forPrimary: "production-1499")?.cellSize.height ?? 0, 0)
        }
    }

    func testConcurrentPrewarmDoesNotMutateInstalledMainLookupSnapshot() throws {
        let oldItems = (0..<128).map { makeDatasource(primary: "old-\($0)") }
        let oldSnapshot = ChatMessageLayoutPrewarmer.prewarm(
            items: oldItems,
            context: context(width: 390),
            reuse: .empty,
            capacity: 256,
            measure: measuredFixture
        )
        let cache = ChatMessageLayoutCache(capacity: 256)
        cache.install(oldSnapshot)
        let finished = expectation(description: "new snapshot")
        var newSnapshot: ChatMessageLayoutSnapshot?

        DispatchQueue(label: "chat-layout-concurrent").async {
            newSnapshot = ChatMessageLayoutPrewarmer.prewarm(
                items: (0..<128).map { self.makeDatasource(primary: "new-\($0)") },
                context: self.context(width: 430),
                reuse: cache.reuseSnapshot(),
                capacity: 256,
                measure: self.measuredFixture
            )
            finished.fulfill()
        }

        for index in 0..<128 {
            XCTAssertNotNil(cache.layout(forPrimary: "old-\(index)"))
        }
        wait(for: [finished], timeout: 5)
        cache.install(try XCTUnwrap(newSnapshot))
        XCTAssertNil(cache.layout(forPrimary: "old-0"))
        XCTAssertNotNil(cache.layout(forPrimary: "new-127"))
    }

    func testLateCallRecordingChangesLayoutKeyAndReservesSpaceOnlyForItsEvent() {
        let owner = UUID().uuidString
        let peer = "romeo@example.com"
        let primary = MessageStorageItem.messageIdForVoIPCall(owner: owner, jid: peer, callId: "sid")
        var message = makeDatasource(primary: primary)
        message.owner = owner
        message.kind = .call(CallAttachment(primary: primary, incoming: true, missed: false))
        let layoutContext = context(width: 320)
        let before = ChatMessageLayoutCalculator.measure(message, layoutContext)
        let key = ChatMessageLayoutKey(message: message, context: layoutContext)
        let job = CallRecordingUpload(owner: owner, gallery: "", sid: "sid", peer: peer, outgoing: false)
        defer { CallRecordingIndex.shared.remove(owner: owner) }
        CallRecordingIndex.shared.store(job, filename: "test.ogg")

        let after = ChatMessageLayoutCalculator.measure(message, layoutContext)
        XCTAssertNotEqual(key, ChatMessageLayoutKey(message: message, context: layoutContext))
        XCTAssertEqual(after.cellSize.height, before.cellSize.height + 50)
        XCTAssertEqual(after.messageContainerSize.height, after.cellSize.height)
        XCTAssertEqual(after.textInlineViewSize, before.textInlineViewSize)
        XCTAssertTrue(message.audios.isEmpty)
        message.owner = "other"
        XCTAssertEqual(ChatMessageLayoutCalculator.measure(message, layoutContext).cellSize, before.cellSize)
    }

    @MainActor
    func testSingleLineTextHasExtraVerticalPaddingWithoutWrappingTime() {
        var message = makeDatasource()
        message.kind = .attributedText(NSAttributedString(
            string: "Hi", attributes: [.font: UIFont.systemFont(ofSize: 17)]
        ))

        let layout = ChatMessageLayoutCalculator.measure(message, context(width: 390))
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        layout.apply(to: attributes)
        let cell = TextMessageCell(frame: attributes.frame)
        cell.layoutLabelView(with: attributes)

        let outerHeight = layout.messageContainerPadding.vertical + layout.messageContainerMargin.vertical
        XCTAssertEqual(cell.messageLabel.frame.minY, 2)
        XCTAssertEqual(cell.labelContainer.bounds.maxY - cell.messageLabel.frame.maxY, 4)
        XCTAssertEqual(cell.messageLabel.frame.minX, 6)
        XCTAssertEqual(layout.cellSize.height, layout.textInlineViewSize.height + 6 + outerHeight)
    }

    func testCaptionPaddingDoesNotChangeAuthorOrImageOnlyLayout() {
        var message = makeDatasource(text: "")
        let author = NSAttributedString(string: "Romeo", attributes: [.font: UIFont.systemFont(ofSize: 14)])
        message.withAuthor = true
        message.attributedAuthor = author
        message.images = [ImageAttachment(primary: "photo", url: nil, size: CGSize(square: 300))]

        let photo = ChatMessageLayoutCalculator.measure(message, context(width: 390))
        message.kind = .attributedText(NSAttributedString(string: "First\nSecond"))
        let captioned = ChatMessageLayoutCalculator.measure(message, context(width: 390))

        let outerHeight = photo.messageContainerPadding.vertical + photo.messageContainerMargin.vertical
        XCTAssertEqual(photo.authorInlineSize.height, ceil(author.size().height) + 2)
        XCTAssertEqual(photo.messageLabelInsets, UIEdgeInsets(top: 0, left: 6, bottom: 2, right: 6))
        XCTAssertEqual(photo.cellSize.height, photo.authorInlineSize.height + photo.imagesInlineViewSize.height + outerHeight)
        XCTAssertEqual(captioned.authorInlineSize, photo.authorInlineSize)
        XCTAssertEqual(captioned.imagesInlineViewSize, photo.imagesInlineViewSize)
        XCTAssertEqual(captioned.cellSize.height, photo.cellSize.height + captioned.textInlineViewSize.height + 6)
    }

    func testEmptyHistoricalTextKeepsTimeMarkerInsideMessageContainer() {
        let message = makeDatasource(primary: "empty-historical", text: "")
        let layout = ChatMessageLayoutCalculator.measure(
            message,
            context(width: 390)
        )
        let timeFrame = CGRect(
            x: layout.messageContainerSize.width - layout.timeMarkerSize.width -
                layout.timeMarkerInsets.right - layout.tailWidth -
                layout.messageContainerPadding.right - layout.messageContainerMargin.right,
            y: layout.messageContainerSize.height - layout.timeMarkerSize.height -
                layout.timeMarkerInsets.bottom - layout.messageContainerPadding.bottom -
                layout.messageContainerMargin.bottom - 2,
            width: layout.timeMarkerSize.width,
            height: layout.timeMarkerSize.height
        )

        XCTAssertEqual(
            ChatMessageFrameGeometryValidator.violations(
                frames: [.init(name: "time", frame: timeFrame)],
                containerBounds: CGRect(origin: .zero, size: layout.messageContainerSize)
            ),
            []
        )
    }

    func testNarrowForwardedMediaLeavesRoomForTimestamp() throws {
        let forward = MessageAttachment(
            primary: "quoted", author: "A", jid: "peer@example.com", outgoing: false, textMessage: nil,
            images: [ImageAttachment(primary: "tall", url: nil, size: CGSize(width: 50, height: 2000))],
            videos: [], files: [], audios: [],
            timeMarker: NSAttributedString(string: "Yesterday 12:45 PM"), subforwards: []
        )
        let layout = ChatMessageLayoutCalculator.measure(
            makeDatasource(primary: "narrow", text: "", forwards: [forward]), context(width: 320)
        )
        let quoted = try XCTUnwrap(layout.forwardsInlineViewSize.first)
        XCTAssertGreaterThanOrEqual(quoted.containerSize.width, quoted.timeMarker.width)
    }

    func testForwardedAudioUsesInlineAvailableWidthAt320Points() throws {
        let forward = MessageAttachment(
            primary: "forwarded-audio",
            author: "Juliet",
            jid: "juliet@example.com",
            outgoing: false,
            textMessage: nil,
            images: [
                ImageAttachment(
                    primary: "forwarded-image-width-reference",
                    url: nil,
                    size: CGSize(width: 640, height: 480)
                )
            ],
            videos: [],
            files: [],
            audios: [
                AudioAttachment(
                    primary: "forwarded-audio-reference",
                    url: nil,
                    size: 1_024,
                    name: "voice.ogg",
                    duration: 12,
                    downloaded: true,
                    pcm: [0.2, 0.6]
                )
            ],
            timeMarker: NSAttributedString(string: "12:00"),
            subforwards: []
        )
        let layout = ChatMessageLayoutCalculator.measure(
            makeDatasource(primary: "narrow-forward", text: "", forwards: [forward]),
            context(width: 320)
        )
        let forwardedLayout = try XCTUnwrap(layout.forwardsInlineViewSize.first)

        XCTAssertEqual(
            forwardedLayout.audiosContainerSize.width,
            forwardedLayout.imagesContainerSize.width
        )
        XCTAssertLessThan(forwardedLayout.audiosContainerSize.width, 320)
    }

    private func context(
        width: CGFloat,
        category: String = "UICTContentSizeCategoryL",
        locale: String = "en_US",
        style: String = "no_tail",
        avatarMode: String = "bottom"
    ) -> ChatMessageLayoutContext {
        ChatMessageLayoutContext(
            width: width,
            contentSizeCategory: category,
            localeIdentifier: locale,
            interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
            messageStyle: style,
            cornerRadius: "16",
            avatarMode: avatarMode
        )
    }

    private func measuredFixture(
        message: ChatViewController.Datasource,
        context: ChatMessageLayoutContext
    ) -> ChatMessageLayout {
        ChatMessageLayout.empty(
            cellSize: CGSize(
                width: context.width,
                height: 40 + CGFloat(message.kind.textLength % 80)
            )
        )
    }

    private func makeDatasource(
        primary: String = "message-1",
        text: String = "Hello",
        editDate: Date? = nil,
        withAvatar: Bool = false,
        forwards: [MessageAttachment] = []
    ) -> ChatViewController.Datasource {
        ChatViewController.Datasource(
            primary: primary,
            jid: "romeo@example.com",
            owner: "owner@example.com",
            outgoing: false,
            sender: Sender(id: "romeo@example.com", displayName: "Romeo"),
            messageId: "\(primary)-message-id",
            sentDate: Date(timeIntervalSince1970: 1_700_000_000),
            editDate: editDate,
            kind: .attributedText(NSAttributedString(
                string: text,
                attributes: [.font: UIFont.preferredFont(forTextStyle: .body)]
            )),
            withAuthor: false,
            withAvatar: withAvatar,
            reservesAvatarSpace: withAvatar,
            error: false,
            errorType: "",
            canPinMessage: true,
            canEditMessage: true,
            canDeleteMessage: true,
            forwards: forwards,
            isOutgoing: false,
            isEdited: editDate != nil,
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
            archivedId: "\(primary)-archived",
            queryIds: nil,
            isRead: false,
            selectedSearchResultId: nil,
            isHadHistoryGap: false,
            isFakeMessage: false,
            images: [],
            videos: [],
            files: [],
            audios: [],
            timeMarkerText: NSAttributedString(string: "12:00"),
            indicator: .none,
            avatarUrl: nil,
            attributedAuthor: nil
        )
    }
}

private extension MessageKind {
    var textLength: Int {
        switch self {
        case .attributedText(let text), .system(let text), .initial(let text),
                .date(let text), .unread(let text):
            return text.length
        case .emoji(let text):
            return text.count
        case .sticker, .call:
            return 1
        }
    }
}

extension ChatMessageLayoutCacheTests {
    @MainActor
    func testCodeBlockReservesRoomForHeaderAndTimeWithoutWrapping() throws {
        func layout(_ code: String) -> ChatMessageLayout {
            var message = makeDatasource()
            let text = ChatAttributedBodyFormatter.format(body: code, references: [
                .markup(begin: 0, end: code.utf16.count, styles: [], structure: ["pre": "swift"])
            ], attributes: [.font: UIFont.systemFont(ofSize: 17)])
            message.kind = .attributedText(text)
            return ChatMessageLayoutCalculator.measure(message, context(width: 320))
        }
        let short = layout("let x = 1")
        let long = layout("let x = " + String(repeating: "1", count: 100))
        XCTAssertEqual(short.textInlineViewSize, long.textInlineViewSize)
        XCTAssertGreaterThan(short.textInlineViewSize.height, 60)
        XCTAssertLessThanOrEqual(short.messageContainerSize.width, 320)
        XCTAssertGreaterThanOrEqual(short.messageContainerSize.height, short.textInlineViewSize.height + short.timeMarkerSize.height)
    }
}
