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

    var webView: WKWebView!
    private var canGoBackObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?


    override func viewDidLoad() {
        super.viewDidLoad()
        setupNavigationBar()

        XabberAccountManager.shared.prepareAccount(for: self.owner) { [weak self] token in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let token = token else {
                    let alert = UIAlertController(
                        title: L10n.text("premium__dialog__error_title", fallback: "Error"),
                        message: L10n.text("xabber_account__login__could_not_sign_in", fallback: "Could not sign in. Try again."),
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: L10n.text("ok", fallback: "OK"), style: .default))
                    self.present(alert, animated: true)
                    return
                }
                self.setupAndLoadWebView(token: token)
            }
        }
    }

    deinit {
        canGoBackObservation?.invalidate()
        urlObservation?.invalidate()
    }

    private func setupNavigationBar() {
        navigationItem.hidesBackButton = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "chevron.left"),
            style: .plain,
            target: self,
            action: #selector(backButtonTapped)
        )
    }

    @objc private func backButtonTapped() {
        if let components = webView?.url?.absoluteString.contains("confirm") {
            navigationController?.popViewController(animated: true)
        }
        if webView?.canGoBack == true {
            webView.goBack()
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    private func setupAndLoadWebView(token: String) {
        webView = createWebViewWithPreSavedLocalStorage(token: token)
        view.addSubview(webView)

        webView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        webView.allowsBackForwardNavigationGestures = true
        
        canGoBackObservation = webView.observe(\.canGoBack, options: .new) { [weak self] _, _ in
            self?.updateInteractivePopGesture()
        }

        urlObservation = webView.observe(\.url, options: .new) { [weak self] _, _ in
            self?.updateTitleFromRoute()
        }

        if let url = initialURL {
            webView.load(URLRequest(url: url))
        }
    }

    private func createWebViewWithPreSavedLocalStorage(token: String) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.nonPersistent()

        let clearScript = WKUserScript(
            source: "localStorage.clear();",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(clearScript)

        let data: [String: String] = [
            "token": token,
            "platform": "ios"
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: data),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return WKWebView(frame: .zero, configuration: config)
        }

        let jsSource = """
        (function() {
            const data = \(jsonString);
            for (const [key, value] of Object.entries(data)) {
                localStorage.setItem(key, value);
            }
        })();
        """

        let script = WKUserScript(
            source: jsSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(script)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        return webView
    }

    private func updateInteractivePopGesture() {
        navigationController?.interactivePopGestureRecognizer?.isEnabled = !(webView?.canGoBack ?? false)
    }

    private func updateTitleFromRoute() {
        title = self.webView?.title
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let baseHost = URL(string: CommonConfigManager.shared.config.xabber_account_url)?.host

        if url.host == baseHost || url.scheme == "about" {
            decisionHandler(.allow)
            return
        }

        UIApplication.shared.open(url)
        decisionHandler(.cancel)
    }
}
