import UIKit
import XCTest
@testable import xabber

final class PasscodeWindowLifecycleTests: XCTestCase {
    @MainActor
    func testUnlockKeepsRealPINWindowUntilChatCellAppears() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let main = UIWindow(windowScene: scene)
        let coordinator = PasscodeLockCoordinator()
        main.rootViewController = UIViewController()
        main.makeKeyAndVisible()
        defer {
            coordinator.sceneDidDisconnect(mainWindow: main)
            main.isHidden = true
            prior?.makeKeyAndVisible()
        }
        XCTAssertTrue(coordinator.show(animated: false, mainWindow: main, onUnlock: {}))
        let pin = try XCTUnwrap(coordinator.visibleWindow)
        let chats = LastChatsViewController()
        let previousRoot = AppRootCoordinator.active
        let root = AppRootCoordinator(window: main, appDelegate: nil)
        defer { AppRootCoordinator.active = previousRoot }
        coordinator.revealAfterUnlock {
            XCTAssertFalse(pin.isHidden)
            XCTAssertFalse(coordinator.isProtected)
            let split = UISplitViewController(style: .tripleColumn)
            split.viewControllers = [UIViewController(), UINavigationController(rootViewController: chats),
                                     UINavigationController(rootViewController: UIViewController())]
            split.delegate = root
            MainSplitLayout.apply(to: split)
            main.rootViewController = MinimizedBotAppRootContainer(
                content: BackgroundRootContainerViewController(contentViewController: split))
        }
        XCTAssertFalse(pin.isHidden)
        XCTAssertTrue(main.isKeyWindow)
        XCTAssertNil((pin.rootViewController as? PasscodeOrBiometricViewController)?.onUnlockSucceeded)
        chats.unlockContentDidDisplay(UITableViewCell())
        XCTAssertFalse(pin.isHidden)
        chats.unlockContentDidDisplay(ChatListTableViewCell(style: .default, reuseIdentifier: nil))
        XCTAssertTrue(pin.isHidden)
        XCTAssertNil(pin.rootViewController)
    }

    @MainActor
    func testUnlockDoesNotWaitForChatsOnAnotherScreen() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let main = UIWindow(windowScene: scene)
        let coordinator = PasscodeLockCoordinator()
        main.rootViewController = UIViewController()
        main.makeKeyAndVisible()
        defer {
            main.isHidden = true
            prior?.makeKeyAndVisible()
        }
        XCTAssertTrue(coordinator.show(animated: false, mainWindow: main, onUnlock: {}))
        let pin = try XCTUnwrap(coordinator.visibleWindow)
        coordinator.revealAfterUnlock {}
        XCTAssertTrue(pin.isHidden)
        XCTAssertTrue(main.isKeyWindow)
    }

    @MainActor
    func testBothWipeReasonsShowCheckingCredentialsIncludingRetry() throws {
        for special in [false, true] {
            let blocker = PasscodeWipeBlockingViewController()
            blocker.special = special
            blocker.loadViewIfNeeded()
            let stack = try XCTUnwrap(blocker.view.subviews.compactMap { $0 as? UIStackView }.first)
            let label = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? UILabel }.first)
            XCTAssertEqual(label.text, "checking credentials")
            blocker.showRetry()
            if special { XCTAssertFalse(label.text?.contains("delet") == true) }
            let retry = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? UIButton }.first)
            retry.sendActions(for: .touchUpInside)
            XCTAssertEqual(label.text, "checking credentials")
        }
    }

    @MainActor
    func testScreenLockIntroAndInputLoad() throws {
        let screen = ScreenLockViewController()
        screen.loadViewIfNeeded()
        screen.viewWillAppear(false)
        screen.view.layoutIfNeeded()
        XCTAssertNotNil(screen.tableView.tableHeaderView)
        let input = PasscodeViewController(mode: .createNew)
        input.loadViewIfNeeded()
        input.view.layoutIfNeeded()
        XCTAssertFalse(input.view.subviews.isEmpty)
    }

    func testUnlockCompletionRequiresForegroundPINWindow() {
        XCTAssertTrue(PasscodeUnlockPresentationPolicy.canComplete(
            isLocked: true,
            isPINWindow: true,
            sceneState: .foregroundActive,
            wipePending: false
        ))
        XCTAssertFalse(PasscodeUnlockPresentationPolicy.canComplete(
            isLocked: true,
            isPINWindow: true,
            sceneState: .foregroundInactive,
            wipePending: false
        ))
        XCTAssertFalse(PasscodeUnlockPresentationPolicy.canComplete(
            isLocked: true,
            isPINWindow: true,
            sceneState: .background,
            wipePending: false
        ))
        XCTAssertFalse(PasscodeUnlockPresentationPolicy.canComplete(
            isLocked: true,
            isPINWindow: false,
            sceneState: .foregroundActive,
            wipePending: false
        ))
        XCTAssertFalse(PasscodeUnlockPresentationPolicy.canComplete(
            isLocked: true,
            isPINWindow: true,
            sceneState: .foregroundActive,
            wipePending: true
        ))
    }

    func testAutoLockUsesBackgroundElapsedTimeAndNever() {
        let now = Date(timeIntervalSince1970: 1_000)
        let leftAt = now.addingTimeInterval(-299)

        XCTAssertFalse(PasscodeAutoLockPolicy.shouldLockOnResume(
            period: 300,
            leftAt: leftAt,
            now: now
        ))
        XCTAssertTrue(PasscodeAutoLockPolicy.shouldLockOnResume(
            period: 300,
            leftAt: now.addingTimeInterval(-300),
            now: now
        ))
        XCTAssertFalse(PasscodeAutoLockPolicy.shouldLockOnResume(
            period: 0,
            leftAt: nil,
            now: now
        ))
        XCTAssertTrue(PasscodeAutoLockPolicy.shouldLockOnResume(
            period: 300,
            leftAt: nil,
            now: now
        ))
        XCTAssertTrue(PasscodeAutoLockPolicy.shouldLockOnResume(
            period: 300,
            leftAt: now.addingTimeInterval(1),
            now: now
        ))
    }

    func testAccountStoreRecoveryCannotBypassExpiredAutoLock() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(PasscodeAccountStoreRecoveryPolicy.requiresPIN(
            hasEnrolledPIN: true,
            period: 300,
            wasDueWhenForegrounded: false,
            pendingBackgroundAt: now.addingTimeInterval(-301),
            now: now
        ))
        XCTAssertTrue(PasscodeAccountStoreRecoveryPolicy.requiresPIN(
            hasEnrolledPIN: true,
            period: 300,
            wasDueWhenForegrounded: true,
            pendingBackgroundAt: nil,
            now: now
        ))
        XCTAssertFalse(PasscodeAccountStoreRecoveryPolicy.requiresPIN(
            hasEnrolledPIN: true,
            period: 300,
            wasDueWhenForegrounded: false,
            pendingBackgroundAt: now.addingTimeInterval(-299),
            now: now
        ))
        XCTAssertFalse(PasscodeAccountStoreRecoveryPolicy.requiresPIN(
            hasEnrolledPIN: true,
            period: 300,
            wasDueWhenForegrounded: false,
            pendingBackgroundAt: nil,
            now: now.addingTimeInterval(1_000)
        ))
        XCTAssertFalse(PasscodeAccountStoreRecoveryPolicy.requiresPIN(
            hasEnrolledPIN: true,
            period: 0,
            wasDueWhenForegrounded: true,
            pendingBackgroundAt: now.addingTimeInterval(-301),
            now: now
        ))
    }

    @MainActor
    func testLockDetachesContentAndRestoresItAfterUnlock() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        )
        let priorKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let coordinator = PasscodeLockCoordinator()
        let mainWindow = UIWindow(windowScene: scene)
        let content = UIViewController()
        content.view.accessibilityIdentifier = "private.content"
        mainWindow.rootViewController = content
        mainWindow.makeKeyAndVisible()
        defer {
            coordinator.hide(animated: false)
            mainWindow.isHidden = true
            priorKeyWindow?.makeKeyAndVisible()
        }

        XCTAssertTrue(coordinator.show(
            animated: true,
            mainWindow: mainWindow,
            onUnlock: {}
        ))

        let lockWindow = try XCTUnwrap(coordinator.visibleWindow)
        XCTAssertTrue(lockWindow.windowScene === scene)
        XCTAssertTrue(lockWindow.rootViewController is PasscodeOrBiometricViewController)
        XCTAssertNil(lockWindow.rootViewController?.presentingViewController)
        XCTAssertEqual(lockWindow.alpha, 1)
        XCTAssertTrue(lockWindow.accessibilityViewIsModal)
        XCTAssertTrue(coordinator.isProtected)
        XCTAssertTrue(mainWindow.accessibilityElementsHidden)
        XCTAssertFalse(mainWindow.rootViewController === content)
        XCTAssertEqual(
            mainWindow.rootViewController?.view.accessibilityIdentifier,
            "passcode.neutralRoot"
        )
        XCTAssertNil(content.view.window)

        coordinator.hide(animated: false)

        XCTAssertTrue(mainWindow.rootViewController === content)
        XCTAssertFalse(mainWindow.accessibilityElementsHidden)
        XCTAssertFalse(coordinator.isProtected)
        XCTAssertNil(coordinator.visibleWindow)
    }

    @MainActor
    func testRecoveredAccountStoreBlockerSwapsToPINBeforeRevealingContent() throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        )
        let priorKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let coordinator = PasscodeLockCoordinator()
        let mainWindow = UIWindow(windowScene: scene)
        let content = UIViewController()
        content.view.accessibilityIdentifier = "private.content"
        mainWindow.rootViewController = content
        mainWindow.makeKeyAndVisible()
        defer {
            coordinator.hide(animated: false)
            mainWindow.isHidden = true
            priorKeyWindow?.makeKeyAndVisible()
        }

        XCTAssertTrue(coordinator.showAccountStoreBlocker(
            mainWindow: mainWindow,
            onRetry: {}
        ))
        let blockerWindow = try XCTUnwrap(coordinator.visibleWindow)
        XCTAssertTrue(coordinator.isShowingAccountStoreBlocker)
        XCTAssertNil(content.view.window)

        XCTAssertTrue(coordinator.show(
            animated: false,
            mainWindow: mainWindow,
            onUnlock: {}
        ))

        XCTAssertTrue(coordinator.visibleWindow === blockerWindow)
        XCTAssertTrue(blockerWindow.rootViewController is PasscodeOrBiometricViewController)
        XCTAssertFalse(coordinator.isShowingAccountStoreBlocker)
        XCTAssertTrue(mainWindow.accessibilityElementsHidden)
        XCTAssertNil(content.view.window)
        XCTAssertEqual(
            mainWindow.rootViewController?.view.accessibilityIdentifier,
            "passcode.neutralRoot"
        )
    }
}
