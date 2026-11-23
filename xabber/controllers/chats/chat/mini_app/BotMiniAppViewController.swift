import UIKit
import WebKit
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
                        requiresConfirmation: Bool, isCurrent: @escaping () -> Bool,
                        completion: @escaping (Result) -> Void) {
        guard Thread.isMainThread, let url = descriptor.request.url,
              let bare = XMPPJID(string: bot)?.bare, bare == bot,
              chat.owner == owner, XMPPJID(string: chat.jid)?.bare == bot,
              chat.conversationType == .regular, let realm = try? WRealm.safe() else {
            completion(.unavailable)
            return
        }
        let scene = chat.viewIfLoaded?.window?.windowScene
        let botEligible = realm.object(ofType: BlockStorageItem.self, forPrimaryKey: [bot, owner].prp()) == nil &&
            BotCatalogStore(owner: owner).snapshot(jid: bot, realm: realm)?.isBot == true
        let context = BotMiniAppPresentationPolicy.Context(
            expectedScene: sceneID, actualScene: scene?.session.persistentIdentifier,
            isForeground: scene?.activationState == .foregroundActive,
            accountMatches: AccountManager.shared.find(for: owner) === account,
            botEligible: botEligible, isCurrent: isCurrent(), isPresenting: chat.presentedViewController != nil)
        guard BotMiniAppPresentationPolicy.canPresent(context),
              let identity = BotMiniAppSession.Identity(owner: owner, bot: bot, appID: nil, url: url, sceneID: sceneID) else {
            completion(.unavailable)
            return
        }
        if requiresConfirmation {
            YesNoPresenter().present(in: chat,
                title: L10n.text("open_this_link", fallback: "Open this link?"),
                message: identity.origin.host,
                yesText: L10n.text("common__action__open", fallback: "Open"),
                noText: L10n.text("common__action__cancel", fallback: "Cancel"),
                animated: true, confirmAfterDismissal: true) { approved in
                    guard approved else { completion(.unavailable); return }
                    present(descriptor, from: chat, account: account, owner: owner, bot: bot,
                            sceneID: sceneID, requiresConfirmation: false, isCurrent: isCurrent,
                            completion: completion)
                }
            return
        }
        guard let controller = BotMiniAppViewController(session: BotMiniAppSession(identity: identity),
                                                        request: descriptor.request, title: bot,
                                                        closeTitle: L10n.text("common__action__close", fallback: "Close")) else {
            completion(.unsupportedMethod)
            return
        }
        let navigation = UINavigationController(rootViewController: controller)
        controller.onClose = { [weak navigation] in navigation?.dismiss(animated: true) }
        controller.onExternalLink = { [weak controller] url in
            guard let controller, isCurrent() else { return }
            YesNoPresenter().present(in: controller,
                title: L10n.text("open_this_link", fallback: "Open this link?"),
                message: url.host ?? "",
                yesText: L10n.text("common__action__open", fallback: "Open"),
                noText: L10n.text("common__action__cancel", fallback: "Cancel"),
                animated: true, confirmAfterDismissal: true) { approved in
                    guard approved, isCurrent(), controller.session.state != .closed else { return }
                    UIApplication.shared.open(url, options: [:])
                }
        }
        chat.present(navigation, animated: true) { navigation.presentationController?.delegate = controller }
        completion(.presented)
    }
}

enum BotMiniAppWebViewFactory {
    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController = WKUserContentController()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        return configuration
    }
}

/// A scene-owned web surface. POST must remain disabled until redirects are
/// verified on an actual HTTPS server and cannot forward the initial body.
final class BotMiniAppViewController: UIViewController, WKNavigationDelegate, UIAdaptivePresentationControllerDelegate {
    enum Failure {
        case navigation
        case webProcessTerminated
    }

    let session: BotMiniAppSession
    var onExternalLink: ((URL) -> Void)?
    var onFailure: ((Failure) -> Void)?
    var onClose: (() -> Void)?
    var onWebViewCreated: ((WKWebView) -> Void)?
    var onDocumentInvalidated: (() -> Void)?
    var onDocumentCommitted: ((WKWebView, UUID) -> Void)?

    private let request: URLRequest
    private let policy: BotMiniAppNavigationPolicy
    private let closeTitle: String
    private var webView: WKWebView?
    private var document: UUID?
    private var currentNavigation: WKNavigation?
    private var closed = false

    init?(session: BotMiniAppSession, request: URLRequest, title: String, closeTitle: String) {
        guard (request.httpMethod ?? "GET").uppercased() == "GET", request.httpBody == nil,
              request.httpBodyStream == nil, let url = request.url,
              let origin = BotMiniAppSession.Origin(url: url), origin == session.identity.origin,
              let policy = BotMiniAppNavigationPolicy(initialURL: url) else { return nil }
        self.session = session
        self.request = request
        self.policy = policy
        self.closeTitle = closeTitle
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.prompt = session.identity.origin.host
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: closeTitle, style: .plain, target: self, action: #selector(close))
        navigationItem.leftBarButtonItem?.accessibilityIdentifier = "bot-mini-app-close"

        let webView = WKWebView(frame: .zero, configuration: BotMiniAppWebViewFactory.makeConfiguration())
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        self.webView = webView
        onWebViewCreated?(webView)
        webView.load(request)
        presentationController?.delegate = self
    }

    @objc func close() {
        guard !closed else { return }
        closed = true
        onDocumentInvalidated?()
        session.close()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        document = nil
        currentNavigation = nil
        onExternalLink = nil
        onFailure = nil
        onWebViewCreated = nil
        onDocumentInvalidated = nil
        onDocumentCommitted = nil
        let callback = onClose
        onClose = nil
        callback?()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        close()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !closed, let target = action.targetFrame else {
            decisionHandler(.cancel)
            return
        }
        switch policy.decide(url: action.request.url, isMainFrame: target.isMainFrame,
                             isUserInitiated: action.navigationType == .linkActivated, postInFlight: false) {
        case .allow:
            if target.isMainFrame {
                if document != nil { onDocumentInvalidated?() }
                document = session.beginDocument()
            }
            decisionHandler(.allow)
        case .confirmExternal:
            decisionHandler(.cancel)
            if let url = action.request.url { onExternalLink?(url) }
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard navigation === currentNavigation, let document = document,
              session.didFinishDocument(document) else { return }
        onDocumentCommitted?(webView, document)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        currentNavigation = navigation
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard navigation === currentNavigation else { return }
        onFailure?(.navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard navigation === currentNavigation else { return }
        onFailure?(.navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onDocumentInvalidated?()
        session.suspend()
        onFailure?(.webProcessTerminated)
    }
}
