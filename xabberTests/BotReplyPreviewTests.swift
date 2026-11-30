import UIKit
import XCTest
@testable import xabber

@MainActor
final class BotReplyPreviewTests: XCTestCase {
    func testReplyPanelTogglesWithoutRenderingAnInternalHeader() {
        let panel = BotReplyKeyboardPanel()
        panel.configure(rows: [[.init(id: "a", label: "A")]], placeholder: nil, onSelect: { _ in })
        panel.frame = CGRect(x: 0, y: 0, width: 280, height: 180)
        panel.layoutIfNeeded()

        XCTAssertTrue(panel.isExpanded)
        XCTAssertEqual(panel.scrollView.frame.minY, 0, accuracy: 0.5)
        panel.toggleExpanded()
        XCTAssertFalse(panel.isExpanded)
        XCTAssertTrue(panel.scrollView.isHidden)
        XCTAssertEqual(panel.sizeThatFits(CGSize(width: 280, height: 180)).height, 0)
        panel.toggleExpanded()
        XCTAssertTrue(panel.isExpanded)
        XCTAssertFalse(panel.scrollView.isHidden)
    }

    func testReplyPanelPreservesSelectionAndResetRestoresExpansion() {
        let panel = BotReplyKeyboardPanel()
        var selected: [String] = []
        let rows = (0..<12).map { [BotKeyboardGridView.Item(id: "id-\($0)", label: "Row \($0)")] }
        panel.configure(rows: rows, placeholder: "Choose", onSelect: { selected.append($0) })
        panel.frame = CGRect(x: 0, y: 0, width: 280, height: 180)
        panel.layoutIfNeeded()
        XCTAssertEqual(panel.placeholder, "Choose")
        XCTAssertGreaterThan(panel.scrollView.contentSize.height, panel.scrollView.bounds.height)
        panel.grid.buttons[0].sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, ["id-0"])

        panel.toggleExpanded()
        panel.configure(rows: rows, placeholder: nil, onSelect: { _ in })
        XCTAssertFalse(panel.isExpanded)
        panel.resetExpansion()
        XCTAssertTrue(panel.isExpanded)
    }

    func testDefaultOffReplyPanelKeepsDraftAndRestoresPlaceholder() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let composer = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(composer)
        composer.textField.text = "draft"
        let original = composer.textField.placeholder
        composer.configureBotReplyPanel(rows: [[.init(id: "a", label: "A")]], placeholder: "Choose", onSelect: { _ in })
        XCTAssertTrue(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.placeholder, original)
        composer.botReplyPanelEnabled = true
        composer.updateBotOverlayLayout()
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.placeholder, "Choose")
        XCTAssertEqual(composer.textField.text, "draft")
        composer.botReplyPanelEnabled = false
        XCTAssertTrue(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.placeholder, original)
        XCTAssertEqual(composer.textField.text, "draft")
    }

    func testReplyPanelRemainsVisibleWhenCommandButtonIsAvailable() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let composer = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(composer)
        composer.configureBotReplyPanel(rows: [[.init(id: "0", label: "Choice")]], placeholder: nil, onSelect: { _ in })
        composer.botReplyPanelEnabled = true
        composer.botCommandsAllowed = true
        composer.botCommandScope = .init(owner: "owner@example.org", jid: "bot@example.org", revision: 1)
        composer.botCommandSuggestionsProvider = { [.init(node: "help", title: "Help", detail: nil)] }
        _ = composer.textField.becomeFirstResponder()
        composer.refreshBotCommandSuggestions()
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        XCTAssertGreaterThanOrEqual(composer.botReplyPanel.frame.minX, composer.frame.minX)
        XCTAssertLessThanOrEqual(composer.botReplyPanel.frame.maxY, composer.frame.minY)
    }

    func testReplyPanelHidesDuringEditAndForwardWithoutLosingDraft() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let composer = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(composer)
        composer.update(screenHeight: 844, keyboardHeight: 0, animate: false)
        composer.textField.text = "draft"
        composer.configureBotReplyPanel(rows: [[.init(id: "0", label: "Choice")]], placeholder: "Pick", onSelect: { _ in })
        composer.botReplyPanelEnabled = true
        composer.updateBotOverlayLayout()
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        composer.showEditPanel()
        XCTAssertTrue(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.text, "draft")
        composer.hideEditPanel()
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        composer.showForwardPanel()
        XCTAssertTrue(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.text, "draft")
        composer.hideForwardPanel()
        XCTAssertFalse(composer.botReplyPanel.isHidden)
    }

    func testReplyPanelTracksStartVisibilityWithoutLosingDraft() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let composer = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(composer)
        composer.textField.text = "draft"
        composer.configureBotReplyPanel(rows: [[.init(id: "0", label: "Choice")]], placeholder: "Pick", onSelect: { _ in })
        composer.botReplyPanelEnabled = true
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        composer.botStartAction = {}
        composer.botStartVisible = true
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.text, "draft")
        composer.botStartVisible = false
        XCTAssertFalse(composer.botReplyPanel.isHidden)
        XCTAssertEqual(composer.textField.text, "draft")
    }
    func testPreviewIsDisabledAndDoesNotChangeDraftOrPlaceholder() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let composer = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(composer)
        composer.textField.text = "draft"
        let placeholder = composer.textField.placeholder
        composer.setBotReplyPreview(rows: [["One", "Two"]])
        composer.updateBotOverlayLayout()
        XCTAssertFalse(composer.botReplyPreviewPanel.isHidden)
        XCTAssertEqual(composer.botReplyPreviewPanel.grid.buttons.count, 2)
        XCTAssertTrue(composer.botReplyPreviewPanel.grid.buttons.allSatisfy { !$0.isEnabled })
        XCTAssertEqual(composer.textField.text, "draft")
        XCTAssertEqual(composer.textField.placeholder, placeholder)
        XCTAssertLessThanOrEqual(composer.botReplyPreviewPanel.frame.maxY, composer.frame.minY)
        composer.state = .search
        XCTAssertTrue(composer.botReplyPreviewPanel.isHidden)
        composer.state = .normal
        XCTAssertFalse(composer.botReplyPreviewPanel.isHidden)
        composer.setBotReplyPreview(rows: [])
        XCTAssertTrue(composer.botReplyPreviewPanel.isHidden)
        XCTAssertEqual(composer.textField.text, "draft")
        XCTAssertEqual(composer.textField.placeholder, placeholder)
    }

    func testPreviewCapsHeightAndCanScroll() {
        let panel = BotReplyKeyboardPreviewPanel()
        panel.configure(rows: (0..<12).map { ["row \($0)"] })
        panel.frame = CGRect(x: 0, y: 0, width: 280, height: 160)
        panel.layoutIfNeeded()
        XCTAssertGreaterThan(panel.contentSize.height, panel.bounds.height)
        XCTAssertEqual(panel.grid.buttons.count, 12)
        XCTAssertTrue(panel.grid.buttons.allSatisfy { !$0.isEnabled })
    }
}
