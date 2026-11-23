import UIKit
import XCTest
@testable import xabber

@MainActor
final class BotReplyPreviewTests: XCTestCase {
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
