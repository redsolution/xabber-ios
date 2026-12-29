import Foundation
import UIKit
import UserNotifications
import RealmSwift

let EULA_VERSION = "2026-05-04"

enum EULAAcceptance {
    static let currentVersion = EULA_VERSION
    static let acceptedKey = "eulaAccepted"
    static let versionKey = "eulaVersion"
    static let acceptedAtKey = "eulaAcceptedAt"

    static var sharedDefaults: UserDefaults {
        let suiteName = CredentialsManager.uniqueAccessGroup()
        if suiteName.isNotEmpty,
           let defaults = UserDefaults(suiteName: suiteName) {
            return defaults
        }
        return .standard
    }

    static func hasAcceptedCurrentVersion(defaults: UserDefaults = sharedDefaults) -> Bool {
        defaults.bool(forKey: acceptedKey) && defaults.string(forKey: versionKey) == currentVersion
    }

    @discardableResult
    static func accept(date: Date = Date(), defaults: UserDefaults = sharedDefaults) -> String {
        let timestamp = ISO8601DateFormatter().string(from: date)
        defaults.set(true, forKey: acceptedKey)
        defaults.set(currentVersion, forKey: versionKey)
        defaults.set(timestamp, forKey: acceptedAtKey)
        defaults.synchronize()
        return timestamp
    }

    static func clear(defaults: UserDefaults = sharedDefaults) {
        defaults.removeObject(forKey: acceptedKey)
        defaults.removeObject(forKey: versionKey)
        defaults.removeObject(forKey: acceptedAtKey)
        defaults.synchronize()
    }

    static func decline(defaults: UserDefaults = sharedDefaults) {
        clear(defaults: defaults)
    }

    static func supportEmail() -> String {
        let reportAddress = CommonConfigManager.shared.config.default_report_address
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if reportAddress.isNotEmpty {
            return reportAddress
        }

        let supportJid = CommonConfigManager.shared.config.support_jid
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if supportJid.isNotEmpty {
            return supportJid
        }

        let domain = CommonConfigManager.shared.config.domain
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return domain.isNotEmpty ? "abuse@\(domain)" : "abuse"
    }

    static func eulaText(supportEmail: String = supportEmail()) -> String {
        """
        End User License Agreement and User Conduct Policy

        This application is an XMPP client that allows users to connect to XMPP messaging services. Some XMPP servers and services may be operated by the application developer. Other XMPP servers may be operated by independent third parties and are outside the developer's ownership, jurisdiction, and direct administrative control.

        By using this application, you agree to the following terms:

        1. No tolerance for objectionable content or abusive conduct

        You may not create, send, upload, post, transmit, distribute, or make available any objectionable content or engage in abusive behavior through this application.

        Objectionable content and abusive behavior include, but are not limited to:
        - harassment, bullying, stalking, threats, or intimidation;
        - hate speech or content attacking people based on protected characteristics;
        - sexually explicit, pornographic, or exploitative content;
        - content involving child sexual abuse material or exploitation of minors;
        - graphic violence, incitement to violence, or threats of physical harm;
        - illegal content or content that encourages illegal activity;
        - spam, scams, impersonation, phishing, or malicious links;
        - content that infringes intellectual property or privacy rights;
        - any content or behavior that makes the service unsafe for other users.

        The application has no tolerance for objectionable content or abusive users.

        2. Third-party XMPP servers

        This application may allow you to connect to third-party XMPP servers that are not operated, moderated, or controlled by the application developer.

        When connecting to a third-party XMPP server, you are responsible for following that server's own terms, policies, and applicable laws. The developer is not responsible for operating, moderating, or administering third-party XMPP servers.

        However, your use of third-party XMPP servers through this application must still comply with this User Conduct Policy.

        3. Developer-operated services

        For XMPP services, accounts, chat rooms, or servers operated by the developer, violation of these terms may result in removal or hiding of content, suspension or termination of access, ejection from rooms or services, or other measures needed to protect users and comply with applicable law.

        4. User responsibility

        You are responsible for the content you send, upload, post, transmit, or otherwise make available through this application.

        You agree not to use this application to engage in abusive, harmful, illegal, deceptive, or unsafe behavior.

        5. Safety and moderation limitations

        Because XMPP is a federated protocol and users may connect to third-party servers, the developer may not always have the technical or legal ability to remove content from a remote server, moderate a third-party room, or terminate a third-party account.

        This does not change your obligation to follow this User Conduct Policy when using the application.

        6. Termination and restrictions

        Violation of these terms may result in restriction or termination of access to developer-operated services, disabling of app features, restriction of access to specific servers through the app, or other measures needed to protect users and comply with applicable law.

        7. Contact

        Users can contact the developer to report safety issues, objectionable content, abusive users, legal concerns, or moderation concerns at:

        \(supportEmail)

        By tapping "I Agree", you confirm that you have read and agree to this End User License Agreement and User Conduct Policy.
        """.localizeString(id: "eula_terms_text", arguments: [supportEmail])
    }
}

enum AppRootKind: Equatable {
    case onboarding
    case split
    case tabs
}

enum MainSplitLayout {
    static let lastChatsSupplementaryColumnWidth: CGFloat = 414

    static func apply(to splitViewController: UISplitViewController) {
        splitViewController.preferredSupplementaryColumnWidth = lastChatsSupplementaryColumnWidth
        splitViewController.minimumSupplementaryColumnWidth = lastChatsSupplementaryColumnWidth
        splitViewController.maximumSupplementaryColumnWidth = lastChatsSupplementaryColumnWidth
    }
}

final class EULAViewController: SimpleBaseViewController {
    enum Mode {
        case acceptance(onAccept: (() -> Void)?)
        case viewOnly
    }

    private let mode: Mode
    private var didActivateConstraints = false
    private var isAcknowledged = false

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let supportEmailLabel = UILabel()
    private let controlsStack = UIStackView()
    private let acknowledgementControl = UIControl()
    private let acknowledgementRow = UIStackView()
    private let acknowledgementImageView = UIImageView()
    private let acknowledgementLabel = UILabel()
    private let agreeButton = UIButton(type: .system)
    private let declineButton = UIButton(type: .system)
    private let declineMessageLabel = UILabel()

    init(mode: Mode) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setupSubviews() {
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)

        [titleLabel, subtitleLabel, bodyLabel, supportEmailLabel].forEach {
            $0.numberOfLines = 0
            $0.adjustsFontForContentSizeCategory = true
        }

        titleLabel.font = .preferredFont(forTextStyle: .largeTitle)
        titleLabel.textColor = .label
        titleLabel.accessibilityIdentifier = "eula.title"

        subtitleLabel.font = .preferredFont(forTextStyle: .body)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.accessibilityIdentifier = "eula.subtitle"

        bodyLabel.font = .preferredFont(forTextStyle: .body)
        bodyLabel.textColor = .label
        bodyLabel.accessibilityIdentifier = "eula.body"

        supportEmailLabel.font = .preferredFont(forTextStyle: .callout)
        supportEmailLabel.textColor = .secondaryLabel
        supportEmailLabel.accessibilityIdentifier = "eula.supportEmail"

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(bodyLabel)
        contentStack.addArrangedSubview(supportEmailLabel)

        configureControls()
    }

    override func configure() {
        super.configure()
        view.accessibilityIdentifier = "eula.screen"
        view.backgroundColor = .systemBackground
        scrollView.alwaysBounceVertical = true
        scrollView.accessibilityIdentifier = "eula.scroll"

        switch mode {
        case .acceptance:
            navigationItem.hidesBackButton = true
        case .viewOnly:
            title = "End User License Agreement".localizeString(id: "eula_screen_title", arguments: [])
        }
    }

    override func activateConstraints() {
        guard !didActivateConstraints else {
            return
        }
        didActivateConstraints = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.translatesAutoresizingMaskIntoConstraints = false

        let guide = view.safeAreaLayoutGuide
        let bottomAnchor: NSLayoutYAxisAnchor

        switch mode {
        case .acceptance:
            view.addSubview(controlsStack)
            bottomAnchor = controlsStack.topAnchor
            NSLayoutConstraint.activate([
                controlsStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
                controlsStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
                controlsStack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16)
            ])
        case .viewOnly:
            bottomAnchor = guide.bottomAnchor
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    override func localizeResources() {
        titleLabel.text = "End User License Agreement".localizeString(id: "eula_screen_title", arguments: [])
        subtitleLabel.text = "You must accept these terms before using the app.".localizeString(id: "eula_screen_subtitle", arguments: [])
        bodyLabel.text = EULAAcceptance.eulaText()
        let supportEmail = EULAAcceptance.supportEmail()
        supportEmailLabel.text = "Contact: %@".localizeString(id: "eula_support_email", arguments: [supportEmail])
        acknowledgementLabel.text = "I have read and agree to the End User License Agreement and User Conduct Policy."
            .localizeString(id: "eula_acknowledgement", arguments: [])
        agreeButton.setTitle("I Agree".localizeString(id: "eula_agree", arguments: []), for: .normal)
        declineButton.setTitle("Decline".localizeString(id: "eula_decline", arguments: []), for: .normal)
        declineMessageLabel.text = "You cannot use this app unless you accept the End User License Agreement."
            .localizeString(id: "eula_decline_message", arguments: [])
        updateAcknowledgementState()
    }

    private func configureControls() {
        guard case .acceptance = mode else {
            return
        }

        controlsStack.axis = .vertical
        controlsStack.spacing = 14
        controlsStack.alignment = .fill

        acknowledgementControl.accessibilityIdentifier = "eula.checkbox"
        acknowledgementControl.isAccessibilityElement = true
        acknowledgementControl.addTarget(self, action: #selector(toggleAcknowledgement), for: .touchUpInside)

        acknowledgementRow.axis = .horizontal
        acknowledgementRow.alignment = .top
        acknowledgementRow.spacing = 10
        acknowledgementRow.isUserInteractionEnabled = false

        acknowledgementImageView.contentMode = .scaleAspectFit
        acknowledgementImageView.tintColor = .secondaryLabel
        acknowledgementImageView.setContentHuggingPriority(.required, for: .horizontal)
        acknowledgementImageView.setContentCompressionResistancePriority(.required, for: .horizontal)

        acknowledgementLabel.font = .preferredFont(forTextStyle: .body)
        acknowledgementLabel.adjustsFontForContentSizeCategory = true
        acknowledgementLabel.numberOfLines = 0
        acknowledgementLabel.textColor = .label
        acknowledgementLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        acknowledgementControl.addSubview(acknowledgementRow)
        acknowledgementRow.translatesAutoresizingMaskIntoConstraints = false
        acknowledgementRow.addArrangedSubview(acknowledgementImageView)
        acknowledgementRow.addArrangedSubview(acknowledgementLabel)
        NSLayoutConstraint.activate([
            acknowledgementRow.topAnchor.constraint(equalTo: acknowledgementControl.topAnchor),
            acknowledgementRow.leadingAnchor.constraint(equalTo: acknowledgementControl.leadingAnchor),
            acknowledgementRow.trailingAnchor.constraint(equalTo: acknowledgementControl.trailingAnchor),
            acknowledgementRow.bottomAnchor.constraint(equalTo: acknowledgementControl.bottomAnchor),
            acknowledgementImageView.widthAnchor.constraint(equalToConstant: 28),
            acknowledgementImageView.heightAnchor.constraint(equalToConstant: 28)
        ])

        agreeButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        agreeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        agreeButton.layer.cornerRadius = 10
        agreeButton.accessibilityIdentifier = "eula.agree"
        agreeButton.addTarget(self, action: #selector(acceptTapped), for: .touchUpInside)
        agreeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true

        declineButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        declineButton.titleLabel?.adjustsFontForContentSizeCategory = true
        declineButton.accessibilityIdentifier = "eula.decline"
        declineButton.addTarget(self, action: #selector(declineTapped), for: .touchUpInside)

        declineMessageLabel.font = .preferredFont(forTextStyle: .callout)
        declineMessageLabel.adjustsFontForContentSizeCategory = true
        declineMessageLabel.textColor = .systemRed
        declineMessageLabel.numberOfLines = 0
        declineMessageLabel.isHidden = true
        declineMessageLabel.accessibilityIdentifier = "eula.declineMessage"

        controlsStack.addArrangedSubview(acknowledgementControl)
        controlsStack.addArrangedSubview(agreeButton)
        controlsStack.addArrangedSubview(declineButton)
        controlsStack.addArrangedSubview(declineMessageLabel)
    }

    private func updateAcknowledgementState() {
        let imageName = isAcknowledged ? "checkmark.square.fill" : "square"
        acknowledgementImageView.image = UIImage(systemName: imageName)
        acknowledgementImageView.tintColor = isAcknowledged ? .systemGreen : .secondaryLabel
        acknowledgementControl.accessibilityLabel = acknowledgementLabel.text
        acknowledgementControl.accessibilityValue = isAcknowledged
            ? "Checked".localizeString(id: "eula_checkbox_checked", arguments: [])
            : "Unchecked".localizeString(id: "eula_checkbox_unchecked", arguments: [])
        var traits: UIAccessibilityTraits = .button
        if isAcknowledged {
            traits.insert(.selected)
        }
        acknowledgementControl.accessibilityTraits = traits

        agreeButton.isEnabled = isAcknowledged
        agreeButton.backgroundColor = isAcknowledged ? .systemBlue : .tertiarySystemFill
        agreeButton.setTitleColor(isAcknowledged ? .white : .secondaryLabel, for: .normal)
        agreeButton.accessibilityHint = isAcknowledged
            ? nil
            : "Check the acknowledgement before accepting."
                .localizeString(id: "eula_agree_disabled_hint", arguments: [])
        agreeButton.contentEdgeInsets = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    }

    @objc
    private func toggleAcknowledgement() {
        isAcknowledged.toggle()
        declineMessageLabel.isHidden = true
        updateAcknowledgementState()
    }

    @objc
    private func acceptTapped() {
        guard isAcknowledged else {
            return
        }

        EULAAcceptance.accept()
        if case let .acceptance(onAccept) = mode {
            onAccept?()
        }
    }

    @objc
    private func declineTapped() {
        EULAAcceptance.decline()
        declineMessageLabel.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: declineMessageLabel.text)
    }
}

enum EULANavigationGate {
    enum Decision: Equatable {
        case continueNavigation
        case presentEULA
    }

    static func decision(hasAcceptedCurrentVersion: Bool = EULAAcceptance.hasAcceptedCurrentVersion()) -> Decision {
        hasAcceptedCurrentVersion ? .continueNavigation : .presentEULA
    }

    static func continueAfterAcceptance(from presenter: UIViewController, navigation: @escaping () -> Void) {
        switch decision() {
        case .continueNavigation:
            navigation()
        case .presentEULA:
            let vc = EULAAcceptanceNavigationController(onAccepted: navigation)
            presentContainedNavigationModal(
                vc,
                rootViewController: vc.viewControllers.first ?? vc,
                presentedContentViewController: vc.viewControllers.first ?? vc,
                from: presenter,
                forwardedDelegate: presenter as? UIAdaptivePresentationControllerDelegate
            )
        }
    }
}

private final class EULAAcceptanceNavigationController: UINavigationController {
    private let onAccepted: () -> Void

    init(onAccepted: @escaping () -> Void) {
        self.onAccepted = onAccepted
        super.init(nibName: nil, bundle: nil)

        let vc = EULAViewController(mode: .acceptance(onAccept: { [weak self] in
            self?.acceptAndContinue()
        }))
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancelTapped)
        )
        setViewControllers([vc], animated: false)
        modalPresentationStyle = .formSheet
        modalTransitionStyle = .coverVertical
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc
    private func cancelTapped() {
        dismiss(animated: true)
    }

    private func acceptAndContinue() {
        dismiss(animated: true) { [onAccepted] in
            onAccepted()
        }
    }
}

enum AppRoute {
    case chat(owner: String, jid: String, conversationType: ClientSynchronizationManager.ConversationType)
    case chatMessage(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        openMessageRequest: ChatOpenMessageRequest?,
        configure: ((ChatViewController?) -> Void)?
    )
    case notification(PushNotificationRoutePayload)
    case externalURL(URL)
    case userActivity(NSUserActivity)
    case settingsLanguage

    static func notification(userInfo: [AnyHashable: Any]?) -> AppRoute? {
        if let route = PushNotificationRoutePayload(userInfo: userInfo) {
            return .notification(route)
        }

        guard let owner = userInfo?["owner"] as? String,
              let jid = userInfo?["jid"] as? String else {
            return nil
        }

        let conversationType: ClientSynchronizationManager.ConversationType
        if let raw = userInfo?["conversation_type"] as? String {
            conversationType = ClientSynchronizationManager.ConversationType(rawValue: raw)
                ?? ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type)
                ?? .regular
        } else {
            conversationType = .regular
        }

        return .chat(owner: owner, jid: jid, conversationType: conversationType)
    }

    static func chatAtMessage(
        jid: String,
        owner: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        stanzaId: String,
        configure: ((ChatViewController?) -> Void)? = nil
    ) -> AppRoute? {
        guard let openMessageRequest = ChatOpenMessageRequest.openAtMessage(
            jid: jid,
            owner: owner,
            conversationType: conversationType,
            stanzaId: stanzaId
        ) else {
            return nil
        }

        return .chatMessage(
            owner: owner,
            jid: jid,
            conversationType: conversationType,
            openMessageRequest: openMessageRequest,
            configure: configure
        )
    }
}

enum AppRootLifecycleEvent {
    case willResignActive
}

struct AppRootLifecycleActions: Equatable {
    let addBlurredScreen: Bool
    let loadAccounts: Bool
}

enum AppRootLifecyclePolicy {
    static func actions(for event: AppRootLifecycleEvent) -> AppRootLifecycleActions {
        switch event {
        case .willResignActive:
            return AppRootLifecycleActions(
                addBlurredScreen: true,
                loadAccounts: false
            )
        }
    }
}

final class AppRootCoordinator: NSObject {
    static var active: AppRootCoordinator?

    static func rootKind(
        hasAccounts: Bool,
        interfaceType: CommonConfigManager.InterfaceType
    ) -> AppRootKind {
        guard hasAccounts else {
            return .onboarding
        }

        switch interfaceType {
        case .split:
            return .split
        case .tabs:
            return .tabs
        }
    }

    static func canRoute() -> Bool {
        canRoute(hasPresentedModal: false)
    }

    static func canRoute(hasPresentedModal: Bool) -> Bool {
        !hasPresentedModal
    }

    static func rebuildAllForLocalizationChange(sourceWindow: UIWindow?) {
        dispatchPrecondition(condition: .onQueue(.main))
        var coordinators = UIApplication.shared.connectedScenes.compactMap {
            ($0.delegate as? SceneDelegate)?.rootCoordinator
        }
        if let active, !coordinators.contains(where: { $0 === active }) {
            coordinators.append(active)
        }

        for coordinator in coordinators {
            coordinator.rebuildRootForLocalizationChange(
                reopenLanguageSettings: coordinator.window === sourceWindow
            )
        }
    }

    static func makeTopLevelSectionNavigationController(
        rootViewController: UIViewController
    ) -> UINavigationController {
        let navigationController = UINavigationController(rootViewController: rootViewController)
        NavigationLargeTitlePolicy.apply(to: navigationController, rootViewController: rootViewController)
        return navigationController
    }

    static func makeStockSearchSectionNavigationController(
        rootViewController: UIViewController
    ) -> UINavigationController {
        makeTopLevelSectionNavigationController(rootViewController: rootViewController)
    }

    let window: UIWindow
    weak var appDelegate: AppDelegate?

    private(set) var splitController: UISplitViewController?
    private(set) var tabController: UITabBarController?
    private weak var splitMenu: LeftMenuViewController?
    private var didDisconnect = false
    var minimizedBotApp: BotMiniAppMinimizedHandle?
    private var minimizedBotAppBarHost: MinimizedBotAppBarHost?

    func installMinimizedBotAppBar(_ bar: UIView) {
        if minimizedBotAppBarHost == nil {
            minimizedBotAppBarHost = MinimizedBotAppBarHost(coordinator: self)
        }
        minimizedBotAppBarHost?.install(bar)
    }

    func removeMinimizedBotAppBar(_ bar: UIView) {
        minimizedBotAppBarHost?.remove(bar)
    }

    func refreshMinimizedBotAppBar() {
        minimizedBotAppBarHost?.refresh()
    }

    func refreshMinimizedBotAppBarAfterNavigation() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshMinimizedBotAppBar()
        }
    }

    func minimizedBotAppAffects(_ view: UIView) -> Bool {
        minimizedBotAppBarHost?.affects(view) == true
    }

    func minimizedBotAppPresenter() -> UIViewController? {
        guard !PasscodeLockCoordinator.shared.isProtected,
              let root = presentationRootViewController,
              root.viewIfLoaded?.window === window else { return nil }
        let presenter = MinimizedBotAppBarHost.visibleController(from: root)
        guard !(presenter is UIAlertController), !(presenter is UIImagePickerController),
              !(presenter.navigationController is UIImagePickerController) else { return nil }
        return presenter
    }
    var currentPresentedVc: UIViewController? {
        didSet {
            appDelegate?.currentPresentedVc = currentPresentedVc
            if currentPresentedVc == nil {
                DispatchQueue.main.async { [weak self] in
                    self?.retryPendingMessageNotificationChatRouteIfPossible()
                    self?.retryPendingNotificationRequestListIfPossible()
                }
            }
        }
    }

    private var blurEffectView: UIVisualEffectView?
    private var pendingRoute: AppRoute?
    private var pendingRebuildUserInfo: [AnyHashable: Any]?
    private var needsRootRebuild = false
    private var pendingSceneNotificationRequest: (request: UNNotificationRequest, actionIdentifier: String)?
    private var pendingNotificationRequestList: PushNotificationRequestListDestination?
    #if DEBUG || CHAT_PERFORMANCE_LAB
    private var performanceFixtureDescriptor: ChatPerformanceUITestLaunchDescriptor?
    private var isDebugFixtureActive = false
    #endif

    init(window: UIWindow, appDelegate: AppDelegate?) {
        self.window = window
        self.appDelegate = appDelegate
        super.init()
        Self.active = self
        applyCompatibilityReferences()
    }

    func start(connectionOptions: UIScene.ConnectionOptions, restorationActivity: NSUserActivity?) {
        // This must run before debug fixtures, routes, or any account root is attached.
        ApplicationStateManager.shared.runPincodeTask(animated: false, force: true)
        if !PasscodeLockCoordinator.shared.isProtected {
            appDelegate?.loadAccountsAfterPasscodeStorageRecoversIfNeeded()
        }
        #if DEBUG || CHAT_PERFORMANCE_LAB
        if !PasscodeLockCoordinator.shared.isProtected,
           AvatarPickerUITestLaunchPolicy.isEnabled() {
            isDebugFixtureActive = true
            window.rootViewController = UINavigationController(
                rootViewController: AvatarPickerViewController()
            )
            applyCompatibilityReferences()
            return
        }
        if !PasscodeLockCoordinator.shared.isProtected,
           let descriptor = ChatPerformanceUITestLaunchPolicy.descriptor() {
            isDebugFixtureActive = true
            performanceFixtureDescriptor = descriptor
            if GlobalSearchNativeMockFixture.isEnabled {
                window.rootViewController = GlobalSearchNativeMockFixture.makeRoot()
                applyCompatibilityReferences()
            } else if GlobalSearchMockFixture.isEnabled {
                window.rootViewController = UINavigationController(rootViewController: GlobalSearchMockFixture())
                applyCompatibilityReferences()
            } else if ChatPerformanceManualNativeBackLaunchPolicy.isEnabled() {
                startChatPerformanceManualNativeBackFixture(
                    descriptor: descriptor
                )
            } else if let scenario = descriptor.openScenario,
               ChatPerformanceFixtureRootPolicy.mode(for: scenario) ==
                .lastChatsNativeRoute {
                startChatPerformanceProductionRouteFixture(
                    descriptor: descriptor
                )
            } else {
                window.rootViewController = UINavigationController(
                    rootViewController:
                        ChatPerformanceFixtureViewController(
                            descriptor: descriptor
                        )
                )
                applyCompatibilityReferences()
            }
            return
        }
        #endif

        let launchNotificationResponse = connectionOptions.notificationResponse
        let launchUserInfo = launchNotificationResponse?.notification.request
            .content.userInfo
        pendingRoute = launchNotificationResponse == nil
            ? route(from: connectionOptions) ?? route(from: restorationActivity)
            : nil
        rebuildRoot(userInfo: launchUserInfo)
        if let launchNotificationResponse {
            _ = routeSceneNotificationRequest(
                launchNotificationResponse.notification.request,
                actionIdentifier: launchNotificationResponse.actionIdentifier
            )
        } else if let pendingRoute {
            if case .chat = pendingRoute,
               CommonConfigManager.shared.interfaceType == .split,
               launchUserInfo != nil,
               !PasscodeLockCoordinator.shared.isProtected {
                self.pendingRoute = nil
                return
            }
            if route(pendingRoute) {
                self.pendingRoute = nil
            }
        }
        retryPendingMessageNotificationChatRouteIfPossible()
    }

    func rebuildRoot(userInfo: [AnyHashable: Any]?) {
        if PasscodeWipeCoordinator.shared.isPending {
            _ = PasscodeLockCoordinator.shared.protect(mainWindow: window)
            needsRootRebuild = true
            pendingRebuildUserInfo = userInfo
            ApplicationStateManager.shared.runPincodeTask(animated: false, force: true)
            return
        }
        guard !PasscodeLockCoordinator.shared.isProtected else {
            needsRootRebuild = true
            pendingRebuildUserInfo = userInfo
            return
        }
        let accountPresence = AccountManager.shared.accountStorePresence()
        guard accountPresence != .unavailable else {
            needsRootRebuild = true
            pendingRebuildUserInfo = userInfo
            _ = PasscodeLockCoordinator.shared.showAccountStoreBlocker(
                mainWindow: window
            ) { [weak self] in
                self?.retryRootAfterAccountStoreError()
            }
            return
        }
        if accountPresence == .hasAccounts, ApplicationStateManager.shared.requireScreenLockSetupIfNeeded() {
            needsRootRebuild = true
            pendingRebuildUserInfo = userInfo
            return
        }
        needsRootRebuild = false
        pendingRebuildUserInfo = nil
        LocalizationUIKitDirection.apply(
            LocalizationRuntime.shared.context,
            to: window
        )
        splitController = nil
        splitMenu = nil
        tabController = nil
        NotifyManager.shared.leftMenuDelegate = nil
        clearPresentedModalStateForRootRebuild()

        switch Self.rootKind(
            hasAccounts: accountPresence == .hasAccounts,
            interfaceType: CommonConfigManager.shared.interfaceType
        ) {
        case .onboarding:
            // A successful last-account Realm deletion can be interrupted before
            // its post-cleanup callback removes the installation PIN. Reconcile
            // that state only after Realm has conclusively reported no accounts.
            do {
                if try PasscodeCredentialStore.shared.enrollmentState() != .notEnrolled {
                    try PasscodeCredentialStore.shared.clear()
                }
            } catch {
                needsRootRebuild = true
                pendingRebuildUserInfo = userInfo
                _ = PasscodeLockCoordinator.shared.showAccountStoreBlocker(
                    mainWindow: window
                ) { [weak self] in
                    self?.retryRootAfterAccountStoreError()
                }
                return
            }
            CredentialsManager.shared.clearKeyachain()
            DispatchQueue.main.async {
                AccountManager.shared.connectingUsers.accept(Set<String>())
            }
            window.rootViewController = makeOnboardingRoot()

        case .split:
            window.rootViewController = MinimizedBotAppRootContainer(content: makeSplitRoot(userInfo: userInfo))

        case .tabs:
            window.rootViewController = MinimizedBotAppRootContainer(content: makeTabRoot())
        }

        applyCompatibilityReferences()
        LocalizationUIKitDirection.apply(
            LocalizationRuntime.shared.context,
            to: window
        )
        refreshMinimizedBotAppBar()
        retryPendingMessageNotificationChatRouteIfPossible()
        retryPendingNotificationRequestListIfPossible()
    }

    func resumeAfterUnlock() {
        guard !PasscodeLockCoordinator.shared.isProtected else { return }
        if needsRootRebuild {
            rebuildRoot(userInfo: pendingRebuildUserInfo)
        }
        if let pendingSceneNotificationRequest {
            self.pendingSceneNotificationRequest = nil
            _ = routeSceneNotificationRequest(
                pendingSceneNotificationRequest.request,
                actionIdentifier: pendingSceneNotificationRequest.actionIdentifier
            )
        }
        if let pendingRoute, route(pendingRoute) {
            self.pendingRoute = nil
        }
        VoIPManager.shared.presentAnsweredCallIfNeeded()
        retryPendingMessageNotificationChatRouteIfPossible()
        retryPendingNotificationRequestListIfPossible()
    }

    func rebuildRootAfterAccountRemoval() {
        minimizedBotApp?.finishIfInvalid()
        pendingRoute = nil
        pendingSceneNotificationRequest = nil
        pendingNotificationRequestList = nil
        NotifyManager.shared.clearPendingRoutesForSessionReset()
        rebuildRoot(userInfo: nil)
    }

    func resumeAfterWipe() {
        pendingRoute = nil
        pendingSceneNotificationRequest = nil
        pendingNotificationRequestList = nil
        needsRootRebuild = false
        pendingRebuildUserInfo = nil
        rebuildRoot(userInfo: nil)
    }

    private func retryRootAfterAccountStoreError() {
        if PasscodeWipeCoordinator.shared.isPending {
            ApplicationStateManager.shared.runPincodeTask(animated: false, force: true)
            return
        }
        let accountPresence = AccountManager.shared.accountStorePresence()
        guard accountPresence != .unavailable else {
            (PasscodeLockCoordinator.shared.visibleWindow?.rootViewController
                as? PasscodeWipeBlockingViewController)?.showAccountStoreError()
            return
        }
        guard !ApplicationStateManager.shared.accountStoreDidRecover() else {
            return
        }
        if accountPresence == .hasAccounts,
           AccountManager.shared.users.isEmpty {
            AccountManager.shared.load(
                AppLaunchEnvironmentPolicy.shouldAutoconnectAccounts(
                    isPushKit: appDelegate?.isPushKit ?? false
                )
            )
        }
        let userInfo = pendingRebuildUserInfo
        PasscodeLockCoordinator.shared.allowRootReplacementAfterWipe()
        rebuildRoot(userInfo: userInfo)
        if !PasscodeLockCoordinator.shared.isProtected {
            PasscodeLockCoordinator.shared.hide(animated: false)
            resumeAfterUnlock()
        }
    }

    func discardProtectedContentForWipe() {
        minimizedBotApp?.finish()
        splitController = nil
        splitMenu = nil
        tabController = nil
        currentPresentedVc = nil
        appDelegate?.splitController = nil
        appDelegate?.tabController = nil
        NotifyManager.shared.leftMenuDelegate = nil
        pendingRoute = nil
        pendingSceneNotificationRequest = nil
        pendingNotificationRequestList = nil
        pendingRebuildUserInfo = nil
        needsRootRebuild = true
    }

    func sceneWillResignActive() {
        #if DEBUG || CHAT_PERFORMANCE_LAB
        guard !isDebugFixtureActive else { return }
        #endif
        ApplicationStateManager.shared.sceneWillResignActive(mainWindow: window)
        let lifecycleActions = AppRootLifecyclePolicy.actions(for: .willResignActive)
        ConnectionDiagnosticsLogger.log(
            event: "scene_lifecycle_will_resign_active",
            stream: .primary,
            jid: nil,
            details: [
                "source": "appRootCoordinator",
                "willLoadAccounts": lifecycleActions.loadAccounts
            ]
        )
        if lifecycleActions.addBlurredScreen {
            addBlurredScreen()
        }
        if lifecycleActions.loadAccounts {
            AccountManager.shared.load()
        }
    }

    func sceneDidEnterBackground() {
        #if DEBUG || CHAT_PERFORMANCE_LAB
        guard !isDebugFixtureActive else { return }
        #endif
        LastChatsStartupPresentation.shared.end()
        ApplicationStateManager.shared.sceneDidEnterBackground(mainWindow: window)
        ConnectionDiagnosticsLogger.log(
            event: "scene_lifecycle_did_enter_background",
            stream: .primary,
            jid: nil,
            details: [
                "source": "appRootCoordinator",
                "willDisconnectAccounts": true,
                "accountCount": AccountManager.shared.users.count
            ]
        )
        AccountManager.shared.users.forEach { user in
            user.disconnect(hard: true, cause: .backgroundSuspension)
        }

        if !PasscodeLockCoordinator.shared.isProtected {
            if UIDevice.current.userInterfaceIdiom == .pad {
                splitController?.hide(.primary)
            } else {
                UIView.performWithoutAnimation {
                    splitController?.show(.supplementary)
                    splitController?.hide(.primary)
                }
            }
        }
    }

    func sceneWillEnterForeground() {
        #if DEBUG || CHAT_PERFORMANCE_LAB
        guard !isDebugFixtureActive else { return }
        #endif
        if PasscodeWipeCoordinator.shared.isPending {
            ApplicationStateManager.shared.sceneWillEnterForeground()
            return
        }
        if appDelegate?.refreshLocalizationContextIfNeeded() == true {
            Self.rebuildAllForLocalizationChange(sourceWindow: nil)
        }
        ConnectionDiagnosticsLogger.log(
            event: "scene_lifecycle_will_enter_foreground",
            stream: .primary,
            jid: nil,
            details: ["source": "appRootCoordinator"]
        )
        AccountManager.shared.prepare()
        CloudStorageQuotaRefreshCoordinator.shared.refreshAll(reason: .foreground)
        NotifyManager.shared.setLastChats(displayed: true)
        ApplicationStateManager.shared.sceneWillEnterForeground()
    }

    func sceneDidBecomeActive() {
        #if DEBUG || CHAT_PERFORMANCE_LAB
        guard !isDebugFixtureActive else { return }
        #endif
        ConnectionDiagnosticsLogger.log(
            event: "scene_lifecycle_did_become_active",
            stream: .primary,
            jid: nil,
            details: ["source": "appRootCoordinator"]
        )
        ApplicationStateManager.shared.sceneDidBecomeActive()
        removeBlurredScreen()
        VoIPManager.shared.presentAnsweredCallIfNeeded()
        retryPendingMessageNotificationChatRouteIfPossible()
        retryPendingNotificationRequestListIfPossible()
    }

    func sceneDidDisconnect() {
        guard !didDisconnect else { return }
        didDisconnect = true
        if Self.active === self {
            Self.active = nil
        }
        // Cancel only this scene's preparations. The pending notification
        // belongs to the account and can still be opened by a replacement scene.
        if let splitMenu, NotifyManager.shared.leftMenuDelegate === splitMenu {
            NotifyManager.shared.leftMenuDelegate = nil
        }
        let chatsTab = tabController?.viewControllers?.first as? UINavigationController
        let chats = splitMenu?.chatsVc ?? (chatsTab?.viewControllers.first as? LastChatsViewController)
        chats?.resetState()
        pendingSceneNotificationRequest = nil
        minimizedBotApp?.finish()
        ApplicationStateManager.shared.sceneDidDisconnect(mainWindow: window)
        blurEffectView?.removeFromSuperview()
        blurEffectView = nil
    }

    @discardableResult
    func route(_ route: AppRoute, atStart: Bool = false) -> Bool {
        guard !PasscodeLockCoordinator.shared.isProtected else {
            pendingRoute = route
            return false
        }
        guard Self.canRoute(hasPresentedModal: currentPresentedVc != nil) else {
            return false
        }

        switch route {
        case let .chat(owner, jid, conversationType):
            return openChat(owner: owner, jid: jid, conversationType: conversationType)
        case let .chatMessage(owner, jid, conversationType, openMessageRequest, configure):
            return openChat(
                owner: owner,
                jid: jid,
                conversationType: conversationType,
                openMessageRequest: openMessageRequest,
                configure: configure
            )
        case let .notification(route):
            return NotifyManager.shared.onTouchNotificationRoute(
                route,
                atStart: atStart,
                handler: nil
            )
        case .externalURL:
            return false
        case .userActivity:
            return false
        case .settingsLanguage:
            return presentLanguageSettings()
        }
    }

    private func rebuildRootForLocalizationChange(
        reopenLanguageSettings: Bool
    ) {
        rebuildRoot(userInfo: nil)
        guard reopenLanguageSettings else { return }
        DispatchQueue.main.async { [weak self] in
            _ = self?.route(.settingsLanguage)
        }
    }

    @discardableResult
    private func presentLanguageSettings() -> Bool {
        guard let presenter = window.rootViewController else { return false }

        let settings = SettingsViewController()
        let account = AccountManager.shared.users.first?.jid ?? ""
        settings.jid = account
        settings.owner = account
        let language = LanguageSettingsViewController()
        let navigationController = UINavigationController(
            rootViewController: settings
        )
        navigationController.setViewControllers(
            [settings, language],
            animated: false
        )
        let currentControllerAccess = ModalPresentationCurrentControllerAccess(
            get: { [weak self] in self?.currentPresentedVc },
            set: { [weak self] in self?.currentPresentedVc = $0 }
        )
        return presentContainedNavigationModal(
            navigationController,
            rootViewController: settings,
            presentedContentViewController: language,
            from: presenter,
            currentControllerAccess: currentControllerAccess
        )
    }

    @discardableResult
    internal func routeNotificationRequest(
        _ request: UNNotificationRequest,
        actionIdentifier: String,
        atStart: Bool
    ) -> Bool {
        guard !didDisconnect else { return false }
        guard !PasscodeLockCoordinator.shared.isProtected else {
            pendingSceneNotificationRequest = (request, actionIdentifier)
            return false
        }
        return NotifyManager.shared.onTouchNotificationRequest(
            request,
            actionIdentifier: actionIdentifier,
            atStart: atStart,
            handler: nil
        )
    }

    @discardableResult
    internal func routeSceneNotificationRequest(
        _ request: UNNotificationRequest,
        actionIdentifier: String
    ) -> Bool {
        routeNotificationRequest(
            request,
            actionIdentifier: actionIdentifier,
            atStart: true
        )
    }

    func clearPresentedModalStateForRootRebuild() {
        currentPresentedVc = nil
    }

    @discardableResult
    internal func retryPendingMessageNotificationChatRouteIfPossible() -> Bool {
        guard Self.active === self,
              !PasscodeLockCoordinator.shared.isProtected,
              currentPresentedVc == nil else {
            return false
        }
        return NotifyManager.shared.retryPendingMessageNotificationChatRouteIfPossible()
    }

    @discardableResult
    internal func routeNotificationChat(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        openMessageRequest: ChatOpenMessageRequest?,
        configure: ((ChatViewController?) -> Void)?
    ) -> Bool {
        guard !didDisconnect, !PasscodeLockCoordinator.shared.isProtected else { return false }
        guard Self.canRoute(hasPresentedModal: currentPresentedVc != nil) else {
            return false
        }
        return openChat(
            owner: owner,
            jid: jid,
            conversationType: conversationType,
            openMessageRequest: openMessageRequest,
            navigationSource: .notification,
            configure: configure
        )
    }

    @discardableResult
    internal func routeNotificationRequestList(
        _ destination: PushNotificationRequestListDestination
    ) -> Bool {
        guard !PasscodeLockCoordinator.shared.isProtected else {
            pendingNotificationRequestList = destination
            return false
        }
        guard Self.canRoute(hasPresentedModal: currentPresentedVc != nil) else {
            pendingNotificationRequestList = destination
            return false
        }

        let routed: Bool
        switch CommonConfigManager.shared.interfaceType {
        case .split:
            guard let leftMenuDelegate = NotifyManager.shared.leftMenuDelegate else {
                pendingNotificationRequestList = destination
                return false
            }
            routed = leftMenuDelegate.selectRootScreenAndCategory(
                screen: destination.screenKey,
                category: destination.categoryKey
            )
        case .tabs:
            routed = routeTabRequestList(destination)
        }

        pendingNotificationRequestList = routed ? nil : destination
        return routed
    }

    @discardableResult
    private func retryPendingNotificationRequestListIfPossible() -> Bool {
        guard Self.active === self,
              !PasscodeLockCoordinator.shared.isProtected,
              currentPresentedVc == nil,
              let destination = pendingNotificationRequestList else {
            return false
        }
        return routeNotificationRequestList(destination)
    }

    @discardableResult
    func openChat(
        jid: String,
        owner: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        stanzaId: String
    ) -> Bool {
        guard let route = AppRoute.chatAtMessage(
            jid: jid,
            owner: owner,
            conversationType: conversationType,
            stanzaId: stanzaId
        ) else {
            return false
        }

        return self.route(route)
    }

    func addBlurredScreen() {
        guard ScreenLockPreferences.blurEnabled, appDelegate?.excludeBlur != true else { return }
        guard blurEffectView == nil,
              !PasscodeLockCoordinator.shared.isProtected,
              !ApplicationStateManager.shared.isPincodeShowed else {
            return
        }

        let blurEffect = UIBlurEffect(style: .light)
        let blurEffectView = UIVisualEffectView(effect: blurEffect)
        blurEffectView.frame = window.frame
        window.addSubview(blurEffectView)
        self.blurEffectView = blurEffectView
        appDelegate?.blurEffectView = blurEffectView
    }

    func removeBlurredScreen() {
        blurEffectView?.removeFromSuperview()
        blurEffectView = nil
        appDelegate?.blurEffectView = nil
    }

    var presentationRootViewController: UIViewController? {
        guard !PasscodeLockCoordinator.shared.isProtected else { return nil }
        switch CommonConfigManager.shared.interfaceType {
        case .tabs:
            return tabController ?? window.rootViewController
        case .split:
            return splitController ?? window.rootViewController
        }
    }

    func restorationActivity() -> NSUserActivity? {
        let activityType = [Bundle.main.bundleIdentifier ?? "xabber", "scene"].joined(separator: ".")
        let activity = NSUserActivity(activityType: activityType)
        activity.title = CommonConfigManager.shared.config.app_name

        switch CommonConfigManager.shared.interfaceType {
        case .tabs:
            activity.userInfo = [
                "interface_type": CommonConfigManager.shared.config.interface_type,
                "selected_tab": tabController?.selectedIndex ?? 0
            ]
        case .split:
            activity.userInfo = [
                "interface_type": CommonConfigManager.shared.config.interface_type
            ]
        }

        return activity
    }

    private func route(from connectionOptions: UIScene.ConnectionOptions) -> AppRoute? {
        if let notificationResponse = connectionOptions.notificationResponse,
           let route = AppRoute.notification(userInfo: notificationResponse.notification.request.content.userInfo) {
            return route
        }

        if let urlContext = connectionOptions.urlContexts.first {
            return .externalURL(urlContext.url)
        }

        if let activity = connectionOptions.userActivities.first {
            return .userActivity(activity)
        }

        return nil
    }

    private func route(from restorationActivity: NSUserActivity?) -> AppRoute? {
        guard let restorationActivity else {
            return nil
        }
        return .userActivity(restorationActivity)
    }

    private func makeOnboardingRoot() -> UIViewController {
        let vc = OnboardingViewController()
        let navigationController = UINavigationController(rootViewController: vc)
        navigationController.isNavigationBarHidden = true
        return navigationController
    }

    private func makeSplitRoot(userInfo: [AnyHashable: Any]?) -> UIViewController {
        let vc = UISplitViewController(style: .tripleColumn)
        MainSplitLayout.apply(to: vc)
        NavigationLargeTitlePolicy.apply(to: vc)
        vc.restorationIdentifier = "MainSplitViewController"
        vc.restoresFocusAfterTransition = true

        let chatsVc = LastChatsViewController()
        let primaryVc = LeftMenuViewController()
        let emptyChatVc = EmptyChatViewController()
        var chatViewController: ChatViewController? = nil

        if PushNotificationRoutePayload(userInfo: userInfo) == nil,
           let jid = userInfo?["jid"] as? String,
           let owner = userInfo?["owner"] as? String {
            chatViewController = ChatViewController()
            chatViewController?.jid = jid
            chatViewController?.owner = owner
            chatViewController?.conversationType = .regular
        }

        chatsVc.leftMenuSelectRootCategoryDelegate = primaryVc
        primaryVc.chatsVc = chatsVc
        chatsVc.splitDelegate = emptyChatVc
        NavigationLargeTitlePolicy.apply(to: chatsVc)
        vc.displayModeButtonVisibility = .never
        vc.preferredDisplayMode = .oneBesideSecondary
        vc.preferredSplitBehavior = .displace
        vc.primaryBackgroundStyle = .sidebar
        vc.delegate = self

        let chatsNvc = UINavigationController(rootViewController: chatsVc)
        NavigationLargeTitlePolicy.apply(to: chatsNvc, rootViewController: chatsVc)

        let detailNvc = UINavigationController(rootViewController: chatViewController ?? emptyChatVc)

        vc.viewControllers = [
            primaryVc,
            chatsNvc,
            detailNvc
        ]
        splitController = vc
        splitMenu = primaryVc
        NotifyManager.shared.leftMenuDelegate = primaryVc
        if ContinuousSplitBackgroundExperiment.mode(for: vc) != .inactive {
            return BackgroundRootContainerViewController(contentViewController: vc)
        }
        return vc
    }

    private func makeTabRoot(
        chatsViewController: LastChatsViewController? = nil,
        notificationsViewController:
            NotificationsListViewController? = nil
    ) -> UITabBarController {
        let vc = XabberTabBarViewController()
        vc.restorationIdentifier = "MainTabBarController"
        vc.restoresFocusAfterTransition = true

        let chatsVc = chatsViewController ?? LastChatsViewController()
        let contactsVc = ContactsViewController()
        let archivedVc = LastChatsViewController()
        archivedVc.filter.accept(.archived)
        let notificationsVc = notificationsViewController ??
            NotificationsListViewController()
        notificationsVc.leftMenuDelegate = self
        let callsVc = LastCallsViewController()
        let chatsNavigationController = Self.makeTopLevelSectionNavigationController(rootViewController: chatsVc)
        let contactsNavigationController = Self.makeTopLevelSectionNavigationController(rootViewController: contactsVc)
        let archivedNavigationController = Self.makeTopLevelSectionNavigationController(rootViewController: archivedVc)
        let notificationsNavigationController = Self.makeTopLevelSectionNavigationController(rootViewController: notificationsVc)
        let callsNavigationController = Self.makeTopLevelSectionNavigationController(rootViewController: callsVc)

        if CommonConfigManager.shared.config.support_calls {
            vc.viewControllers = [
                chatsNavigationController,
                contactsNavigationController,
                notificationsNavigationController,
                archivedNavigationController,
                callsNavigationController
            ]
        } else {
            vc.viewControllers = [
                chatsNavigationController,
                contactsNavigationController,
                notificationsNavigationController,
                archivedNavigationController
            ]
        }

        tabController = vc
        return vc
    }

    #if DEBUG || CHAT_PERFORMANCE_LAB
    internal func startChatPerformanceManualNativeBackFixture(
        descriptor: ChatPerformanceUITestLaunchDescriptor
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        precondition(
            descriptor.openScenario == nil,
            "The native-back fixture must stay outside the open matrix"
        )
        CommonConfigManager.shared.config.interface_type =
            CommonConfigManager.InterfaceType.tabs.rawValue
        splitController = nil
        splitMenu = nil
        tabController = nil
        NotifyManager.shared.leftMenuDelegate = nil
        NotifyManager.shared.resetPendingMessageNotificationChatRouteForTesting()

        let destination = ChatPerformanceFixtureViewController(
            descriptor: descriptor
        )
        let host =
            ChatPerformanceManualNativeBackLastChatsHostViewController(
                destination: destination
            )
        let root = makeTabRoot(chatsViewController: host)
        window.rootViewController = MinimizedBotAppRootContainer(content: root)
        root.view.accessibilityIdentifier =
            ChatPerformanceManualNativeBackAccessibility.tabShell
        if let navigationController = root.viewControllers?.first
            as? UINavigationController {
            navigationController.view.accessibilityIdentifier =
                ChatPerformanceManualNativeBackAccessibility.navigationShell
        }
        applyCompatibilityReferences()
    }

    internal func startChatPerformanceProductionRouteFixture(
        descriptor: ChatPerformanceUITestLaunchDescriptor
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        CommonConfigManager.shared.config.interface_type =
            CommonConfigManager.InterfaceType.tabs.rawValue
        splitController = nil
        splitMenu = nil
        tabController = nil
        NotifyManager.shared.leftMenuDelegate = nil
        NotifyManager.shared.resetPendingMessageNotificationChatRouteForTesting()

        let destination = ChatPerformanceFixtureViewController(
            descriptor: descriptor
        )
        let host = ChatPerformanceLastChatsRouteHostViewController(
            descriptor: descriptor,
            destination: destination,
            rootCoordinator: self
        )
        let notificationsHost:
            ChatPerformanceMentionNotificationsRouteHostViewController? =
                descriptor.openScenario == .mentionDeletedAdvance
                ? ChatPerformanceMentionNotificationsRouteHostViewController(
                    descriptor: descriptor,
                    destination: destination
                )
                : nil

        var coldPendingBeforeRoot = 0
        if descriptor.openScenario == .coldPushExact {
            guard let request = destination.pendingOpenMessageRequest,
                  request.source == .pushNotification,
                  request.owner == destination.owner,
                  request.chatJid == destination.jid,
                  request.conversationType == destination.conversationType,
                  request.anchor.archivedId?.isEmpty == false ||
                    request.anchor.messageId?.isEmpty == false else {
                preconditionFailure(
                    "P04 requires one complete exact push request"
                )
            }
            let payload = PushNotificationRoutePayload.message(
                owner: request.owner,
                routeJid: request.chatJid,
                conversationType: request.conversationType.rawValue,
                stanzaId: request.anchor.archivedId,
                messageId: request.anchor.messageId,
                stanza: nil,
                senderJid: request.anchor.authorId,
                senderNickname: nil,
                groupchat: request.conversationType == .group
                    ? request.chatJid
                    : nil,
                timestamp: request.anchor.sourceDate?
                    .timeIntervalSinceReferenceDate
            )
            _ = NotifyManager.shared.onTouchNotificationRoute(
                payload,
                atStart: true,
                handler: nil
            )
            guard let pendingRoute = NotifyManager.shared
                .performancePendingMessageNotificationChatRoute else {
                preconditionFailure(
                    "P04 notification must remain pending before root install"
                )
            }
            coldPendingBeforeRoot = 1
            host.installColdPendingRoute(pendingRoute)
        }

        let root = makeTabRoot(
            chatsViewController: host,
            notificationsViewController: notificationsHost
        )
        window.rootViewController = MinimizedBotAppRootContainer(content: root)
        if let notificationsHost {
            host.attachP13SourceHost(notificationsHost)
            notificationsHost.bind(
                lastChatsRouteHost: host,
                rootCoordinator: self
            )
            root.selectedIndex = 2
        }
        host.rootDidInstall(coldPendingBeforeRoot: coldPendingBeforeRoot)
        applyCompatibilityReferences()
    }
    #endif

    private func openChat(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        openMessageRequest: ChatOpenMessageRequest? = nil,
        navigationSource explicitNavigationSource: ChatOpenNavigationSource? = nil,
        configure configureCallback: ((ChatViewController?) -> Void)? = nil
    ) -> Bool {
        let navigationSource = explicitNavigationSource ?? (
            openMessageRequest?.source == .pushNotification
                ? .notification
                : .standard
        )
        switch CommonConfigManager.shared.interfaceType {
        case .split:
            if let leftMenuDelegate = NotifyManager.shared.leftMenuDelegate {
                return leftMenuDelegate.openChatlistWithChat(
                    owner: owner,
                    jid: jid,
                    conversationType: conversationType,
                    openMessageRequest: openMessageRequest,
                    navigationSource: navigationSource,
                    configure: configureCallback
                )
            }

            if let lastChats = splitController?.viewController(for: .supplementary)
                as? UINavigationController,
               let lastChats = lastChats.topViewController
                as? LastChatsViewController {
                return lastChats.stackNewChat(
                    owner: owner,
                    jid: jid,
                    conversationType: conversationType,
                    openMessageRequest: openMessageRequest,
                    navigationSource: navigationSource,
                    configure: configureCallback
                )
            }

            guard navigationSource != .notification else {
                return false
            }

            let vc = ChatViewController()
            vc.owner = owner
            vc.jid = jid
            vc.conversationType = conversationType
            _ = vc.acceptChatOpenPerformanceTrace(
                purpose: .fallbackRoute,
                semanticTargetFingerprint:
                    vc.chatOpenPerformanceSemanticTargetFingerprint(
                        for: openMessageRequest
                    )
            )
            configureCallback?(vc)
            if let openMessageRequest {
                vc.queueOpenMessageRequest(openMessageRequest)
            }
            if let presenter = splitController?.viewControllers
                .compactMap({ $0 as? UINavigationController })
                .first(where: { $0.topViewController is LastChatsViewController })?
                .topViewController ?? splitController {
                showStacked(vc, in: presenter)
            }
            return splitController != nil

        case .tabs:
            guard let tabController,
                  let navigationController = tabController.viewControllers?.first as? UINavigationController else {
                return false
            }

            tabController.selectedIndex = 0
            let root = navigationController.viewControllers.first
            if let lastChats = root as? LastChatsViewController {
                return lastChats.stackNewChat(
                    owner: owner,
                    jid: jid,
                    conversationType: conversationType,
                    openMessageRequest: openMessageRequest,
                    navigationSource: navigationSource,
                    configure: configureCallback
                )
            } else {
                guard navigationSource != .notification else {
                    return false
                }
                let vc = ChatViewController()
                vc.owner = owner
                vc.jid = jid
                vc.conversationType = conversationType
                _ = vc.acceptChatOpenPerformanceTrace(
                    purpose: .fallbackRoute,
                    semanticTargetFingerprint:
                        vc.chatOpenPerformanceSemanticTargetFingerprint(
                            for: openMessageRequest
                        )
                )
                configureCallback?(vc)
                if let openMessageRequest {
                    vc.queueOpenMessageRequest(openMessageRequest)
                }
                navigationController.pushViewController(vc, animated: false)
                return true
            }
        }
    }

    private func routeTabRequestList(
        _ destination: PushNotificationRequestListDestination
    ) -> Bool {
        guard let tabController,
              let controllers = tabController.viewControllers,
              controllers.indices.contains(1),
              let navigationController = controllers[1] as? UINavigationController,
              let contactsRoot = navigationController.viewControllers.first
                as? ContactsViewController else {
            return false
        }

        tabController.selectedIndex = 1
        navigationController.popToRootViewController(animated: false)

        switch destination {
        case .contactRequests:
            contactsRoot.isGroup = false
            contactsRoot.leftMenuDelegate = self
            applyRequestListCategory(destination.categoryKey, to: contactsRoot)
        case .groupInvitations:
            let groupsController = ContactsViewController()
            groupsController.isGroup = true
            groupsController.leftMenuDelegate = self
            applyRequestListCategory(destination.categoryKey, to: groupsController)
            navigationController.pushViewController(groupsController, animated: false)
        }
        return true
    }

    private func applyRequestListCategory(
        _ category: String,
        to controller: ContactsViewController
    ) {
        if controller.isViewLoaded {
            controller.selectSpecialCategory(category)
        } else {
            controller.didSelectSpecialCategory(category)
        }
    }

    private func applyCompatibilityReferences() {
        appDelegate?.window = window
        appDelegate?.splitController = splitController
        appDelegate?.tabController = tabController
        appDelegate?.currentPresentedVc = currentPresentedVc
    }
}

/// Holds the minimized bar in the current scene without owning the mini app.
final class MinimizedBotAppRootContainer: UIViewController {
    let content: UIViewController
    private var contentBottom: NSLayoutConstraint?
    private var originalCornerRadius: CGFloat?
    private var originalMaskedCorners: CACornerMask = []
    private var originalCornerCurve: CALayerCornerCurve = .circular
    private var originalMasksToBounds = false

    init(content: UIViewController) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override var childForStatusBarStyle: UIViewController? { content }
    override var childForStatusBarHidden: UIViewController? { content }
    override var childForHomeIndicatorAutoHidden: UIViewController? { content }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { content.supportedInterfaceOrientations }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        addChild(content)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content.view)
        let bottom = content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        contentBottom = bottom
        NSLayoutConstraint.activate([
            content.view.topAnchor.constraint(equalTo: view.topAnchor),
            content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom
        ])
        content.didMove(toParent: self)
    }

    func reserveBottom(_ height: CGFloat) {
        loadViewIfNeeded()
        contentBottom?.constant = -max(0, height)
        let layer = content.view.layer
        if height > 0 {
            if originalCornerRadius == nil {
                originalCornerRadius = layer.cornerRadius
                originalMaskedCorners = layer.maskedCorners
                originalCornerCurve = layer.cornerCurve
                originalMasksToBounds = layer.masksToBounds
            }
            layer.cornerRadius = 30
            layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        } else if let originalCornerRadius {
            layer.cornerRadius = originalCornerRadius
            layer.maskedCorners = originalMaskedCorners
            layer.cornerCurve = originalCornerCurve
            layer.masksToBounds = originalMasksToBounds
            self.originalCornerRadius = nil
        }
    }
}

/// Draws the exposed background below a rounded content area in a split column.
final class MinimizedBotAppSeparator: UIView {
    private let shape = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        shape.fillColor = UIColor.black.cgColor
        shape.fillRule = .evenOdd
        layer.addSublayer(shape)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shape.frame = bounds
        let path = UIBezierPath(rect: bounds)
        let content = CGRect(x: 0, y: -30, width: bounds.width, height: 60)
        path.append(UIBezierPath(roundedRect: content,
                                 byRoundingCorners: [.bottomLeft, .bottomRight],
                                 cornerRadii: CGSize(width: 30, height: 30)))
        shape.path = path.cgPath
    }
}

private final class MinimizedBotAppLayoutObserver: UIView {
    var onGeometryChange: (() -> Void)?
    private var previousFrame: CGRect = .null
    private var previousSafeArea: UIEdgeInsets = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let frame = superview?.convert(superview?.bounds ?? .zero, to: window) ?? .null
        let safeArea = superview?.safeAreaInsets ?? .zero
        guard frame != previousFrame || safeArea != previousSafeArea else { return }
        previousFrame = frame
        previousSafeArea = safeArea
        onGeometryChange?()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }
}

final class MinimizedBotAppBarHost {
    private weak var coordinator: AppRootCoordinator?
    private weak var container: UIViewController?
    private var bar: UIView?
    private let fill = UIView()
    private let separator = MinimizedBotAppSeparator()
    private let layoutObserver = MinimizedBotAppLayoutObserver()
    private var constraints: [NSLayoutConstraint] = []
    private var layoutObserverConstraints: [NSLayoutConstraint] = []
    private var keyboardObserver: NSObjectProtocol?
    private var keyboardFrame: CGRect = .null
    private var appliedInset: CGFloat = 0
    private var lastBottom: CGFloat?
    private var lastDockedKeyboard: Bool?
    private var isRefreshing = false

    init(coordinator: AppRootCoordinator) {
        self.coordinator = coordinator
        fill.backgroundColor = .secondarySystemBackground
        fill.layer.cornerRadius = 30
        fill.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        fill.layer.cornerCurve = .continuous
        fill.clipsToBounds = true
        fill.isUserInteractionEnabled = false
        layoutObserver.isUserInteractionEnabled = false
        layoutObserver.onGeometryChange = { [weak self] in self?.refresh() }
        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            self.keyboardFrame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .null
            self.refresh()
            let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
            let curve = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
            let options = UIView.AnimationOptions(rawValue: curve << 16).union([.beginFromCurrentState, .allowUserInteraction])
            UIView.animate(withDuration: duration, delay: 0, options: options) { [weak self] in
                self?.container?.view.layoutIfNeeded()
            }
        }
    }

    deinit {
        if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
        detach()
    }

    func install(_ bar: UIView) {
        if self.bar !== bar {
            detach()
            self.bar = bar
        }
        refresh()
    }

    func remove(_ bar: UIView) {
        guard self.bar === bar else { return }
        detach()
        self.bar = nil
        updateVisibleChat()
    }

    func affects(_ view: UIView) -> Bool {
        guard let bar, let hostView = container?.viewIfLoaded,
              !(container is MinimizedBotAppRootContainer),
              bar.superview === hostView, !bar.isHidden,
              view.window != nil, view.window === hostView.window,
              view === hostView || view.isDescendant(of: hostView),
              !keyboardFrame.isNull else { return false }
        let keyboard = Self.keyboardFrame(keyboardFrame, in: hostView).intersection(hostView.bounds)
        guard !keyboard.isNull, keyboard.width >= hostView.bounds.width - 1,
              keyboard.maxY >= hostView.bounds.maxY - 1 else { return false }
        let barFrame = hostView.convert(hostView.bounds, to: view.window)
        let viewFrame = view.convert(view.bounds, to: view.window)
        return barFrame.maxX > viewFrame.minX && viewFrame.maxX > barFrame.minX
    }

    static func keyboardFrame(_ frame: CGRect, in view: UIView) -> CGRect {
        guard !frame.isNull, let window = view.window else { return .null }
        let frameInWindow = window.convert(frame, from: window.screen.coordinateSpace)
        return view.convert(frameInWindow, from: window)
    }

    private func updateVisibleChat() {
        guard let root = coordinator?.presentationRootViewController,
              let chat = Self.visibleController(from: root) as? ChatViewController else { return }
        chat.updateChatInputKeyboardLayoutMode()
    }

    static func visibleController(from controller: UIViewController) -> UIViewController {
        if let presented = controller.presentedViewController, !presented.isBeingDismissed {
            return visibleController(from: presented)
        }
        if let navigation = controller as? UINavigationController, let visible = navigation.visibleViewController {
            return visibleController(from: visible)
        }
        if let tab = controller as? UITabBarController, let selected = tab.selectedViewController {
            return visibleController(from: selected)
        }
        if let container = controller as? MinimizedBotAppRootContainer {
            return visibleController(from: container.content)
        }
        if let background = controller as? BackgroundRootContainerViewController {
            return visibleController(from: background.contentViewController)
        }
        if let split = controller as? UISplitViewController {
            let columns: [UISplitViewController.Column] = split.isCollapsed
                ? [.compact, .supplementary, .secondary] : [.secondary, .supplementary, .primary]
            if let visible = columns.compactMap({ split.viewController(for: $0) })
                .first(where: { $0.viewIfLoaded?.window != nil }) {
                return visibleController(from: visible)
            }
        }
        return controller
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        guard let coordinator, let bar, let root = coordinator.presentationRootViewController,
              root.viewIfLoaded?.window === coordinator.window else { return }
        var target: UIViewController = root
        if let container = coordinator.window.rootViewController as? MinimizedBotAppRootContainer,
           root.view.isDescendant(of: container.view) {
            target = container
        }
        if UIDevice.current.userInterfaceIdiom == .pad,
           let split = coordinator.splitController ?? (root as? UISplitViewController), !split.isCollapsed {
            let columns: [UISplitViewController.Column] = [.primary, .supplementary, .secondary]
            let candidates = columns.compactMap { split.viewController(for: $0) }
                .filter { $0.viewIfLoaded?.window === coordinator.window && !$0.view.isHidden && $0.view.bounds.width > 0 }
            target = candidates.max {
                $0.view.convert($0.view.bounds, to: coordinator.window).maxX <
                    $1.view.convert($1.view.bounds, to: coordinator.window).maxX
            } ?? root
        }
        if UIDevice.current.userInterfaceIdiom == .phone {
            let visible = Self.visibleController(from: root)
            if let navigation = visible.navigationController,
               navigation.presentingViewController != nil,
               !(navigation.viewControllers.first is BotMiniAppViewController),
               navigation.viewIfLoaded?.window === coordinator.window {
                target = navigation
            }
        }
        if container !== target {
            detach()
            container = target
            appliedInset = target is MinimizedBotAppRootContainer ? 0 :
                BotMiniAppMinimizedBar.height + BotMiniAppMinimizedBar.contentSpacing
            target.additionalSafeAreaInsets.bottom += appliedInset
            target.view.addSubview(layoutObserver)
            layoutObserver.translatesAutoresizingMaskIntoConstraints = false
            layoutObserverConstraints = [
                layoutObserver.leadingAnchor.constraint(equalTo: target.view.leadingAnchor),
                layoutObserver.trailingAnchor.constraint(equalTo: target.view.trailingAnchor),
                layoutObserver.topAnchor.constraint(equalTo: target.view.topAnchor),
                layoutObserver.bottomAnchor.constraint(equalTo: target.view.bottomAnchor)
            ]
            NSLayoutConstraint.activate(layoutObserverConstraints)
            target.view.addSubview(fill)
            target.view.addSubview(separator)
            target.view.addSubview(bar)
            fill.translatesAutoresizingMaskIntoConstraints = false
            separator.translatesAutoresizingMaskIntoConstraints = false
            bar.translatesAutoresizingMaskIntoConstraints = false
        }
        target.view.bringSubviewToFront(fill)
        target.view.bringSubviewToFront(separator)
        target.view.bringSubviewToFront(bar)
        let view = target.view!
        let safeBottom = max(0, view.safeAreaInsets.bottom - appliedInset)
        let overlap = Self.keyboardFrame(keyboardFrame, in: view).intersection(view.bounds)
        let dockedKeyboard = !overlap.isNull && overlap.width >= view.bounds.width - 1 && overlap.maxY >= view.bounds.maxY - 1
        let bottom = dockedKeyboard ? overlap.height : safeBottom
        (target as? MinimizedBotAppRootContainer)?.reserveBottom(
            BotMiniAppMinimizedBar.height + BotMiniAppMinimizedBar.contentSpacing + bottom)
        separator.isHidden = target is MinimizedBotAppRootContainer
        guard lastBottom != bottom || lastDockedKeyboard != dockedKeyboard || constraints.isEmpty else {
            updateVisibleChat()
            return
        }
        NSLayoutConstraint.deactivate(constraints)
        lastBottom = bottom
        lastDockedKeyboard = dockedKeyboard
        constraints = [
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottom),
            bar.heightAnchor.constraint(equalToConstant: BotMiniAppMinimizedBar.height),
            separator.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bar.topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 34),
            fill.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            fill.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            fill.topAnchor.constraint(equalTo: bar.topAnchor),
            fill.bottomAnchor.constraint(equalTo: dockedKeyboard ? bar.bottomAnchor : view.bottomAnchor)
        ]
        NSLayoutConstraint.activate(constraints)
        updateVisibleChat()
    }

    private func detach() {
        NSLayoutConstraint.deactivate(constraints)
        constraints.removeAll()
        NSLayoutConstraint.deactivate(layoutObserverConstraints)
        layoutObserverConstraints.removeAll()
        lastBottom = nil
        lastDockedKeyboard = nil
        bar?.removeFromSuperview()
        fill.removeFromSuperview()
        separator.removeFromSuperview()
        layoutObserver.removeFromSuperview()
        (container as? MinimizedBotAppRootContainer)?.reserveBottom(0)
        if let container, appliedInset != 0 {
            container.additionalSafeAreaInsets.bottom -= appliedInset
        }
        appliedInset = 0
        container = nil
    }
}

extension AppRootCoordinator: UISplitViewControllerDelegate {
    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column {
        NavigationLargeTitlePolicy.apply(to: svc)
        return .supplementary
    }
}

extension AppRootCoordinator: LeftMenuSelectRootScreenDelegate {
    @discardableResult
    func selectRootScreenAndCategory(screen key: String, category: String?) -> Bool {
        switch key {
        case "chat":
            guard let tabController else { return false }
            tabController.selectedIndex = 0
            return true
        case "contacts" where category == "show_all_contacts":
            return routeTabRequestList(
                .contactRequests(owner: "")
            )
        case "groups" where category == "show_all_invites":
            return routeTabRequestList(
                .groupInvitations(owner: "")
            )
        default:
            return false
        }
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
        openChat(
            owner: owner,
            jid: jid,
            conversationType: conversationType,
            openMessageRequest: openMessageRequest,
            navigationSource: navigationSource,
            configure: configure
        )
    }
}

enum SceneWindowProvider {
    static var activeWindow: UIWindow? {
        if let window = AppRootCoordinator.active?.window {
            return window
        }

        if let foregroundWindow = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }) {
            return foregroundWindow
        }

        if let sceneWindow = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { !$0.isHidden }) {
            return sceneWindow
        }

        return (UIApplication.shared.delegate as? AppDelegate)?.window
    }

    static var presentationRootViewController: UIViewController? {
        guard !PasscodeLockCoordinator.shared.isProtected else { return nil }
        return AppRootCoordinator.active?.presentationRootViewController ?? activeWindow?.rootViewController
    }

    static func topMostViewController(base: UIViewController? = presentationRootViewController) -> UIViewController? {
        if let nav = base as? UINavigationController {
            return topMostViewController(base: nav.visibleViewController)
        }

        if let tab = base as? UITabBarController,
           let selected = tab.selectedViewController {
            return topMostViewController(base: selected)
        }

        if let presented = base?.presentedViewController {
            return topMostViewController(base: presented)
        }

        return base
    }
}

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    var rootCoordinator: AppRootCoordinator?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        let coordinator = AppRootCoordinator(
            window: window,
            appDelegate: UIApplication.shared.delegate as? AppDelegate
        )
        self.window = window
        self.rootCoordinator = coordinator
        coordinator.start(
            connectionOptions: connectionOptions,
            restorationActivity: session.stateRestorationActivity
        )

        AppearanceCoordinator.shared.apply(to: window)
        if PasscodeLockCoordinator.shared.isShowing {
            window.isHidden = false
        } else {
            window.makeKeyAndVisible()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        rootCoordinator?.sceneWillResignActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        rootCoordinator?.sceneDidEnterBackground()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        rootCoordinator?.sceneWillEnterForeground()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        rootCoordinator?.sceneDidBecomeActive()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        rootCoordinator?.sceneDidDisconnect()
        rootCoordinator = nil
        window = nil
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else {
            return
        }
        _ = rootCoordinator?.route(.externalURL(url))
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        _ = rootCoordinator?.route(.userActivity(userActivity))
    }

    func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? {
        rootCoordinator?.restorationActivity()
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(false)
    }
}

#if DEBUG || CHAT_PERFORMANCE_LAB
/// A real Recents screen and real chat, with only their storage and archive
/// search response supplied by the isolated UI-test fixture.
private enum GlobalSearchNativeMockFixture {
    static var isEnabled: Bool {
        GlobalSearchMockFixture.isEnabled &&
            ProcessInfo.processInfo.arguments.contains("--xabber-global-search-native-route")
    }

    private static var realmLease: Realm?
    static var requiresRemoteLoad: Bool {
        isEnabled && ProcessInfo.processInfo.arguments.contains("--xabber-global-search-remote-load")
    }

    static func makeMessage(_ ordinal: Int, owner: String, peer: String) -> MessageStorageItem {
        let message = MessageStorageItem()
        message.messageId = "global-native-message-\(ordinal)"
        message.primary = MessageStorageItem.genPrimary(messageId: message.messageId, owner: owner)
        message.owner = owner
        message.opponent = peer
        message.conversationType = .regular
        message.archivedId = ordinal == 42 ? "archive-1" : String(format: "archive-%@-%03d", ordinal < 42 ? "0" : "2", ordinal)
        message.mamArchiveId = message.archivedId
        message.date = Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + ordinal * 60))
        message.sentDate = message.date
        message.body = ordinal == 42 ? "Meet me in the garden" : "Global native fixture message \(ordinal)"
        message.outgoing = ordinal.isMultiple(of: 3)
        message.isRead = true
        message.state = .read
        return message
    }

    static func makeRoot() -> UIViewController {
        precondition(isEnabled)
        do {
            let realm = try WRealm.safe()
            precondition(realm.configuration.inMemoryIdentifier != nil)
            realmLease = realm
            let owner = GlobalSearchMockFixture.owner
            let peer = GlobalSearchMockFixture.peer
            let type = ClientSynchronizationManager.ConversationType.regular
            let generation: UInt64 = 42
            let fingerprint = "session:\(generation)"
            let remoteLoad = requiresRemoteLoad
            let messages = (0..<100).map { makeMessage($0, owner: owner, peer: peer) }
            try realm.write {
                let account = AccountStorageItem()
                account.jid = owner
                account.enabled = true
                account.savePassword = false
                realm.add(account, update: .modified)
                for (ordinal, message) in messages.enumerated() where !remoteLoad || ordinal != 42 {
                    realm.add(message, update: .modified)
                }
                let chat = LastChatsStorageItem()
                chat.primary = LastChatsStorageItem.genPrimary(jid: peer, owner: owner, conversationType: type)
                chat.owner = owner
                chat.jid = peer
                chat.conversationType = type
                chat.messageDate = messages[99].date
                chat.lastMessageId = messages[99].messageId
                chat.syncSnapshotLastArchiveId = messages[99].archivedId
                realm.add(chat, update: .modified)
                if !remoteLoad {
                    let coverage = ConversationArchiveCoverageStorageItem.ensure(
                        key: ArchiveConversationKey(owner: owner, jid: peer, conversationType: type), in: realm
                    )
                    let cursors = messages.compactMap { ArchiveCursor(rawValue: $0.mamArchiveId) }
                    if cursors.count == messages.count,
                       let segment = ArchiveCoverageSegment(orderedArchiveIDs: cursors,
                           reachesArchiveStart: true, reachesLiveEdge: true,
                           fingerprint: fingerprint, isVerified: true) {
                        coverage.segments = [segment]
                    }
                    coverage.coverageGeneration = 1
                    coverage.lastObservedXEPSYNCFingerprint = fingerprint
                    coverage.updatedAt = Date()
                }
            }
            if remoteLoad {
                let target = messages[42]
                precondition(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: target.primary) == nil)
                precondition(realm.objects(MessageStorageItem.self).filter(
                    "owner == %@ AND opponent == %@ AND mamArchiveId == %@", owner, peer, "archive-1"
                ).isEmpty)
            }
            AccountManager.shared.add(withJid: owner, autoConnect: false)
            AccountManager.shared.markAsConnected(jid: owner)
            guard let account = AccountManager.shared.find(for: owner) else {
                fatalError("Could not create isolated global-search account")
            }
            let navigation = UINavigationController(rootViewController: UIViewController())
            let marker = UILabel(frame: CGRect(x: 2, y: 110, width: 2, height: 2))
            if remoteLoad {
                marker.text = "Target initially absent"
                marker.textColor = .clear
                marker.isAccessibilityElement = true
                marker.accessibilityIdentifier = "fixture.global.native.target-absent"
                navigation.view.addSubview(marker)
            }
            let engine = AccountArchiveEngine(
                owner: owner, repository: RealmArchiveCoverageRepository(),
                transport: GlobalSearchNativeArchiveTransport(remoteLoad: remoteLoad) { [weak navigation, weak marker] in
                    DispatchQueue.main.async {
                        guard let navigation, let marker else { return }
                        marker.accessibilityIdentifier = "fixture.global.native.target-loaded"
                        marker.text = "Target loaded from mock archive"
                        if let window = navigation.view.window { window.addSubview(marker) }
                        else { navigation.view.bringSubviewToFront(marker) }
                    }
                },
                admissionProvider: GlobalSearchNativeAdmissionProvider()
            )
            account.archiveEngine = engine
            Task { @MainActor in
                await engine.connectionDidBecomeReady(generation: generation)
                navigation.setViewControllers([LastChatsViewController()], animated: false)
                if remoteLoad { navigation.view.bringSubviewToFront(marker) }
            }
            return navigation
        } catch {
            fatalError("Could not set up isolated global-search native fixture: \(error)")
        }
    }
}

/// Supplies page receipts and persists their messages without using the network.
private actor GlobalSearchNativeArchiveTransport: ArchiveTransport {
    private let remoteLoad: Bool
    private let onTargetPersisted: () -> Void
    private var targetPersisted = false

    init(remoteLoad: Bool, onTargetPersisted: @escaping () -> Void) {
        self.remoteLoad = remoteLoad
        self.onTargetPersisted = onTargetPersisted
    }

    func request(_ request: ArchiveTransportRequest,
                 priority: ArchiveIntentPriority) async throws -> ArchiveTransportReceipt {
        guard remoteLoad,
              request.conversation.owner == GlobalSearchMockFixture.owner,
              request.conversation.jid == GlobalSearchMockFixture.peer,
              request.conversation.conversationType == .regular else {
            throw ArchiveTransportError.protocolViolation
        }
        let ids = (0..<100).map { ordinal in
            ordinal == 42 ? "archive-1" : String(format: "archive-%@-%03d", ordinal < 42 ? "0" : "2", ordinal)
        }
        let matching: [Int]
        let selected: [Int]
        switch request.locator {
        case .archiveID(let cursor):
            matching = ids.indices.filter { ids[$0] == cursor.rawValue }
            selected = matching
        case .older(let cursor):
            guard let index = ids.firstIndex(of: cursor.rawValue) else { throw ArchiveTransportError.malformedCursor }
            matching = Array(0..<index)
            selected = Array(matching.suffix(request.pageSize))
        case .newer(let cursor):
            guard let index = ids.firstIndex(of: cursor.rawValue) else { throw ArchiveTransportError.malformedCursor }
            matching = Array((index + 1)..<ids.count)
            selected = Array(matching.prefix(request.pageSize))
        case .latest:
            matching = Array(ids.indices)
            selected = Array(matching.suffix(request.pageSize))
        default:
            throw ArchiveTransportError.protocolViolation
        }
        let isExactTarget: Bool
        if case .archiveID(let cursor) = request.locator {
            isExactTarget = cursor.rawValue == "archive-1"
        } else {
            isExactTarget = false
        }
        // A foreground/latest request must never prepopulate the searched row.
        if !targetPersisted && selected.contains(42) && !isExactTarget {
            throw ArchiveTransportError.protocolViolation
        }
        let realm = try WRealm.safe()
        guard realm.configuration.inMemoryIdentifier != nil else { throw ArchiveTransportError.storage }
        let owner = request.conversation.owner
        let peer = request.conversation.jid
        if isExactTarget && !targetPersisted {
            let primary = MessageStorageItem.genPrimary(messageId: "global-native-message-42", owner: owner)
            guard realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary) == nil,
                  realm.objects(MessageStorageItem.self).filter(
                    "owner == %@ AND opponent == %@ AND mamArchiveId == %@", owner, peer, "archive-1"
                  ).isEmpty else { throw ArchiveTransportError.protocolViolation }
        }
        let messages = selected.map { GlobalSearchNativeMockFixture.makeMessage($0, owner: owner, peer: peer) }
        let primaries = messages.map(\.primary)
        try realm.write { messages.forEach { realm.add($0, update: .modified) } }
        if isExactTarget && !targetPersisted {
            targetPersisted = true
            onTargetPersisted()
        }
        let chronological = selected.map { ids[$0] }
        let transmitted = request.usesFlippedPage ? Array(chronological.reversed()) : chronological
        return ArchiveTransportReceipt(
            queryID: request.queryID, connectionGeneration: request.connectionGeneration,
            resultArchiveIDs: transmitted, messagePrimaryIDs: primaries,
            first: transmitted.first ?? "", last: transmitted.last ?? "",
            complete: selected.count == matching.count, cheapPageCount: matching.count,
            deliveredResultCount: selected.count, persistedResultCount: selected.count,
            intentionallyConsumedResultCount: 0, failedPersistenceCount: 0, finalReceived: true
        )
    }
    func promote(descriptor: ArchiveIntentDescriptor, connectionGeneration: UInt64,
                 to priority: ArchiveIntentPriority) async {}
    func searchPage(_ request: ArchiveSearchTransportRequest,
                    priority: ArchiveIntentPriority) async throws -> ArchiveSearchTransportReceipt {
        throw ArchiveTransportError.protocolViolation
    }
}

private struct GlobalSearchNativeAdmissionProvider: ArchiveConversationAdmissionProviding {
    func connectionDidBecomeReady(generation: UInt64) async {}
    func connectionDidDisconnect() async {}
    func admit(_ conversation: ArchiveConversationKey,
               connectionGeneration: UInt64) async throws -> ArchiveConversationAdmissionResult {
        guard conversation.conversationType == .regular else {
            throw ArchiveConversationAdmissionError.ownerMismatch
        }
        return .notRequired
    }
}
#endif
