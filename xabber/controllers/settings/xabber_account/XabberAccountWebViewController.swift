//
//  XabberAccountWebViewController.swift
//  xabber
//
//  Created by Игорь Болдин on 05.03.2026.
//  Copyright © 2026 Igor Boldin. All rights reserved.
//

import Foundation
import UIKit
import CocoaLumberjack
import WebKit

class XabberAccountWebViewController: SimpleBaseViewController, WKNavigationDelegate {
    enum Destination {
        case home
        case storage

        var navigationTitle: String {
            switch self {
            case .home: return L10n.text("settings__title__account_overview", fallback: "Account overview")
            case .storage: return L10n.text("account_cloud_storage", fallback: "Cloud storage")
            }
        }
    }

    var destination: Destination = .home

    var initialURL: URL? {
        let config = CommonConfigManager.shared.config
        switch destination {
        case .home:
            return URL(string: config.xabber_account_url)
        case .storage:
            return config.xabberAccountStorageURL
        }
    }

    var webView: WKWebView! {
        didSet {
            updateNavigationTitle()
            titleObservation = webView?.observe(\.title, options: .new) { [weak self] _, _ in
                self?.updateNavigationTitle()
            }
        }
    }
    private var cabinetOrigin: XabberAccountCabinetOrigin?
    private var canGoBackObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private let loadingIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.hidesWhenStopped = true
        indicator.isAccessibilityElement = true
        indicator.accessibilityIdentifier = "cabinet.loading"
        indicator.accessibilityLabel = L10n.text("placeholder_loading", fallback: "Loading…")
        return indicator
    }()

    override func configure() {
        super.configure()
        setupNavigationBar()
        view.addSubview(loadingIndicator)
        NSLayoutConstraint.activate([
            loadingIndicator.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])
        loadingIndicator.startAnimating()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let owner = self.owner
        XabberAccountManager.shared.prepareAccount(for: owner) { [weak self] token in
            DispatchQueue.main.async {
                guard let self, self.owner == owner else { return }
                guard let token = token else {
                    self.showLoadingError(L10n.text("xabber_account__login__could_not_sign_in", fallback: "Could not sign in. Try again."))
                    return
                }
                self.setupAndLoadWebView(token: token, owner: owner)
            }
        }
    }

    deinit {
        canGoBackObservation?.invalidate()
        titleObservation?.invalidate()
    }

    private func setupNavigationBar() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.titleTextAttributes = [.foregroundColor: UIColor.label]
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
        navigationItem.compactAppearance = appearance
        navigationItem.compactScrollEdgeAppearance = appearance
        navigationItem.largeTitleDisplayMode = .never

        navigationItem.hidesBackButton = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.left"),
            style: .plain,
            target: self,
            action: #selector(backButtonTapped)
        )
    }

    @objc func backButtonTapped() {
        guard let navigationController, navigationController.topViewController === self else { return }
        if let webView, webView.canGoBack, webView.url?.absoluteString.contains("confirm") != true {
            webView.goBack()
        } else {
            navigationController.popViewController(animated: true)
        }
    }

    private func setupAndLoadWebView(token: String, owner: String) {
        guard let url = initialURL, let origin = XabberAccountCabinetOrigin(url: url) else {
            showLoadingError(URLError(.badURL).localizedDescription)
            return
        }
        cabinetOrigin = origin
        webView = createWebViewWithPreSavedLocalStorage(token: token, owner: owner, origin: origin)
        webView.isHidden = true
        view.insertSubview(webView, belowSubview: loadingIndicator)

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.scrollView.contentInsetAdjustmentBehavior = .always
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        webView.allowsBackForwardNavigationGestures = true
        
        canGoBackObservation = webView.observe(\.canGoBack, options: .new) { [weak self] _, _ in
            self?.updateInteractivePopGesture()
        }

        webView.load(URLRequest(url: url))
    }

    private func createWebViewWithPreSavedLocalStorage(
        token: String, owner: String, origin: XabberAccountCabinetOrigin
    ) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()

        let data: [String: String] = [
            "token": token,
            "platform": "ios"
        ]

        if let jsonData = try? JSONEncoder().encode(data), let originData = try? JSONEncoder().encode(origin.javascriptOrigin) {
            let jsSource = """
            (function() {
                if (location.origin !== \(String(decoding: originData, as: UTF8.self))) return;
                localStorage.clear();
                for (const [key, value] of Object.entries(\(String(decoding: jsonData, as: UTF8.self)))) {
                    localStorage.setItem(key, value);
                }
            })();
            """
            config.userContentController.addUserScript(
                WKUserScript(source: jsSource, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
            if CommonConfigManager.shared.config.support_subscribtions {
                config.userContentController.addScriptMessageHandler(
                    XabberAccountStoreKitBridge(controller: self, owner: owner, origin: origin),
                    contentWorld: .page,
                    name: XabberAccountStoreKitBridge.name
                )
            }
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        return webView
    }

    private func updateInteractivePopGesture() {
        navigationController?.interactivePopGestureRecognizer?.isEnabled = !(webView?.canGoBack ?? false)
    }

    private func updateNavigationTitle() {
        // The HTML shell and older cabinets publish placeholder titles before their first route.
        guard let pageTitle = webView?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pageTitle.isEmpty,
              !["xabber services ui", "xabber account"].contains(pageTitle.lowercased()) else { return }
        switch pageTitle {
        case "Account overview": title = Destination.home.navigationTitle
        case "Cloud storage", "Cloud Storage": title = Destination.storage.navigationTitle
        default: title = pageTitle
        }
        revealPage()
    }

    private func revealPage() {
        webView?.isHidden = false
        loadingIndicator.stopAnimating()
    }

    private func showLoadingError(_ message: String) {
        loadingIndicator.stopAnimating()
        let alert = UIAlertController(
            title: L10n.text("premium__dialog__error_title", fallback: "Error"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.text("ok", fallback: "OK"), style: .default))
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, loadingIndicator.isAnimating else { return }
        // The cabinet may still be fetching account data after its HTML loads.
        // Older cabinets have no loading marker and can be shown at didFinish.
        let isPageLoading = "document.documentElement.hasAttribute('data-native-cabinet-loading')"
        webView.evaluateJavaScript(isPageLoading) { [weak self, weak webView] result, _ in
            guard let self, let webView, webView === self.webView, self.loadingIndicator.isAnimating,
                  result as? Bool != true else { return }
            self.revealPage()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadingFailure(webView, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadingFailure(webView, error: error)
    }

    private func handleLoadingFailure(_ webView: WKWebView, error: Error) {
        guard webView === self.webView, loadingIndicator.isAnimating,
              (error as? URLError)?.code != .cancelled else { return }
        showLoadingError(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if cabinetOrigin?.matches(url) == true || url.scheme == "about" {
            decisionHandler(.allow)
            return
        }

        if navigationAction.targetFrame?.isMainFrame != false {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }
}
