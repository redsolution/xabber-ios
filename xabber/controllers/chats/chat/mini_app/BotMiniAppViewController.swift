import UIKit
import WebKit
import SafariServices
import XMPPFramework

enum BotMiniAppPresentationPolicy {
    struct Context {
        var expectedScene: String
        var actualScene: String?
        var isForeground: Bool
        var accountMatches: Bool
        var botEligible: Bool
        var isCurrent: Bool
        var isPresenting: Bool
    }

    static func canPresent(_ context: Context) -> Bool {
        !context.expectedScene.isEmpty && context.actualScene == context.expectedScene &&
            context.isForeground && context.accountMatches && context.botEligible &&
            context.isCurrent && !context.isPresenting
    }

    static func canKeepSession(accountEnabled: Bool, botBlocked: Bool, botEligible: Bool) -> Bool {
        accountEnabled && !botBlocked && botEligible
    }
}

enum BotMiniAppAccess {
    static func storageAllowed(identity: BotMiniAppSession.Identity, approved: Bool,
                               bindings: MiniAppOriginBindings) -> Bool {
        approved && bindings.acceptFirstOrigin(identity)
    }
}

enum BotMiniAppPresenter {
    enum Result {
        case presented
        case unavailable
        case unsupportedMethod
    }

    /// The descriptor and action must already have been authenticated and
    /// correlated by the caller. This is the final presentation-time check.
    static func present(_ descriptor: BotWebAppLaunch.Descriptor, from chat: ChatViewController,
                        account: Account, owner: String, bot: String, sceneID: String,
                        appID: String? = nil, requiresConfirmation: Bool, isCurrent: @escaping () -> Bool,
                        accessApproved: Bool? = nil,
                        completion: @escaping (Result) -> Void) {
        let scopeIsCurrent: () -> Bool = { [weak chat] in
            guard let chat else { return false }
            return chat.owner == owner && XMPPJID(string: chat.jid)?.bare == bot &&
                chat.conversationType == .regular && isCurrent()
        }
        present(descriptor, from: chat as UIViewController, account: account, owner: owner,
                bot: bot, sceneID: sceneID, appID: appID, requiresConfirmation: requiresConfirmation,
                displayName: chat.titleLabel.text, isCurrent: scopeIsCurrent,
                accessApproved: accessApproved, completion: completion)
    }

    static func present(_ descriptor: BotWebAppLaunch.Descriptor, from presenter: UIViewController,
                        account: Account, owner: String, bot: String, sceneID: String,
                        appID: String? = nil, requiresConfirmation: Bool, displayName: String?,
                        isCurrent: @escaping () -> Bool, accessApproved: Bool? = nil,
                        completion: @escaping (Result) -> Void) {
        guard Thread.isMainThread, let url = descriptor.request.url,
              let bare = XMPPJID(string: bot)?.bare, bare == bot,
              let realm = try? WRealm.safe() else {
            completion(.unavailable)
            return
        }
        let scene = presenter.viewIfLoaded?.window?.windowScene
        let botEligible = realm.object(ofType: BlockStorageItem.self, forPrimaryKey: [bot, owner].prp()) == nil &&
            BotCatalogStore(owner: owner).snapshot(jid: bot, realm: realm)?.isBot == true
        let context = BotMiniAppPresentationPolicy.Context(
            expectedScene: sceneID, actualScene: scene?.session.persistentIdentifier,
            isForeground: scene?.activationState == .foregroundActive,
            accountMatches: AccountManager.shared.find(for: owner) === account,
            botEligible: botEligible, isCurrent: isCurrent(), isPresenting: presenter.presentedViewController != nil)
        guard BotMiniAppPresentationPolicy.canPresent(context),
              let identity = BotMiniAppSession.Identity(owner: owner, bot: bot, appID: requiresConfirmation ? nil : appID, url: url, sceneID: sceneID) else {
            completion(.unavailable)
            return
        }
        if requiresConfirmation {
            YesNoPresenter().present(in: presenter,
                title: L10n.text("open_this_link", fallback: "Open this link?"),
                message: identity.origin.host,
                yesText: L10n.text("common__action__open", fallback: "Open"),
                noText: L10n.text("common__action__cancel", fallback: "Cancel"),
                animated: true, confirmAfterDismissal: true) { approved in
                    guard approved else { completion(.unavailable); return }
                    present(descriptor, from: presenter, account: account, owner: owner, bot: bot,
                            sceneID: sceneID, appID: nil, requiresConfirmation: false,
                            displayName: displayName, isCurrent: isCurrent,
                            accessApproved: false, completion: completion)
                }
            return
        }
        if identity.appID != nil, accessApproved == nil {
            let message = L10n.format("mini_app_access_message",
                fallback: "Allow %@ on %@ to send data to its bot, open chats and access app storage? Saved data may be unavailable if the website changed.",
                arguments: [bot, identity.origin.host])
            let alert = UIAlertController(title: L10n.text("mini_app_access_title", fallback: "Mini app access"),
                                          message: message, preferredStyle: .alert)
            let resolve: (Bool) -> Void = { [weak alert, weak presenter, weak account] approved in
                guard let alert, let presenter, let account else { completion(.unavailable); return }
                alert.dismiss(animated: true) {
                    present(descriptor, from: presenter, account: account, owner: owner, bot: bot,
                            sceneID: sceneID, appID: appID, requiresConfirmation: false,
                            displayName: displayName, isCurrent: isCurrent, accessApproved: approved, completion: completion)
                }
            }
            alert.addAction(UIAlertAction(title: L10n.text("mini_app_access_deny", fallback: "Open without access"), style: .cancel) { _ in resolve(false) })
            alert.addAction(UIAlertAction(title: L10n.text("mini_app_access_allow", fallback: "Allow"), style: .default) { _ in resolve(true) })
            presenter.present(alert, animated: true)
            return
        }
        let approved = accessApproved == true
        let storageAllowed = BotMiniAppAccess.storageAllowed(identity: identity, approved: approved, bindings: MiniAppOriginBindings())
        let sessionIsCurrent: () -> Bool = { [weak scene, weak account] in
            guard let scene, let account, scene.activationState == .foregroundActive,
                  scene.session.persistentIdentifier == sceneID,
                  AccountManager.shared.find(for: owner) === account,
                  let realm = try? WRealm.safe() else { return false }
            return BotMiniAppPresentationPolicy.canKeepSession(
                accountEnabled: realm.object(ofType: AccountStorageItem.self, forPrimaryKey: owner)?.enabled == true,
                botBlocked: realm.object(ofType: BlockStorageItem.self, forPrimaryKey: [bot, owner].prp()) != nil,
                botEligible: BotCatalogStore(owner: owner).snapshot(jid: bot, realm: realm)?.isBot == true)
        }
        let contactName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = descriptor.displayName ?? BotMiniAppCommandSelection.localizedName(
            in: BotCatalogStore(owner: owner).snapshot(jid: bot, realm: realm),
            appID: identity.appID, languageTag: LocalizationRuntime.shared.context.locale.identifier)
            ?? contactName.flatMap { $0.isEmpty ? nil : $0 } ?? bot
        guard let controller = BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
                                                        request: descriptor.request, title: appName,
                                                        closeTitle: L10n.text("common__action__close", fallback: "Close"),
                                                        fallback: descriptor.fallback) else {
            completion(.unsupportedMethod)
            return
        }
        if approved {
            controller.configureAccount(account, storageAllowed: storageAllowed, isCurrent: sessionIsCurrent)
        }
        let navigation = UINavigationController(rootViewController: controller)
        controller.configureSheetPresentation(navigation)
        controller.onClose = { [weak navigation] in navigation?.dismiss(animated: true) }
        controller.onMinimize = { [weak navigation, weak controller, weak scene, weak account] in
            guard let navigation, let controller, let scene, let account,
                  let coordinator = (scene.delegate as? SceneDelegate)?.rootCoordinator,
                  sessionIsCurrent(), controller.session.state == .displayed,
                  scene.activationState == .foregroundActive else { return false }
            coordinator.minimizedBotApp?.finish()
            controller.suspendForMinimize()
            coordinator.minimizedBotApp = BotMiniAppMinimizedHandle(coordinator: coordinator, navigation: navigation,
                controller: controller, account: account, scene: scene, isCurrent: sessionIsCurrent)
            if navigation.presentingViewController != nil && !controller.hasInteractiveDismissal {
                navigation.dismiss(animated: true) { [weak coordinator] in
                    coordinator?.refreshMinimizedBotAppBar()
                }
            } else {
                coordinator.refreshMinimizedBotAppBar()
            }
            return true
        }
        controller.onNavigate = { [weak controller, weak navigation, weak scene, weak account] jid, isGroup in
            guard let controller, let navigation, let scene, let account, sessionIsCurrent(),
                  scene.activationState == .foregroundActive,
                  scene.session.persistentIdentifier == sceneID,
                  AccountManager.shared.find(for: owner) === account else { return }
            controller.onClose = nil
            controller.close()
            navigation.dismiss(animated: true) { [weak scene, weak account] in
                guard let scene, let account, sessionIsCurrent(), scene.activationState == .foregroundActive,
                      scene.session.persistentIdentifier == sceneID,
                      AccountManager.shared.find(for: owner) === account,
                      let coordinator = (scene.delegate as? SceneDelegate)?.rootCoordinator else { return }
                _ = coordinator.route(.chat(owner: owner, jid: jid, conversationType: isGroup ? .group : .regular))
            }
        }
        controller.onExternalLink = { [weak controller] url in
            guard let controller, sessionIsCurrent() else { return }
            YesNoPresenter().present(in: controller,
                title: L10n.text("open_this_link", fallback: "Open this link?"),
                message: url.host ?? "",
                yesText: L10n.text("common__action__open", fallback: "Open"),
                noText: L10n.text("common__action__cancel", fallback: "Cancel"),
                animated: true, confirmAfterDismissal: true) { approved in
                    guard approved, sessionIsCurrent(), controller.session.state != .closed else { return }
                    UIApplication.shared.open(url, options: [:])
                }
        }
        presenter.present(navigation, animated: true) { navigation.presentationController?.delegate = controller }
        completion(.presented)
    }
}

/// A compact, scene-local affordance with independent restore and close targets.
final class BotMiniAppMinimizedBar: UIView {
    static let height: CGFloat = 44
    static let contentSpacing: CGFloat = 4

    let resumeButton = UIButton(type: .system)
    let closeButton = UIButton(type: .system)
    var onResume: (() -> Void)?
    var onClose: (() -> Void)?

    init(title: String) {
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 30
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.cornerCurve = .continuous
        clipsToBounds = true
        resumeButton.setTitle(title, for: .normal)
        resumeButton.setTitleColor(.label, for: .normal)
        resumeButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        resumeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        resumeButton.titleLabel?.lineBreakMode = .byTruncatingTail
        resumeButton.accessibilityIdentifier = "bot-mini-app-continue"
        resumeButton.accessibilityHint = L10n.text("mini_app_continue", fallback: "Continue app")
        resumeButton.addTarget(self, action: #selector(resumeTapped), for: .touchUpInside)
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = .label
        closeButton.accessibilityLabel = L10n.text("common__action__close", fallback: "Close")
        closeButton.accessibilityIdentifier = "bot-mini-app-minimized-close"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        [resumeButton, closeButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            resumeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 56),
            resumeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -56),
            resumeButton.topAnchor.constraint(equalTo: topAnchor),
            resumeButton.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { return nil }
    @objc private func resumeTapped() { onResume?() }
    @objc private func closeTapped() { onClose?() }

    static func installBottomFill(in view: UIView) -> UIView {
        let fill = UIView()
        fill.translatesAutoresizingMaskIntoConstraints = false
        fill.backgroundColor = .secondarySystemBackground
        fill.isUserInteractionEnabled = false
        view.addSubview(fill)
        NSLayoutConstraint.activate([
            fill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            fill.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            fill.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            fill.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        return fill
    }
}

/// Owns a minimized page for the lifetime of its scene, independently of a chat.
final class BotMiniAppMinimizedHandle: NSObject {
    private weak var coordinator: AppRootCoordinator?
    private weak var account: Account?
    private weak var scene: UIWindowScene?
    private var navigation: UINavigationController?
    private var controller: BotMiniAppViewController?
    private let isCurrent: () -> Bool
    private let bar: BotMiniAppMinimizedBar
    private var observers: [NSObjectProtocol] = []
    private var validationTimer: Timer?
    private var isResuming = false

    convenience init(coordinator: AppRootCoordinator, navigation: UINavigationController,
                     controller: BotMiniAppViewController, account: Account, scene: UIWindowScene,
                     isCurrent: @escaping () -> Bool) {
        self.init(coordinator: coordinator, navigation: navigation, controller: controller,
                  optionalAccount: account, optionalScene: scene, isCurrent: isCurrent)
    }

    #if DEBUG
    static func makeForTesting(coordinator: AppRootCoordinator, navigation: UINavigationController,
                               controller: BotMiniAppViewController,
                               isCurrent: @escaping () -> Bool) -> BotMiniAppMinimizedHandle {
        BotMiniAppMinimizedHandle(coordinator: coordinator, navigation: navigation, controller: controller,
                                  optionalAccount: nil, optionalScene: nil, isCurrent: isCurrent)
    }

    var sessionControllerForTesting: BotMiniAppViewController? { controller }
    #endif

    func owns(_ candidate: BotMiniAppViewController) -> Bool {
        controller === candidate
    }

    private init(coordinator: AppRootCoordinator, navigation: UINavigationController,
                 controller: BotMiniAppViewController, optionalAccount account: Account?,
                 optionalScene scene: UIWindowScene?, isCurrent: @escaping () -> Bool) {
        self.coordinator = coordinator
        self.navigation = navigation
        self.controller = controller
        self.account = account
        self.scene = scene
        self.isCurrent = isCurrent
        let name = controller.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bar = BotMiniAppMinimizedBar(title: name.flatMap { $0.isEmpty ? nil : $0 } ?? controller.session.identity.bot)
        super.init()
        controller.minimizedCoordinator = coordinator
        bar.onResume = { [weak self] in self?.resume() }
        bar.onClose = { [weak self] in self?.finish() }
        coordinator.installMinimizedBotAppBar(bar)
        let center = NotificationCenter.default
        if let scene {
            observers.append(center.addObserver(forName: UIScene.willDeactivateNotification, object: scene, queue: .main) { [weak self] _ in self?.finish() })
        }
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in self?.finish() })
        validationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.isCurrent() { self.finish() }
        }
    }

    /// A different chat or app ID must leave the existing session untouched.
    @discardableResult
    func resumeForComposer(appID: String, owner: String, bot: String, sceneID: String) -> Bool {
        guard let controller, let scene,
              BotMiniAppMinimizePolicy.canResumeComposer(identity: controller.session.identity,
                  appID: appID, owner: owner, bot: bot, scene: sceneID,
                  foreground: scene.activationState == .foregroundActive, accountCurrent: true) else {
            return false
        }
        guard isCurrent() else {
            finish()
            return false
        }
        resume()
        return true
    }

    private func resume() {
        guard !isResuming, let coordinator, let scene, let account, let navigation, let controller else { return }
        let identity = controller.session.identity
        guard controller.session.state != .closed, isCurrent(),
              BotMiniAppMinimizePolicy.canResume(identity: identity, owner: identity.owner, bot: identity.bot,
                  scene: scene.session.persistentIdentifier, foreground: scene.activationState == .foregroundActive,
                  accountCurrent: AccountManager.shared.find(for: identity.owner) === account) else {
            finish()
            return
        }
        guard let presenter = coordinator.minimizedBotAppPresenter(),
              presenter.viewIfLoaded?.window?.windowScene === scene,
              presenter.presentedViewController == nil,
              !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
        isResuming = true
        bar.isUserInteractionEnabled = false
        controller.restoreFromMinimizedBar = true
        presenter.present(navigation, animated: true) { [weak self, weak navigation, weak controller] in
            guard let navigation, let controller else { return }
            guard let self,
                  self.navigation === navigation, self.controller === controller,
                  navigation.presentingViewController != nil else {
                self?.isResuming = false
                self?.bar.isUserInteractionEnabled = true
                if controller.session.state == .closed, navigation.presentingViewController != nil {
                    navigation.dismiss(animated: true)
                }
                return
            }
            navigation.presentationController?.delegate = controller
            self.detach()
        }
    }

    private func detach() {
        validationTimer?.invalidate()
        validationTimer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        coordinator?.removeMinimizedBotAppBar(bar)
        controller?.minimizedCoordinator = nil
        navigation = nil
        controller = nil
        if coordinator?.minimizedBotApp === self { coordinator?.minimizedBotApp = nil }
        isResuming = false
    }

    func finish() {
        let controller = self.controller
        let presentedNavigation = isResuming ? navigation : nil
        detach()
        // The page is already dismissed. Avoid dismissing a newly presented screen.
        controller?.onClose = nil
        controller?.close()
        if presentedNavigation?.presentingViewController != nil {
            presentedNavigation?.dismiss(animated: true)
        }
    }

    func finishIfInvalid() {
        if !isCurrent() { finish() }
    }

    deinit {
        validationTimer?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        bar.removeFromSuperview()
        controller?.onClose = nil
        controller?.close()
    }
}

enum BotMiniAppWebViewFactory {
    static func makeConfiguration(dataStore: WKWebsiteDataStore = .nonPersistent()) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.userContentController = WKUserContentController()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        return configuration
    }
}

enum BotMiniAppReconnectPolicy {
    static func canReopen(url: URL?, method: String, origin: BotMiniAppSession.Origin) -> Bool {
        guard method.uppercased() == "GET", let url,
              let current = BotMiniAppSession.Origin(url: url) else { return false }
        return current == origin
    }
}

/// Presents the same navigation controller when a minimized page is resumed.
/// The web view never leaves that controller during a transition.
private final class BotMiniAppSheetTransition: NSObject, UIViewControllerTransitioningDelegate, UIGestureRecognizerDelegate {
    private weak var controller: BotMiniAppViewController?
    private var interaction: UIPercentDrivenInteractiveTransition?
    private var panGesture: UIPanGestureRecognizer?
    private weak var gestureContainer: UIView?
    private var gestureDistance: CGFloat = 1
    var isInteractive: Bool { interaction != nil }

    init(controller: BotMiniAppViewController) {
        self.controller = controller
    }

    func installGesture(on navigation: UINavigationController) {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        gesture.delegate = self
        gesture.cancelsTouchesInView = false
        navigation.view.addGestureRecognizer(gesture)
        panGesture = gesture
    }

    func coordinateScrollGesture(_ scrollView: UIScrollView) {
        guard let panGesture else { return }
        scrollView.panGestureRecognizer.require(toFail: panGesture)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let controller, controller.session.state == .displayed,
              let navigation = controller.navigationController,
              navigation.presentedViewController == nil else { return false }
        let velocity = pan.velocity(in: navigation.view)
        guard velocity.y > 0 && velocity.y > abs(velocity.x) else { return false }
        if navigation.navigationBar.bounds.contains(pan.location(in: navigation.navigationBar)) {
            return true
        }
        return controller.canMinimizeFromPage(at: pan.location(in: controller.view))
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let controller, let navigation = controller.navigationController,
              let container = gestureContainer ?? navigation.view.superview else { return }
        if gesture.state == .began {
            gestureContainer = container
            gestureDistance = max(1, container.bounds.height - navigation.view.frame.minY - BotMiniAppMinimizedBar.height)
        }
        let progress = min(1, max(0, gesture.translation(in: container).y / gestureDistance))
        switch gesture.state {
        case .began:
            let driver = UIPercentDrivenInteractiveTransition()
            interaction = driver
            navigation.dismiss(animated: true)
        case .changed:
            interaction?.update(progress)
        case .ended:
            let shouldFinish = progress > 0.25 ||
                (progress > 0.1 && gesture.velocity(in: container).y > 700)
            if shouldFinish && controller.minimizeAfterInteractiveSwipe() {
                controller.interactiveMinimizeAccepted = true
                interaction?.finish()
            } else {
                interaction?.cancel()
            }
            gestureContainer = nil
        case .cancelled, .failed:
            interaction?.cancel()
            gestureContainer = nil
        default:
            break
        }
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let fromBar = controller?.restoreFromMinimizedBar == true
        controller?.restoreFromMinimizedBar = false
        return BotMiniAppSheetAnimator(presenting: true, fromBar: fromBar)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        BotMiniAppSheetAnimator(presenting: false, fromBar: controller?.isMinimizing == true || isInteractive) { [weak self] in
            self?.interaction = nil
        }
    }

    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning)
        -> UIViewControllerInteractiveTransitioning? {
        interaction
    }

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        BotMiniAppSheetPresentationController(presentedViewController: presented, presenting: presenting)
    }
}

private final class BotMiniAppSheetPresentationController: UIPresentationController {
    private let dimmingView = UIView()

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let container = containerView else { return .zero }
        let bounds = container.bounds
        let safeTop = container.window?.safeAreaInsets.top ?? container.safeAreaInsets.top
        let top = max(safeTop + 12, 24)
        let width = min(bounds.width, 600)
        return CGRect(x: bounds.midX - width / 2, y: top, width: width, height: bounds.height - top)
    }

    override func presentationTransitionWillBegin() {
        guard let container = containerView else { return }
        dimmingView.frame = container.bounds
        dimmingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimmingView.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        dimmingView.alpha = 0
        container.addSubview(dimmingView)
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in
            self.dimmingView.alpha = 1
        }, completion: { context in
            if context.isCancelled { self.dimmingView.removeFromSuperview() }
        })
    }

    override func dismissalTransitionWillBegin() {
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in
            self.dimmingView.alpha = 0
        }, completion: { context in
            if context.isCancelled {
                self.dimmingView.alpha = 1
            } else {
                self.dimmingView.removeFromSuperview()
            }
        })
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        guard presentedViewController.transitionCoordinator == nil else { return }
        presentedView?.frame = frameOfPresentedViewInContainerView
    }
}

private final class BotMiniAppSheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let presenting: Bool
    private let fromBar: Bool
    private let onCompletion: (() -> Void)?

    init(presenting: Bool, fromBar: Bool, onCompletion: (() -> Void)? = nil) {
        self.presenting = presenting
        self.fromBar = fromBar
        self.onCompletion = onCompletion
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? 0.15 : 0.35
    }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        let key: UITransitionContextViewKey = presenting ? .to : .from
        let controllerKey: UITransitionContextViewControllerKey = presenting ? .to : .from
        guard let view = context.view(forKey: key),
              let controller = context.viewController(forKey: controllerKey) else {
            context.completeTransition(false)
            onCompletion?()
            return
        }
        let container = context.containerView
        let frame = presenting ? context.finalFrame(for: controller) : view.frame
        let barHeight = BotMiniAppMinimizedBar.height + (container.window?.safeAreaInsets.bottom ?? container.safeAreaInsets.bottom)
        let lowerY = fromBar ? container.bounds.maxY - barHeight : container.bounds.maxY
        let lowered = frame.offsetBy(dx: 0, dy: max(0, lowerY - frame.minY))
        view.layer.cornerRadius = 32
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        if presenting {
            view.frame = lowered
            container.addSubview(view)
        }
        UIView.animate(withDuration: transitionDuration(using: context), delay: 0,
                       options: [.curveEaseInOut, .beginFromCurrentState]) {
            view.frame = self.presenting ? frame : lowered
        } completion: { _ in
            if context.transitionWasCancelled { view.frame = frame }
            context.completeTransition(!context.transitionWasCancelled)
            self.onCompletion?()
        }
    }
}

/// A scene-owned web surface with one controlled initial navigation.
final class BotMiniAppViewController: UIViewController, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    enum Failure {
        case navigation
        case webProcessTerminated
    }

    let session: BotMiniAppSession
    private lazy var sheetTransition = BotMiniAppSheetTransition(controller: self)
    var restoreFromMinimizedBar = false
    var hasInteractiveDismissal: Bool { sheetTransition.isInteractive }
    fileprivate var interactiveMinimizeAccepted = false
    fileprivate private(set) var isMinimizing = false
    private var usesCustomSheetPresentation = false
    weak var minimizedCoordinator: AppRootCoordinator?
    var onExternalLink: ((URL) -> Void)?
    var onFailure: ((Failure) -> Void)?
    var onClose: (() -> Void)?
    var onMinimize: (() -> Bool)?
    var onNavigate: ((String, Bool) -> Void)?
    var onWebViewCreated: ((WKWebView) -> Void)?
    var onDocumentInvalidated: (() -> Void)?
    var onDocumentCommitted: ((WKWebView, UUID) -> Void)?

    private var request: URLRequest?
    private let initialURL: URL
    private var expectedURL: URL
    private var expectedMethod: String
    private var currentMethod: String
    private let websiteDataStore = WKWebsiteDataStore.nonPersistent()
    private var initialAdmitted = false
    private var postInFlight = false
    private let policy: BotMiniAppNavigationPolicy
    private let closeTitle: String
    private var fallback: String?
    private var failureView: UITextView?
    private var webView: WKWebView?
    private var document: UUID?
    private var currentNavigation: WKNavigation?
    private var sceneObserver: NSObjectProtocol?
    private var bridgeTransport: MiniAppBridgeTransport?
    private var bridgeRouter: MiniAppBridgeRouter?
    private var accountBinding: MiniAppAccountBinding?
    private weak var bindingAccount: Account?
    private var bindingStorageAllowed = false
    private var bindingIsCurrent: (() -> Bool)?
    private var closed = false
    private var showRestoreAccessNotice = false

    init?(session: BotMiniAppSession, request: URLRequest, title: String, closeTitle: String, fallback: String = "") {
        let method = (request.httpMethod ?? "GET").uppercased()
        guard ["GET", "POST"].contains(method), request.httpBodyStream == nil,
              (method != "GET" || request.httpBody == nil), let url = request.url,
              let origin = BotMiniAppSession.Origin(url: url), origin == session.identity.origin,
              let policy = BotMiniAppNavigationPolicy(initialURL: url) else { return nil }
        self.session = session
        self.request = request
        self.initialURL = url
        self.expectedURL = url
        self.expectedMethod = method
        self.currentMethod = method
        self.policy = policy
        self.closeTitle = closeTitle
        self.fallback = fallback
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { return nil }

    func configureSheetPresentation(_ navigation: UINavigationController) {
        usesCustomSheetPresentation = true
        navigation.modalPresentationStyle = .custom
        navigation.transitioningDelegate = sheetTransition
        sheetTransition.installGesture(on: navigation)
        if let webView { sheetTransition.coordinateScrollGesture(webView.scrollView) }
    }

    func canMinimizeFromPage(at point: CGPoint) -> Bool {
        guard let webView, webView.bounds.contains(view.convert(point, to: webView)) else { return false }
        let scrollView = webView.scrollView
        return scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1
    }

    func configureAccount(_ account: Account, storageAllowed: Bool, isCurrent: @escaping () -> Bool) {
        guard !isViewLoaded else { return }
        bindingAccount = account
        bindingStorageAllowed = storageAllowed
        bindingIsCurrent = isCurrent
    }

    deinit {
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        interactiveMinimizeAccepted = false
        if showRestoreAccessNotice {
            showRestoreAccessNotice = false
            let message = L10n.text("mini_app_reload_after_minimize", fallback: "Reload the page from the menu to restore mini app access.")
            view.makeToast(message)
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        guard sceneObserver == nil, let scene = view.window?.windowScene else { return }
        sceneObserver = NotificationCenter.default.addObserver(forName: UIScene.willDeactivateNotification,
                                                                object: scene, queue: .main) { [weak self] _ in
            self?.suspendForBackground()
        }
    }

    func suspendForBackground() {
        guard !closed else { return }
        invalidateBridge()
        session.suspend()
        updateMenu()
        failureView?.text = L10n.text("mini_app_reconnect_post_message",
            fallback: "Close this page and open the app again from the bot.")
        failureView?.isHidden = false
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let close = UIBarButtonItem(image: UIImage(systemName: "xmark"), style: .plain, target: self, action: #selector(BotMiniAppViewController.close))
        close.accessibilityLabel = closeTitle
        close.accessibilityIdentifier = "bot-mini-app-close"
        navigationItem.leftBarButtonItems = [close]
        updateMenu()

        let failureView = UITextView()
        failureView.isEditable = false
        failureView.font = UIFont.preferredFont(forTextStyle: .body)
        failureView.adjustsFontForContentSizeCategory = true
        failureView.accessibilityIdentifier = "bot-mini-app-error"
        failureView.backgroundColor = .systemBackground
        failureView.isHidden = true
        failureView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(failureView)
        NSLayoutConstraint.activate([
            failureView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            failureView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            failureView.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            failureView.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)
        ])
        self.failureView = failureView
        if let request { installWebView(for: request) }
        request = nil
        presentationController?.delegate = self
    }

    private func installWebView(for request: URLRequest) {
        let webView = WKWebView(frame: .zero, configuration: BotMiniAppWebViewFactory.makeConfiguration(dataStore: websiteDataStore))
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        if let failureView { view.insertSubview(webView, belowSubview: failureView) }
        else { view.addSubview(webView) }
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        self.webView = webView
        sheetTransition.coordinateScrollGesture(webView.scrollView)
        if let account = bindingAccount {
            accountBinding = MiniAppAccountBinding(account: account, session: session, storageAllowed: bindingStorageAllowed) { [weak self] in
                guard let self, self.session.state == .displayed, self.bindingIsCurrent?() == true,
                      let scene = self.viewIfLoaded?.window?.windowScene else { return false }
                return scene.activationState == .foregroundActive && scene.session.persistentIdentifier == self.session.identity.sceneID
            }
        }
        let capabilities = ["theme", "close"] + (accountBinding == nil ? [] : ["sendData", "navigate"]) + (accountBinding != nil && bindingStorageAllowed ? ["storage"] : [])
        let router = MiniAppBridgeRouter(bot: session.identity.bot, capabilities: capabilities,
                                         theme: themeParameters(), send: { [weak self] payload in
            self?.bridgeTransport?.send(payload) { _ in }
        }, close: { [weak self] in self?.close() },
        sendData: { [weak self] id, value, close in self?.accountBinding?.sendData(id: id, value: value, close: close) },
        storage: { [weak self] type, id, key, value, completion in
            guard let binding = self?.accountBinding else { completion(.failure); return }
            binding.storage(type: type, id: id, key: key, value: value, completion: completion)
        }, sendWithCompletion: { [weak self] payload, completion in
            guard let transport = self?.bridgeTransport else { completion(false); return }
            transport.send(payload, completion: completion)
        }, owner: session.identity.owner, navigate: { [weak self] jid, isGroup in
            guard self?.accountBinding?.isCurrent == true else { return }
            self?.onNavigate?(jid, isGroup)
        })
        bridgeRouter = router
        bridgeTransport = MiniAppBridgeTransport(webView: webView, origin: initialURL) { [weak self] message in
            self?.bridgeRouter?.handle(message)
        }
        onWebViewCreated?(webView)
        webView.load(request)
    }

    @objc func close() {
        guard !closed else { return }
        closed = true
        invalidateBridge()
        onDocumentInvalidated?()
        session.close()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        failureView?.text = nil
        failureView?.removeFromSuperview()
        failureView = nil
        fallback = nil
        request = nil
        document = nil
        currentNavigation = nil
        onExternalLink = nil
        onFailure = nil
        onWebViewCreated = nil
        onDocumentInvalidated = nil
        onDocumentCommitted = nil
        let callback = onClose
        onClose = nil
        onNavigate = nil
        onMinimize = nil
        bindingAccount = nil
        bindingIsCurrent = nil
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
        sceneObserver = nil
        callback?()
    }

    private func minimize() -> Bool {
        guard !closed, session.state == .displayed else { return false }
        isMinimizing = true
        defer { isMinimizing = false }
        return onMinimize?() == true
    }

    fileprivate func minimizeAfterInteractiveSwipe() -> Bool {
        minimize()
    }

    private func updateMenu() {
        let minimize = UIAction(title: L10n.text("mini_app_minimize", fallback: "Minimize"),
                                image: UIImage(systemName: "arrow.down.right.and.arrow.up.left"),
                                identifier: UIAction.Identifier("bot-mini-app-minimize"),
                                attributes: session.state == .displayed && !closed ? [] : [.disabled]) { [weak self] _ in
            _ = self?.minimize()
        }
        let reload = UIAction(title: L10n.text("mini_app_reload", fallback: "Reload page"),
                              image: UIImage(systemName: "arrow.clockwise"),
                              identifier: UIAction.Identifier("bot-mini-app-reload")) { [weak self] _ in
            self?.reloadPage()
        }
        let terms = UIAction(title: L10n.text("mini_app_terms", fallback: "Terms of use"),
                             image: UIImage(systemName: "doc.text"),
                             identifier: UIAction.Identifier("bot-mini-app-terms")) { [weak self] _ in
            self?.openPlatformDocument("https://www.xabber.com/terms/")
        }
        let privacy = UIAction(title: L10n.text("mini_app_privacy", fallback: "Privacy policy"),
                               image: UIImage(systemName: "hand.raised"),
                               identifier: UIAction.Identifier("bot-mini-app-privacy")) { [weak self] _ in
            self?.openPlatformDocument("https://www.xabber.com/policy/")
        }
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [minimize, reload, terms, privacy]))
        item.accessibilityIdentifier = "bot-mini-app-menu"
        item.accessibilityLabel = L10n.text("mini_app_menu", fallback: "More options")
        navigationItem.rightBarButtonItem = item
    }

    func openPlatformDocument(_ address: String) {
        guard !closed, let url = URL(string: address) else { return }
        present(SFSafariViewController(url: url), animated: true)
    }

    func reloadPage() {
        guard !closed, let webView else { return }
        guard session.state != .suspended else {
            showReopenRequiredAlert()
            return
        }
        let url = webView.url ?? expectedURL
        guard BotMiniAppReconnectPolicy.canReopen(url: url, method: currentMethod,
                                                 origin: session.identity.origin) else {
            requestReconnect()
            return
        }
        reopenCurrentPage(url)
    }

    func suspendForMinimize() {
        invalidateBridge()
        onDocumentInvalidated?()
        showRestoreAccessNotice = true
        updateMenu()
    }

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        !closed && session.state == .displayed && onMinimize != nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if usesCustomSheetPresentation || interactiveMinimizeAccepted {
            interactiveMinimizeAccepted = false
            return
        }
        if !minimize() { close() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !closed, webView === self.webView, let target = action.targetFrame else {
            decisionHandler(.cancel)
            return
        }
        if target.isMainFrame && !initialAdmitted {
            guard action.request.url == expectedURL,
                  (action.request.httpMethod ?? "GET").uppercased() == expectedMethod else {
                decisionHandler(.cancel)
                return
            }
            initialAdmitted = true
            postInFlight = expectedMethod == "POST"
            document = session.beginDocument()
            decisionHandler(.allow)
            return
        }
        switch policy.decide(url: action.request.url, isMainFrame: target.isMainFrame,
                             isUserInitiated: action.navigationType == .linkActivated, postInFlight: postInFlight) {
        case .allow:
            if target.isMainFrame {
                if document != nil {
                    invalidateBridge()
                    onDocumentInvalidated?()
                }
                currentMethod = (action.request.httpMethod ?? "GET").uppercased()
                document = session.beginDocument()
                updateMenu()
            }
            decisionHandler(.allow)
        case .confirmExternal:
            decisionHandler(.cancel)
            if let url = action.request.url { onExternalLink?(url) }
        case .cancel:
            let rejectedRedirect = postInFlight && target.isMainFrame
            decisionHandler(.cancel)
            if rejectedRedirect { showFailure(.navigation) }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard navigation === currentNavigation, let document = document,
              session.didFinishDocument(document) else { return }
        postInFlight = false
        bridgeTransport?.activate()
        updateMenu()
        onDocumentCommitted?(webView, document)
    }

    @objc private func requestReconnect() {
        guard !closed, webView != nil else { return }
        let url = webView?.url ?? expectedURL
        guard BotMiniAppReconnectPolicy.canReopen(url: url, method: currentMethod,
                                                 origin: session.identity.origin) else {
            showReopenRequiredAlert()
            return
        }
        let alert = UIAlertController(
            title: L10n.text("mini_app_reconnect_title", fallback: "Restore mini-app access"),
            message: L10n.text("mini_app_reconnect_message", fallback: "Reopen this page to restore mini-app access?"),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("mini_app_reconnect", fallback: "Reopen app"), style: .default) { [weak self] _ in
            self?.reopenCurrentPage(url)
        })
        present(alert, animated: true)
    }

    private func showReopenRequiredAlert() {
        let alert = UIAlertController(
            title: L10n.text("mini_app_reconnect_title", fallback: "Restore mini-app access"),
            message: L10n.text("mini_app_reconnect_post_message", fallback: "Close this page and open the app again from the bot."),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__close", fallback: "Close"), style: .cancel))
        present(alert, animated: true)
    }

    func reopenCurrentPage(_ url: URL) {
        guard !closed, session.state != .suspended, (webView?.url ?? expectedURL) == url,
              BotMiniAppReconnectPolicy.canReopen(url: url, method: currentMethod,
                                                 origin: session.identity.origin) else { return }
        invalidateBridge()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        document = nil
        currentNavigation = nil
        initialAdmitted = false
        postInFlight = false
        expectedURL = url
        expectedMethod = "GET"
        currentMethod = "GET"
        failureView?.isHidden = true
        updateMenu()
        installWebView(for: URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        currentNavigation = navigation
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === currentNavigation else { return }
        showFailure(.navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === currentNavigation else { return }
        showFailure(.navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onDocumentInvalidated?()
        invalidateBridge()
        session.suspend()
        if let coordinator = minimizedCoordinator,
           coordinator.minimizedBotApp?.owns(self) == true {
            coordinator.minimizedBotApp?.finish()
            return
        }
        showFailure(.webProcessTerminated)
    }

    var visibleFallback: String? {
        guard failureView?.isHidden == false else { return nil }
        return fallback
    }

    func showFailure(_ failure: Failure) {
        guard !closed else { return }
        postInFlight = false
        invalidateBridge()
        updateMenu()
        let message = L10n.text("mini_app_open_failed", fallback: "Unable to open this page")
        failureView?.text = [message, fallback].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        failureView?.isHidden = false
        UIAccessibility.post(notification: .screenChanged, argument: failureView)
        onFailure?(failure)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
        bridgeRouter?.updateTheme(themeParameters())
    }

    private func themeParameters() -> [String: String] {
        let dark = traitCollection.userInterfaceStyle == .dark
        return ["bg_color": dark ? "#000000" : "#ffffff",
                "text_color": dark ? "#ffffff" : "#000000"]
    }

    private func invalidateBridge() {
        accountBinding?.invalidate()
        accountBinding = nil
        bridgeRouter?.invalidate()
        bridgeTransport?.invalidate()
        bridgeRouter = nil
        bridgeTransport = nil
    }
}
