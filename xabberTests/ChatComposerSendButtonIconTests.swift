//
//  ChatComposerSendButtonIconTests.swift
//  xabberTests
//
//  Created by Codex on 03.07.2026.
//  Copyright © 2026 Igor Boldin. All rights reserved.
//

import XCTest
@testable import xabber

@MainActor
final class ChatComposerSendButtonIconTests: XCTestCase {
    private static let composerActionGlyphDimension: CGFloat = 24

    func testTypingPolicySkipsLayoutAndControlAnimationForStableOneLineSendState() {
        let previousVisualState = ComposerTypingVisualState(
            actionMode: .textSend,
            timerHidden: true,
            scheduledMessagesVisible: false
        )
        let nextVisualState = ComposerTypingVisualState(
            actionMode: .textSend,
            timerHidden: true,
            scheduledMessagesVisible: false
        )

        let decision = ComposerTypingUpdatePolicy.decision(
            force: false,
            requiredContentHeight: ModernXabberInputView.minimumComposerHeight,
            currentContentHeight: ModernXabberInputView.minimumComposerHeight,
            previousVisualState: previousVisualState,
            nextVisualState: nextVisualState
        )

        XCTAssertFalse(decision.shouldInvalidateIntrinsicContentSize)
        XCTAssertFalse(decision.shouldUpdateControls)
    }

    func testTypingPolicyUpdatesControlsWhenComposerCrossesEmptyBoundary() {
        let previousVisualState = ComposerTypingVisualState(
            actionMode: .record,
            timerHidden: false,
            scheduledMessagesVisible: true
        )
        let nextVisualState = ComposerTypingVisualState(
            actionMode: .textSend,
            timerHidden: true,
            scheduledMessagesVisible: false
        )

        let decision = ComposerTypingUpdatePolicy.decision(
            force: false,
            requiredContentHeight: ModernXabberInputView.minimumComposerHeight,
            currentContentHeight: ModernXabberInputView.minimumComposerHeight,
            previousVisualState: previousVisualState,
            nextVisualState: nextVisualState
        )

        XCTAssertFalse(decision.shouldInvalidateIntrinsicContentSize)
        XCTAssertTrue(decision.shouldUpdateControls)
    }

    func testHiddenComposerPanelsDoNotStartWithZeroSizedConstraintHosts() {
        let inputView = ModernXabberInputView(frame: .zero)

        XCTAssertTrue(inputView.selectionPanel.isHidden)
        XCTAssertGreaterThanOrEqual(inputView.selectionPanel.bounds.width, NativeGlassBarStyle.buttonSize)
        XCTAssertGreaterThanOrEqual(inputView.selectionPanel.bounds.height, NativeGlassBarStyle.minimumHeight)
        XCTAssertTrue(inputView.searchPanel.isHidden)
        XCTAssertGreaterThanOrEqual(inputView.searchPanel.bounds.width, NativeGlassBarStyle.buttonSize)
        XCTAssertGreaterThanOrEqual(inputView.searchPanel.bounds.height, 38)
        XCTAssertFalse(inputView.searchPanel.isUserInteractionEnabled)
    }

    func testSearchPanelCannotInterceptAttachmentButtonOutsideSearchMode() {
        let inputView = ModernXabberInputView(frame: CGRect(
            x: 0,
            y: 0,
            width: 343,
            height: ModernXabberInputView.defaultBarHeight
        ))
        inputView.changeState(to: .normal)
        inputView.layoutIfNeeded()

        let attachmentCenter = inputView.attachButton.convert(
            CGPoint(x: inputView.attachButton.bounds.midX, y: inputView.attachButton.bounds.midY),
            to: inputView
        )

        XCTAssertFalse(inputView.searchPanel.isUserInteractionEnabled)
        XCTAssertIdentical(inputView.hitTest(attachmentCenter, with: nil), inputView.attachButton)
    }

    func testSearchPanelBecomesInteractiveOnlyInSearchMode() {
        let inputView = ModernXabberInputView(frame: CGRect(
            x: 0,
            y: 0,
            width: 343,
            height: ModernXabberInputView.defaultBarHeight
        ))

        inputView.changeState(to: .search)
        inputView.layoutIfNeeded()

        XCTAssertFalse(inputView.searchPanel.isHidden)
        XCTAssertTrue(inputView.searchPanel.isUserInteractionEnabled)

        inputView.changeState(to: .normal)
        inputView.layoutIfNeeded()

        XCTAssertTrue(inputView.searchPanel.isHidden)
        XCTAssertFalse(inputView.searchPanel.isUserInteractionEnabled)
    }

    func testMentionPanelTracksComposerGlassWhenResized() throws {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        let input = ModernXabberInputView(frame: CGRect(x: 19, y: 600, width: 390, height: 48))
        host.addSubview(input)
        input.changeState(to: .normal)
        input.layoutIfNeeded()
        let field = input.sendOptionsMenuSourceView
        let panel = input.mentionPanel
        panel.update(items: [.mentionAll(groupJID: "room@example.test")], isLoading: false, preservingSelection: false)
        input.updateBottomPanels(withOffset: 0)
        XCTAssertTrue(panel.superview === host)
        for width in [390, 754, 320] as [CGFloat] {
            input.frame.size.width = width
            input.layoutIfNeeded()
            let frame = field.convert(field.bounds, to: host)
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertEqual(panel.frame.minX, frame.minX, accuracy: 0.5)
            XCTAssertEqual(panel.frame.maxX, frame.maxX, accuracy: 0.5)
            XCTAssertEqual(panel.frame.maxY, frame.minY - 8, accuracy: 0.5)
        }
        let fieldGlass = try XCTUnwrap(field.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        let panelGlass = try XCTUnwrap(panel.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        XCTAssertEqual(panelGlass.layer.cornerRadius, fieldGlass.layer.cornerRadius)
        XCTAssertEqual(panelGlass.layer.cornerCurve, fieldGlass.layer.cornerCurve)
        let fieldEffect = try XCTUnwrap(fieldGlass.effect)
        let panelEffect = try XCTUnwrap(panelGlass.effect)
        XCTAssertTrue(type(of: panelEffect) == type(of: fieldEffect))
        XCTAssertEqual(panel.layer.shadowOpacity, field.layer.shadowOpacity)
    }

    func testMentionPanelShowsKeyboardChoiceWithoutTintingTheDefaultRow() throws {
        let panel = ModernXabberInputView.MentionSuggestionsPanel(frame: CGRect(x: 0, y: 0, width: 300, height: 150))
        let snapshot = ComposerMentionSnapshot(owner: "me@example.test", groupJID: "room@example.test",
            selfMemberID: "self", senderRole: .member, members: [GroupMember(id: "m", nickname: "Alex Doe")])
        let items: [ComposerMentionCandidate] = [try XCTUnwrap(snapshot.candidate(memberID: "m")),
                                               .mentionAll(groupJID: "room@example.test")]
        panel.update(items: items, isLoading: false, preservingSelection: false)
        panel.layoutIfNeeded()
        let glass = try XCTUnwrap(panel.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        let table = try XCTUnwrap(panel.subviews.compactMap { $0 as? UITableView }.first)
        XCTAssertFalse(table.isDescendant(of: glass), "Glass must not tint the avatar masks")
        table.layoutIfNeeded()
        let first = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)))
        let second = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 1, section: 0)))
        XCTAssertEqual(panel.highlightedIndex, 0)
        XCTAssertEqual(first.accessoryType, .none)
        XCTAssertEqual(first.selectionStyle, .none)
        panel.moveSelection(offset: 1)
        XCTAssertEqual(second.accessoryType, .checkmark)
        XCTAssertEqual(panel.selectHighlightedItem()?.isMentionAll, true)
        panel.moveSelection(offset: 1)
        XCTAssertEqual(first.accessoryType, .checkmark)
        XCTAssertEqual(second.accessoryType, .none)
    }

    func testHiddenMentionPanelIsDetachedUntilSuggestionsAreShown() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        let inputView = ModernXabberInputView(frame: CGRect(
            x: 0,
            y: 651,
            width: 390,
            height: ModernXabberInputView.defaultBarHeight
        ))

        host.addSubview(inputView)

        XCTAssertTrue(inputView.mentionPanel.isHidden)
        XCTAssertNil(inputView.mentionPanel.superview)
    }

    func testComposerSendButtonImagesUseRequestedActionGlyphSize() throws {
        let recordImage = try XCTUnwrap(ModernXabberInputView.composerActionButtonImage(for: .record))
        let sendImage = try XCTUnwrap(ModernXabberInputView.composerActionButtonImage(for: .textSend))

        XCTAssertEqual(max(recordImage.size.width, recordImage.size.height), Self.composerActionGlyphDimension, accuracy: 0.001)
        XCTAssertEqual(max(sendImage.size.width, sendImage.size.height), Self.composerActionGlyphDimension, accuracy: 0.001)
    }

    func testComposerSendButtonImagesUseSameGlyphBox() throws {
        let expectedGlyphDimension = Self.composerActionGlyphDimension
        let recordImage = try XCTUnwrap(ModernXabberInputView.composerActionButtonImage(for: .record))
        let sendImage = try XCTUnwrap(ModernXabberInputView.composerActionButtonImage(for: .textSend))
        let recordAlphaBounds = try alphaBounds(of: recordImage)
        let sendAlphaBounds = try alphaBounds(of: sendImage)

        XCTAssertEqual(recordImage.size.width, expectedGlyphDimension, accuracy: 0.001)
        XCTAssertEqual(recordImage.size.height, expectedGlyphDimension, accuracy: 0.001)
        XCTAssertEqual(sendImage.size.width, expectedGlyphDimension, accuracy: 0.001)
        XCTAssertEqual(sendImage.size.height, expectedGlyphDimension, accuracy: 0.001)
        XCTAssertEqual(
            max(recordAlphaBounds.width, recordAlphaBounds.height),
            max(sendAlphaBounds.width, sendAlphaBounds.height),
            accuracy: 1
        )
    }

    func testSeparateComposerActionsPreserveGlyphTintAndTapTargets() throws {
        let inputView = ModernXabberInputView(frame: CGRect(
            x: 0,
            y: 0,
            width: 390,
            height: ModernXabberInputView.defaultBarHeight
        ))
        inputView.layoutIfNeeded()

        inputView.isSendButtonEnabled = true
        inputView.changeComposerActionMode(to: .record)

        XCTAssertNotNil(buttonGlyphImage(inputView.recordButton))
        XCTAssertEqual(inputView.recordButton.bounds.width, NativeGlassBarStyle.buttonSize, accuracy: 0.001)
        XCTAssertEqual(inputView.recordButton.bounds.height, NativeGlassBarStyle.buttonSize, accuracy: 0.001)
        XCTAssertEqual(try buttonGlyphMaxDimension(inputView.recordButton), Self.composerActionGlyphDimension, accuracy: 0.001)
        XCTAssertTrue(inputView.recordButton.tintColor.isEqual(UIColor.secondaryLabel))
        XCTAssertFalse(inputView.recordButton.isHidden)
        XCTAssertTrue(inputView.sendButton.isHidden)

        XCTAssertNotNil(buttonGlyphImage(inputView.sendButton))
        XCTAssertEqual(inputView.sendButton.bounds.width, NativeGlassBarStyle.buttonSize, accuracy: 0.001)
        XCTAssertEqual(inputView.sendButton.bounds.height, NativeGlassBarStyle.buttonSize, accuracy: 0.001)
        XCTAssertEqual(try buttonGlyphMaxDimension(inputView.sendButton), Self.composerActionGlyphDimension, accuracy: 0.001)

        inputView.changeComposerActionMode(to: .textSend)

        XCTAssertTrue(inputView.recordButton.isHidden)
        XCTAssertFalse(inputView.sendButton.isHidden)
        XCTAssertNotNil(buttonGlyphImage(inputView.sendButton))
        XCTAssertEqual(inputView.sendButton.bounds.width, NativeGlassBarStyle.buttonSize, accuracy: 0.001)
        XCTAssertEqual(inputView.sendButton.bounds.height, NativeGlassBarStyle.buttonSize, accuracy: 0.001)
        XCTAssertEqual(try buttonGlyphMaxDimension(inputView.sendButton), Self.composerActionGlyphDimension, accuracy: 0.001)
        XCTAssertTrue(inputView.sendButton.tintColor.isEqual(inputView.accountPalette.tint600))
        XCTAssertTrue(inputView.sendButton.isEnabled)

        inputView.isSendButtonEnabled = false
        inputView.changeComposerActionMode(to: .textSend)

        XCTAssertNotNil(buttonGlyphImage(inputView.sendButton))
        XCTAssertFalse(inputView.sendButton.isEnabled)
        XCTAssertTrue(inputView.sendButton.tintColor.isEqual(UIColor.secondaryLabel))
    }

    func testRepeatedModeRefreshesDoNotDropEitherActionGlyph() throws {
        let inputView = ModernXabberInputView(frame: CGRect(
            x: 0,
            y: 0,
            width: 390,
            height: ModernXabberInputView.defaultBarHeight
        ))
        inputView.layoutIfNeeded()
        inputView.isSendButtonEnabled = true

        for _ in 0..<3 {
            inputView.changeComposerActionMode(to: .textSend)
            XCTAssertNotNil(buttonGlyphImage(inputView.sendButton))
            XCTAssertEqual(try buttonGlyphMaxDimension(inputView.sendButton), Self.composerActionGlyphDimension, accuracy: 0.001)
            XCTAssertNotNil(buttonGlyphImage(inputView.recordButton))

            inputView.changeComposerActionMode(to: .record)
            XCTAssertNotNil(buttonGlyphImage(inputView.recordButton))
            XCTAssertEqual(try buttonGlyphMaxDimension(inputView.recordButton), Self.composerActionGlyphDimension, accuracy: 0.001)
            XCTAssertNotNil(buttonGlyphImage(inputView.sendButton))
        }
    }

    private func buttonGlyphImage(_ button: UIButton) -> UIImage? {
        button.image(for: .normal) ?? button.configuration?.image
    }

    private func buttonGlyphMaxDimension(_ button: UIButton) throws -> CGFloat {
        let image = try XCTUnwrap(buttonGlyphImage(button))
        return max(image.size.width, image.size.height)
    }

    private func alphaBounds(of image: UIImage) throws -> CGRect {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Unable to create bitmap context")
            return .zero
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let alpha = pixels[y * bytesPerRow + x * bytesPerPixel + 3]
                guard alpha > 0 else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }

        guard maxX >= minX, maxY >= minY else {
            XCTFail("Image has no visible alpha")
            return .zero
        }

        let scale = image.scale
        return CGRect(
            x: CGFloat(minX) / scale,
            y: CGFloat(minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale,
            height: CGFloat(maxY - minY + 1) / scale
        )
    }
}
