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

extension URL {
    /// Appends the `platform=ios` query item expected by the Xabber Account web app.
    /// The item is inserted before any URL fragment so fragment-based routing (`#/storage/`)
    /// keeps working and the parameter stays visible in `location.search`.
    func appendingXabberAccountPlatform() -> URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        var items = components.queryItems ?? []
        guard !items.contains(where: { $0.name == "platform" }) else { return self }
        items.append(URLQueryItem(name: "platform", value: "ios"))
        components.queryItems = items
        return components.url ?? self
    }
}

class XabberAccountWebViewController: SimpleBaseViewController, WKNavigationDelegate {
    /// The cabinet page to open (#89402: a path under the configured base).
    var destination: XabberAccountCabinetPath = .account

    /// The page, with the parameters the cabinet styles itself from: platform,
    /// this account's colour and our light/dark choice. The token is never in
    /// the URL; it goes through the pre-saved localStorage below.
    var initialURL: URL? {
        let config = CommonConfigManager.shared.config
        let page = destination == .storage ? config.xabberAccountStorageURL : config.xabberAccountURL(destination)
        guard let page, var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        var items = (components.queryItems ?? []).filter { !["platform", "color", "theme"].contains($0.name) }
        items.append(URLQueryItem(name: "platform", value: "ios"))
        if let color = AccountColorManager.shared.accounts.first(where: { $0.jid == owner })?.color.key {
            items.append(URLQueryItem(name: "color", value: color))
        }
        items.append(URLQueryItem(name: "theme", value: traitCollection.userInterfaceStyle == .dark ? "dark" : "light"))
        components.queryItems = items
        return components.url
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

    override func configure() {
        super.configure()
        setupNavigationBar()
        updateNavigationTitle()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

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
        guard let url = initialURL, let origin = XabberAccountCabinetOrigin(url: url) else { return }
        cabinetOrigin = origin
        webView = createWebViewWithPreSavedLocalStorage(token: token, owner: owner, origin: origin)
        view.addSubview(webView)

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
        if let pageTitle = webView?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !pageTitle.isEmpty {
            title = pageTitle
        } else {
            title = L10n.format("settings__menu_item__xabber_account", fallback: "%1$@ Account", arguments: ["Xabber"])
        }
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
