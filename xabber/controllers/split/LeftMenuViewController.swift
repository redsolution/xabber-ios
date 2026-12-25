//
//  LeftMenuViewController.swift
//  xabber
//
//  Created by Игорь Болдин on 22.04.2024.
//  Copyright © 2024 Igor Boldin. All rights reserved.
//

import Foundation
import UIKit
import QuartzCore
import ObjectiveC
import MaterialComponents.MDCPalettes
import CocoaLumberjack
import RealmSwift

import RxSwift
import RxCocoa
import RxRealm

enum LeftMenuSurfaceEffectFactory {
    static var fallbackBlurStyle: UIBlurEffect.Style {
        XabberGlassStyle.fallbackBlurStyle(for: .leftMenuSurface)
    }

    static var nativeGlassTintColor: UIColor? {
        XabberGlassStyle.nativeGlassTintColor
    }

    static var fallbackSurfaceBackgroundColor: UIColor {
        XabberGlassStyle.surfaceBackgroundColor(role: .leftMenuSurface, prefersNativeGlass: false)
    }

    static func makeEffect(prefersNativeGlass: Bool = true) -> UIVisualEffect {
        XabberGlassStyle.makeEffect(
            role: .leftMenuSurface,
            interactive: false,
            prefersNativeGlass: prefersNativeGlass
        )
    }

    static func surfaceBackgroundColor(prefersNativeGlass: Bool = true) -> UIColor {
        XabberGlassStyle.surfaceBackgroundColor(
            role: .leftMenuSurface,
            prefersNativeGlass: prefersNativeGlass
        )
    }
}

enum LeftMenuSelectionPresentationPolicy {
    enum PresentationAction: Equatable {
        case compactRevealSupplementary
        case regularRevealSupplementaryAndHidePrimary

        var hidesPrimary: Bool {
            self == .regularRevealSupplementaryAndHidePrimary
        }
    }

    static func action(
        isSplitCollapsed: Bool,
        splitHorizontalSizeClass: UIUserInterfaceSizeClass,
        windowHorizontalSizeClass: UIUserInterfaceSizeClass,
        viewHorizontalSizeClass: UIUserInterfaceSizeClass
    ) -> PresentationAction {
        // The left-menu primary column can report compact width inside an expanded iPad split.
        // Use only split/window state to choose the global presentation action.
        if isSplitCollapsed ||
            splitHorizontalSizeClass == .compact ||
            windowHorizontalSizeClass == .compact {
            return .compactRevealSupplementary
        }

        return .regularRevealSupplementaryAndHidePrimary
    }
}

protocol LeftMenuRootNavigationChromeRefreshable: AnyObject {
    func refreshLeftMenuRootNavigationChromeAfterModalDismiss()
}

enum LeftMenuRootNavigationChromeRecovery {
    static func refreshRootChrome(in splitViewController: UISplitViewController?) {
        guard let splitViewController else {
            return
        }

        refreshRootChrome(in: splitViewController.viewController(for: .supplementary))
        refreshRootChrome(in: splitViewController.viewController(for: .secondary))
    }

    private static func refreshRootChrome(in viewController: UIViewController?) {
        guard let viewController else {
            return
        }

        if let navigationController = viewController as? UINavigationController {
            refreshRootChrome(in: navigationController)
            return
        }

        (viewController as? LeftMenuRootNavigationChromeRefreshable)?
            .refreshLeftMenuRootNavigationChromeAfterModalDismiss()
    }

    private static func refreshRootChrome(in navigationController: UINavigationController) {
        let candidates = [
            navigationController.visibleViewController,
            navigationController.topViewController,
            navigationController.viewControllers.first
        ].compactMap { $0 }
        var visited = Set<ObjectIdentifier>()

        for candidate in candidates {
            let identifier = ObjectIdentifier(candidate)
            guard visited.insert(identifier).inserted else {
                continue
            }
            (candidate as? LeftMenuRootNavigationChromeRefreshable)?
                .refreshLeftMenuRootNavigationChromeAfterModalDismiss()
        }
    }
}

enum LeftMenuSplitPresentationAnimationPolicy {
    enum Phase {
        case destinationPreparation
        case columnInstallation
        case selectionReveal
    }

    static func disablesAnimations(for phase: Phase) -> Bool {
        switch phase {
            case .destinationPreparation, .columnInstallation:
                return true
            case .selectionReveal:
                return false
        }
    }

    static func revealPhase(for _: LeftMenuSelectionPresentationPolicy.PresentationAction) -> Phase {
        .selectionReveal
    }
}

enum SearchSectionNavigationContainerPolicy {
    static func requiresNativeDefaultNavigationContainer(for rootViewController: UIViewController) -> Bool {
        rootViewController is ChatViewController ||
            rootViewController is LastChatsViewController ||
            rootViewController is ContactsViewController ||
            rootViewController is ContactsCategoryViewController ||
            rootViewController is NotificationsListViewController ||
            rootViewController is NotificationsCategoriesViewController ||
            rootViewController is LastCallsViewController ||
            rootViewController is CallsCategoriesViewController ||
            rootViewController is SettingsViewController
    }

    static func requiresNativeDefaultNavigationContainer(for navigationController: UINavigationController) -> Bool {
        navigationController.viewControllers.contains {
            requiresNativeDefaultNavigationContainer(for: $0)
        }
    }

    static func requiresDeferredAttachedLayout(for navigationController: UINavigationController) -> Bool {
        requiresNativeDefaultNavigationContainer(for: navigationController)
    }

    static func requiresDeferredAttachedLayout(for viewController: UIViewController) -> Bool {
        if let navigationController = viewController as? UINavigationController {
            return requiresDeferredAttachedLayout(for: navigationController)
        }

        return requiresNativeDefaultNavigationContainer(for: viewController)
    }

    static func applyTransparentSplitAppearanceIfAllowed(
        to navigationController: UINavigationController,
        in splitViewController: UISplitViewController? = nil
    ) {
        let backgroundMode = splitViewController.map {
            ContinuousSplitBackgroundExperiment.mode(for: $0)
        } ?? ContinuousSplitBackgroundExperiment.mode(for: navigationController)

        switch backgroundMode {
        case .sharedBackdrop, .stockCompact:
            if requiresNativeDefaultNavigationContainer(for: navigationController) {
                navigationController.applyTransparentSplitContainerBackground(backgroundMode: backgroundMode)
                return
            }
            navigationController.applyTransparentSplitAppearance(backgroundMode: backgroundMode)
        case .inactive, .deferred:
            break
        }
    }
}

enum LeftMenuSavedMessagesEntryPolicy {
    static func hasAvailableFavoritesService(
        enabledAccountJids: [String],
        favoritesNodesByOwner: [String: String]
    ) -> Bool {
        enabledAccountJids.contains {
            favoritesNodesByOwner[$0]?.isNotEmpty == true
        }
    }

    static func menuItem(
        enabledAccountJids: [String],
        favoritesNodesByOwner: [String: String],
        unreadCount: Int
    ) -> LeftMenuViewController.Datasource? {
        guard hasAvailableFavoritesService(
            enabledAccountJids: enabledAccountJids,
            favoritesNodesByOwner: favoritesNodesByOwner
        ) else {
            return nil
        }

        return LeftMenuViewController.Datasource(
            title: SavedMessagesChatListPresentationPolicy.title,
            icon: SavedMessagesChatListPresentationPolicy.leftMenuIconName,
            key: "saved",
            category: "",
            subtitle: "\(unreadCount)",
            showTriangle: false
        )
    }
}

enum LeftMenuSavedMessagesSelectionPolicy {
    struct SavedChat: Equatable {
        let owner: String
        let jid: String
    }

    enum Decision: Equatable {
        case showSavedList
        case openChatDirectly(SavedChat)
    }

    static func savedChats(
        enabledAccountJids: [String],
        favoritesNodesByOwner: [String: String]
    ) -> [SavedChat] {
        enabledAccountJids.compactMap { owner in
            guard let jid = favoritesNodesByOwner[owner],
                  jid.isNotEmpty else {
                return nil
            }
            return SavedChat(owner: owner, jid: jid)
        }
    }

    static func decision(availableChats: [SavedChat]) -> Decision {
        guard availableChats.count == 1,
              let chat = availableChats.first else {
            return .showSavedList
        }
        return .openChatDirectly(chat)
    }
}

enum LeftMenuFirstPresentationPolicy {
    static func rowAnimation(
        requested: UITableView.RowAnimation,
        isQuietModeActive: Bool
    ) -> UITableView.RowAnimation {
        isQuietModeActive ? .none : requested
    }

    static func shouldAnimate(
        requested: Bool,
        isQuietModeActive: Bool
    ) -> Bool {
        requested && !isQuietModeActive
    }

    static func performWithoutAnimationsIfNeeded(
        isQuietModeActive: Bool,
        _ updates: () -> Void
    ) {
        guard isQuietModeActive else {
            updates()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            updates()
        }
        CATransaction.commit()
    }

    static func animate(
        withDuration duration: TimeInterval,
        isQuietModeActive: Bool,
        animations: @escaping () -> Void
    ) {
        guard !isQuietModeActive else {
            performWithoutAnimationsIfNeeded(isQuietModeActive: true, animations)
            return
        }

        UIView.animate(withDuration: duration, animations: animations)
    }
}

protocol LeftMenuFirstPresentationQuieting: AnyObject {
    var isLeftMenuFirstPresentationQuietModeActive: Bool { get }

    func beginLeftMenuFirstPresentationQuietMode()
    func completeLeftMenuFirstPresentationQuietModeAfterFirstStableFrame()
    func endLeftMenuFirstPresentationQuietMode()
}

private enum LeftMenuFirstPresentationQuietingStorage {
    static var activeKey: UInt8 = 0
    static var completionWorkItemKey: UInt8 = 0
}

extension LeftMenuFirstPresentationQuieting where Self: UIViewController {
    var isLeftMenuFirstPresentationQuietModeActive: Bool {
        (objc_getAssociatedObject(
            self,
            &LeftMenuFirstPresentationQuietingStorage.activeKey
        ) as? NSNumber)?.boolValue ?? false
    }

    func beginLeftMenuFirstPresentationQuietMode() {
        cancelLeftMenuFirstPresentationCompletion()
        objc_setAssociatedObject(
            self,
            &LeftMenuFirstPresentationQuietingStorage.activeKey,
            NSNumber(value: true),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    func completeLeftMenuFirstPresentationQuietModeAfterFirstStableFrame() {
        cancelLeftMenuFirstPresentationCompletion()
        let workItem = DispatchWorkItem { [weak self] in
            self?.endLeftMenuFirstPresentationQuietMode()
        }
        objc_setAssociatedObject(
            self,
            &LeftMenuFirstPresentationQuietingStorage.completionWorkItemKey,
            workItem,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        DispatchQueue.main.async {
            DispatchQueue.main.async(execute: workItem)
        }
    }

    func endLeftMenuFirstPresentationQuietMode() {
        cancelLeftMenuFirstPresentationCompletion()
        objc_setAssociatedObject(
            self,
            &LeftMenuFirstPresentationQuietingStorage.activeKey,
            NSNumber(value: false),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    private func cancelLeftMenuFirstPresentationCompletion() {
        let workItem = objc_getAssociatedObject(
            self,
            &LeftMenuFirstPresentationQuietingStorage.completionWorkItemKey
        ) as? DispatchWorkItem
        workItem?.cancel()
        objc_setAssociatedObject(
            self,
            &LeftMenuFirstPresentationQuietingStorage.completionWorkItemKey,
            nil,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }
}

enum LeftMenuSplitDestinationPreparer {
    static func targetBounds(
        existingColumnBounds: CGRect,
        splitBounds: CGRect,
        presenterBounds: CGRect
    ) -> CGRect? {
        [existingColumnBounds, splitBounds, presenterBounds]
            .compactMap(normalizedNonZeroBounds)
            .first
    }

    static func targetBounds(
        for column: UISplitViewController.Column,
        in splitViewController: UISplitViewController,
        presenter: UIViewController
    ) -> CGRect? {
        targetBounds(
            existingColumnBounds: splitViewController.viewController(for: column)?.view.bounds ?? .zero,
            splitBounds: splitViewController.view.bounds,
            presenterBounds: presenter.view.bounds
        )
    }

    static func prepare(_ viewController: UIViewController, targetBounds: CGRect?) {
        if SearchSectionNavigationContainerPolicy.requiresDeferredAttachedLayout(for: viewController) {
            return
        }

        prepareAttached(viewController, targetBounds: targetBounds)
    }

    static func prepareAttached(_ viewController: UIViewController, targetBounds: CGRect?) {
        guard let targetBounds = targetBounds.flatMap(normalizedNonZeroBounds) else {
            return
        }

        perform(.destinationPreparation) {
            prepareLoaded(viewController, targetBounds: targetBounds)
        }
    }

    static func perform(_ phase: LeftMenuSplitPresentationAnimationPolicy.Phase, updates: () -> Void) {
        guard LeftMenuSplitPresentationAnimationPolicy.disablesAnimations(for: phase) else {
            updates()
            return
        }

        performWithoutAnimations(updates)
    }

    static func performWithoutAnimations(_ updates: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            updates()
        }
        CATransaction.commit()
    }

    private static func prepareLoaded(_ viewController: UIViewController, targetBounds: CGRect) {
        (viewController as? LeftMenuFirstPresentationQuieting)?
            .beginLeftMenuFirstPresentationQuietMode()
        viewController.loadViewIfNeeded()
        apply(targetBounds: targetBounds, to: viewController.view)

        if let navigationController = viewController as? UINavigationController,
           let rootViewController = navigationController.topViewController {
            navigationController.view.setNeedsLayout()
            navigationController.view.layoutIfNeeded()
            prepareLoaded(rootViewController, targetBounds: navigationController.view.bounds)
        }

        viewController.view.setNeedsLayout()
        viewController.view.layoutIfNeeded()
    }

    private static func apply(targetBounds: CGRect, to view: UIView) {
        let normalizedFrame = CGRect(origin: .zero, size: targetBounds.size)
        view.frame = normalizedFrame
        view.bounds = normalizedFrame
    }

    private static func normalizedNonZeroBounds(_ rect: CGRect) -> CGRect? {
        guard !rect.isNull,
              !rect.isInfinite,
              rect.width.isFinite,
              rect.height.isFinite,
              rect.width > 0,
              rect.height > 0 else {
            return nil
        }

        return CGRect(
            origin: .zero,
            size: CGSize(width: rect.width, height: rect.height)
        )
    }
}

enum LeftMenuSplitColumnInstaller {
    static func install(
        primary: UIViewController,
        supplementaryNavigationController: UINavigationController,
        secondary: UIViewController,
        in splitViewController: UISplitViewController
    ) {
        if let currentPrimary = splitViewController.viewController(for: .primary),
           currentPrimary === primary {
            // Keep the existing primary column stable when it already owns the left menu.
        } else {
            splitViewController.setViewController(primary, for: .primary)
        }
        splitViewController.setViewController(supplementaryNavigationController, for: .supplementary)
        splitViewController.setViewController(secondary, for: .secondary)
        (splitViewController.view.window?.windowScene?.delegate as? SceneDelegate)?
            .rootCoordinator?.refreshMinimizedBotAppBarAfterNavigation()
    }

    static func applyAccessibilityContainment(
        for action: LeftMenuSelectionPresentationPolicy.PresentationAction,
        in splitViewController: UISplitViewController
    ) {
        switch action {
        case .compactRevealSupplementary, .regularRevealSupplementaryAndHidePrimary:
            splitViewController.viewController(for: .primary)?.view.accessibilityElementsHidden = true
        }

        splitViewController.viewController(for: .supplementary)?.view.accessibilityElementsHidden = false
        splitViewController.viewController(for: .secondary)?.view.accessibilityElementsHidden = false
    }

    static func restorePrimaryAccessibility(for viewController: UIViewController) {
        viewController.view.accessibilityElementsHidden = false
    }
}

/// Returns from a compact split root, which has no previous navigation-stack item.
final class LeftMenuRootBackGestureCoordinator: NSObject, UIGestureRecognizerDelegate {
    private weak var navigationController: UINavigationController?
    private weak var rootController: UIViewController?
    private let isActive: () -> Bool
    private let returnToChats: () -> Bool
    private var didReturn = false

    private(set) var leadingEdge: UIRectEdge = .left

    lazy var gestureRecognizer: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
        recognizer.delegate = self
        recognizer.maximumNumberOfTouches = 1
        return recognizer
    }()

    init(
        navigationController: UINavigationController,
        rootController: UIViewController,
        isActive: @escaping () -> Bool = { true },
        returnToChats: @escaping () -> Bool
    ) {
        self.navigationController = navigationController
        self.rootController = rootController
        self.isActive = isActive
        self.returnToChats = returnToChats
        super.init()
    }

    static func shouldInstall(isPhone: Bool, isSplit: Bool, isChatsRoot: Bool) -> Bool {
        isPhone && isSplit && !isChatsRoot
    }

    func install() {
        guard let view = navigationController?.view else { return }
        leadingEdge = layoutDirection(for: view) == .rightToLeft ? .right : .left
        if gestureRecognizer.view !== view {
            view.addGestureRecognizer(gestureRecognizer)
        }
    }

    private func layoutDirection(for view: UIView) -> UIUserInterfaceLayoutDirection {
        var ancestor: UIView? = view
        while let current = ancestor {
            switch current.semanticContentAttribute {
            case .forceLeftToRight: return .leftToRight
            case .forceRightToLeft: return .rightToLeft
            default: ancestor = current.superview
            }
        }
        return view.effectiveUserInterfaceLayoutDirection
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === self.gestureRecognizer,
              canReturnToChats(), other is UIPanGestureRecognizer,
              let ourView = navigationController?.view,
              let otherView = other.view, !(otherView is UIWindow) else { return false }
        return otherView === ourView || otherView.isDescendant(of: ourView) || ourView.isDescendant(of: otherView)
    }

    static func shouldReceiveTouch(x: CGFloat, width: CGFloat, edge: UIRectEdge) -> Bool {
        guard width > 0, x >= 0, x <= width else { return false }
        let edgeDistance = edge == .right ? width - x : x
        return edgeDistance <= 30
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === self.gestureRecognizer,
              canReturnToChats(), let view = navigationController?.view else { return false }
        return Self.shouldReceiveTouch(x: touch.location(in: view).x, width: view.bounds.width, edge: leadingEdge)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === self.gestureRecognizer,
              canReturnToChats(),
              let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let view = navigationController?.view else { return false }
        return Self.isBackDirection(velocity: pan.velocity(in: view), edge: leadingEdge)
    }

    static func isBackDirection(velocity: CGPoint, edge: UIRectEdge) -> Bool {
        let horizontalVelocity = edge == .right ? -velocity.x : velocity.x
        return (velocity.x == 0 && velocity.y == 0) ||
            (horizontalVelocity > 0 && horizontalVelocity > abs(velocity.y))
    }

    func finishSwipe(translation: CGFloat, velocity: CGFloat, state: UIGestureRecognizer.State) {
        guard state == .ended, canReturnToChats() else { return }
        let direction: CGFloat = leadingEdge == .right ? -1 : 1
        let distance = direction * translation
        let speed = direction * velocity
        guard speed > -250,
              distance >= 60 || (distance >= 15 && speed >= 500) else { return }
        didReturn = true
        if !returnToChats() {
            didReturn = false
        }
    }

    private func canReturnToChats() -> Bool {
        guard !didReturn, isActive(),
              let navigationController, let rootController,
              navigationController.viewIfLoaded?.window != nil,
              navigationController.viewControllers.count == 1,
              navigationController.topViewController === rootController,
              navigationController.visibleViewController === rootController,
              navigationController.transitionCoordinator == nil,
              navigationController.presentedViewController == nil,
              rootController.presentedViewController == nil else { return false }
        return true
    }

    @objc private func handleSwipe(_ recognizer: UIPanGestureRecognizer) {
        guard let view = navigationController?.view else { return }
        finishSwipe(
            translation: recognizer.translation(in: view).x,
            velocity: recognizer.velocity(in: view).x,
            state: recognizer.state
        )
    }
}

class LeftMenuViewController: UIViewController {
    private var rootBackGestureCoordinator: LeftMenuRootBackGestureCoordinator?

    private func configureRootBackGesture(
        navigationController: UINavigationController,
        rootController: UIViewController,
        splitViewController: UISplitViewController
    ) {
        guard LeftMenuRootBackGestureCoordinator.shouldInstall(
            isPhone: UIDevice.current.userInterfaceIdiom == .phone,
            isSplit: CommonConfigManager.shared.interfaceType == .split,
            isChatsRoot: rootController === chatsVc
        ) else {
            rootBackGestureCoordinator = nil
            return
        }
        let coordinator = LeftMenuRootBackGestureCoordinator(
            navigationController: navigationController,
            rootController: rootController,
            isActive: { [weak self, weak navigationController, weak splitViewController] in
                guard let self, let navigationController, let splitViewController else { return false }
                return self.splitViewController === splitViewController &&
                    splitViewController.viewController(for: .supplementary) === navigationController &&
                    splitViewController.viewIfLoaded?.window?.isKeyWindow == true &&
                    splitViewController.transitionCoordinator == nil &&
                    splitViewController.presentedViewController == nil
            },
            returnToChats: { [weak self] in
                self?.selectRootScreenAndCategory(screen: "chat", category: nil) ?? false
            }
        )
        rootBackGestureCoordinator = coordinator
        coordinator.install()
    }

    internal var chatNavigationRouteResolver: (UIViewController) -> StackedNavigationRoute = {
        stackedNavigationRoute(for: $0)
    }
    private enum ExperimentLayout {
        static let menuSurfaceHorizontalInset: CGFloat = 16
        static let tableHeaderHeight: CGFloat = 112
        // Match the first section of the neighboring inset-grouped Chats table.
        static let iPadTableHeaderHeight: CGFloat = 35
        static let titleSafeAreaTopOffset: CGFloat = 8
        static let titleHorizontalInset: CGFloat = 16
    }

    
    class AccountView: UIView {
        
        internal let stack: UIStackView = {
            let stack = UIStackView()
            
            stack.axis = .horizontal
            stack.alignment = .center
            stack.distribution = .fill
            stack.spacing = 8
            
            stack.isLayoutMarginsRelativeArrangement = true
            stack.layoutMargins = UIEdgeInsets(top: 8, bottom: 8, left: 16, right: 18)
            
            return stack
        }()
        
        internal let labelsStack: UIStackView = {
            let stack = UIStackView()
            
            stack.axis = .vertical
            stack.alignment = .leading
            stack.distribution = .fill
            stack.spacing = 2
            
            return stack
        }()
        
        internal let avatarView: UIImageView = {
            let view = UIImageView(frame: CGRect(square: 48))
            if let image = UIImage(named: AccountMasksManager.shared.mask48pt), AccountMasksManager.shared.load() != "square" {
                view.mask = UIImageView(image: image)
            } else {
                view.mask = nil
            }
            view.contentMode = .scaleAspectFill
            
            return view
        }()
        
        internal let titleLabel: UILabel = {
            let label = UILabel()
            
            label.font = UIFont.preferredFont(forTextStyle: .body)
            label.textColor = .label
            
            return label
        }()
        
        internal let subtitleLabel: UILabel = {
            let label = UILabel()
            
            label.font = UIFont.preferredFont(forTextStyle: .caption1)
            label.textColor = .secondaryLabel
            
            return label
        }()
        
        internal let statusIndicator: RoundedStatusView = {
            let view = RoundedStatusView()
            
            view.frame = CGRect(
                origin: CGPoint(x: 34, y: 34),
                size: CGSize(square: 12)
            )
            
            return view
        }()
        
        let userImageView: UIView = {
            let view = UIView(frame: CGRect(square: 48))
            
            view.backgroundColor = .clear
            
            return view
        }()
        
        let errorIndicator: UIImageView = {
            let view = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill")?.upscale(dimension: 24).withRenderingMode(.alwaysTemplate))
            
            view.tintColor = .systemOrange
//            view.isHidden = true
            
            return view
        }()
        
        internal func activateConstraints() {
            NSLayoutConstraint.activate([
//                errorIndicator.widthAnchor.constraint(equalToConstant: 24),
                errorIndicator.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        
        public func configure() {
            addSubview(stack)
            if let bottomInset = (UIApplication.shared.delegate as? AppDelegate)?.window?.safeAreaInsets.bottom {
                stack.fillSuperviewWithOffset(top: 0, bottom: bottomInset + 8, left: 70, right: 8)
            } else {
                stack.fillSuperviewWithOffset(top: 0, bottom: 8, left: 70, right: 8)
            }
//            stack.addArrangedSubview(avatarView)
            stack.addArrangedSubview(labelsStack)
            stack.addArrangedSubview(errorIndicator)
            labelsStack.addArrangedSubview(titleLabel)
            labelsStack.addArrangedSubview(subtitleLabel)
            addSubview(userImageView)
            userImageView.frame = CGRect(x: 20, y: 10, width: 48, height: 48)
            userImageView.addSubview(avatarView)
            userImageView.addSubview(statusIndicator)
            activateConstraints()
        }
        
        var avatarUrl: String? = nil
        
        public func update(nickname: String, jid: String, status: ResourceStatus, avatarUrl: String) {
            titleLabel.text = nickname
            subtitleLabel.text = jid//JidManager.shared.prepareJid(jid: subtitle)
            statusIndicator.border(1)
            statusIndicator.setStatus(status: status, entity: .contact)
            if avatarUrl != self.avatarUrl {
                DefaultAvatarManager.shared.getAvatar(url: avatarUrl, jid: jid, owner: jid, size: 48) { image in
                    if let image = image {
                        self.avatarUrl = avatarUrl
                        self.avatarView.image = image
                    } else {
                        self.avatarView.image = UIImageView.getDefaultAvatar(for: jid, owner: jid, size: 48)
                    }
                }
            }
        }
    }
    
    struct Datasource {
        let title: String
        let icon: String
        let key: String
        let category: String
        var subtitle: String
        var showTriangle: Bool
    }
    
    var datasource: [[Datasource]] = []
    
    var chatsVc: LastChatsViewController? = nil
    var archivedVc: LastChatsViewController? = nil
    var callsVc: LastCallsViewController? = nil
    var callsCategoriesVc: CallsCategoriesViewController? = nil
    var notificationsVc: NotificationsListViewController? = nil
    var notificationsCategoriesVc: NotificationsCategoriesViewController? = nil
    var contactsCategoriesVc: ContactsCategoryViewController? = nil
    var groupsCategoriesVc: ContactsCategoryViewController? = nil
    var contactsVc: ContactsViewController? = nil
    var groupsVc: ContactsViewController? = nil
    var savedMessagesChatsVc: LastChatsViewController? = nil
    private var savedMessagesDirectActivationGeneration: UInt = 0
    private weak var savedMessagesCompactActivationController:
        LastChatsViewController?
    private weak var savedMessagesExpandedActivationController:
        LastChatsViewController?
    
    internal let tableView: UITableView = {
        let view = UITableView(frame: .zero, style: .insetGrouped)
        view.register(LeftMenuGlassTableViewCell.self, forCellReuseIdentifier: LeftMenuGlassTableViewCell.cellName)
        view.register(LeftMenuGlassTableViewCell.self, forCellReuseIdentifier: LeftMenuGlassTableViewCell.premiumCellName)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.separatorStyle = .none
        view.estimatedRowHeight = 56
        view.sectionHeaderTopPadding = 0
        view.isScrollEnabled = true
        view.alwaysBounceVertical = false
        
        return view
    }()

    private let menuSurfaceView: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: nil)
        XabberGlassStyle.applySurface(
            to: view, role: .leftMenuSurface, cornerStyle: .capsule, interactive: false
        )
        view.backgroundColor = LeftMenuSurfaceEffectFactory.surfaceBackgroundColor()
        view.isUserInteractionEnabled = false
        return view
    }()

    private let menuTitleLabel: UILabel = {
        let label = UILabel()
        let font = UIFont.systemFont(ofSize: 20, weight: .semibold)

        label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: font)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.textColor = .label
        label.backgroundColor = .clear
        label.isUserInteractionEnabled = false

        return label
    }()

    private let iPadMenuTitleLabel: UILabel = {
        let label = UILabel()
        let font = UIFont.systemFont(ofSize: 34, weight: .bold)
        label.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: font)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .natural
        label.textColor = .label
        label.accessibilityTraits.insert(.header)
        return label
    }()

    internal let accountButton: UIButton = {
        let button = UIButton(frame: .zero)
        
        return button
    }()
    
    internal let accountView: AccountView = {
        let view = AccountView()
        
        return view
    }()
    
    var previousSelectedKey: String? = "chat"

    private let menuBackgroundBackdropView = ChatBackgroundBackdropView()

    private func loadDatasource() {
        do {
            let realm = try WRealm.safe()
            let accounts = realm.objects(AccountStorageItem.self).filter("enabled == true").sorted(byKeyPath: "order")
            let jids = accounts.toArray().compactMap({ return $0.jid })
            let ignoredJids = XMPPServiceJidsSupport.ignoredServiceJids(in: realm, accountJids: jids)
            let chats = realm.objects(LastChatsStorageItem.self).filter("isArchived == false AND unread > 0").compactMap({ $0.unread }).reduce(0, +)
            let archived = realm.objects(LastChatsStorageItem.self).filter("isArchived == true AND unread > 0").compactMap({ $0.unread }).reduce(0, +)
            let calls = realm.objects(CallMetadataStorageItem.self)
            let contacts = realm.objects(RosterStorageItem.self).filter("owner IN %@ AND isHidden == false AND removed == false AND ask_ == %@ AND isContact == true AND NOT (jid IN %@)", jids, "in", ignoredJids)
            let notificationsCount = NotificationsSupport.unreadVisibleCount(in: realm, owners: jids)
            let invitations = try CanonicalGroupInviteUIQuery.incoming(
                in: realm,
                owners: jids
            )
            let favoritesNodesByOwner = SavedMessagesAvailabilityPolicy.favoritesNodesByOwner(
                in: realm,
                enabledOwners: jids
            )
            let savedUnread = SavedMessagesAvailabilityPolicy
                .visibleSavedLastChats(
                    in: realm,
                    enabledOwners: jids,
                    favoritesNodesByOwner: favoritesNodesByOwner
                )
                .compactMap(\.unread)
                .reduce(0, +)
            let savedItem = LeftMenuSavedMessagesEntryPolicy.menuItem(
                enabledAccountJids: jids,
                favoritesNodesByOwner: favoritesNodesByOwner,
                unreadCount: savedUnread
            )
            if CommonConfigManager.shared.config.support_groupchats {
                var mainItems = [
                    Datasource(title: L10n.text("navigation__destination__chats", fallback: "Chats"), icon: "custom.bubble", key: "chat", category: "", subtitle: "\(chats)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__calls", fallback: "Calls"), icon: "phone", key: "calls", category: "", subtitle: "\(calls.count)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__notifications", fallback: "Notifications"), icon: "bell", key: "notifications", category: "", subtitle: "\(notificationsCount)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__contacts", fallback: "Contacts"), icon: "person", key: "contacts", category: "contacts", subtitle: "\(contacts.count)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__groups", fallback: "Groups"), icon: "person.2", key: "groups", category: "all", subtitle: "\(invitations.count)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__archive", fallback: "Archive"), icon: "archivebox", key: "archive", category: "", subtitle: "\(archived)", showTriangle: false),
                ]
                if let savedItem {
                    mainItems.append(savedItem)
                }
                mainItems.append(Datasource(
                    title: L10n.text("navigation__destination__settings", fallback: "Settings"),
                    icon: "gearshape", key: "settings", category: "", subtitle: "0", showTriangle: false
                ))
                self.datasource = [mainItems]
            } else {
                var mainItems = [
                    Datasource(title: L10n.text("navigation__destination__chats", fallback: "Chats"), icon: "custom.bubble", key: "chat", category: "", subtitle: "\(chats)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__calls", fallback: "Calls"), icon: "phone", key: "calls", category: "", subtitle: "\(calls.count)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__notifications", fallback: "Notifications"), icon: "bell", key: "notifications", category: "", subtitle: "\(notificationsCount)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__contacts", fallback: "Contacts"), icon: "person", key: "contacts", category: "contacts", subtitle: "\(contacts.count)", showTriangle: false),
                    Datasource(title: L10n.text("navigation__destination__archive", fallback: "Archive"), icon: "archivebox", key: "archive", category: "", subtitle: "\(archived)", showTriangle: false),
                ]
                if let savedItem {
                    mainItems.append(savedItem)
                }
                mainItems.append(Datasource(
                    title: L10n.text("navigation__destination__settings", fallback: "Settings"),
                    icon: "gearshape", key: "settings", category: "", subtitle: "0", showTriangle: false
                ))
                self.datasource = [mainItems]
            }
            
            if CommonConfigManager.shared.config.support_subscribtions {
                datasource.append([LeftMenuPremiumContent.menuItem])
            }
        } catch {
            DDLogDebug("LeftMenuViewController: \(#function). \(error.localizedDescription)")
        }
        
    }
    
    @objc
    private func onAppear() {
        
    }
    
    var bag = DisposeBag()
    
    enum TriangleIndicatorStyle {
        case none
        case orangeTriangle
        case redTriangle
    }
    
    var triangleIndicatorStyle: TriangleIndicatorStyle = .none
    
    func subscribe() {
        self.bag = DisposeBag()
        do {
            let realm = try WRealm.safe()
            let accounts = realm.objects(AccountStorageItem.self).filter("enabled == true").sorted(byKeyPath: "order")
            let jids = accounts.toArray().compactMap({ return $0.jid })
            var ignoredJids: [String] = AccountManager.shared.users.compactMap { $0.notifications.node }
            ignoredJids.append(contentsOf: AccountManager.shared.users.compactMap { $0.favorites.node })
            if CommonConfigManager.shared.config.support_jid.isNotEmpty {
                ignoredJids.append(CommonConfigManager.shared.config.support_jid)
            }
            var ignoredAbuse = Set(realm.objects(XMPPAbuseConfigStorageItem.self).toArray().compactMap({ $0.abuseAddress }))
            ignoredAbuse.insert(CommonConfigManager.shared.config.default_report_address)
            ignoredJids.append(contentsOf: Array(ignoredAbuse))
            let chats = realm.objects(LastChatsStorageItem.self).filter("isArchived == false AND unread > 0")
            let archived = realm.objects(LastChatsStorageItem.self).filter("isArchived == true AND unread > 0")
            let calls = realm.objects(CallMetadataStorageItem.self)
            let contacts = realm.objects(RosterStorageItem.self).filter("owner IN %@ AND isHidden == false AND removed == false AND ask_ == %@ AND isContact == true AND NOT (jid IN %@)", jids, "in", ignoredJids)
            let notifications = realm.objects(NotificationStorageItem.self).filter("owner IN %@ AND isRead == false AND shouldShow == true", jids)
            let favoritesNodes = realm.objects(XMPPFavoritesManagerStorageItem.self).filter("owner IN %@", jids)
            let savedConversations = SavedMessagesAvailabilityPolicy.visibleSavedLastChats(
                in: realm,
                enabledOwners: jids,
                favoritesNodesByOwner: SavedMessagesAvailabilityPolicy.favoritesNodesByOwner(
                    in: realm,
                    enabledOwners: jids
                )
            )
            let section = 0
            
            let badDevices = realm
                .objects(SignalDeviceStorageItem.self)
                .filter("owner IN %@ AND owner == jid AND isInDeviceList == true AND state_ IN %@", jids, [SignalDeviceStorageItem.TrustState.unknown.rawValue, SignalDeviceStorageItem.TrustState.fingerprintChanged.rawValue, SignalDeviceStorageItem.TrustState.revoked.rawValue])
            
            Observable
                .collection(from: badDevices)
                .debounce(.milliseconds(100), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    if results.isEmpty {
                        self.accountView.errorIndicator.isHidden = true
                        self.triangleIndicatorStyle = .none
                        return
                    }
                    self.accountView.errorIndicator.isHidden = false
                    if results.filter({ $0.state == .fingerprintChanged || $0.state == .revoked }).count > 0 {
                        self.accountView.errorIndicator.tintColor = .systemRed
                        self.triangleIndicatorStyle = .redTriangle
                        return
                    }
                    self.accountView.errorIndicator.tintColor = .systemOrange
                    self.triangleIndicatorStyle = .orangeTriangle
                    
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }.disposed(by: bag)

            
            Observable
                .collection(from: accounts)
                .subscribe { results in
                    if let item = results.first {
                        self.accountView.update(nickname: item.username, jid: item.jid, status: .online, avatarUrl: item.avatarMaxUrl ?? item.avatarMinUrl ?? item.oldschoolAvatarKey ?? "none")
                    }
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }
                .disposed(by: self.bag)

            
            Observable
                .collection(from: chats)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    self.updateDatasourceSubtitle(
                        for: "chat",
                        section: section,
                        subtitle: "\(results.compactMap({ $0.unread }).reduce(0, +))"
                    )
                    
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }
                .disposed(by: self.bag)
            
            Observable
                .collection(from: archived)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    self.updateDatasourceSubtitle(
                        for: "archive",
                        section: section,
                        subtitle: "\(results.compactMap({ $0.unread }).reduce(0, +))"
                    )
                    
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }
                .disposed(by: self.bag)
            
            Observable
                .collection(from: calls)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    self.updateDatasourceSubtitle(for: "calls", section: section, subtitle: "\(results.count)")
                    
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }
                .disposed(by: self.bag)
            
            Observable
                .collection(from: contacts)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    self.updateDatasourceSubtitle(for: "contacts", section: section, subtitle: "\(results.count)")
                    
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }
                .disposed(by: self.bag)
            
            let incomingInvites = PublishSubject<[GroupInviteRecord]>()
            incomingInvites
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self] invites in
                    self?.updateDatasourceSubtitle(
                        for: "groups",
                        section: section,
                        subtitle: "\(invites.count)"
                    )
                })
                .disposed(by: self.bag)
            let invitationObservation = GroupRepository(realm: realm).observeIncomingInvites(
                owners: jids
            ) { invites in
                incomingInvites.onNext(invites)
            }
            Disposables.create { invitationObservation.invalidate() }
                .disposed(by: bag)

            Observable
                .collection(from: favoritesNodes)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { _ in
                    self.loadDatasource()
                    self.tableView.reloadData()
                } onError: { _ in

                } onCompleted: {

                } onDisposed: {

                }
                .disposed(by: self.bag)

            Observable
                .collection(from: savedConversations)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    self.updateDatasourceSubtitle(
                        for: "saved",
                        section: section,
                        subtitle: "\(results.compactMap(\.unread).reduce(0, +))"
                    )

                } onError: { _ in

                } onCompleted: {

                } onDisposed: {

                }
                .disposed(by: self.bag)
            
            Observable
                .collection(from: notifications)
                .skip(1)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe { results in
                    self.updateDatasourceSubtitle(for: "notifications", section: section, subtitle: "\(results.count)")
                    
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }
                .disposed(by: self.bag)
            
        } catch {
            DDLogDebug("LeftMenuViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
    func unsubscribe() {
        self.bag = DisposeBag()
    }

    private func updateDatasourceSubtitle(for key: String, section: Int = 0, subtitle: String) {
        guard datasource.indices.contains(section),
              let index = datasource[section].firstIndex(where: { $0.key == key }) else {
            return
        }

        datasource[section][index].subtitle = subtitle
        reloadMenuRowIfPossible(at: IndexPath(row: index, section: section))
    }

    private func reloadMenuRowIfPossible(at indexPath: IndexPath) {
        UIView.performWithoutAnimation {
            guard tableView.window != nil else {
                tableView.reloadData()
                return
            }

            let tableSections = tableView.numberOfSections
            guard tableSections == datasource.count,
                  indexPath.section < tableSections,
                  indexPath.row < tableView.numberOfRows(inSection: indexPath.section) else {
                tableView.reloadData()
                return
            }

            tableView.reloadRows(at: [indexPath], with: .none)
        }
    }
    
//    internal let bottomBar: AccountView = {
//        let view = AccountView()
//        
//        return view
//    }()
    
    public func configure() {
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(self)

        navigationItem.largeTitleDisplayMode = .automatic
        navigationController?.navigationBar.prefersLargeTitles = true
        self.navigationItem.backButtonDisplayMode = .minimal
//        if CommonConfigManager.shared.config.use_large_title {
//            navigationItem.largeTitleDisplayMode = .automatic
//        } else {
//            navigationItem.largeTitleDisplayMode = .never
//        }
//        navigationController?.navigationBar.prefersLargeTitles = CommonConfigManager.shared.config.use_large_title

        view.addSubview(tableView)
        tableView.fillSuperview()
        configureMenuBackground()
        configureMenuHeader()
        tableView.delegate = self
        tableView.dataSource = self
        loadDatasource()

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(onTableViewEmptySpaceTap))
        tapGesture.cancelsTouchesInView = false
//        tableView.addGestureRecognizer(tapGesture)

    }

    private func configureMenuHeader() {
        let usesSharedBackdrop = ContinuousSplitBackgroundExperiment.mode(for: self) == .sharedBackdrop
        let usesIPadLayout = usesSharedBackdrop && traitCollection.userInterfaceIdiom == .pad
        menuSurfaceView.isHidden = !usesSharedBackdrop || usesIPadLayout
        iPadMenuTitleLabel.isHidden = !usesIPadLayout
        let appTitle = CommonConfigManager.shared.config.app_name.capitalized
        guard usesSharedBackdrop else {
            if title != appTitle { title = appTitle }
            if tableView.tableHeaderView != nil { tableView.tableHeaderView = nil }
            return
        }

        if title != nil { title = nil }
        if navigationItem.title != nil { navigationItem.title = nil }
        if usesIPadLayout {
            configureExperimentTableHeaderIfNeeded(height: ExperimentLayout.iPadTableHeaderHeight)
            layoutIPadMenuTitle(appTitle)
            return
        }

        menuTitleLabel.text = appTitle
        if menuSurfaceView.superview == nil {
            view.addSubview(menuSurfaceView)
            menuSurfaceView.contentView.addSubview(menuTitleLabel)
        }
        configureExperimentTableHeaderIfNeeded(height: ExperimentLayout.tableHeaderHeight)
        layoutMenuSurfaceIfNeeded()
        menuTitleLabel.frame = menuSurfaceView.bounds.insetBy(dx: ExperimentLayout.titleHorizontalInset, dy: 0)
    }

    private func layoutIPadMenuTitle(_ title: String) {
        if iPadMenuTitleLabel.superview == nil {
            view.addSubview(iPadMenuTitleLabel)
        }
        iPadMenuTitleLabel.text = title
        let safeAreaTop = view.window.map {
            view.convert($0.safeAreaLayoutGuide.layoutFrame, from: $0).minY
        } ?? view.safeAreaInsets.top
        let inset = ExperimentLayout.titleHorizontalInset
        iPadMenuTitleLabel.frame = CGRect(
            x: inset,
            y: max(view.bounds.minY, safeAreaTop) + ExperimentLayout.titleSafeAreaTopOffset,
            width: max(0, view.bounds.width - inset * 2),
            height: iPadMenuTitleLabel.intrinsicContentSize.height
        )
    }

    private func configureExperimentTableHeaderIfNeeded(height: CGFloat) {
        let headerFrame = CGRect(
            x: 0,
            y: 0,
            width: max(tableView.bounds.width, view.bounds.width),
            height: height
        )

        if let headerView = tableView.tableHeaderView {
            guard headerView.frame != headerFrame else { return }
            headerView.frame = headerFrame
            tableView.tableHeaderView = headerView
            return
        }

        let headerView = UIView(frame: headerFrame)
        headerView.backgroundColor = .clear
        headerView.isUserInteractionEnabled = false
        tableView.tableHeaderView = headerView
    }

    private func configureMenuBackground() {
        tableView.backgroundColor = .clear
        tableView.isOpaque = false
        if ContinuousSplitBackgroundExperiment.mode(for: self) == .sharedBackdrop {
            tableView.backgroundView = nil
        } else if tableView.backgroundView !== menuBackgroundBackdropView {
            menuBackgroundBackdropView.reloadFromSettings()
            tableView.backgroundView = menuBackgroundBackdropView
        }
    }

    private func layoutMenuSurfaceIfNeeded() {
        let topSafeAreaInset = view.window?.safeAreaInsets.top ?? view.safeAreaInsets.top
        menuSurfaceView.frame = CGRect(
            x: ExperimentLayout.menuSurfaceHorizontalInset,
            y: topSafeAreaInset + ExperimentLayout.titleSafeAreaTopOffset,
            width: max(0, view.bounds.width - ExperimentLayout.menuSurfaceHorizontalInset * 2),
            height: XabberGlassStyle.minimumHeight
        )
        view.bringSubviewToFront(menuSurfaceView)
    }

    @discardableResult
    internal func presentPremiumPurchase() -> Bool {
        guard CommonConfigManager.shared.config.support_subscribtions else { return false }
        let didPresent = SubscribtionsPresenter().present(
            animated: true,
            owner: AccountManager.shared.users.first?.jid,
            parent: self,
            dismissalHandler: makeModalDismissalRecoveryHandler()
        )
        if didPresent { revealSelectedContentColumn() }
        return didPresent
    }
    
    @objc
    func onTableViewEmptySpaceTap(_ sender: AnyObject) {
        revealSelectedContentColumn()
    }
 
    @objc
    func onAccountButton(_ sender: UIButton) {
        let vc = SettingsViewController()
        vc.jid = AccountManager.shared.users.first?.jid ?? ""
        vc.owner = AccountManager.shared.users.first?.jid ?? ""
        showModal(vc, parent: self, dismissalHandler: makeModalDismissalRecoveryHandler())
        revealSelectedContentColumn()
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        observer()
        configure()
        subscribe()
    }

    private func observer() {
        NotificationCenter.default.addObserver(
            menuBackgroundBackdropView,
            selector: #selector(ChatBackgroundBackdropView.reloadFromSettings),
            name: .chatBackgroundChanged,
            object: nil
        )
        NotificationCenter
            .default
            .addObserver(self,
                         selector: #selector(onAppear),
                         name: UIApplication.willEnterForegroundNotification,
                         object: UIApplication.shared)
    }

    private func removeNotificationObserer() {
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.removeObserver(menuBackgroundBackdropView)
    }

    deinit {
        unsubscribe()
        removeNotificationObserer()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        LeftMenuSplitColumnInstaller.restorePrimaryAccessibility(for: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        configureMenuHeader()
        configureMenuBackground()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
    }
}


extension LeftMenuViewController: UITableViewDataSource {
    
    func numberOfSections(in tableView: UITableView) -> Int {
        return datasource.count
    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return datasource[section].count
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = datasource[indexPath.section][indexPath.row]
        let reuseIdentifier = item.key == LeftMenuPremiumContent.key
            ? LeftMenuGlassTableViewCell.premiumCellName
            : LeftMenuGlassTableViewCell.cellName
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: reuseIdentifier, for: indexPath
        ) as? LeftMenuGlassTableViewCell else {
            fatalError("Unexpected sidebar cell type")
        }
        cell.configure(item: item)
        return cell
    }
    
    
}

class MenuItemHeaderTableCell: UITableViewCell {
    static let cellName: String = "MenuItemHeaderTableCell"
    private var suppressSelectionFeedback = false
    
    let stack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .vertical
        stack.distribution = .fill
        stack.alignment = .center
        stack.spacing = 0
        stack.layoutMargins = UIEdgeInsets(top: 12, bottom: 12, left: 24, right: 24)
        stack.isLayoutMarginsRelativeArrangement = true
        
//        stack.layer.cornerRadius = 8
//        stack.layer.masksToBounds = true
        
        return stack
    }()
    
    let titleLabel: UILabel = {
        let label = UILabel()
        
        label.font = UIFont.systemFont(ofSize: 25, weight: .bold)
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.textAlignment = .center
        
        return label
    }()
    
    let subtitleLabel: UILabel = {
        let label = UILabel()
        
        label.font = UIFont.preferredFont(forTextStyle: .body)
        label.textColor = .label
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.textAlignment = .center
        
        return label
    }()
    
    let iconView: UIButton = {
        let button = UIButton()
        
        return button
    }()
    
    func configure(title: String, subtitle: String, icon: String, color: UIColor, withCircle: Bool = false) {
        self.titleLabel.text = title
        self.subtitleLabel.text = subtitle
        
        var configuration = UIButton.Configuration.filled()
        if withCircle {
            configuration.baseBackgroundColor = .secondarySystemBackground
        } else {
            configuration.baseBackgroundColor = .systemBackground
        }
        
        configuration.baseForegroundColor = color
        configuration.buttonSize = .large
        configuration.cornerStyle = .capsule
        if withCircle {
            configuration.image = imageLiteral(icon)?.upscale(dimension: 48).withRenderingMode(.alwaysTemplate)
            self.stack.setCustomSpacing(8, after: self.iconView)
        } else {
            configuration.image = imageLiteral(icon)?.upscale(dimension: 76).withRenderingMode(.alwaysTemplate)
            self.stack.setCustomSpacing(0, after: self.iconView)
        }
        self.stack.setCustomSpacing(4, after: self.titleLabel)
        self.iconView.configuration = configuration
    }

    func configureAsInformationalHeader() {
        suppressSelectionFeedback = true
        selectionStyle = .none
        focusStyle = .custom
        backgroundView = nil
        selectedBackgroundView = nil
        multipleSelectionBackgroundView = nil
        layer.borderWidth = 0
        layer.borderColor = UIColor.clear.cgColor
        layer.shadowOpacity = 0
        layer.shadowColor = nil
        contentView.layer.borderWidth = 0
        contentView.layer.borderColor = UIColor.clear.cgColor
        contentView.layer.shadowOpacity = 0
        contentView.layer.shadowColor = nil
        super.setHighlighted(false, animated: false)
        super.setSelected(false, animated: false)
    }
    
    func setupSubviews() {
        self.backgroundColor = .systemBackground
        self.contentView.addSubview(stack)
        self.stack.fillSuperviewWithOffset(top: 0, bottom: 16, left: 16, right: 16)
        self.stack.addArrangedSubview(self.iconView)
        self.stack.addArrangedSubview(self.titleLabel)
        self.stack.addArrangedSubview(self.subtitleLabel)
//        self.stack.backgroundColor = .systemBackground
//        self.stack.setCustomSpacing(8, after: self.titleLabel)
        self.activateConstraints()
    }
    
    func activateConstraints() {
        NSLayoutConstraint.activate([
            self.iconView.widthAnchor.constraint(equalToConstant: 96),
            self.iconView.heightAnchor.constraint(equalToConstant: 96)
        ])
    }
    
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.setupSubviews()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.setupSubviews()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        suppressSelectionFeedback = false
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        guard suppressSelectionFeedback else {
            super.setSelected(selected, animated: animated)
            return
        }

        super.setSelected(false, animated: animated)
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        guard suppressSelectionFeedback else {
            super.setHighlighted(highlighted, animated: animated)
            return
        }

        super.setHighlighted(false, animated: animated)
    }
}

class MenuItemTableCell: UITableViewCell {
    static let cellName: String = "MenuItemTableCell"

    private final class BadgeButton: UIButton {
        private static let minSize: CGFloat = 20
        private static let horizontalPadding: CGFloat = 8

        override var intrinsicContentSize: CGSize {
            let titleWidth = titleLabel?.intrinsicContentSize.width ?? 0
            return CGSize(
                width: max(Self.minSize, ceil(titleWidth + Self.horizontalPadding)),
                height: Self.minSize
            )
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = bounds.height / 2
        }
    }
    
    let stack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .horizontal
        stack.distribution = .fill
        stack.alignment = .center
        stack.spacing = 8
        stack.layoutMargins = UIEdgeInsets(top: 2, bottom: 0, left: 16, right: 16)
        stack.isLayoutMarginsRelativeArrangement = true
        
        return stack
    }()
    
    let titleLabel: UILabel = {
        let label = UILabel()
        
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.lineBreakMode = .byTruncatingTail
        
        return label
    }()

    let subtitleLabel: UILabel = {
        let label = UILabel()

        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 1
        label.isHidden = true

        return label
    }()

    let labelsStack: UIStackView = {
        let stack = UIStackView()

        stack.axis = .vertical
        stack.spacing = 1
        stack.alignment = .fill
        stack.distribution = .fill
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        return stack
    }()
    
    let badgeView: UIButton = {
        let view = BadgeButton(type: .custom)

        view.layer.cornerRadius = 10
        view.layer.masksToBounds = true
        view.isUserInteractionEnabled = false
        view.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .regular)
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        view.isHidden = true

        return view
    }()
    
    func configure(
        title: String,
        subtitle: String = "",
        badge: String,
        icon: String,
        isImportant: Bool,
        iconRenderingMode: UIImage.RenderingMode = .alwaysTemplate,
        accessibilityIdentifier: String? = nil
    ) {
        self.titleLabel.text = title
        self.subtitleLabel.text = subtitle
        self.subtitleLabel.isHidden = subtitle.isEmpty
        self.imageView?.image = (UIImage(named: icon) ?? UIImage(systemName: icon))?.withRenderingMode(iconRenderingMode)
        self.imageView?.contentMode = iconRenderingMode == .alwaysOriginal ? .scaleAspectFill : .scaleAspectFit
        self.imageView?.clipsToBounds = iconRenderingMode == .alwaysOriginal
        self.imageView?.layer.cornerRadius = iconRenderingMode == .alwaysOriginal ? 6 : 0
        self.badgeView.setTitle(badge, for: .normal)
        self.badgeView.isHidden = badge.isEmpty || badge == "0"
        if isImportant {
            self.badgeView.backgroundColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
            self.badgeView.setTitleColor(.white, for: .normal)
        } else {
            self.badgeView.backgroundColor = .clear
            self.badgeView.setTitleColor(.secondaryLabel, for: .normal)
        }
        self.badgeView.setNeedsLayout()
        self.badgeView.invalidateIntrinsicContentSize()
        self.badgeView.layoutIfNeeded()
        self.isAccessibilityElement = true
        self.accessibilityIdentifier = accessibilityIdentifier
        self.accessibilityLabel = title
        self.accessibilityValue = self.badgeView.isHidden ? nil : badge
        self.accessibilityTraits = [.button]
    }
    
    func setupSubviews() {
        self.backgroundColor = .clear
        self.layer.cornerRadius = 8
        self.layer.masksToBounds = true
        self.contentView.isAccessibilityElement = false
        self.titleLabel.isAccessibilityElement = false
        self.subtitleLabel.isAccessibilityElement = false
        self.badgeView.isAccessibilityElement = false
        self.contentView.addSubview(stack)
        self.stack.fillSuperviewWithOffset(top: 0, bottom: 4, left: 56, right: 4)
        self.stack.addArrangedSubview(self.labelsStack)
        self.labelsStack.addArrangedSubview(self.titleLabel)
        self.labelsStack.addArrangedSubview(self.subtitleLabel)
        self.stack.addArrangedSubview(self.badgeView)
        self.activateConstraints()
    }

    func activateConstraints() {
        NSLayoutConstraint.activate([
            self.badgeView.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            self.badgeView.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        self.titleLabel.text = nil
        self.subtitleLabel.text = nil
        self.subtitleLabel.isHidden = true
        self.imageView?.image = nil
        self.badgeView.setTitle(nil, for: .normal)
        self.badgeView.backgroundColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        self.badgeView.setTitleColor(.white, for: .normal)
        self.badgeView.isHidden = true
        self.isAccessibilityElement = false
        self.accessibilityIdentifier = nil
        self.accessibilityLabel = nil
        self.accessibilityValue = nil
        self.accessibilityTraits = []
    }
    
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.setupSubviews()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.setupSubviews()
    }
    
}

extension LeftMenuViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return UITableView.automaticDimension
    }
    
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        return nil
    }
    
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return nil
    }
    
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        return 0
    }
    
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        return section == 0 ? .leastNormalMagnitude : 12
    }
    
    private func selectionPresentationAction(for splitVC: UISplitViewController) -> LeftMenuSelectionPresentationPolicy.PresentationAction {
        let windowHorizontalSizeClass = splitVC.view.window?.traitCollection.horizontalSizeClass
            ?? view.window?.traitCollection.horizontalSizeClass
            ?? .unspecified

        return LeftMenuSelectionPresentationPolicy.action(
            isSplitCollapsed: splitVC.isCollapsed,
            splitHorizontalSizeClass: splitVC.traitCollection.horizontalSizeClass,
            windowHorizontalSizeClass: windowHorizontalSizeClass,
            viewHorizontalSizeClass: view.traitCollection.horizontalSizeClass
        )
    }

    private func applySelectionPresentation(to splitVC: UISplitViewController) {
        if usesStockCompactSplit(splitVC) {
            let action = selectionPresentationAction(for: splitVC)
            splitVC.show(.supplementary)
            if action.hidesPrimary {
                splitVC.hide(.primary)
            }
            LeftMenuSplitColumnInstaller.applyAccessibilityContainment(for: action, in: splitVC)
            return
        }

        let action = selectionPresentationAction(for: splitVC)
        let phase = LeftMenuSplitPresentationAnimationPolicy.revealPhase(for: action)
        LeftMenuSplitDestinationPreparer.perform(phase) {
            splitVC.show(.supplementary)
            if action.hidesPrimary {
                splitVC.hide(.primary)
            }
            LeftMenuSplitColumnInstaller.applyAccessibilityContainment(for: action, in: splitVC)
            splitVC.view.setNeedsLayout()
        }
    }

    @discardableResult
    private func revealSelectedContentColumn() -> Bool {
        guard let splitVC = splitViewController else {
            return false
        }

        applySelectionPresentation(to: splitVC)
        return true
    }

    private func makeModalDismissalRecoveryHandler() -> () -> Void {
        { [weak self] in
            guard let self else {
                return
            }

            _ = self.revealSelectedContentColumn()
            LeftMenuRootNavigationChromeRecovery.refreshRootChrome(in: self.splitViewController)
        }
    }

    private func usesRegularCategorySplit() -> Bool {
        guard let splitVC = splitViewController else {
            return UIDevice.current.userInterfaceIdiom == .pad
        }

        return selectionPresentationAction(for: splitVC) == .regularRevealSupplementaryAndHidePrimary
    }

    private func usesStockCompactSplit(_ splitVC: UISplitViewController) -> Bool {
        ContinuousSplitBackgroundExperiment.mode(for: splitVC) == .stockCompact
    }

    private func show(controller vc: BaseViewController, kind: EmptyChatViewController.Kind, isNotifications: Bool = false, isCalls: Bool = false, isContacts: Bool = false, isGroups: Bool = false, category: String? = nil, leftMenuDelegate: LeftMenuSelectRootScreenDelegate? = nil) -> Bool {
        if #available(iOS 26, *) {
            // Code for iOS 26 and above
            return self.showNew(controller: vc, kind: kind, isNotifications: isNotifications, isCalls: isCalls, isContacts: isContacts, isGroups: isGroups, category: category, leftMenuDelegate: leftMenuDelegate)
        } else {
            // Fallback for older iOS versions
            return self.showOld(controller: vc, kind: kind, isNotifications: isNotifications, isCalls: isCalls, isContacts: isContacts, isGroups: isGroups, category: category, leftMenuDelegate: leftMenuDelegate)
        }
    }
    
    private func showNew(controller vc: BaseViewController, kind: EmptyChatViewController.Kind, isNotifications: Bool = false, isCalls: Bool = false, isContacts: Bool = false, isGroups: Bool = false, category: String? = nil, leftMenuDelegate: LeftMenuSelectRootScreenDelegate? = nil) -> Bool {
        let svc: UIViewController
        vc.resetState()
        if isNotifications {
            let listController = notificationsVc ?? NotificationsListViewController()
            notificationsVc = listController
            svc = listController
            (vc as? NotificationsCategoriesViewController)?.filterDelegate = listController
            (vc as? NotificationsCategoriesViewController)?.leftMenuDelegate = leftMenuDelegate
            listController.leftMenuDelegate = leftMenuDelegate
        } else if isCalls {
            let listController = callsVc ?? LastCallsViewController()
            callsVc = listController
            svc = listController
            if let categoriesController = vc as? CallsCategoriesViewController {
                CallsSectionCoordinator.wire(
                    categoriesController: categoriesController,
                    listController: listController,
                    leftMenuDelegate: leftMenuDelegate
                )
            }
        } else if isContacts {
            svc = ContactsViewController()
            (vc as? ContactsCategoryViewController)?.filterDelegate = (svc as? ContactsViewController)
            (svc as? ContactsViewController)?.categoryDelegate = (vc as? ContactsCategoryViewController)
            (svc as? ContactsViewController)?.leftMenuDelegate = leftMenuDelegate
            (svc as? ContactsViewController)?.didSelectSpecialCategory(category ?? "")
        } else if isGroups {
            svc = ContactsViewController()
            (svc as? ContactsViewController)?.isGroup = true
            (vc as? ContactsCategoryViewController)?.filterDelegate = (svc as? ContactsViewController)
            (svc as? ContactsViewController)?.categoryDelegate = (vc as? ContactsCategoryViewController)
            (svc as? ContactsViewController)?.leftMenuDelegate = leftMenuDelegate
            (svc as? ContactsViewController)?.didSelectSpecialCategory(category ?? "")
        } else {
            svc = EmptyChatViewController()
        }
        (svc as? EmptyChatViewController)?.kind = kind
        
//        let nsvc = UINavigationController(rootViewController: svc)
        guard let splitVC = self.splitViewController else {
            print("Error: splitViewController is nil")
            return false
        }
        
        let nvc = UINavigationController(rootViewController: vc)
        let supplementaryTargetBounds = LeftMenuSplitDestinationPreparer.targetBounds(
            for: .supplementary,
            in: splitVC,
            presenter: self
        )
        let secondaryTargetBounds = LeftMenuSplitDestinationPreparer.targetBounds(
            for: .secondary,
            in: splitVC,
            presenter: self
        )
        if usesStockCompactSplit(splitVC) {
            LeftMenuSplitColumnInstaller.install(
                primary: self,
                supplementaryNavigationController: nvc,
                secondary: svc,
                in: splitVC
            )
            applySelectionPresentation(to: splitVC)
            configureRootBackGesture(
                navigationController: nvc,
                rootController: vc,
                splitViewController: splitVC
            )
            return true
        }

        SearchSectionNavigationContainerPolicy.applyTransparentSplitAppearanceIfAllowed(to: nvc, in: splitVC)
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(vc)
        LeftMenuSplitDestinationPreparer.prepare(
            nvc,
            targetBounds: supplementaryTargetBounds
        )
        LeftMenuSplitDestinationPreparer.prepare(
            svc,
            targetBounds: secondaryTargetBounds
        )
        LeftMenuSplitDestinationPreparer.perform(.columnInstallation) {
            LeftMenuSplitColumnInstaller.install(
                primary: self,
                supplementaryNavigationController: nvc,
                secondary: svc,
                in: splitVC
            )
        }
        LeftMenuSplitDestinationPreparer.prepareAttached(nvc, targetBounds: supplementaryTargetBounds)
        LeftMenuSplitDestinationPreparer.prepareAttached(svc, targetBounds: secondaryTargetBounds)
        applySelectionPresentation(to: splitVC)
        configureRootBackGesture(
            navigationController: nvc,
            rootController: vc,
            splitViewController: splitVC
        )
        return true
    }
    
    private func showOld(controller vc: BaseViewController, kind: EmptyChatViewController.Kind, isNotifications: Bool = false, isCalls: Bool = false, isContacts: Bool = false, isGroups: Bool = false, category: String? = nil, leftMenuDelegate: LeftMenuSelectRootScreenDelegate? = nil) -> Bool {
        let svc: UIViewController
        vc.resetState()
        if isNotifications {
            let listController = notificationsVc ?? NotificationsListViewController()
            notificationsVc = listController
            svc = listController
            (vc as? NotificationsCategoriesViewController)?.filterDelegate = listController
            (vc as? NotificationsCategoriesViewController)?.leftMenuDelegate = leftMenuDelegate
            listController.leftMenuDelegate = leftMenuDelegate
        } else if isCalls {
            let listController = callsVc ?? LastCallsViewController()
            callsVc = listController
            svc = listController
            if let categoriesController = vc as? CallsCategoriesViewController {
                CallsSectionCoordinator.wire(
                    categoriesController: categoriesController,
                    listController: listController,
                    leftMenuDelegate: leftMenuDelegate
                )
            }
        } else if isContacts {
            svc = ContactsViewController()
            (vc as? ContactsCategoryViewController)?.filterDelegate = (svc as? ContactsViewController)
            (svc as? ContactsViewController)?.categoryDelegate = (vc as? ContactsCategoryViewController)
            (svc as? ContactsViewController)?.leftMenuDelegate = leftMenuDelegate
            (svc as? ContactsViewController)?.didSelectSpecialCategory(category ?? "")
            
        } else if isGroups {
            svc = ContactsViewController()
            (svc as? ContactsViewController)?.isGroup = true
            (vc as? ContactsCategoryViewController)?.filterDelegate = (svc as? ContactsViewController)
            (svc as? ContactsViewController)?.categoryDelegate = (vc as? ContactsCategoryViewController)
            (svc as? ContactsViewController)?.leftMenuDelegate = leftMenuDelegate
            (svc as? ContactsViewController)?.didSelectSpecialCategory(category ?? "")
            
        } else {
            svc = EmptyChatViewController()
        }
        (svc as? EmptyChatViewController)?.kind = kind
        let nvc = UINavigationController(rootViewController: vc)
        guard let splitVC = self.splitViewController else {
            return false
        }
        let supplementaryTargetBounds = LeftMenuSplitDestinationPreparer.targetBounds(
            for: .supplementary,
            in: splitVC,
            presenter: self
        )
        let secondaryTargetBounds = LeftMenuSplitDestinationPreparer.targetBounds(
            for: .secondary,
            in: splitVC,
            presenter: self
        )
        if usesStockCompactSplit(splitVC) {
            LeftMenuSplitColumnInstaller.install(
                primary: self,
                supplementaryNavigationController: nvc,
                secondary: svc,
                in: splitVC
            )
            applySelectionPresentation(to: splitVC)
            configureRootBackGesture(
                navigationController: nvc,
                rootController: vc,
                splitViewController: splitVC
            )
            return true
        }

        SearchSectionNavigationContainerPolicy.applyTransparentSplitAppearanceIfAllowed(to: nvc, in: splitVC)
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(vc)
        LeftMenuSplitDestinationPreparer.prepare(
            nvc,
            targetBounds: supplementaryTargetBounds
        )
        LeftMenuSplitDestinationPreparer.prepare(
            svc,
            targetBounds: secondaryTargetBounds
        )
        LeftMenuSplitDestinationPreparer.perform(.columnInstallation) {
            LeftMenuSplitColumnInstaller.install(
                primary: self,
                supplementaryNavigationController: nvc,
                secondary: svc,
                in: splitVC
            )
        }
        LeftMenuSplitDestinationPreparer.prepareAttached(nvc, targetBounds: supplementaryTargetBounds)
        LeftMenuSplitDestinationPreparer.prepareAttached(svc, targetBounds: secondaryTargetBounds)
        applySelectionPresentation(to: splitVC)
        configureRootBackGesture(
            navigationController: nvc,
            rootController: vc,
            splitViewController: splitVC
        )
        return true
    }
    
    private func showSavedMessages(controller vc: BaseViewController) -> Bool {
        guard self.splitViewController != nil else {
            return false
        }
        return show(controller: vc, kind: .emptyChat)
    }

    private func savedMessagesChats() -> [LeftMenuSavedMessagesSelectionPolicy.SavedChat] {
        do {
            let realm = try WRealm.safe()
            let enabledOwners = realm
                .objects(AccountStorageItem.self)
                .filter("enabled == true")
                .sorted(byKeyPath: "order")
                .toArray()
                .compactMap(\.jid)
            let favoritesNodesByOwner = SavedMessagesAvailabilityPolicy.favoritesNodesByOwner(
                in: realm,
                enabledOwners: enabledOwners
            )
            return LeftMenuSavedMessagesSelectionPolicy.savedChats(
                enabledAccountJids: enabledOwners,
                favoritesNodesByOwner: favoritesNodesByOwner
            )
        } catch {
            DDLogDebug("LeftMenuViewController: \(#function). \(error.localizedDescription)")
            return []
        }
    }

    private func savedMessagesController() -> LastChatsViewController {
        if let vc = savedMessagesChatsVc {
            vc.leftMenuSelectRootCategoryDelegate = self
            vc.shouldShowBottomBar = false
            vc.filter.accept(.saved)
            return vc
        }

        let vc = LastChatsViewController()
        vc.shouldShowBottomBar = false
        vc.leftMenuSelectRootCategoryDelegate = self
        vc.filter.accept(.saved)
        self.savedMessagesChatsVc = vc
        return vc
    }

    private func normalChatsController() -> LastChatsViewController {
        let vc: LastChatsViewController
        if let chatsVc {
            vc = chatsVc
        } else {
            vc = LastChatsViewController()
            self.chatsVc = vc
        }

        vc.filter.accept(.chats)
        vc.leftMenuSelectRootCategoryDelegate = self
        return vc
    }

    private func cancelPendingSavedMessagesDirectActivation() {
        savedMessagesDirectActivationGeneration &+= 1
        savedMessagesCompactActivationController?
            .resetChatNavigationTransaction(cancelled: true)
        savedMessagesCompactActivationController = nil
        if let controller = savedMessagesExpandedActivationController {
            controller.resetExpandedSplitChatNavigationTransaction(
                restorePreviousDetail: true
            )
        }
        savedMessagesExpandedActivationController = nil
    }

    /// A replacement chat open must let Last Chats resolve its own expanded
    /// transaction phase. In particular, resetting a `.presenting` Saved chat
    /// here would leave the provisional secondary and `currentChatVC` owned by
    /// different routes until UIKit reports the native terminal.
    private func invalidateSavedMessagesDirectActivationForReplacementOpen(
        target: LastChatsNavigationSingleFlightCoordinator.Target
    ) {
        let expandedTransaction = savedMessagesExpandedActivationController?
            .expandedSplitChatNavigationTransaction
        if savedMessagesCompactActivationController?
                .chatNavigationSingleFlight.state?.target == target ||
            expandedTransaction?.target == target ||
            expandedTransaction?.phase == .presenting {
            return
        }
        savedMessagesDirectActivationGeneration &+= 1
        savedMessagesCompactActivationController?
            .resetChatNavigationTransaction(cancelled: true)
        savedMessagesCompactActivationController = nil
        savedMessagesExpandedActivationController = nil
    }

    private func savedMessagesDirectActivationIsCurrent(
        generation: UInt,
        chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat
    ) -> Bool {
        savedMessagesDirectActivationGeneration == generation &&
            savedMessagesChats() == [chat]
    }

    @discardableResult
    private func showSavedMessagesListAfterInvalidatedDirectActivation(
        generation: UInt
    ) -> Bool {
        guard savedMessagesDirectActivationGeneration == generation else {
            return false
        }
        let vc = savedMessagesController()
        if showSavedMessages(controller: vc) {
            previousSelectedKey = "saved"
            return true
        }
        return false
    }

    private func compactSavedMessagesNavigationController(
        root chatsController: LastChatsViewController,
        expectedSupplementary: UIViewController?
    ) -> UINavigationController? {
        if let installedNavigationController = expectedSupplementary
                as? UINavigationController,
           installedNavigationController.viewControllers.contains(where: {
               $0 === chatsController
           }) {
            return installedNavigationController
        }
        if let owningNavigationController = chatsController.navigationController {
            return owningNavigationController.viewIfLoaded?.window == nil
                ? owningNavigationController
                : nil
        }
        guard chatsController.parent == nil else {
            return nil
        }
        return UINavigationController(rootViewController: chatsController)
    }

    private func compactSavedMessagesActivationIsEligible(
        chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat,
        generation: UInt,
        chatsController: LastChatsViewController,
        navigationController: UINavigationController,
        splitViewController: UISplitViewController,
        expectedSupplementary: UIViewController?,
        expectedSupplementaryTop: UIViewController?,
        expectedSecondary: UIViewController?,
        expectedSecondaryTop: UIViewController?
    ) -> Bool {
        let currentSupplementary = splitViewController.viewController(
            for: .supplementary
        )
        let currentSupplementaryTop =
            (currentSupplementary as? UINavigationController)?
                .topViewController ?? currentSupplementary
        let currentSecondary = splitViewController.viewController(
            for: .secondary
        )
        let currentSecondaryTop = (currentSecondary as? UINavigationController)?
            .topViewController ?? currentSecondary
        let window = splitViewController.viewIfLoaded?.window

        return savedMessagesDirectActivationIsCurrent(
            generation: generation,
            chat: chat
        ) && chatNavigationRouteResolver(splitViewController) ==
            .currentNavigationPush &&
            currentSupplementary === expectedSupplementary &&
            currentSupplementaryTop === expectedSupplementaryTop &&
            currentSecondary === expectedSecondary &&
            currentSecondaryTop === expectedSecondaryTop &&
            chatsController.navigationController === navigationController &&
            navigationController.viewControllers.contains(where: {
                $0 === chatsController
            }) &&
            UIApplication.shared.applicationState == .active &&
            window != nil &&
            window?.isHidden == false &&
            (window?.alpha ?? 0) > 0 &&
            window?.isKeyWindow == true &&
            window?.windowScene?.activationState == .foregroundActive &&
            splitViewController.transitionCoordinator == nil &&
            currentSupplementary?.transitionCoordinator == nil &&
            currentSupplementaryTop?.transitionCoordinator == nil &&
            currentSecondary?.transitionCoordinator == nil &&
            currentSecondaryTop?.transitionCoordinator == nil &&
            navigationController.transitionCoordinator == nil &&
            chatsController.transitionCoordinator == nil &&
            splitViewController.presentedViewController == nil &&
            currentSupplementary?.presentedViewController == nil &&
            currentSupplementaryTop?.presentedViewController == nil &&
            currentSecondary?.presentedViewController == nil &&
            currentSecondaryTop?.presentedViewController == nil &&
            navigationController.presentedViewController == nil &&
            chatsController.presentedViewController == nil
    }

    private func completeCompactSavedMessagesInstallation(
        chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat,
        generation: UInt,
        destination: ChatViewController,
        chatsController: LastChatsViewController,
        navigationController: UINavigationController,
        splitViewController: UISplitViewController,
        secondaryController: UIViewController,
        completion: @escaping (Bool) -> Void
    ) {
        let finish: (Bool) -> Void = { [weak self, weak destination,
                                       weak chatsController,
                                       weak navigationController,
                                       weak splitViewController] didComplete in
            guard let self, let destination, let chatsController,
                  let navigationController, let splitViewController else {
                completion(false)
                return
            }
            let isInstalled = splitViewController.viewController(
                for: .supplementary
            ) === navigationController &&
                splitViewController.viewController(for: .primary) === self &&
                splitViewController.viewController(for: .secondary) ===
                    secondaryController &&
                navigationController.viewControllers.count == 2 &&
                navigationController.viewControllers.first === chatsController &&
                navigationController.topViewController === destination
            let window = splitViewController.viewIfLoaded?.window
            completion(
                didComplete &&
                    self.savedMessagesDirectActivationIsCurrent(
                        generation: generation,
                        chat: chat
                    ) &&
                    self.chatNavigationRouteResolver(splitViewController) ==
                        .currentNavigationPush &&
                    UIApplication.shared.applicationState == .active &&
                    window != nil &&
                    window?.isHidden == false &&
                    window?.isKeyWindow == true &&
                    window?.windowScene?.activationState == .foregroundActive &&
                    isInstalled
            )
        }

        if let transitionCoordinator = splitViewController.transitionCoordinator,
           transitionCoordinator.animate(
            alongsideTransition: nil,
            completion: { context in
                finish(!context.isCancelled)
            }
           ) {
            return
        }
        DispatchQueue.main.async {
            finish(true)
        }
    }

    private func installPreparedCompactSavedMessagesNavigationController(
        _ navigationController: UINavigationController,
        destination: ChatViewController,
        chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat,
        generation: UInt,
        chatsController: LastChatsViewController,
        splitViewController: UISplitViewController,
        expectedSupplementary: UIViewController?,
        expectedSecondary: UIViewController?,
        completion: @escaping (Bool) -> Void
    ) {
        let currentSupplementary = splitViewController.viewController(
            for: .supplementary
        )
        let currentSecondary = splitViewController.viewController(
            for: .secondary
        )
        let currentSupplementaryTop =
            (currentSupplementary as? UINavigationController)?
                .topViewController ?? currentSupplementary
        let currentSecondaryTop = (currentSecondary as? UINavigationController)?
            .topViewController ?? currentSecondary
        let window = splitViewController.viewIfLoaded?.window
        let reusesInstalledSupplementary =
            currentSupplementary === navigationController
        let hasInteractiveSupplementaryTransition = [
            currentSupplementary,
            currentSupplementaryTop,
            navigationController,
            destination
        ].contains { controller in
            controller?.transitionCoordinator?.isInteractive == true
        }
        guard savedMessagesDirectActivationIsCurrent(
                generation: generation,
                chat: chat
              ),
              chatNavigationRouteResolver(splitViewController) ==
                .currentNavigationPush,
              currentSupplementary === expectedSupplementary,
              currentSecondary === expectedSecondary,
              navigationController.viewControllers.count == 2,
              navigationController.viewControllers.first === chatsController,
              navigationController.topViewController === destination,
              UIApplication.shared.applicationState == .active,
              window != nil,
              window?.isHidden == false,
              (window?.alpha ?? 0) > 0,
              window?.isKeyWindow == true,
              window?.windowScene?.activationState == .foregroundActive,
              splitViewController.transitionCoordinator == nil,
              currentSecondary?.transitionCoordinator == nil,
              currentSecondaryTop?.transitionCoordinator == nil,
              (reusesInstalledSupplementary &&
                !hasInteractiveSupplementaryTransition) || (
                currentSupplementary?.transitionCoordinator == nil &&
                    currentSupplementaryTop?.transitionCoordinator == nil &&
                    navigationController.transitionCoordinator == nil &&
                    destination.transitionCoordinator == nil
              ),
              splitViewController.presentedViewController == nil,
              currentSupplementary?.presentedViewController == nil,
              currentSupplementaryTop?.presentedViewController == nil,
              currentSecondary?.presentedViewController == nil,
              currentSecondaryTop?.presentedViewController == nil,
              navigationController.presentedViewController == nil,
              destination.presentedViewController == nil else {
            completion(false)
            return
        }

        if reusesInstalledSupplementary {
            guard let currentSecondary else {
                completion(false)
                return
            }
            applySelectionPresentation(to: splitViewController)
            completeCompactSavedMessagesInstallation(
                chat: chat,
                generation: generation,
                destination: destination,
                chatsController: chatsController,
                navigationController: navigationController,
                splitViewController: splitViewController,
                secondaryController: currentSecondary,
                completion: completion
            )
            return
        }

        SearchSectionNavigationContainerPolicy
            .applyTransparentSplitAppearanceIfAllowed(
                to: navigationController,
                in: splitViewController
            )
        let emptyChatController = EmptyChatViewController()
        emptyChatController.kind = .emptyChat
        let supplementaryTargetBounds =
            LeftMenuSplitDestinationPreparer.targetBounds(
                for: .supplementary,
                in: splitViewController,
                presenter: self
            )
        let secondaryTargetBounds =
            LeftMenuSplitDestinationPreparer.targetBounds(
                for: .secondary,
                in: splitViewController,
                presenter: self
            )

        LeftMenuSplitDestinationPreparer.perform(.columnInstallation) {
            LeftMenuSplitColumnInstaller.install(
                primary: self,
                supplementaryNavigationController: navigationController,
                secondary: emptyChatController,
                in: splitViewController
            )
        }
        LeftMenuSplitDestinationPreparer.prepareAttached(
            navigationController,
            targetBounds: supplementaryTargetBounds
        )
        LeftMenuSplitDestinationPreparer.prepareAttached(
            emptyChatController,
            targetBounds: secondaryTargetBounds
        )
        applySelectionPresentation(to: splitViewController)
        completeCompactSavedMessagesInstallation(
            chat: chat,
            generation: generation,
            destination: destination,
            chatsController: chatsController,
            navigationController: navigationController,
            splitViewController: splitViewController,
            secondaryController: emptyChatController,
            completion: completion
        )
    }

    private func compactSavedMessagesActivationContext(
        for chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat,
        chatsController: LastChatsViewController,
        generation: UInt
    ) -> LastChatsCompactActivationContext? {
        guard let splitViewController else {
            return nil
        }
        let expectedSupplementary = splitViewController.viewController(
            for: .supplementary
        )
        let expectedSecondary = splitViewController.viewController(
            for: .secondary
        )
        let expectedSupplementaryTop =
            (expectedSupplementary as? UINavigationController)?
                .topViewController ?? expectedSupplementary
        let expectedSecondaryTop = (expectedSecondary as? UINavigationController)?
            .topViewController ?? expectedSecondary
        guard let navigationController =
                compactSavedMessagesNavigationController(
                    root: chatsController,
                    expectedSupplementary: expectedSupplementary
                ) else {
            return nil
        }
        let expectedNavigationStackIdentifiers = navigationController
            .viewControllers
            .map(ObjectIdentifier.init)

        let validateBeforePush: () -> Bool = {
            [weak self, weak chatsController, weak navigationController,
             weak splitViewController] in
            guard let self, let chatsController, let navigationController,
                  let splitViewController else {
                return false
            }
            return navigationController.viewControllers
                .map(ObjectIdentifier.init) ==
                    expectedNavigationStackIdentifiers &&
                self.compactSavedMessagesActivationIsEligible(
                chat: chat,
                generation: generation,
                chatsController: chatsController,
                navigationController: navigationController,
                splitViewController: splitViewController,
                expectedSupplementary: expectedSupplementary,
                expectedSupplementaryTop: expectedSupplementaryTop,
                expectedSecondary: expectedSecondary,
                expectedSecondaryTop: expectedSecondaryTop
            )
        }
        return LastChatsCompactActivationContext(
            navigationController: navigationController,
            validateBeforePush: validateBeforePush,
            prepareNavigationControllerForPush: {
                [weak chatsController, weak navigationController] in
                guard validateBeforePush(), let chatsController,
                      let navigationController else {
                    return false
                }
                navigationController.setViewControllers(
                    [chatsController],
                    animated: false
                )
                return navigationController.topViewController === chatsController
            },
            installPreparedNavigationController: {
                [weak self, weak chatsController, weak navigationController,
                 weak splitViewController] destination, completion in
                DispatchQueue.main.async {
                    guard let self, let chatsController,
                          let navigationController,
                          let splitViewController else {
                        completion(false)
                        return
                    }
                    self.installPreparedCompactSavedMessagesNavigationController(
                        navigationController,
                        destination: destination,
                        chat: chat,
                        generation: generation,
                        chatsController: chatsController,
                        splitViewController: splitViewController,
                        expectedSupplementary: expectedSupplementary,
                        expectedSecondary: expectedSecondary,
                        completion: completion
                    )
                }
            },
            fallback: { [weak self, weak chatsController] in
                DispatchQueue.main.async {
                    guard let self,
                          self.savedMessagesDirectActivationGeneration ==
                            generation else {
                        return
                    }
                    chatsController?.resetChatNavigationTransaction(
                        cancelled: true
                    )
                    self.savedMessagesCompactActivationController = nil
                    self
                        .showSavedMessagesListAfterInvalidatedDirectActivation(
                            generation: generation
                        )
                }
            }
        )
    }

    private func openSavedMessagesChatInCompactActivation(
        _ chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat,
        chatsController: LastChatsViewController,
        generation: UInt
    ) -> Bool {
        guard let activationContext = compactSavedMessagesActivationContext(
            for: chat,
            chatsController: chatsController,
            generation: generation
        ) else {
            return showSavedMessagesListAfterInvalidatedDirectActivation(
                generation: generation
            )
        }
        savedMessagesCompactActivationController = chatsController
        return chatsController.stackNewChatForCompactActivation(
            owner: chat.owner,
            jid: chat.jid,
            conversationType: .saved,
            activationContext: activationContext,
            configure: nil
        )
    }

    private func openSavedMessagesChatDirectly(
        _ chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat,
        generation: UInt
    ) -> Bool {
        let chatsController = normalChatsController()
        reconcileDetachedExpandedChatState(in: chatsController)
        if let activationContext = expandedSplitChatActivationContext(
            for: chatsController,
            additionalValidation: { [weak self] in
                self?.savedMessagesDirectActivationIsCurrent(
                    generation: generation,
                    chat: chat
                ) ?? false
            },
            additionalValidationFailure: { [weak self, weak chatsController] in
                DispatchQueue.main.async {
                    guard let self,
                          self.savedMessagesDirectActivationGeneration ==
                            generation else {
                        return
                    }
                    chatsController?
                        .resetExpandedSplitChatNavigationTransaction(
                            restorePreviousDetail: true
                        )
                    self.savedMessagesExpandedActivationController = nil
                    self
                        .showSavedMessagesListAfterInvalidatedDirectActivation(
                            generation: generation
                        )
                }
            }
        ) {
            savedMessagesExpandedActivationController = chatsController
            return chatsController.stackNewChatForExpandedSplitActivation(
                owner: chat.owner,
                jid: chat.jid,
                conversationType: .saved,
                openMessageRequest: nil,
                navigationSource: .standard,
                activationContext: activationContext,
                configure: nil
            )
        }

        return openSavedMessagesChatInCompactActivation(
            chat,
            chatsController: chatsController,
            generation: generation
        )
    }

    /// Root replacement can remove the expanded detail without going through
    /// Last Chats. Drop only transaction/current-chat state that no longer
    /// describes the installed secondary before starting the Saved route.
    private func reconcileDetachedExpandedChatState(
        in chatsController: LastChatsViewController
    ) {
        guard let splitViewController,
              chatNavigationRouteResolver(splitViewController) ==
                .splitDetailReplacement else {
            return
        }
        let secondary = splitViewController.viewController(for: .secondary)
        let secondaryTop = (secondary as? UINavigationController)?
            .topViewController ?? secondary
        if let transaction = chatsController
                .expandedSplitChatNavigationTransaction,
           transaction.destination !== secondaryTop {
            let shouldReset: Bool
            switch transaction.phase {
            case .preparing, .waitingForEligibility:
                shouldReset = !isInstalledChatListController(chatsController)
            case .presented:
                shouldReset = true
            case .presenting:
                shouldReset = false
            }
            if shouldReset {
                chatsController.resetExpandedSplitChatNavigationTransaction(
                    restorePreviousDetail: false
                )
            }
        }
        if let currentChat = chatsController.currentChatVC,
           currentChat !== secondaryTop {
            chatsController.currentChatVC = nil
            if chatsController.playerViewToolbar.delegate === currentChat {
                chatsController.playerViewToolbar.delegate = nil
            }
        }
    }

    @discardableResult
    private func revealPresentedSavedMessagesChat(
        _ chatController: ChatViewController
    ) -> Bool {
        guard let splitViewController else {
            return false
        }
        if chatNavigationRouteResolver(splitViewController) ==
            .splitDetailReplacement {
            let secondary = splitViewController.viewController(for: .secondary)
            let secondaryTop = (secondary as? UINavigationController)?
                .topViewController ?? secondary
            guard secondaryTop === chatController else {
                return false
            }
            splitViewController.show(.secondary)
            splitViewController.hide(.primary)
            return true
        }
        guard let navigationController = chatController.navigationController,
              navigationController.topViewController === chatController,
              splitViewController.viewController(for: .supplementary) ===
                navigationController else {
            return false
        }
        applySelectionPresentation(to: splitViewController)
        return true
    }

    private func coalesceSavedMessagesDirectActivation(
        _ chat: LeftMenuSavedMessagesSelectionPolicy.SavedChat
    ) -> Bool {
        let target = LastChatsNavigationSingleFlightCoordinator.Target(
            owner: chat.owner,
            jid: chat.jid,
            conversationType: .saved
        )
        if let controller = savedMessagesCompactActivationController,
           let state = controller.chatNavigationSingleFlight.state,
           state.target == target {
            if state.phase == .presented {
                guard let destination = controller.currentChatVC else {
                    return false
                }
                guard revealPresentedSavedMessagesChat(destination) else {
                    controller.currentChatVC = nil
                    if controller.playerViewToolbar.delegate === destination {
                        controller.playerViewToolbar.delegate = nil
                    }
                    controller.resetChatNavigationTransaction(cancelled: true)
                    savedMessagesCompactActivationController = nil
                    return false
                }
                return true
            }
            return true
        }
        if let controller = savedMessagesExpandedActivationController,
           let transaction = controller.expandedSplitChatNavigationTransaction,
           transaction.target == target {
            if transaction.phase == .waitingForEligibility {
                return false
            }
            if transaction.phase == .presented {
                return revealPresentedSavedMessagesChat(
                    transaction.destination
                )
            }
            return true
        }
        guard let destination = chatsVc?.currentChatVC,
              destination.owner == chat.owner,
              destination.jid == chat.jid,
              destination.conversationType == .saved else {
            return false
        }
        guard revealPresentedSavedMessagesChat(destination) else {
            chatsVc?.currentChatVC = nil
            if chatsVc?.playerViewToolbar.delegate === destination {
                chatsVc?.playerViewToolbar.delegate = nil
            }
            chatsVc?.resetChatNavigationTransaction(cancelled: true)
            return false
        }
        return true
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let key = self.datasource[indexPath.section][indexPath.row].key
        if key == LeftMenuPremiumContent.key {
            tableView.deselectRow(at: indexPath, animated: true)
            presentPremiumPurchase()
            return
        }
        if key == "settings" {
            chatsVc?.cancelPendingRootChatActivation()
            let vc = SettingsViewController()
            vc.jid = AccountManager.shared.users.first?.jid ?? ""
            vc.owner = AccountManager.shared.users.first?.jid ?? ""
            showModal(vc, parent: self, dismissalHandler: makeModalDismissalRecoveryHandler())
            revealSelectedContentColumn()
        } else {
            let category = self.datasource[indexPath.section][indexPath.row].category
            self.didSelectRootScreenBy(key: key, category: category)
        }
    }
}

extension LeftMenuViewController: LeftMenuSelectRootScreenDelegate {
    
    @discardableResult
    func didSelectRootScreenBy(key: String, category: String? = nil) -> Bool {
        chatsVc?.cancelPendingRootChatActivation()
        if key != "saved" {
            cancelPendingSavedMessagesDirectActivation()
        }
        if self.previousSelectedKey == key, key != "saved", category == nil {
            revealSelectedContentColumn()
            return true
        }
        var didPresent = false
        switch key {
            case "chat":
                if let vc = self.chatsVc {
                    vc.filter.accept(.chats)
                    didPresent = self.show(controller: vc, kind: .emptyChat)
                    vc.leftMenuSelectRootCategoryDelegate = self
                  
                } else {
                    let vc = LastChatsViewController()
                    self.chatsVc = vc
                    didPresent = self.show(controller: vc, kind: .emptyChat)
                    vc.leftMenuSelectRootCategoryDelegate = self
                    
                }
            case "calls":
                if self.chatsVc?.filter.value == .unread {
                    self.chatsVc?.filter.accept(.chats)
                }
                if self.archivedVc?.filter.value == .unread {
                    self.archivedVc?.filter.accept(.archived)
                }
                if usesRegularCategorySplit() {
                    let listController = self.callsVc ?? LastCallsViewController()
                    let categoriesController = self.callsCategoriesVc ?? CallsCategoriesViewController()
                    self.callsVc = listController
                    self.callsCategoriesVc = categoriesController
                    CallsSectionCoordinator.wire(
                        categoriesController: categoriesController,
                        listController: listController,
                        leftMenuDelegate: self
                    )
                    didPresent = self.show(controller: categoriesController, kind: .emptyCall, isCalls: true, leftMenuDelegate: self)
                } else {
                    if let vc = self.callsVc {
                        vc.leftMenuDelegate = self
                        didPresent = self.show(controller: vc, kind: .emptyCall)
                    } else {
                        let vc = LastCallsViewController()
                        vc.leftMenuDelegate = self
                        self.callsVc = vc
                        didPresent = self.show(controller: vc, kind: .emptyCall)
                    }
                }
            case "mentions":
                if self.chatsVc?.filter.value == .unread {
                    self.chatsVc?.filter.accept(.chats)
                }
                if self.archivedVc?.filter.value == .unread {
                    self.archivedVc?.filter.accept(.archived)
                }
                if let vc = self.notificationsVc {
                    vc.leftMenuDelegate = self
                    didPresent = self.show(controller: vc, kind: .emptyChat)
                } else {
                    let vc = NotificationsListViewController()
                    vc.leftMenuDelegate = self
                    self.notificationsVc = vc
                    didPresent = self.show(controller: vc, kind: .emptyChat)
                }
            case "notifications":
                if self.chatsVc?.filter.value == .unread {
                    self.chatsVc?.filter.accept(.chats)
                }
                if self.archivedVc?.filter.value == .unread {
                    self.archivedVc?.filter.accept(.archived)
                }
                if usesRegularCategorySplit() {
                    if let vc = self.notificationsCategoriesVc {
                        vc.leftMenuDelegate = self
                        didPresent = self.show(controller: vc, kind: .emptyChat, isNotifications: true, leftMenuDelegate: self)
                    } else {
                        let vc = NotificationsCategoriesViewController()
                        vc.leftMenuDelegate = self
                        self.notificationsCategoriesVc = vc
                        didPresent = self.show(controller: vc, kind: .emptyChat, isNotifications: true, leftMenuDelegate: self)
                    }
                } else {
                    if let vc = self.notificationsVc {
                        vc.leftMenuDelegate = self
                        didPresent = self.show(controller: vc, kind: .emptyChat)
                    } else {
                        let vc = NotificationsListViewController()
                        vc.leftMenuDelegate = self
                        self.notificationsVc = vc
                        didPresent = self.show(controller: vc, kind: .emptyChat)
                    }
                }
                
            case "contacts":
                if self.chatsVc?.filter.value == .unread {
                    self.chatsVc?.filter.accept(.chats)
                }
                if self.archivedVc?.filter.value == .unread {
                    self.archivedVc?.filter.accept(.archived)
                }
                if usesRegularCategorySplit() {
                    if let vc = self.contactsCategoriesVc {
                        vc.leftMenuDelegate = self
                        didPresent = self.show(controller: vc, kind: .emptyChat, isContacts: true, category: category, leftMenuDelegate: self)
                    } else {
                        let vc = ContactsCategoryViewController()
                        self.contactsCategoriesVc = vc
                        vc.leftMenuDelegate = self
                        didPresent = self.show(controller: vc, kind: .emptyChat, isContacts: true, category: category, leftMenuDelegate: self)
                    }
                } else {
                    if let vc = self.contactsVc {
                        vc.leftMenuDelegate = self
                        if let category {
                            vc.selectSpecialCategory(category)
                        }
                        didPresent = self.show(controller: vc, kind: .emptyChat, category: category, leftMenuDelegate: self)
                    } else {
                        let vc = ContactsViewController()
                        vc.leftMenuDelegate = self
                        if let category {
                            vc.didSelectSpecialCategory(category)
                        }
                        self.contactsVc = vc
                        didPresent = self.show(controller: vc, kind: .emptyChat, category: category, leftMenuDelegate: self)
                    }
                }
            case "groups":
                if self.chatsVc?.filter.value == .unread {
                    self.chatsVc?.filter.accept(.chats)
                }
                if self.archivedVc?.filter.value == .unread {
                    self.archivedVc?.filter.accept(.archived)
                }
                if usesRegularCategorySplit() {
                    if let vc = self.groupsCategoriesVc {
                        vc.leftMenuDelegate = self
                        didPresent = self.show(controller: vc, kind: .emptyChat, isGroups: true, category: category, leftMenuDelegate: self)
                    } else {
                        let vc = ContactsCategoryViewController()
                        vc.isGroup = true
                        vc.leftMenuDelegate = self
                        self.groupsCategoriesVc = vc
                        didPresent = self.show(controller: vc, kind: .emptyChat, isGroups: true, category: category, leftMenuDelegate: self)
                    }
                } else {
                    if let vc = self.groupsVc {
                        vc.leftMenuDelegate = self
                        if let category {
                            vc.selectSpecialCategory(category)
                        }
                        didPresent = self.show(controller: vc, kind: .emptyChat, category: category, leftMenuDelegate: self)
                    } else {
                        let vc = ContactsViewController()
                        vc.isGroup = true
                        vc.leftMenuDelegate = self
                        if let category {
                            vc.didSelectSpecialCategory(category)
                        }
                        self.groupsVc = vc
                        didPresent = self.show(controller: vc, kind: .emptyChat, category: category, leftMenuDelegate: self)
                    }
                }
            case "archive":
                if let vc = self.archivedVc {
                    vc.filter.accept(.archived)
                    vc.leftMenuSelectRootCategoryDelegate = self
                    didPresent = self.show(controller: vc, kind: .emptyChat)
                } else {
                    let vc = LastChatsViewController()
                    vc.shouldShowBottomBar = false
                    vc.leftMenuSelectRootCategoryDelegate = self
                    vc.filter.accept(.archived)
                    self.archivedVc = vc
                    didPresent = self.show(controller: vc, kind: .emptyChat)
//                    self.showEmptyDetail(for: .emptyChat)
                }
            case "saved":
                if self.chatsVc?.filter.value == .unread {
                    self.chatsVc?.filter.accept(.chats)
                }
                if self.archivedVc?.filter.value == .unread {
                    self.archivedVc?.filter.accept(.archived)
                }
                let decision = LeftMenuSavedMessagesSelectionPolicy.decision(
                    availableChats: savedMessagesChats()
                )

                switch decision {
                case .showSavedList:
                    cancelPendingSavedMessagesDirectActivation()
                    let vc = savedMessagesController()
                    didPresent = self.showSavedMessages(controller: vc)
                case .openChatDirectly(let chat):
                    if coalesceSavedMessagesDirectActivation(chat) {
                        didPresent = true
                    } else {
                        cancelPendingSavedMessagesDirectActivation()
                        didPresent = openSavedMessagesChatDirectly(
                            chat,
                            generation: savedMessagesDirectActivationGeneration
                        )
                    }
                }
            default:
                break
        }

        if didPresent {
            self.previousSelectedKey = key
        }
        return didPresent
    }
    
    @discardableResult
    func selectRootScreenAndCategory(screen key: String, category: String?) -> Bool {
        self.didSelectRootScreenBy(key: key, category: category)
    }

    func openSearchNotification(_ hit: NotificationSearchHit) -> Bool {
        guard didSelectRootScreenBy(key: "notifications"), let list = notificationsVc else { return false }
        notificationsCategoriesVc?.selectFilter(.all, animated: false, notify: false)
        return list.openSearchNotification(hit)
    }

    private func isInstalledChatListController(
        _ controller: LastChatsViewController
    ) -> Bool {
        guard let supplementary = splitViewController?.viewController(
            for: .supplementary
        ) else {
            return false
        }
        if supplementary === controller {
            return true
        }
        guard let navigationController = supplementary as? UINavigationController else {
            return false
        }
        return navigationController.topViewController === controller
    }

    private func expandedSplitChatActivationContext(
        for controller: LastChatsViewController,
        additionalValidation: (() -> Bool)? = nil,
        additionalValidationFailure: (() -> Void)? = nil
    ) -> LastChatsExpandedSplitActivationContext? {
        guard let splitVC = splitViewController,
              chatNavigationRouteResolver(splitVC) == .splitDetailReplacement else {
            return nil
        }

        let expectedSupplementary = splitVC.viewController(for: .supplementary)
        let expectedSupplementaryTop =
            (expectedSupplementary as? UINavigationController)?.topViewController
                ?? expectedSupplementary
        let expectedSupplementaryIdentifier = expectedSupplementary
            .map(ObjectIdentifier.init)
        let expectedSupplementaryTopIdentifier = expectedSupplementaryTop
            .map(ObjectIdentifier.init)
        let installedNavigationController = expectedSupplementary as? UINavigationController
        let reusesInstalledNavigationController = installedNavigationController?
            .viewControllers
            .contains(where: { $0 === controller }) == true
        var didReportAdditionalValidationFailure = false
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(controller)
        LeftMenuSplitDestinationPreparer.prepare(
            controller,
            targetBounds: LeftMenuSplitDestinationPreparer.targetBounds(
                for: .supplementary,
                in: splitVC,
                presenter: self
            )
        )

        let reportAdditionalValidationFailure: () -> Void = {
            guard !didReportAdditionalValidationFailure else {
                return
            }
            didReportAdditionalValidationFailure = true
            additionalValidationFailure?()
        }
        let validate: () -> Bool = { [weak self, weak splitVC, weak controller] in
            guard let self, let splitVC, let controller else {
                return false
            }
            guard self.chatNavigationRouteResolver(splitVC) ==
                    .splitDetailReplacement else {
                reportAdditionalValidationFailure()
                return false
            }
            guard additionalValidation?() ?? true else {
                reportAdditionalValidationFailure()
                return false
            }
            let currentSupplementary = splitVC.viewController(for: .supplementary)
            let currentSupplementaryIdentifier = currentSupplementary
                .map(ObjectIdentifier.init)
            let currentTop = (currentSupplementary as? UINavigationController)?
                .topViewController ?? currentSupplementary
            let currentTopIdentifier = currentTop.map(ObjectIdentifier.init)
            let window = splitVC.viewIfLoaded?.window
            return currentSupplementaryIdentifier == expectedSupplementaryIdentifier &&
                currentTopIdentifier == expectedSupplementaryTopIdentifier &&
                UIApplication.shared.applicationState == .active &&
                window != nil &&
                window?.isHidden == false &&
                (window?.alpha ?? 0) > 0 &&
                window?.isKeyWindow == true &&
                window?.windowScene?.activationState == .foregroundActive &&
                splitVC.transitionCoordinator == nil &&
                currentSupplementary?.transitionCoordinator == nil &&
                currentTop?.transitionCoordinator == nil &&
                controller.transitionCoordinator == nil &&
                splitVC.presentedViewController == nil &&
                currentSupplementary?.presentedViewController == nil &&
                currentTop?.presentedViewController == nil &&
                controller.presentedViewController == nil
        }

        let commit: () -> Bool = {
            [weak self, weak splitVC, weak controller] in
            guard let self,
                  let splitVC,
                  let controller,
                  validate() else {
                return false
            }
            let currentSupplementary = splitVC.viewController(for: .supplementary)
            let preparedNavigationController: UINavigationController
            if reusesInstalledNavigationController,
               let installedNavigationController = currentSupplementary
                    as? UINavigationController {
                preparedNavigationController = installedNavigationController
            } else if let owningNavigationController = controller.navigationController,
                      owningNavigationController.viewControllers.contains(where: {
                        $0 === controller
                      }) {
                guard owningNavigationController.viewIfLoaded?.window == nil else {
                    return false
                }
                preparedNavigationController = owningNavigationController
            } else {
                preparedNavigationController = UINavigationController(
                    rootViewController: controller
                )
            }
            SearchSectionNavigationContainerPolicy
                .applyTransparentSplitAppearanceIfAllowed(
                    to: preparedNavigationController,
                    in: splitVC
                )
            LeftMenuSplitDestinationPreparer.performWithoutAnimations {
                if let index = preparedNavigationController.viewControllers
                    .firstIndex(where: { $0 === controller }) {
                    preparedNavigationController.setViewControllers(
                        Array(preparedNavigationController.viewControllers.prefix(index + 1)),
                        animated: false
                    )
                }
                if !reusesInstalledNavigationController {
                    splitVC.setViewController(
                        preparedNavigationController,
                        for: .supplementary
                    )
                }
                self.applySelectionPresentation(to: splitVC)
                splitVC.view.setNeedsLayout()
                splitVC.view.layoutIfNeeded()
            }
            LeftMenuSplitDestinationPreparer.prepareAttached(
                preparedNavigationController,
                targetBounds: preparedNavigationController.view.bounds
            )
            return self.isInstalledChatListController(controller)
        }
        let validateAfterPresentation: ((ChatViewController) -> Bool)?
        if additionalValidation != nil || additionalValidationFailure != nil {
            validateAfterPresentation = { [weak self, weak splitVC] _ in
                guard let self, let splitVC,
                      self.chatNavigationRouteResolver(splitVC) ==
                        .splitDetailReplacement else {
                    return false
                }
                return additionalValidation?() ?? true
            }
        } else {
            validateAfterPresentation = nil
        }
        let validationFailure: (() -> Void)? =
            additionalValidationFailure == nil
                ? nil
                : reportAdditionalValidationFailure

        return LastChatsExpandedSplitActivationContext(
            splitViewController: splitVC,
            presentationPresenter: splitVC,
            expectedSupplementaryContainerIdentifier:
                expectedSupplementaryIdentifier,
            expectedSupplementaryTopViewControllerIdentifier:
                expectedSupplementaryTopIdentifier,
            validate: validate,
            commit: commit,
            validateAfterPresentation: validateAfterPresentation,
            validationFailure: validationFailure
        )
    }
    
    @discardableResult
    func openChatlistWithChat(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        openMessageRequest: ChatOpenMessageRequest?,
        navigationSource: ChatOpenNavigationSource,
        configure: ((ChatViewController?) -> Void)?
    ) -> Bool {
        let target = LastChatsNavigationSingleFlightCoordinator.Target(
            owner: owner,
            jid: jid,
            conversationType: conversationType
        )
        chatsVc?.cancelPendingRootChatActivation()
        invalidateSavedMessagesDirectActivationForReplacementOpen(
            target: target
        )
        if let compactSavedController =
                savedMessagesCompactActivationController,
           compactSavedController.chatNavigationSingleFlight.state?.target ==
                target {
            return compactSavedController.stackNewChat(
                owner: owner,
                jid: jid,
                conversationType: conversationType,
                openMessageRequest: openMessageRequest,
                navigationSource: navigationSource,
                configure: configure
            )
        }
        self.previousSelectedKey = nil
        let vc: LastChatsViewController
        if let chatsVc {
            vc = chatsVc
        } else {
            vc = LastChatsViewController()
            chatsVc = vc
        }
        vc.filter.accept(.chats)
        vc.leftMenuSelectRootCategoryDelegate = self

        // A notification stays pending until the visible chat confirms its
        // first stable frame. Its retry must reach the existing compact stack
        // without replacing the list's navigation controller underneath it.
        if navigationSource == .notification,
           vc.chatNavigationSingleFlight.state != nil,
           let splitViewController,
           chatNavigationRouteResolver(splitViewController) == .currentNavigationPush,
           let navigationController = vc.navigationController,
           splitViewController.viewController(for: .supplementary) === navigationController,
           navigationController.viewControllers.first === vc,
           navigationController.topViewController is ChatViewController {
            self.previousSelectedKey = "chat"
            return vc.stackNewChat(
                owner: owner,
                jid: jid,
                conversationType: conversationType,
                openMessageRequest: openMessageRequest,
                navigationSource: navigationSource,
                configure: configure
            )
        }

        if let activationContext = expandedSplitChatActivationContext(for: vc) {
            self.previousSelectedKey = "chat"
            return vc.stackNewChatForExpandedSplitActivation(
                owner: owner,
                jid: jid,
                conversationType: conversationType,
                openMessageRequest: openMessageRequest,
                navigationSource: navigationSource,
                activationContext: activationContext,
                configure: configure
            )
        }

        if isInstalledChatListController(vc) {
            self.previousSelectedKey = "chat"
            _ = revealSelectedContentColumn()
        } else if self.show(controller: vc, kind: .emptyChat) {
            self.previousSelectedKey = "chat"
        } else {
            return false
        }
        let expectedNavigationController = vc.navigationController
        if vc.deferRootChatActivationIfNeeded(target: target, activate: {
            [weak self, weak vc, weak expectedNavigationController] in
            guard let self, let vc, let expectedNavigationController,
                  self.previousSelectedKey == "chat",
                  self.isInstalledChatListController(vc),
                  vc.navigationController === expectedNavigationController else { return }
            _ = vc.stackNewChat(
                owner: owner,
                jid: jid,
                conversationType: conversationType,
                openMessageRequest: openMessageRequest,
                navigationSource: navigationSource,
                configure: configure
            )
        }) {
            return LastChatsChatOpenAcknowledgementPolicy.shouldAcknowledge(
                navigationSource: navigationSource,
                request: openMessageRequest,
                isStableVisibleDestination: false,
                hasStableTargetAcknowledgement: false
            )
        }
        return vc.stackNewChat(
            owner: owner,
            jid: jid,
            conversationType: conversationType,
            openMessageRequest: openMessageRequest,
            navigationSource: navigationSource,
            configure: configure
        )
    }
}

protocol LeftMenuSelectRootScreenDelegate: AnyObject {
    func openSearchNotification(_ hit: NotificationSearchHit) -> Bool
    @discardableResult
    func selectRootScreenAndCategory(screen key: String, category: String?) -> Bool
    @discardableResult
    func openChatlistWithChat(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        openMessageRequest: ChatOpenMessageRequest?,
        navigationSource: ChatOpenNavigationSource,
        configure: ((ChatViewController?) -> Void)?
    ) -> Bool
}

extension LeftMenuSelectRootScreenDelegate {
    func openSearchNotification(_ hit: NotificationSearchHit) -> Bool { false }

    func openChatlistWithChat(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        configure: ((ChatViewController?) -> Void)?
    ) {
        _ = openChatlistWithChat(
            owner: owner,
            jid: jid,
            conversationType: conversationType,
            openMessageRequest: nil,
            navigationSource: .standard,
            configure: configure
        )
    }

    @discardableResult
    func openChatlistWithChat(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        openMessageRequest: ChatOpenMessageRequest?,
        configure: ((ChatViewController?) -> Void)?
    ) -> Bool {
        openChatlistWithChat(
            owner: owner,
            jid: jid,
            conversationType: conversationType,
            openMessageRequest: openMessageRequest,
            navigationSource: openMessageRequest?.source == .pushNotification
                ? .notification
                : .standard,
            configure: configure
        )
    }
}
