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
    private var cabinetOrigin: XabberAccountCabinetOrigin?
    private var canGoBackObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?


    override func viewDidLoad() {
        super.viewDidLoad()
        setupNavigationBar()

        let owner = self.owner
        XabberAccountManager.shared.prepareAccount(for: owner) { [weak self] token in
            DispatchQueue.main.async {
                guard let self, self.owner == owner else { return }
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
                self.setupAndLoadWebView(token: token, owner: owner)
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

    @objc func backButtonTapped() {
        guard let navigationController, navigationController.topViewController === self else { return }
        if let webView, webView.canGoBack, webView.url?.absoluteString.contains("confirm") != true {
            webView.goBack()
        } else {
            navigationController.popViewController(animated: true)
        }
    }

    private func setupAndLoadWebView(token: String, owner: String) {
        guard let url = initialURL, let origin = XabberAccountCabinetOrigin(url: url) else { return }
        cabinetOrigin = origin
        webView = createWebViewWithPreSavedLocalStorage(token: token, owner: owner, origin: origin)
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

    private func updateTitleFromRoute() {
        title = self.webView?.title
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
