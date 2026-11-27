import UIKit
import WebKit
import XCTest
@testable import xabber

final class BotMiniAppSessionTests: XCTestCase {
    @MainActor
    func testMinimizedPanelRoundsContentAndRestoresOriginalAppearance() {
        let content = UIViewController()
        content.loadViewIfNeeded()
        content.view.layer.cornerRadius = 7
        content.view.layer.maskedCorners = [.layerMinXMinYCorner]
        content.view.layer.masksToBounds = false
        let container = MinimizedBotAppRootContainer(content: content)
        container.loadViewIfNeeded()

        container.reserveBottom(90)
        XCTAssertEqual(content.view.layer.cornerRadius, 30)
        XCTAssertEqual(content.view.layer.maskedCorners, [.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
        XCTAssertTrue(content.view.layer.masksToBounds)

        container.reserveBottom(0)
        XCTAssertEqual(content.view.layer.cornerRadius, 7)
        XCTAssertEqual(content.view.layer.maskedCorners, [.layerMinXMinYCorner])
        XCTAssertFalse(content.view.layer.masksToBounds)
    }

    @MainActor
    func testMinimizedPanelSeparatesRoundedContentWithGap() {
        let content = UIViewController()
        let container = MinimizedBotAppRootContainer(content: content)
        let previousWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = container
        window.makeKeyAndVisible()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let bar = BotMiniAppMinimizedBar(title: "Bot")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }
        coordinator.installMinimizedBotAppBar(bar)
        window.layoutIfNeeded()

        let panelTop = bar.convert(bar.bounds, to: window).minY
        let contentBottom = content.view.convert(content.view.bounds, to: window).maxY
        XCTAssertEqual(panelTop - contentBottom, 4, accuracy: 0.5)
        XCTAssertEqual(container.view.backgroundColor, .black)
    }

    @MainActor
    func testMinimizedPanelBackgroundIsOneRoundedSurfaceIncludingBottomSafeArea() throws {
        let previousWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let content = UIViewController()
        let container = MinimizedBotAppRootContainer(content: content)
        container.additionalSafeAreaInsets.bottom = 34
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = container
        window.makeKeyAndVisible()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let bar = BotMiniAppMinimizedBar(title: "Bot")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }

        coordinator.installMinimizedBotAppBar(bar)
        window.layoutIfNeeded()
        let host = try XCTUnwrap(bar.superview)
        let surface = try XCTUnwrap(host.subviews.first {
            $0 !== bar && $0.backgroundColor == .secondarySystemBackground
        })

        XCTAssertEqual(bar.backgroundColor, .clear)
        XCTAssertEqual(surface.frame.minY, bar.frame.minY, accuracy: 0.5)
        XCTAssertEqual(surface.frame.maxY, host.bounds.maxY, accuracy: 0.5)
        XCTAssertEqual(surface.layer.cornerRadius, 30, accuracy: 0.5)
        XCTAssertEqual(surface.layer.maskedCorners, [.layerMinXMinYCorner, .layerMaxXMinYCorner])
        XCTAssertFalse(surface.isHidden)
        XCTAssertFalse(surface.isUserInteractionEnabled)
    }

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
            bar.frame = CGRect(x: 0, y: 0, width: width, height: 44)
            bar.setNeedsLayout()
            bar.layoutIfNeeded()

            XCTAssertGreaterThanOrEqual(bar.closeButton.frame.width, 44)
            XCTAssertGreaterThanOrEqual(bar.closeButton.frame.height, 44)
            XCTAssertGreaterThanOrEqual(bar.resumeButton.frame.height, 44)
            XCTAssertFalse(bar.closeButton.frame.intersects(bar.resumeButton.frame))
            XCTAssertEqual(bar.resumeButton.frame.midX, bar.bounds.midX, accuracy: 0.5)
        }
    }

    @MainActor
    func testMinimizedSessionSurvivesChatScopeChangeAndTerminalTeardown() throws {
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let list = UIViewController()
        let rootNavigation = UINavigationController(rootViewController: list)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = rootNavigation
        window.makeKeyAndVisible()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        defer {
            coordinator.minimizedBotApp?.finish()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }

        let app = try identity()
        let session = BotMiniAppSession(identity: app)
        let controller = try XCTUnwrap(BotMiniAppViewController(
            session: session,
            request: URLRequest(url: XCTUnwrap(URL(string: "https://example.org"))),
            title: "Bot", closeTitle: "Close"))
        var originalWebView: WKWebView?
        controller.onWebViewCreated = { originalWebView = $0 }
        controller.loadViewIfNeeded()
        let webView = try XCTUnwrap(originalWebView)
        let appNavigation = UINavigationController(rootViewController: controller)
        let handle = BotMiniAppMinimizedHandle.makeForTesting(
            coordinator: coordinator, navigation: appNavigation, controller: controller,
            isCurrent: { true })
        coordinator.minimizedBotApp = handle

        weak var releasedChat: ChatViewController?
        autoreleasepool {
            let chat = ChatViewController()
            releasedChat = chat
            chat.owner = app.owner
            chat.jid = app.bot
            chat.ownerSender = Sender(id: app.owner, displayName: "Owner")
            chat.opponentSender = Sender(id: app.bot, displayName: "Bot")
            chat.showSkeletonObserver.accept(false)
            rootNavigation.pushViewController(chat, animated: false)
            chat.owner = "another-owner@example.org"
            chat.jid = "another-bot@example.org"
            chat.conversationType = .omemo
            chat.performTerminalChatResourceTeardownForTesting()
            rootNavigation.popViewController(animated: false)
        }

        XCTAssertNil(releasedChat)
        XCTAssertTrue(coordinator.minimizedBotApp === handle)
        XCTAssertTrue(handle.sessionControllerForTesting === controller)
        XCTAssertTrue(controller.view.subviews.contains { $0 === webView })
        XCTAssertNotEqual(session.state, .closed)

        let notifications = UIViewController()
        rootNavigation.pushViewController(notifications, animated: false)
        XCTAssertTrue(rootNavigation.topViewController === notifications)
        XCTAssertTrue(handle.sessionControllerForTesting === controller)
        XCTAssertTrue(controller.view.subviews.contains { $0 === webView })

        handle.finish()
        XCTAssertNil(coordinator.minimizedBotApp)
        XCTAssertEqual(session.state, .closed)
    }

    @MainActor
    func testFinishingSceneHandleTwiceIsSafe() throws {
        let previousCoordinator = AppRootCoordinator.active
        defer { AppRootCoordinator.active = previousCoordinator }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let session = BotMiniAppSession(identity: try identity())
        let controller = try XCTUnwrap(BotMiniAppViewController(
            session: session,
            request: URLRequest(url: XCTUnwrap(URL(string: "https://example.org"))),
            title: "Bot", closeTitle: "Close"))
        let navigation = UINavigationController(rootViewController: controller)
        let handle = BotMiniAppMinimizedHandle.makeForTesting(
            coordinator: coordinator, navigation: navigation, controller: controller,
            isCurrent: { true })
        coordinator.minimizedBotApp = handle

        handle.finish()
        handle.finish()

        XCTAssertNil(coordinator.minimizedBotApp)
        XCTAssertNil(handle.sessionControllerForTesting)
        XCTAssertEqual(session.state, .closed)
    }

    @MainActor
    func testWebProcessTerminationClosesMinimizedSession() throws {
        let previousCoordinator = AppRootCoordinator.active
        defer { AppRootCoordinator.active = previousCoordinator }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let session = BotMiniAppSession(identity: try identity())
        let controller = try XCTUnwrap(BotMiniAppViewController(
            session: session,
            request: URLRequest(url: XCTUnwrap(URL(string: "https://example.org"))),
            title: "Bot", closeTitle: "Close"))
        var createdWebView: WKWebView?
        controller.onWebViewCreated = { createdWebView = $0 }
        controller.loadViewIfNeeded()
        let webView = try XCTUnwrap(createdWebView)
        let navigation = UINavigationController(rootViewController: controller)
        let handle = BotMiniAppMinimizedHandle.makeForTesting(
            coordinator: coordinator, navigation: navigation, controller: controller,
            isCurrent: { true })
        coordinator.minimizedBotApp = handle

        controller.webViewWebContentProcessDidTerminate(webView)

        XCTAssertNil(coordinator.minimizedBotApp)
        XCTAssertEqual(session.state, .closed)
        XCTAssertNil(handle.sessionControllerForTesting)
    }

    @MainActor
    func testSceneDisconnectClosesMinimizedSession() throws {
        let previousCoordinator = AppRootCoordinator.active
        defer { AppRootCoordinator.active = previousCoordinator }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let session = BotMiniAppSession(identity: try identity())
        let controller = try XCTUnwrap(BotMiniAppViewController(
            session: session,
            request: URLRequest(url: XCTUnwrap(URL(string: "https://example.org"))),
            title: "Bot", closeTitle: "Close"))
        let navigation = UINavigationController(rootViewController: controller)
        let handle = BotMiniAppMinimizedHandle.makeForTesting(
            coordinator: coordinator, navigation: navigation, controller: controller,
            isCurrent: { true })
        coordinator.minimizedBotApp = handle

        coordinator.sceneDidDisconnect()

        XCTAssertNil(coordinator.minimizedBotApp)
        XCTAssertEqual(session.state, .closed)
    }

    @MainActor
    func testSceneBarSurvivesNavigationAndRestoresRootInsetOnClose() throws {
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let list = UIViewController()
        let navigation = UINavigationController(rootViewController: list)
        navigation.additionalSafeAreaInsets.bottom = 7
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let bar = BotMiniAppMinimizedBar(title: "Example")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }

        coordinator.installMinimizedBotAppBar(bar)
        window.layoutIfNeeded()
        XCTAssertTrue(bar.window === window)
        XCTAssertEqual(navigation.additionalSafeAreaInsets.bottom, 55, accuracy: 0.5)
        XCTAssertEqual(bar.bounds.height, 44, accuracy: 0.5)

        let notifications = UIViewController()
        navigation.pushViewController(notifications, animated: false)
        coordinator.refreshMinimizedBotAppBar()
        window.layoutIfNeeded()
        XCTAssertTrue(navigation.topViewController === notifications)
        XCTAssertTrue(bar.window === window)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(navigation.additionalSafeAreaInsets.bottom, 55, accuracy: 0.5)

        window.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
        window.layoutIfNeeded()
        XCTAssertEqual(bar.bounds.width, window.bounds.width, accuracy: 0.5)
        XCTAssertEqual(bar.bounds.height, 44, accuracy: 0.5)

        coordinator.removeMinimizedBotAppBar(bar)
        XCTAssertNil(bar.window)
        XCTAssertEqual(navigation.additionalSafeAreaInsets.bottom, 7, accuracy: 0.5)
    }

    @MainActor
    func testDockedKeyboardMovesPanelAboveKeyboardAndKeepsComposerAbovePanel() throws {
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sceneDelegate = try XCTUnwrap(scene.delegate as? SceneDelegate)
        let previousSceneCoordinator = sceneDelegate.rootCoordinator
        let chat = ChatViewController()
        chat.owner = "minimized-owner@example.com"
        chat.jid = "minimized-bot@example.com"
        chat.ownerSender = Sender(id: chat.owner, displayName: "Owner")
        chat.opponentSender = Sender(id: chat.jid, displayName: "Bot")
        chat.showSkeletonObserver.accept(false)
        let navigation = UINavigationController(rootViewController: chat)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        chat.loadViewIfNeeded()
        window.layoutIfNeeded()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        sceneDelegate.rootCoordinator = coordinator
        let bar = BotMiniAppMinimizedBar(title: "Example")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            chat.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
            sceneDelegate.rootCoordinator = previousSceneCoordinator
        }
        coordinator.installMinimizedBotAppBar(bar)
        window.layoutIfNeeded()

        let keyboardInWindow = CGRect(x: 0, y: 544, width: 390, height: 300)
        let keyboardOnScreen = window.convert(keyboardInWindow, to: nil)
        NotificationCenter.default.post(
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboardOnScreen)]
        )
        chat.currentChatKeyboardVisibleHeight = 300
        chat.updateChatInputKeyboardLayoutMode()
        window.layoutIfNeeded()

        let panelFrame = bar.convert(bar.bounds, to: window)
        XCTAssertEqual(panelFrame.maxY, keyboardInWindow.minY, accuracy: 1)
        XCTAssertEqual(chat.xabberInputViewKeyboardTopConstraint?.constant ?? 0, -48, accuracy: 0.5)
        let host = try XCTUnwrap(bar.superview)
        let surface = try XCTUnwrap(host.subviews.first {
            $0 !== bar && $0.backgroundColor == .secondarySystemBackground
        })
        XCTAssertFalse(surface.isHidden)
        XCTAssertEqual(surface.frame.minY, bar.frame.minY, accuracy: 0.5)
        XCTAssertEqual(surface.frame.maxY, bar.frame.maxY, accuracy: 0.5)
    }

    @MainActor
    func testBackgroundChangesExtentWhenKeyboardEqualsBottomSafeArea() throws {
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.additionalSafeAreaInsets.bottom = 34
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let bar = BotMiniAppMinimizedBar(title: "Bot")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }
        window.layoutIfNeeded()
        coordinator.installMinimizedBotAppBar(bar)
        window.layoutIfNeeded()
        let host = try XCTUnwrap(bar.superview)
        let surface = try XCTUnwrap(host.subviews.first {
            $0 !== bar && $0.backgroundColor == .secondarySystemBackground
        })
        let safeBottom = host.bounds.maxY - bar.frame.maxY
        XCTAssertGreaterThan(safeBottom, 0)
        XCTAssertEqual(surface.frame.maxY, host.bounds.maxY, accuracy: 0.5)

        let keyboardInHost = CGRect(x: host.bounds.minX, y: host.bounds.maxY - safeBottom,
            width: host.bounds.width, height: safeBottom)
        let keyboardInWindow = host.convert(keyboardInHost, to: window)
        let keyboardOnScreen = window.convert(keyboardInWindow, to: nil)
        NotificationCenter.default.post(
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboardOnScreen)]
        )
        window.layoutIfNeeded()

        XCTAssertEqual(host.bounds.maxY - bar.frame.maxY, safeBottom, accuracy: 0.5)
        XCTAssertEqual(surface.frame.minY, bar.frame.minY, accuracy: 0.5)
        XCTAssertEqual(surface.frame.maxY, bar.frame.maxY, accuracy: 0.5)
        XCTAssertFalse(surface.isHidden)
    }

    @MainActor
    func testSceneBarStaysVisibleAfterTabSwitch() {
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let recent = UINavigationController(rootViewController: UIViewController())
        let notifications = UINavigationController(rootViewController: UIViewController())
        recent.tabBarItem = UITabBarItem(title: "Recent", image: nil, tag: 0)
        notifications.tabBarItem = UITabBarItem(title: "Notifications", image: nil, tag: 1)
        let tabs = XabberTabBarViewController()
        tabs.viewControllers = [recent, notifications, UIViewController(), UIViewController(), UIViewController()]
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = MinimizedBotAppRootContainer(content: tabs)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let bar = BotMiniAppMinimizedBar(title: "Example")
        let originalTabBarTransform = tabs.tabBar.transform
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }

        coordinator.installMinimizedBotAppBar(bar)
        tabs.selectedIndex = 1
        coordinator.refreshMinimizedBotAppBar()
        window.layoutIfNeeded()

        XCTAssertTrue(tabs.selectedViewController === notifications)
        XCTAssertTrue(bar.window === window)
        XCTAssertFalse(bar.isHidden)
        let panelFrame = bar.convert(bar.bounds, to: window)
        let tabFrame = tabs.tabBar.convert(tabs.tabBar.bounds, to: window)
        XCTAssertLessThanOrEqual(tabFrame.maxY, panelFrame.minY + 1,
                                 "tab transform \(tabs.tabBar.transform), tab frame \(tabs.tabBar.frame), panel \(panelFrame), bar parent \(String(describing: bar.superview)), tab parent \(String(describing: tabs.tabBar.superview))")
        let point = tabs.tabBar.convert(
            CGPoint(x: tabs.tabBar.bounds.width / 4, y: tabs.tabBar.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        XCTAssertTrue(hit === tabs.tabBar || hit?.isDescendant(of: tabs.tabBar) == true)
        coordinator.removeMinimizedBotAppBar(bar)
        XCTAssertEqual(tabs.tabBar.transform, originalTabBarTransform)
    }

    @MainActor
    func testContainedModalKeepsBarDuringDismissalAndReturnsItToRoot() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires iPhone") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let sceneDelegate = try XCTUnwrap(scene.delegate as? SceneDelegate)
        let previousCoordinator = sceneDelegate.rootCoordinator
        let previousActive = AppRootCoordinator.active
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let root = UIViewController()
        let container = MinimizedBotAppRootContainer(content: root)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = container
        window.makeKeyAndVisible()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        sceneDelegate.rootCoordinator = coordinator
        let bar = BotMiniAppMinimizedBar(title: "Example")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            sceneDelegate.rootCoordinator = previousCoordinator
            AppRootCoordinator.active = previousActive
            previousKeyWindow?.makeKey()
        }
        window.layoutIfNeeded()
        coordinator.installMinimizedBotAppBar(bar)
        let modalContent = UIViewController()
        let modal = UINavigationController(rootViewController: modalContent)
        let presented = expectation(description: "modal presented")
        XCTAssertTrue(presentContainedNavigationModal(
            modal, rootViewController: modalContent, presentedContentViewController: modalContent,
            from: root, replaceCurrentPresented: false, completion: { presented.fulfill() }
        ))
        wait(for: [presented], timeout: 10)
        window.layoutIfNeeded()
        XCTAssertTrue(bar.superview === modal.view)
        let presentation = try XCTUnwrap(modal.presentationController)
        presentation.delegate?.presentationControllerWillDismiss?(presentation)
        XCTAssertTrue(bar.superview === modal.view)
        let dismissed = expectation(description: "bar returned")
        modal.dismiss(animated: false) {
            presentation.delegate?.presentationControllerDidDismiss?(presentation)
            DispatchQueue.main.async { dismissed.fulfill() }
        }
        wait(for: [dismissed], timeout: 10)
        XCTAssertTrue(bar.superview === container.view)
    }

    @MainActor
    func testMinimizedBarTracksIPadDetailReplacement() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let previousCoordinator = AppRootCoordinator.active
        let primary = UIViewController()
        let list = UINavigationController(rootViewController: UIViewController())
        let detail = UINavigationController(rootViewController: UIViewController())
        let split = UISplitViewController(style: .tripleColumn)
        split.preferredSplitBehavior = .tile
        split.preferredDisplayMode = .twoBesideSecondary
        split.setViewController(primary, for: .primary)
        split.setViewController(list, for: .supplementary)
        split.setViewController(detail, for: .secondary)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = split
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let coordinator = AppRootCoordinator(window: window, appDelegate: nil)
        let bar = BotMiniAppMinimizedBar(title: "Example")
        defer {
            coordinator.removeMinimizedBotAppBar(bar)
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
            AppRootCoordinator.active = previousCoordinator
        }
        XCTAssertFalse(split.isCollapsed)
        let listInset = list.additionalSafeAreaInsets.bottom
        coordinator.installMinimizedBotAppBar(bar)
        window.layoutIfNeeded()
        XCTAssertTrue(bar.superview === detail.view)
        XCTAssertEqual(list.additionalSafeAreaInsets.bottom, listInset, accuracy: 0.5)
        let detailFrame = detail.view.convert(detail.view.bounds, to: window)
        let barFrame = bar.convert(bar.bounds, to: window)
        XCTAssertEqual(barFrame.minX, detailFrame.minX, accuracy: 1)
        XCTAssertEqual(barFrame.maxX, detailFrame.maxX, accuracy: 1)
        let separator = try XCTUnwrap(detail.view.subviews.first { $0 is MinimizedBotAppSeparator })
        XCTAssertFalse(separator.isUserInteractionEnabled)
        let separatorFrame = separator.convert(separator.bounds, to: window)
        XCTAssertEqual(separatorFrame.minX, detailFrame.minX, accuracy: 1)
        XCTAssertEqual(separatorFrame.maxX, detailFrame.maxX, accuracy: 1)
        XCTAssertEqual(separatorFrame.maxY, barFrame.minY, accuracy: 1)

        let replacement = UINavigationController(rootViewController: UIViewController())
        split.setViewController(replacement, for: .secondary)
        window.layoutIfNeeded()
        coordinator.refreshMinimizedBotAppBar()
        window.layoutIfNeeded()
        XCTAssertTrue(bar.superview === replacement.view)
        XCTAssertTrue(separator.superview === replacement.view)
        XCTAssertFalse(detail.view.subviews.contains { $0 is MinimizedBotAppSeparator })
        XCTAssertEqual(detail.additionalSafeAreaInsets.bottom, 0, accuracy: 0.5)
        XCTAssertEqual(list.additionalSafeAreaInsets.bottom, listInset, accuracy: 0.5)
    }

    @MainActor
    func testKeyboardFrameConvertsFromScreenIntoOffsetWindow() throws {
        let previousKeyWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let root = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 50, y: 100, width: 390, height: 700)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        window.layoutIfNeeded()
        let keyboardInWindow = CGRect(x: 0, y: 400, width: 390, height: 300)
        let keyboardOnScreen = window.convert(keyboardInWindow, to: window.screen.coordinateSpace)

        let actual = MinimizedBotAppBarHost.keyboardFrame(keyboardOnScreen, in: root.view)
        let expected = root.view.convert(keyboardInWindow, from: window)

        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.5)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.5)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.5)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.5)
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
            owner: app.owner, bot: "another-bot@example.org", scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResumeComposer(identity: app, appID: "dashboard",
            owner: app.owner, bot: app.bot, scene: app.sceneID, foreground: true, accountCurrent: false))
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
