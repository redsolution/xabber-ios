import UIKit
import WebKit
import XCTest
@testable import xabber

final class BotMiniAppSessionTests: XCTestCase {
    func testMinimizedBarShowsNameAndDispatchesSeparateActions() {
        let bar = BotMiniAppMinimizedBar(title: "Helpful Bot")
        var resumeCount = 0
        var closeCount = 0
        bar.onResume = { resumeCount += 1 }
        bar.onClose = { closeCount += 1 }

        XCTAssertEqual(bar.resumeButton.title(for: .normal), "Helpful Bot")
        XCTAssertEqual(bar.resumeButton.accessibilityIdentifier, "bot-mini-app-continue")
        XCTAssertEqual(bar.closeButton.accessibilityIdentifier, "bot-mini-app-minimized-close")
        bar.resumeButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(resumeCount, 1)
        XCTAssertEqual(closeCount, 0)
        bar.closeButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(resumeCount, 1)
        XCTAssertEqual(closeCount, 1)
    }

    func testMinimizedBarKeepsCloseTargetAndTitleSeparateAtPhoneAndTabletWidths() {
        for width: CGFloat in [320, 768] {
            let bar = BotMiniAppMinimizedBar(title: String(repeating: "Long bot name ", count: 10))
            bar.frame = CGRect(x: 0, y: 0, width: width, height: 56)
            bar.setNeedsLayout()
            bar.layoutIfNeeded()

            XCTAssertGreaterThanOrEqual(bar.closeButton.frame.width, 44)
            XCTAssertGreaterThanOrEqual(bar.closeButton.frame.height, 44)
            XCTAssertFalse(bar.closeButton.frame.intersects(bar.resumeButton.frame))
            XCTAssertEqual(bar.resumeButton.frame.midX, bar.bounds.midX, accuracy: 0.5)
        }
    }

    @MainActor
    func testMinimizedBarReservesAndReleasesSpaceInComposerAndHistory() {
        let chat = ChatViewController()
        chat.owner = "minimized-owner@example.com"
        chat.jid = "minimized-bot@example.com"
        chat.conversationType = .regular
        chat.ownerSender = Sender(id: chat.owner, displayName: "Owner")
        chat.opponentSender = Sender(id: chat.jid, displayName: "Bot")
        chat.showSkeletonObserver.accept(false)
        chat.loadViewIfNeeded()
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = chat
        window.makeKeyAndVisible()
        chat.view.layoutIfNeeded()
        defer {
            chat.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        let initial = chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight

        chat.setMinimizedBotAppReservedHeight(56)
        XCTAssertEqual(chat.xabberInputViewKeyboardTopConstraint?.constant, -56)
        XCTAssertEqual(chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight, initial + 56, accuracy: 0.5)
        chat.reconcileChatCollectionInsetsWithVisibleComposer()
        XCTAssertEqual(chat.currentChatKeyboardVisibleHeight, 0, accuracy: 0.5)

        chat.setMinimizedBotAppReservedHeight(0)
        XCTAssertEqual(chat.xabberInputViewKeyboardTopConstraint?.constant, 0)
        XCTAssertEqual(chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight, initial, accuracy: 0.5)
    }

    @MainActor
    func testMinimizedPanelHidesForStickerAndSearchAndRetainsWebView() async throws {
        let chat = ChatViewController()
        chat.owner = "minimized-owner@example.com"
        chat.jid = "minimized-bot@example.com"
        chat.conversationType = .regular
        chat.ownerSender = Sender(id: chat.owner, displayName: "Owner")
        chat.opponentSender = Sender(id: chat.jid, displayName: "Bot")
        chat.showSkeletonObserver.accept(false)
        chat.loadViewIfNeeded()
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = chat
        window.makeKeyAndVisible()
        defer {
            chat.minimizedBotApp?.finish()
            chat.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }

        let app = try identity(owner: chat.owner, bot: chat.jid)
        let controller = try XCTUnwrap(BotMiniAppViewController(session: BotMiniAppSession(identity: app),
            request: URLRequest(url: XCTUnwrap(URL(string: "https://example.org"))), title: "Bot",
            closeTitle: "Close"))
        var webView: WKWebView?
        controller.onWebViewCreated = { webView = $0 }
        controller.loadViewIfNeeded()
        let originalWebView = try XCTUnwrap(webView)
        let navigation = UINavigationController(rootViewController: controller)
        let handle = BotMiniAppMinimizedHandle.makeForTesting(chat: chat, navigation: navigation,
                                                              controller: controller, isCurrent: { true })
        chat.minimizedBotApp = handle
        let bar = try XCTUnwrap(chat.view.subviews.compactMap { $0 as? BotMiniAppMinimizedBar }.first)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(chat.minimizedBotAppReservedHeight, 56)
        let initialObstruction = chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight

        let picker = ChatStickerPickerViewController(owner: chat.owner, canSchedule: { false },
                                                     onSend: { _ in }, onSchedule: { _ in })
        chat.installInlineStickerPanel(picker)
        chat.setInlineStickerPanelVisible(true, animated: false)
        XCTAssertTrue(bar.isHidden)
        XCTAssertEqual(chat.minimizedBotAppReservedHeight, 0)
        XCTAssertEqual(chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight,
                       chat.inlineStickerPanelContentHeight + chat.view.safeAreaInsets.bottom, accuracy: 0.5)
        chat.setInlineStickerPanelVisible(false, animated: false)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(chat.minimizedBotAppReservedHeight, 56)
        XCTAssertEqual(chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight,
                       initialObstruction, accuracy: 0.5)
        chat.setInlineStickerPanelVisible(true, animated: false)
        XCTAssertTrue(bar.isHidden)
        chat.removeInlineStickerPanel()
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(chat.minimizedBotAppReservedHeight, 56)

        chat.inSearchMode.accept(true)
        handle.updatePresentationVisibility()
        XCTAssertTrue(bar.isHidden)
        XCTAssertEqual(chat.minimizedBotAppReservedHeight, 0)
        chat.inSearchMode.accept(false)
        handle.updatePresentationVisibility()
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(chat.minimizedBotAppReservedHeight, 56)
        XCTAssertTrue(controller.view.subviews.contains { $0 === originalWebView })
    }

    @MainActor
    func testChangingChatScopeOrTerminalTeardownClosesMinimizedSession() throws {
        for change in 0..<4 {
            let chat = ChatViewController()
            chat.owner = "minimized-owner@example.com"
            chat.jid = "minimized-bot@example.com"
            chat.conversationType = .regular
            chat.ownerSender = Sender(id: chat.owner, displayName: "Owner")
            chat.opponentSender = Sender(id: chat.jid, displayName: "Bot")
            chat.showSkeletonObserver.accept(false)
            chat.loadViewIfNeeded()
            chat.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            chat.view.layoutIfNeeded()
            let identity = try identity(owner: chat.owner, bot: chat.jid)
            let session = BotMiniAppSession(identity: identity)
            let controller = try XCTUnwrap(BotMiniAppViewController(session: session,
                request: URLRequest(url: XCTUnwrap(URL(string: "https://example.org"))), title: "Bot", closeTitle: "Close"))
            let navigation = UINavigationController(rootViewController: controller)
            chat.minimizedBotApp = BotMiniAppMinimizedHandle.makeForTesting(
                chat: chat, navigation: navigation, controller: controller, isCurrent: { true })
            let unchangedOwner = chat.owner
            chat.owner = unchangedOwner
            XCTAssertNotNil(chat.minimizedBotApp)
            XCTAssertEqual(chat.minimizedBotAppReservedHeight, 56)
            switch change {
            case 0: chat.owner = "another-owner@example.com"
            case 1: chat.jid = "another-bot@example.com"
            case 2: chat.conversationType = .omemo
            default: chat.performTerminalChatResourceTeardownForTesting()
            }
            XCTAssertNil(chat.minimizedBotApp)
            XCTAssertEqual(session.state, .closed)
            XCTAssertEqual(chat.minimizedBotAppReservedHeight, 0)
            XCTAssertFalse(chat.view.subviews.contains { $0 is BotMiniAppMinimizedBar })
            chat.performTerminalChatResourceTeardownForTesting()
        }
    }

    @MainActor
    func testMinimizedPanelBottomFillOnlyCoversSafeArea() {
        let host = UIViewController()
        host.additionalSafeAreaInsets.bottom = 34
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousKeyWindow?.makeKey() }
        let fill = BotMiniAppMinimizedBar.installBottomFill(in: host.view)
        host.view.layoutIfNeeded()
        XCTAssertEqual(fill.frame.minY, host.view.safeAreaLayoutGuide.layoutFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(fill.frame.maxY, host.view.bounds.maxY, accuracy: 0.5)
        XCTAssertFalse(fill.isUserInteractionEnabled)
    }

    func testMinimizedSessionRequiresSameAccountChatAndForegroundScene() throws {
        let app = try identity()
        XCTAssertTrue(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                         scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: "other", bot: app.bot,
                                                          scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: "other",
                                                          scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                          scene: "other", foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                          scene: app.sceneID, foreground: false, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                          scene: app.sceneID, foreground: true, accountCurrent: false))
    }

    func testComposerResumeRequiresTheSameNonemptyPublishedAppID() throws {
        let app = try identity(app: "dashboard")
        XCTAssertTrue(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "dashboard",
            owner: app.owner, bot: app.bot, scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "other",
            owner: app.owner, bot: app.bot, scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "",
            owner: app.owner, bot: app.bot, scene: app.sceneID, foreground: true, accountCurrent: true))
        let ambiguous = try identity(app: nil)
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: ambiguous, appID: "dashboard",
            owner: ambiguous.owner, bot: ambiguous.bot, scene: ambiguous.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "dashboard",
            owner: "other", bot: app.bot, scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "dashboard",
            owner: app.owner, bot: app.bot, scene: "other", foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "dashboard",
            owner: app.owner, bot: app.bot, scene: app.sceneID, foreground: false, accountCurrent: true))
    }
    private func identity(owner: String = "alice@example.org", bot: String = "bot@example.org", app: String? = "game", origin: String = "https://example.org", scene: String = "scene-1") throws -> BotMiniAppSession.Identity {
        try XCTUnwrap(BotMiniAppSession.Identity(owner: owner, bot: bot, appID: app, url: XCTUnwrap(URL(string: origin)), sceneID: scene))
    }

    func testIdentitySeparatesOwnersAppsOriginsAndScenes() throws {
        let base = try identity()
        XCTAssertNotEqual(base, try identity(owner: "bob@example.org"))
        XCTAssertNotEqual(base, try identity(bot: "other@example.org"))
        XCTAssertNotEqual(base, try identity(app: "other"))
        XCTAssertNotEqual(base, try identity(origin: "https://other.example.org"))
        XCTAssertNotEqual(base, try identity(scene: "scene-2"))
        XCTAssertEqual(base.origin, try identity(origin: "https://EXAMPLE.org:443/path?secret=1").origin)
        XCTAssertNil(try identity(app: nil).persistentKey)
    }

    func testRejectsInsecureOrIncompleteIdentity() throws {
        XCTAssertNil(BotMiniAppSession.Identity(owner: "", bot: "bot@example.org", appID: "game", url: try XCTUnwrap(URL(string: "https://example.org")), sceneID: "scene"))
        XCTAssertNil(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: "game", url: try XCTUnwrap(URL(string: "http://example.org")), sceneID: "scene"))
        XCTAssertNil(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: "game", url: try XCTUnwrap(URL(string: "https://user@example.org")), sceneID: "scene"))
    }

    func testDocumentReplacementInvalidatesOldCallbacksAndBridge() throws {
        let session = BotMiniAppSession(identity: try identity())
        let first = try XCTUnwrap(session.beginDocument())
        XCTAssertTrue(session.didFinishDocument(first))
        XCTAssertTrue(session.markBridgeReady(first))
        let second = try XCTUnwrap(session.beginDocument())
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(session.didFinishDocument(first))
        XCTAssertFalse(session.markBridgeReady(first))
        XCTAssertFalse(session.bridgeReady)
        XCTAssertTrue(session.didFinishDocument(second))
    }

    func testSuspendAndCloseRevokeCallsAndCloseIsIdempotent() throws {
        let session = BotMiniAppSession(identity: try identity())
        let document = try XCTUnwrap(session.beginDocument())
        XCTAssertTrue(session.didFinishDocument(document))
        XCTAssertTrue(session.markBridgeReady(document))
        session.suspend()
        XCTAssertFalse(session.allowsBridgeCall(document))
        XCTAssertFalse(session.markBridgeReady(document))
        session.close()
        session.close()
        XCTAssertEqual(session.state, .closed)
        XCTAssertNil(session.beginDocument())
        XCTAssertFalse(session.didFinishDocument(document))
    }
}
