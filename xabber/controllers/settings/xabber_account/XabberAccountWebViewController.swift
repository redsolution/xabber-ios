import Foundation
import UIKit
import WebKit
import StoreKit

/// The native host captures one owner for the lifetime of a cabinet session.
/// Only the configured first-party HTTPS origin receives credentials or payments.
class XabberAccountWebViewController: SimpleBaseViewController, WKNavigationDelegate {
    var webView: WKWebView!
    private var canGoBackObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var policy: ServicesCabinetPolicy?
    private var sessionOwner = ""
    private let service = ServicesPurchaseService.shared
    private var bridge: ServicesCabinetBridge?
    private var authorizationTask: Task<Void, Never>?
    private let statusLabel = UILabel()
    private var hasNativeSession = false
    private var compatibilityCheck: DispatchWorkItem?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(backButtonTapped))
        sessionOwner = owner
        guard let url = URL(string: CommonConfigManager.shared.config.xabber_account_url),
              let policy = ServicesCabinetPolicy(baseURL: url) else {
            showStatus("The Services cabinet requires a trusted HTTPS address.")
            return
        }
        self.policy = policy
        showStatus("Connecting to Xabber Services…")
        authorizationTask = Task { [weak self, service, sessionOwner] in
            guard await service.authorize(jid: sessionOwner) != nil, !Task.isCancelled else {
                self?.showStatus("Couldn’t authorize Xabber Services. Go back and try again when your account is connected.")
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.setupAndLoadWebView(policy: policy)
        }
    }

    deinit { authorizationTask?.cancel(); compatibilityCheck?.cancel() }

    @objc private func backButtonTapped() {
        if webView?.canGoBack == true { webView.goBack() }
        else { navigationController?.popViewController(animated: true) }
    }

    private func showStatus(_ message: String) {
        statusLabel.text = message
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.textColor = .secondaryLabel
        guard statusLabel.superview == nil else { return }
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func setupAndLoadWebView(policy: ServicesCabinetPolicy) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let bridge = ServicesCabinetBridge(controller: self)
        self.bridge = bridge
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "xabberServices")
        // Credentials are returned only by the versioned session handshake.
        // An older Stripe-only frontend must never receive an authenticated
        // session in a native purchase context.
        let webView = WKWebView(frame: .zero, configuration: config)
        self.webView = webView
        webView.isHidden = true
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        canGoBackObservation = webView.observe(\.canGoBack, options: .new) { [weak self] _, _ in
            self?.navigationController?.interactivePopGestureRecognizer?.isEnabled = !(self?.webView?.canGoBack ?? false)
        }
        urlObservation = webView.observe(\.title, options: .new) { [weak self] _, _ in self?.title = self?.webView?.title }
        webView.load(URLRequest(url: policy.launchURL))
    }

    fileprivate func handle(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        guard message.webView === webView, message.frameInfo.isMainFrame,
              let url = message.frameInfo.request.url, policy?.allows(url, isMainFrame: true) == true,
              let currentURL = webView.url, policy?.allows(currentURL, isMainFrame: true) == true,
              let request = message.body as? [String: Any],
              let action = request["action"] as? String else {
            reply(nil, "Untrusted cabinet request.")
            return
        }
        let jid = sessionOwner
        Task { [weak self, service] in
            do {
                let value: Any
                switch action {
                case "session":
                    guard let token = await service.authorize(jid: jid) else { reply(nil, "Authorization unavailable."); return }
                    self?.hasNativeSession = true
                    self?.compatibilityCheck?.cancel()
                    self?.statusLabel.removeFromSuperview()
                    self?.webView.isHidden = false
                    value = ["version": 1, "jid": jid, "token": token, "platform": "ios", "capabilities": ["storekit"],
                             "apiBaseURL": CommonConfigManager.shared.config.xabber_account_api_url] as [String: Any]
                case "catalog": value = try Self.json(await service.catalog(jid: jid))
                case "purchase":
                    guard let id = request["productID"] as? String, !id.isEmpty else { reply(nil, "Choose a supported product."); return }
                    value = try Self.json(await service.purchase(productID: id, jid: jid))
                case "refresh": value = try Self.json(await service.refresh(jid: jid, productID: request["productID"] as? String))
                case "restore": value = try Self.json(await service.restore(jid: jid))
                case "manageSubscriptions":
                    guard let scene = self?.view.window?.windowScene else { reply(nil, "No active window."); return }
                    try await AppStore.showManageSubscriptions(in: scene)
                    value = ["status": "opened"]
                case "unauthorized":
                    XabberAccountManager.shared.clearToken(for: jid)
                    value = ["status": "cleared"]
                default: reply(nil, "Unsupported cabinet action."); return
                }
                reply(value, nil)
            } catch { reply(nil, "Xabber Services could not complete this request. Please try again.") }
        }
    }

    private static func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if policy?.allows(url, isMainFrame: action.targetFrame?.isMainFrame ?? true) == true {
            if action.targetFrame == nil { webView.load(URLRequest(url: url)); decisionHandler(.cancel) }
            else { decisionHandler(.allow) }
        } else {
            decisionHandler(.cancel)
            // First-party subframes have no privileged bridge. Only deliberate
            // external links leave the app; redirects cannot auto-open a scheme.
            if action.navigationType == .linkActivated, ["https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                UIApplication.shared.open(url)
            }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        hasNativeSession = false
        compatibilityCheck?.cancel()
        webView.isHidden = true
        showStatus("Connecting to Xabber Services…")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !hasNativeSession else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self, !self.hasNativeSession else { return }
            self.showStatus("This cabinet deployment needs the iOS integration update. Please update the Services frontend, then reopen it.")
        }
        compatibilityCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: check)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        webView.isHidden = true
        showStatus("Couldn’t load Xabber Services. Check your connection and try again.")
    }
}

private final class ServicesCabinetBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var controller: XabberAccountWebViewController?
    init(controller: XabberAccountWebViewController) { self.controller = controller }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let controller else { replyHandler(nil, "Cabinet closed."); return }
        controller.handle(message, reply: replyHandler)
    }
}
