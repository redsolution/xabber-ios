import XCTest

final class ChatStickerInteractiveDismissUITests: XCTestCase {
    func testChatDragMatchesKeyboardAndCanReopenStickerPanel() {
        let app = XCUIApplication()
        app.launchArguments = ["--xabber-chat-performance-fixture", "small"]
        app.launchEnvironment["XABBER_CHAT_PERFORMANCE_UI_TEST"] = "1"
        app.launch()
        defer { app.terminate() }

        let timeline = app.collectionViews["chat.performance.timeline"]
        let composer = app.textViews["chat.composer.text_field"]
        let stickerButton = app.buttons["chat.stickers.composer_button"]
        let collapse = app.buttons["chat.stickers.collapse"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 20))
        XCTAssertTrue(stickerButton.waitForExistence(timeout: 10))
        composer.tap()
        composer.typeText("Draft")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let keyboardStart = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: timeline.frame.midX, dy: composer.frame.minY - 50)
        )
        keyboardStart.press(forDuration: 0.1, thenDragTo: keyboardStart.withOffset(CGVector(dx: 0, dy: 25)),
                            withVelocity: .slow, thenHoldForDuration: 0.2)
        let keyboardRemainsVisible = keyboard.exists && keyboard.isHittable
        stickerButton.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))

        let panel = app.otherElements["chat.stickers.panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: timeline.frame.midX, dy: panel.frame.minY - 50)
        )
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 25)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(collapse.exists, keyboardRemainsVisible, "The same drag should settle like the system keyboard")

        if !collapse.exists {
            stickerButton.tap()
            XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        }

        let partialStart = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: timeline.frame.midX, dy: panel.frame.minY - 20)
        )
        partialStart.press(forDuration: 0.1, thenDragTo: partialStart.withOffset(CGVector(dx: 0, dy: 120)),
                           withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(collapse.waitForExistence(timeout: 5), "A partially moved panel must return when released")

        let finalStart = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: timeline.frame.midX, dy: panel.frame.minY - 20)
        )
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
        finalStart.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: collapse)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertTrue((composer.value as? String ?? "").contains("Draft"))
        stickerButton.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
    }
}
