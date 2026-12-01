//
//  ChatComposerRecordSendSeparationTests.swift
//  xabberTests
//
//  Created by Codex on 10.07.2026.
//  Copyright © 2026 Igor Boldin. All rights reserved.
//

import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatComposerRecordSendSeparationTests: XCTestCase {
    private var animationsWereEnabled = true

    override func setUp() {
        super.setUp()
        animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
    }

    override func tearDown() {
        UIView.setAnimationsEnabled(animationsWereEnabled)
        super.tearDown()
    }

    func testEmptyComposerShowsExternalRecordAndHidesInFieldSend() throws {
        let inputView = makeInputView()
        let composerSurface = try XCTUnwrap(composerEffectView(containing: inputView.textField))

        XCTAssertEqual(inputView.currentComposerActionMode, .record)
        XCTAssertFalse(inputView.recordButton.isHidden)
        XCTAssertTrue(inputView.sendButton.isHidden)
        XCTAssertFalse(inputView.recordButton.isDescendant(of: composerSurface.contentView))
        XCTAssertTrue(inputView.sendButton.isDescendant(of: composerSurface.contentView))

        let composerFrame = composerSurface.convert(composerSurface.bounds, to: inputView)
        let recordFrame = inputView.recordButton.convert(inputView.recordButton.bounds, to: inputView)
        XCTAssertLessThanOrEqual(composerFrame.maxX, recordFrame.minX - 5.5)
    }

    func testWhitespaceOnlyComposerRemainsInRecordMode() {
        let inputView = makeInputView()
        inputView.shouldHideTimer = false
        XCTAssertFalse(inputView.timerButton.isHidden)

        inputView.textField.text = "  \n\t "
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()

        XCTAssertEqual(inputView.currentComposerActionMode, .record)
        XCTAssertFalse(inputView.recordButton.isHidden)
        XCTAssertTrue(inputView.sendButton.isHidden)
        XCTAssertTrue(inputView.timerButton.isHidden)
    }

    func testTextComposerExpandsAndShowsTransparentInFieldSend() throws {
        let inputView = makeInputView()

        inputView.textField.text = "Hello"
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()

        let composerSurface = try XCTUnwrap(composerEffectView(containing: inputView.textField))
        let composerFrame = composerSurface.convert(composerSurface.bounds, to: inputView)
        let sendFrame = inputView.sendButton.convert(inputView.sendButton.bounds, to: inputView)

        XCTAssertEqual(inputView.currentComposerActionMode, .textSend)
        XCTAssertTrue(inputView.recordButton.isHidden)
        XCTAssertFalse(inputView.sendButton.isHidden)
        XCTAssertTrue(inputView.sendButton.isDescendant(of: composerSurface.contentView))
        XCTAssertEqual(composerFrame.maxX, inputView.bounds.maxX, accuracy: 0.001)
        XCTAssertEqual(sendFrame.midX, inputView.bounds.maxX - NativeGlassBarStyle.buttonSize / 2, accuracy: 0.001)
        XCTAssertLessThanOrEqual(inputView.textField.frame.maxX, inputView.sendButton.frame.minX)
        XCTAssertEqual((inputView.sendButton.backgroundColor ?? .clear).cgColor.alpha, 0, accuracy: 0.001)
        XCTAssertNil(descendantEffectView(in: inputView.sendButton))
    }

    func testBotMiniAppButtonRemainsBeforeAttachmentWhenTyping() throws {
        for width: CGFloat in [320, 390, 768] {
            let inputView = makeInputView()
            inputView.frame.size.width = width
            inputView.botMiniAppAction = {}
            inputView.botMiniAppAvailable = true
            inputView.layoutIfNeeded()

            let surface = try XCTUnwrap(composerEffectView(containing: inputView.textField))
            let emptySurface = surface.convert(surface.bounds, to: inputView)
            let attachment = inputView.attachButton.convert(inputView.attachButton.bounds, to: inputView)
            let mini = inputView.botMiniAppButton.convert(inputView.botMiniAppButton.bounds, to: inputView)
            let mic = inputView.recordButton.convert(inputView.recordButton.bounds, to: inputView)
            XCTAssertFalse(inputView.botMiniAppButton.isHidden)
            XCTAssertGreaterThanOrEqual(mini.width, mic.width)
            XCTAssertLessThanOrEqual(mini.maxX, attachment.minX)
            XCTAssertLessThanOrEqual(attachment.maxX, emptySurface.minX)
            XCTAssertEqual(mini.midY, mic.midY, accuracy: 0.01)
            let emptyHit = inputView.hitTest(CGPoint(x: mini.midX, y: mini.midY), with: nil)
            XCTAssertTrue(emptyHit === inputView.botMiniAppButton || emptyHit?.isDescendant(of: inputView.botMiniAppButton) == true)

            inputView.textField.text = "Hello"
            inputView.textViewDidChange(force: true)
            inputView.layoutIfNeeded()

            let typedMini = inputView.botMiniAppButton.convert(inputView.botMiniAppButton.bounds, to: inputView)
            let typedSurface = surface.convert(surface.bounds, to: inputView)
            let send = inputView.sendButton.convert(inputView.sendButton.bounds, to: inputView)
            XCTAssertTrue(inputView.recordButton.isHidden)
            XCTAssertFalse(inputView.sendButton.isHidden)
            XCTAssertEqual(typedMini.minX, mini.minX, accuracy: 0.01)
            XCTAssertEqual(typedMini.maxX, mini.maxX, accuracy: 0.01)
            XCTAssertGreaterThan(typedSurface.width, emptySurface.width)
            XCTAssertLessThanOrEqual(typedMini.maxX, attachment.minX)
            XCTAssertLessThanOrEqual(send.maxX, typedSurface.maxX)
            let typedHit = inputView.hitTest(CGPoint(x: typedMini.midX, y: typedMini.midY), with: nil)
            XCTAssertTrue(typedHit === inputView.botMiniAppButton || typedHit?.isDescendant(of: inputView.botMiniAppButton) == true)
        }
    }

    func testBotMiniAppButtonUsesDetachedGlassAndInvokesAction() throws {
        let inputView = makeInputView()
        var calls = 0
        inputView.botMiniAppAvailable = true
        inputView.botMiniAppAction = { calls += 1 }
        inputView.layoutIfNeeded()

        let button = inputView.botMiniAppButton
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.accessibilityIdentifier, "chat.composer.bot_mini_app")
        XCTAssertNotNil(button.accessibilityLabel)
        XCTAssertEqual(button.title(for: .normal), L10n.text("common__action__open", fallback: "Open"))
        XCTAssertGreaterThanOrEqual(button.bounds.width, NativeGlassBarStyle.buttonSize)
        XCTAssertEqual(button.bounds.height, NativeGlassBarStyle.buttonSize)
        if #available(iOS 26.0, *) {
            XCTAssertNotNil(button.configuration)
            XCTAssertEqual(button.configuration?.cornerStyle, inputView.attachButton.configuration?.cornerStyle)
        } else {
            XCTAssertNotNil(descendantEffectView(in: button))
        }
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 1)
        inputView.botMiniAppAvailable = false
        XCTAssertTrue(button.isHidden)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 1)
    }

    func testBotMiniAppButtonYieldsToRecordingAndNonComposerStates() {
        let inputView = makeInputView()
        inputView.botMiniAppAvailable = true
        inputView.botMiniAppAction = {}
        XCTAssertFalse(inputView.botMiniAppButton.isHidden)

        for state: ModernXabberInputView.InputBarState in [.record, .recordAndPlay, .search, .selection, .pendingOptOut] {
            inputView.changeState(to: state)
            inputView.layoutIfNeeded()
            XCTAssertTrue(inputView.botMiniAppButton.isHidden, "Mini app button must not overlap \(state)")
        }
        inputView.changeState(to: .normal)
        XCTAssertFalse(inputView.botMiniAppButton.isHidden)
    }

    func testBotMiniAppButtonYieldsToSelectionPanelAndReturns() {
        let inputView = makeInputView()
        inputView.botMiniAppAvailable = true
        inputView.botMiniAppAction = {}
        XCTAssertFalse(inputView.botMiniAppButton.isHidden)

        inputView.showSelectionPanel()
        XCTAssertTrue(inputView.botMiniAppButton.isHidden)
        inputView.hideSelectionPanel()
        inputView.layoutIfNeeded()
        XCTAssertFalse(inputView.botMiniAppButton.isHidden)
    }

    func testBotMiniAppButtonPrecedesAttachmentWhenTimerIsVisible() throws {
        let inputView = makeInputView()
        inputView.shouldHideTimer = false
        inputView.botMiniAppAvailable = true
        inputView.botMiniAppAction = {}
        inputView.layoutIfNeeded()
        let surface = try XCTUnwrap(composerEffectView(containing: inputView.textField))
        let timer = inputView.timerButton.convert(inputView.timerButton.bounds, to: inputView)
        let mini = inputView.botMiniAppButton.convert(inputView.botMiniAppButton.bounds, to: inputView)
        let mic = inputView.recordButton.convert(inputView.recordButton.bounds, to: inputView)
        let content = surface.convert(surface.bounds, to: inputView)
        XCTAssertFalse(inputView.timerButton.isHidden)
        XCTAssertEqual(timer.minX - content.maxX, NativeGlassBarStyle.interItemSpacing, accuracy: 0.01)
        XCTAssertLessThanOrEqual(mini.maxX, inputView.attachButton.frame.minX)
        XCTAssertEqual(mic.minX - timer.maxX, NativeGlassBarStyle.interItemSpacing, accuracy: 0.01)
    }

    func testBotMiniAppRequiresAnActionAndDoesNotOverlapStart() throws {
        let inputView = makeInputView()
        var calls = 0
        inputView.botMiniAppAvailable = true
        inputView.layoutIfNeeded()
        XCTAssertTrue(inputView.botMiniAppButton.isHidden)
        inputView.botMiniAppButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 0)

        inputView.botMiniAppAction = { calls += 1 }
        inputView.botStartAction = {}
        inputView.botStartVisible = true
        inputView.botStartEnabled = true
        inputView.layoutIfNeeded()
        let mini = inputView.botMiniAppButton.convert(inputView.botMiniAppButton.bounds, to: inputView)
        let start = inputView.botStartButton.convert(inputView.botStartButton.bounds, to: inputView)
        XCTAssertFalse(inputView.botMiniAppButton.isHidden)
        XCTAssertFalse(inputView.botStartButton.isHidden)
        XCTAssertLessThanOrEqual(mini.maxX, inputView.attachButton.frame.minX)
        XCTAssertLessThanOrEqual(inputView.attachButton.frame.maxX, start.minX)
        inputView.botMiniAppButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 1)
        inputView.botMiniAppAction = nil
        inputView.botMiniAppButton.sendActions(for: .touchUpInside)
        XCTAssertTrue(inputView.botMiniAppButton.isHidden)
        XCTAssertEqual(calls, 1)
    }

    func testBotMiniAppKeepsMultilineSendAndReplyKeyboardAccessible() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let inputView = makeInputView()
        inputView.frame.origin.y = 600
        host.view.addSubview(inputView)
        inputView.update(screenHeight: window.bounds.height, keyboardHeight: 0)
        inputView.botMiniAppAvailable = true
        inputView.botMiniAppAction = {}
        inputView.configureBotReplyPanel(rows: [[.init(id: "a", label: "A")]], placeholder: nil, onSelect: { _ in })
        inputView.botReplyPanelEnabled = true
        inputView.updateBotOverlayLayout()
        XCTAssertFalse(inputView.botReplyPanel.isHidden)
        inputView.botReplyPanel.toggleExpanded()
        XCTAssertFalse(inputView.botReplyPanel.isExpanded)

        inputView.textField.text = Array(repeating: "A long line", count: 20).joined(separator: "\n")
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()
        inputView.updateBotOverlayLayout()
        XCTAssertTrue(inputView.textField.isScrollEnabled)
        XCTAssertFalse(inputView.sendButton.isHidden)
        XCTAssertFalse(inputView.botMiniAppButton.isHidden)
        XCTAssertTrue(inputView.botReplyPanel.isHidden)
        let send = inputView.sendButton.convert(inputView.sendButton.bounds, to: inputView)
        let mini = inputView.botMiniAppButton.convert(inputView.botMiniAppButton.bounds, to: inputView)
        XCTAssertLessThanOrEqual(mini.maxX, inputView.attachButton.frame.minX)
        XCTAssertLessThanOrEqual(send.maxX, inputView.bounds.maxX)
    }

    func testRapidEmptyBoundaryChangesFinishInLatestActionMode() {
        let inputView = makeInputView()

        inputView.textField.text = "First"
        inputView.textViewDidChange(force: true)
        inputView.textField.text = ""
        inputView.textViewDidChange(force: true)
        inputView.textField.text = "Latest"
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()

        XCTAssertEqual(inputView.currentComposerActionMode, .textSend)
        XCTAssertTrue(inputView.recordButton.isHidden)
        XCTAssertFalse(inputView.sendButton.isHidden)
        XCTAssertEqual(inputView.recordButton.transform, .identity)
        XCTAssertEqual(inputView.sendButton.transform, .identity)
    }

    func testStableLayoutDoesNotReintroduceInnerSendChrome() {
        let inputView = makeInputView()
        inputView.textField.text = "Stable"
        inputView.textViewDidChange(force: true)

        for _ in 0..<5 {
            inputView.setNeedsLayout()
            inputView.layoutIfNeeded()

            XCTAssertNil(inputView.sendButton.configuration)
            XCTAssertNotNil(buttonGlyphImage(inputView.sendButton))
            XCTAssertEqual(inputView.currentComposerActionMode, .textSend)
        }
    }

    func testStableLayoutKeepsComposerGlassSurfaceAndEffectKind() throws {
        let inputView = makeInputView()
        let composerSurface = try XCTUnwrap(composerEffectView(containing: inputView.textField))
        let initialEffect = try XCTUnwrap(composerSurface.effect)

        for _ in 0..<5 {
            inputView.setNeedsLayout()
            inputView.layoutIfNeeded()

            XCTAssertTrue(composerEffectView(containing: inputView.textField) === composerSurface)
            XCTAssertEqual(
                String(describing: type(of: try XCTUnwrap(composerSurface.effect))),
                String(describing: type(of: initialEffect))
            )
        }
    }

    func testMultilineTextKeepsTextSendModeAndCapsTextViewHeight() {
        let inputView = makeInputView()

        inputView.textField.text = Array(repeating: "Long composer line", count: 20).joined(separator: "\n")
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()

        XCTAssertEqual(inputView.currentComposerActionMode, .textSend)
        XCTAssertTrue(inputView.recordButton.isHidden)
        XCTAssertFalse(inputView.sendButton.isHidden)
        XCTAssertLessThanOrEqual(inputView.textField.bounds.height, inputView.maxTextViewHeight + 0.001)
        XCTAssertTrue(inputView.textField.isScrollEnabled)
    }

    func testReadinessDisablesBothActionsWithoutDisablingAttachments() {
        let inputView = makeInputView()

        inputView.isSendButtonEnabled = false
        inputView.updateComposerActionReadiness()

        XCTAssertFalse(inputView.recordButton.isEnabled)
        XCTAssertFalse(inputView.sendButton.isEnabled)
        XCTAssertTrue(inputView.attachButton.isEnabled)
    }

    func testGroupSendPermissionUsesOrdinaryReadinessWithoutDisablingComposerInputOrSearchSurface() {
        let inputView = makeInputView()
        let groupCanSend = ChatGroupProjectionAdapter.allowsComposer(
            baseEnabled: true,
            isGroupConversation: true,
            state: nil
        )

        inputView.isSendButtonEnabled = groupCanSend
        inputView.updateComposerActionReadiness()
        inputView.changeState(to: .search)

        XCTAssertFalse(groupCanSend)
        XCTAssertTrue(inputView.isUserInteractionEnabled)
        XCTAssertTrue(inputView.textField.isEditable)
        XCTAssertTrue(inputView.textField.isUserInteractionEnabled)
        XCTAssertTrue(inputView.attachButton.isEnabled)
        XCTAssertTrue(inputView.timerButton.isEnabled)
        XCTAssertFalse(inputView.recordButton.isEnabled)
        XCTAssertFalse(inputView.sendButton.isEnabled)
        XCTAssertFalse(inputView.searchPanel.isHidden)
        XCTAssertTrue(inputView.searchPanel.isUserInteractionEnabled)
    }

    func testScheduledMessagesStayInEmptyRecordModeAndHideForTextSend() {
        let inputView = makeInputView()
        inputView.hasScheduledMessagesForCurrentChat = true
        inputView.layoutIfNeeded()

        XCTAssertEqual(inputView.currentComposerActionMode, .record)
        XCTAssertFalse(inputView.scheduledMessagesButton.isHidden)

        inputView.textField.text = "New message"
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()

        XCTAssertEqual(inputView.currentComposerActionMode, .textSend)
        XCTAssertTrue(inputView.scheduledMessagesButton.isHidden)
        XCTAssertFalse(inputView.sendButton.isHidden)
    }

    func testTrailingActionFrameTracksRecordThenTextSendWithoutHorizontalJump() throws {
        let inputView = makeInputView()

        let recordAnchor = try XCTUnwrap(inputView.trailingActionFrame(in: inputView))
        let recordFrame = inputView.recordButton.convert(inputView.recordButton.bounds, to: inputView)
        XCTAssertEqual(recordAnchor, recordFrame)

        inputView.textField.text = "Hello"
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()

        let sendAnchor = try XCTUnwrap(inputView.trailingActionFrame(in: inputView))
        let sendFrame = inputView.sendButton.convert(inputView.sendButton.bounds, to: inputView)
        XCTAssertEqual(sendAnchor, sendFrame)
        XCTAssertEqual(sendAnchor.midX, recordAnchor.midX, accuracy: 0.001)
    }

    func testComposerActionsExposeStableAccessibleIdentity() {
        let inputView = makeInputView()

        XCTAssertEqual(inputView.recordButton.accessibilityIdentifier, "chat.composer.record_button")
        XCTAssertEqual(inputView.recordButton.accessibilityLabel, "Record voice message")
        XCTAssertEqual(inputView.sendButton.accessibilityIdentifier, "chat.composer.send_button")
        XCTAssertEqual(inputView.sendButton.accessibilityLabel, "Send message")
        XCTAssertEqual(inputView.recordButton.bounds.size, CGSize(square: NativeGlassBarStyle.buttonSize))
        XCTAssertEqual(inputView.sendButton.bounds.size, CGSize(square: NativeGlassBarStyle.buttonSize))
    }

    func testRecordingCancelHintKeepsGapBetweenChevronAndTitle() throws {
        let panel = ModernXabberInputView.RecordPanel(frame: CGRect(
            x: 0,
            y: 0,
            width: 390,
            height: ModernXabberInputView.defaultBarHeight
        ))

        panel.update()
        panel.slideToCancelButton.layoutIfNeeded()

        let imageView = try XCTUnwrap(panel.slideToCancelButton.imageView)
        let titleLabel = try XCTUnwrap(panel.slideToCancelButton.titleLabel)
        let imageFrame = imageView.convert(imageView.bounds, to: panel.slideToCancelButton)
        let titleFrame = titleLabel.convert(titleLabel.bounds, to: panel.slideToCancelButton)

        XCTAssertGreaterThanOrEqual(
            titleFrame.minX - imageFrame.maxX,
            8 - 0.001
        )
    }

    func testRecordingCancelHintUsesOneLineAtProductionComposerWidth() throws {
        let inputView = makeInputView()
        inputView.changeState(to: .record)
        inputView.layoutIfNeeded()
        inputView.recordPanel.resetElements()
        inputView.recordPanel.slideToCancelButton.layoutIfNeeded()

        let button = inputView.recordPanel.slideToCancelButton
        let titleLabel = try XCTUnwrap(button.titleLabel)
        let titleFrame = titleLabel.convert(titleLabel.bounds, to: button)

        XCTAssertEqual(titleLabel.numberOfLines, 1)
        XCTAssertLessThanOrEqual(titleFrame.height, titleLabel.font.lineHeight + 0.5)
        XCTAssertLessThanOrEqual(titleFrame.maxX, button.bounds.maxX + 0.001)
    }

    func testRecordingVisualsIgnoreIncidentalInitialFingerDrift() {
        let inputView = makeInputView()
        inputView.changeState(to: .record)
        inputView.recordButton.showPulse()
        inputView.showRecordingLockOverlay(isLocked: false, allowsStop: false, animated: false)

        inputView.updateVoiceRecordingDragUI(CGPoint(x: -5, y: -4))

        XCTAssertEqual(inputView.recordButton.recordingVisualTranslation, .zero)
        XCTAssertEqual(inputView.recordLockButton.transform.tx, 0, accuracy: 0.001)
        XCTAssertEqual(inputView.recordLockButton.transform.ty, 0, accuracy: 0.001)
        XCTAssertEqual(inputView.recordPanel.slideToCancelButton.alpha, 1, accuracy: 0.001)
    }

    func testRecordingVisualDragStartsContinuouslyAfterActivationThreshold() {
        let inputView = makeInputView()
        inputView.changeState(to: .record)
        inputView.recordButton.showPulse()
        inputView.showRecordingLockOverlay(isLocked: false, allowsStop: false, animated: false)

        inputView.updateVoiceRecordingDragUI(CGPoint(x: -20, y: -18))

        XCTAssertEqual(
            inputView.recordButton.recordingVisualTranslation,
            CGPoint(x: -16, y: -12)
        )
        XCTAssertEqual(inputView.recordLockButton.transform.tx, -16, accuracy: 0.001)
        XCTAssertEqual(inputView.recordLockButton.transform.ty, -12, accuracy: 0.001)
    }

    func testRecordingIndicatorUsesSolidCoreAndMeteredHaloWithoutGlass() throws {
        let inputView = makeInputView()
        inputView.changeState(to: .record)
        inputView.recordButton.showPulse()
        inputView.layoutIfNeeded()

        let pulseView = inputView.recordButton.pulseView
        XCTAssertFalse(pulseView.isHidden)
        XCTAssertTrue(pulseView.subviews.compactMap { $0 as? UIVisualEffectView }.isEmpty)
        XCTAssertNil(descendantEffectView(in: pulseView))
        XCTAssertFalse(inputView.recordButton.recordingCoreView.isAccessibilityElement)
        XCTAssertFalse(inputView.recordButton.recordingHaloView.isAccessibilityElement)

        inputView.updateRecordingMeteringLevel(0, animated: false)
        let quietCoreScale = inputView.recordButton.recordingCoreView.transform.a
        let quietHaloScale = inputView.recordButton.recordingHaloView.transform.a
        let quietHaloAlpha = inputView.recordButton.recordingHaloView.alpha

        inputView.updateRecordingMeteringLevel(1, animated: false)

        XCTAssertGreaterThan(inputView.recordButton.recordingCoreView.transform.a, quietCoreScale)
        XCTAssertGreaterThan(inputView.recordButton.recordingHaloView.transform.a, quietHaloScale)
        XCTAssertGreaterThan(inputView.recordButton.recordingHaloView.alpha, quietHaloAlpha)
        XCTAssertLessThanOrEqual(inputView.recordButton.recordingHaloView.frame.width, 128.001)
        XCTAssertTrue(inputView.recordButton.tintColor.isEqual(UIColor.white))
    }

    func testRecordingResetRestoresIdleMicAndHidesSolidIndicator() throws {
        let inputView = makeInputView()
        let idleImage = try XCTUnwrap(buttonGlyphImage(inputView.recordButton))

        inputView.changeState(to: .record)
        inputView.recordButton.showPulse()
        inputView.updateRecordingMeteringLevel(1, animated: false)
        inputView.cancelRecord()
        inputView.layoutIfNeeded()

        XCTAssertTrue(inputView.recordButton.pulseView.isHidden)
        XCTAssertEqual(inputView.recordButton.recordingVisualTranslation, .zero)
        XCTAssertEqual(inputView.recordButton.recordingCoreView.transform, .identity)
        XCTAssertEqual(inputView.recordButton.recordingHaloView.transform, .identity)
        XCTAssertTrue(buttonGlyphImage(inputView.recordButton)?.isEqual(idleImage) == true)
        XCTAssertEqual(inputView.recordButton.accessibilityLabel, "Record voice message")
    }

    func testVoicePreviewUsesExternalSendActionAndRestoresMicOnReset() throws {
        let inputView = makeInputView()
        let sessionID = UUID()
        let idleMic = try XCTUnwrap(buttonGlyphImage(inputView.recordButton))

        inputView.applyVoiceRecordingActions(
            inputView.voiceRecordingInteraction.beginPress(sessionID: sessionID, at: 0)
        )
        inputView.applyVoiceRecordingActions(
            inputView.voiceRecordingInteraction.recorderStarted(sessionID: sessionID)
        )
        inputView.applyVoiceRecordingActions(
            inputView.voiceRecordingInteraction.dragChanged(to: CGPoint(x: 0, y: -109))
        )
        inputView.stopLockedAudioRecording()
        inputView.audioRecordingPreviewReady(sessionID: sessionID)
        inputView.layoutIfNeeded()

        let previewSend = try XCTUnwrap(buttonGlyphImage(inputView.recordButton))
        XCTAssertEqual(inputView.state, .recordAndPlay)
        XCTAssertFalse(inputView.recordButton.isHidden)
        XCTAssertTrue(inputView.sendButton.isHidden)
        XCTAssertEqual(inputView.recordButton.accessibilityLabel, "Send voice message")
        XCTAssertFalse(previewSend.isEqual(idleMic))

        inputView.cancelRecord()
        inputView.layoutIfNeeded()

        XCTAssertEqual(inputView.state, .normal)
        XCTAssertEqual(inputView.recordButton.accessibilityLabel, "Record voice message")
        XCTAssertTrue(buttonGlyphImage(inputView.recordButton)?.isEqual(idleMic) == true)
    }

    private func makeInputView() -> ModernXabberInputView {
        let inputView = ModernXabberInputView(frame: CGRect(
            x: 0,
            y: 0,
            width: 390,
            height: ModernXabberInputView.defaultBarHeight
        ))
        inputView.isSendButtonEnabled = true
        inputView.changeState(to: .normal)
        inputView.textViewDidChange(force: true)
        inputView.layoutIfNeeded()
        return inputView
    }

    private func composerEffectView(containing view: UIView) -> UIVisualEffectView? {
        var candidate = view.superview
        while let current = candidate {
            if let effect = current as? UIVisualEffectView {
                return effect
            }
            candidate = current.superview
        }
        return nil
    }

    private func descendantEffectView(in view: UIView) -> UIVisualEffectView? {
        if let effect = view as? UIVisualEffectView {
            return effect
        }
        for subview in view.subviews {
            if let effect = descendantEffectView(in: subview) {
                return effect
            }
        }
        return nil
    }

    private func buttonGlyphImage(_ button: UIButton) -> UIImage? {
        button.image(for: .normal) ?? button.configuration?.image
    }
}
