import UIKit
import WebKit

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
    var onDocumentInvalidated: (() -> Void)?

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
        document = session.beginDocument()
        if document != nil { webView.load(request) }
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
        onDocumentInvalidated = nil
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
                onDocumentInvalidated?()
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === currentNavigation else { return }
        if let document = document { _ = session.didFinishDocument(document) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        currentNavigation = navigation
        document = session.beginDocument()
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
