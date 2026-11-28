import Foundation
import UIKit
import WebKit
import StoreKit

/// The native host captures one owner for the lifetime of a cabinet session.
/// Only the configured first-party HTTPS origin receives credentials or payments.
class XabberAccountWebViewController: SimpleBaseViewController, WKNavigationDelegate {
    var webView: WKWebView!
    private var policy: ServicesCabinetPolicy?
    private var sessionOwner = ""
    private let service = ServicesPurchaseService.shared
    private var bridge: ServicesCabinetBridge?
    private var authorizationTask: Task<Void, Never>?
    private let statusLabel = UILabel()
    private var breadcrumbDepth = 0
    private var authorizationRenewals = 0
    private var headerBackground = ServicesCabinetPresentation.HeaderBackground.surface
    private var previousNavigationBarInterfaceStyle: UIUserInterfaceStyle?

    override func viewDidLoad() {
        super.viewDidLoad()
        applyCabinetAppearance(headerBackground: headerBackground.rawValue)
        #if DEBUG && targetEnvironment(simulator)
        if SimulatorServicesMode.enabled { navigationItem.prompt = "Simulator test · no charges" }
        #endif
        title = ServicesCabinetPresentation.title(for: nil)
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

    deinit { authorizationTask?.cancel() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyCabinetAppearance(headerBackground: headerBackground.rawValue)
        navigationItem.leftBarButtonItem?.tintColor = .label
        updateBackGesture()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The outgoing Premium scroll view can update the shared bar during
        // the pop transition. Restore this item's appearance after it finishes.
        applyCabinetAppearance(headerBackground: headerBackground.rawValue)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if let previousNavigationBarInterfaceStyle {
            navigationController?.navigationBar.overrideUserInterfaceStyle = previousNavigationBarInterfaceStyle
            self.previousNavigationBarInterfaceStyle = nil
        }
        navigationController?.interactivePopGestureRecognizer?.isEnabled = true
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if navigationController?.topViewController === self,
           traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyCabinetAppearance(headerBackground: headerBackground.rawValue)
        }
    }

    private func updateBackGesture() {
        guard navigationController?.topViewController === self else { return }
        // Nested pages use the cabinet's breadcrumb Back. At the root the
        // standard navigation gesture may exit to Settings.
        navigationController?.interactivePopGestureRecognizer?.isEnabled = breadcrumbDepth <= 1
    }

    /// Appearance belongs to this cabinet item, so it cannot recolor Settings
    /// or other controllers sharing the same navigation controller.
    @discardableResult
    func applyCabinetAppearance(headerBackground value: String?) -> Bool {
        guard let value, let background = ServicesCabinetPresentation.HeaderBackground(rawValue: value) else { return false }
        headerBackground = background
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        // The shared navigation bar may render in a different trait context
        // from the cabinet sheet. Resolve here instead of deferring the color
        // to that context; lifecycle/trait changes reapply the current style.
        appearance.backgroundColor = background.color.resolvedColor(with: traitCollection)
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: UIColor.label]
        if let bar = navigationController?.navigationBar {
            if previousNavigationBarInterfaceStyle == nil { previousNavigationBarInterfaceStyle = bar.overrideUserInterfaceStyle }
            // A colored native hero can leave the bar in a different contrast
            // environment. The cabinet header follows its content's theme.
            bar.overrideUserInterfaceStyle = traitCollection.userInterfaceStyle
            bar.tintColor = .label
        }
        navigationItem.standardAppearance = appearance
        navigationItem.scrollEdgeAppearance = appearance
        navigationItem.compactAppearance = appearance
        navigationItem.compactScrollEdgeAppearance = appearance
        viewIfLoaded?.backgroundColor = background.color
        return true
    }

    @objc private func backButtonTapped() {
        if breadcrumbDepth > 1 { webView?.evaluateJavaScript("window.xabberCabinetBack()", completionHandler: nil) }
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
        guard let script = try? ServicesCabinetEmbed.script(cabinetURL: policy.launchURL, simulator: SimulatorServicesMode.enabled) else {
            showStatus("Couldn’t prepare the Services view."); return
        }
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let webView = WKWebView(frame: .zero, configuration: config)
        self.webView = webView
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        webView.load(URLRequest(url: policy.launchURL))
    }

    fileprivate func handle(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        guard message.webView === webView,
              let url = message.frameInfo.request.url,
              policy?.allows(url, isMainFrame: message.frameInfo.isMainFrame) == true,
              let request = message.body as? [String: Any],
              let action = request["action"] as? String else {
            reply(nil, "Untrusted cabinet request."); return
        }
        let jid = sessionOwner
        Task { [weak self, service] in
            do {
                let value: Any
                switch action {
                case "embeddedToken":
                    guard let token = await service.authorize(jid: jid) else { reply(nil, "Authorization unavailable."); return }
                    self?.statusLabel.removeFromSuperview()
                    value = ["token": token, "color": AccountColorManager.shared.colorItem(for: jid).key]
                case "networkFailure":
                    #if DEBUG
                    NSLog("SERVICES_CABINET request_failed http_status=%ld", request["status"] as? Int ?? -1)
                    #endif
                    value = ["status": "recorded"]
                case "embeddedLoaded":
                    self?.statusLabel.removeFromSuperview()
                    value = ["status": "loaded"]
                case "breadcrumbs":
                    let breadcrumbs = request["breadcrumbs"] as? [[String: Any]] ?? []
                    self?.breadcrumbDepth = breadcrumbs.count
                    self?.updateBackGesture()
                    self?.title = ServicesCabinetPresentation.title(for: breadcrumbs.last?["name"] as? String)
                    value = ["status": "updated"]
                case "appearance":
                    let applied = self?.applyCabinetAppearance(headerBackground: request["headerBackground"] as? String) == true
                    value = ["status": applied ? "updated" : "ignored"]
                case "embeddedUnauthorized":
                    guard let self, self.authorizationRenewals == 0 else { reply(nil, "Authorization rejected."); return }
                    self.authorizationRenewals += 1
                    XabberAccountManager.shared.clearToken(for: jid)
                    guard await service.authorize(jid: jid) != nil else { reply(nil, "Authorization unavailable."); return }
                    value = ["status": "renewed"]
                case "embeddedDeleted":
                    XabberAccountManager.shared.clearToken(for: jid)
                    self?.navigationController?.popViewController(animated: true)
                    value = ["status": "closed"]
                case "embeddedError":
                    self?.showStatus("Couldn’t authorize Xabber Services. Check your connection and reopen Services.")
                    self?.webView.isHidden = true
                    value = ["status": "error"]
                #if DEBUG && targetEnvironment(simulator)
                case "simulatorAPI":
                    guard SimulatorServicesMode.enabled else { reply(nil, "Simulator mode is disabled."); return }
                    value = try SimulatorServices.shared.api(jid: jid, method: request["method"] as? String ?? "get",
                        path: request["url"] as? String ?? "", params: request["params"] as? [String: Any] ?? [:])
                case "simulatorStorageQuote":
                    guard SimulatorServicesMode.enabled, let amount = request["gigabytes"] as? Int else { reply(nil, "Choose a simulator storage amount."); return }
                    value = try Self.json(await service.simulatorStorageQuote(jid: jid, gigabytes: amount))
                case "simulatorExpirePremium":
                    guard SimulatorServicesMode.enabled else { reply(nil, "Simulator mode is disabled."); return }
                    try await service.simulatorExpirePremium(jid: jid)
                    value = ["status": "expired"]
                case "simulatorReset":
                    guard SimulatorServicesMode.enabled else { reply(nil, "Simulator mode is disabled."); return }
                    service.resetSimulator()
                    value = ["status": "reset"]
                #endif
                case "catalog": value = try Self.json(await service.catalog(jid: jid))
                case "capabilities": value = ["premiumOffers": true]
                case "openPremiumOffers":
                    guard let self, await service.authorize(jid: jid) != nil else { throw ServicesPurchaseService.ServiceError.authorization }
                    guard !SubscribtionsManager.shared.subscriptionPresentationState(for: jid).isExternallyManaged else {
                        reply(nil, "This subscription is managed outside the App Store."); return
                    }
                    let opened = self.openPremiumOffers(jid: jid)
                    value = ["status": opened ? "presented" : "busy", "jid": jid]
                case "previewSubscriptionOffers":
                    guard let self, await service.authorize(jid: jid) != nil else { throw ServicesPurchaseService.ServiceError.authorization }
                    guard !SubscribtionsManager.shared.subscriptionPresentationState(for: jid).isExternallyManaged else {
                        reply(nil, "This subscription is managed outside the App Store."); return
                    }
                    if self.presentedViewController != nil {
                        value = ["status": "busy", "jid": jid, "purchasesEnabled": false]
                    } else {
                        let offers = ServicesSubscriptionOffersViewController(accountJID: jid)
                        let navigation = UINavigationController(rootViewController: offers)
                        navigation.modalPresentationStyle = .pageSheet
                        navigation.sheetPresentationController?.detents = [.medium(), .large()]
                        navigation.sheetPresentationController?.prefersGrabberVisible = true
                        self.present(navigation, animated: true)
                        value = ["status": "presented", "jid": jid, "purchasesEnabled": false]
                    }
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

    private func openPremiumOffers(jid: String) -> Bool {
        guard let navigation = navigationController, navigation.topViewController === self,
              presentedViewController == nil,
              let offers = SubscribtionsPresenter.makePremiumController(owner: jid) else { return false }
        offers.onDismiss = { [weak self] in
            guard let self, let script = try? Self.premiumOffersClosedScript(jid: jid) else { return }
            self.webView?.evaluateJavaScript(script, completionHandler: nil)
        }
        offers.onPurchaseConfirmed = { [weak self, weak offers] in
            guard let self, let offers else { return false }
            return self.completePremiumPurchase(offers, jid: jid)
        }
        navigation.pushViewController(offers, animated: true)
        return true
    }

    func completePremiumPurchase(_ offers: PremiumSubscribtionViewController, jid: String) -> Bool {
        guard !jid.isEmpty, offers.jid.lowercased() == jid.lowercased(),
              let navigation = navigationController, navigation.topViewController === offers,
              navigation.viewControllers.contains(where: { $0 === self }) else { return false }
        offers.onDismiss = nil // Completion replaces Back; never send a second close event.
        let close = { [weak self, weak offers, weak navigation] in
            guard let self, let offers, let navigation, navigation.topViewController === offers else { return }
            navigation.popToViewController(self, animated: true)
        }
        guard let webView else { close(); return true }
        // Wait for the cabinet to commit Home before exposing it under UIKit.
        webView.callAsyncJavaScript("""
        if (typeof window.xabberPremiumPurchaseCompleted === 'function') {
          await window.xabberPremiumPurchaseCompleted(detail);
        } else {
          window.dispatchEvent(new CustomEvent('xabber-premium-offers-closed', {detail: {jid: detail.jid}}));
          window.location.hash = '/';
        }
        """, arguments: ["detail": ["jid": jid, "status": "confirmed"]], in: nil, in: .page) { _ in close() }
        return true
    }

    static func premiumOffersClosedScript(jid: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["jid": jid])
        let detail = String(decoding: data, as: UTF8.self)
        return "window.dispatchEvent(new CustomEvent('xabber-premium-offers-closed', {detail: \(detail)}));"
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

/// Supplies the opener/parent message exchange expected by the unmodified
/// cabinet, while keeping the actual cabinet as the top-level HTTPS document.
enum ServicesCabinetEmbed {
    static func script(cabinetURL: URL, simulator: Bool = false) throws -> String {
        var origin = URLComponents()
        origin.scheme = cabinetURL.scheme
        origin.host = cabinetURL.host
        if cabinetURL.port != 443 { origin.port = cabinetURL.port }
        let data = try JSONSerialization.data(withJSONObject: origin.string!, options: .fragmentsAllowed)
        let originLiteral = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
        return """
        (() => {
          const cabinetOrigin = \(originLiteral);
          if (window.location.origin !== cabinetOrigin || window.top !== window) return;
          \(simulator ? "window.xabberSimulatorServices = true;" : "")
          // The cabinet selects opener first, then parent. A self opener keeps
          // MessageEvent.source equal to its selected host window.
          window.opener = window;
          const send = request => window.webkit.messageHandlers.xabberServices.postMessage(request);
          const originalOpen = XMLHttpRequest.prototype.open;
          XMLHttpRequest.prototype.open = function(...args) {
            this.addEventListener('loadend', () => {
              if (this.status === 0 || this.status >= 400)
                send({action: 'networkFailure', status: this.status}).catch(() => {});
            });
            return originalOpen.apply(this, args);
          };
          window.addEventListener('message', async event => {
            if (event.source !== window || event.origin !== cabinetOrigin) return;
            const data = event.data;
            if (!data || typeof data.type !== 'string') return;
            try {
              if (data.type === 'REQUEST_TOKEN') {
                const response = await send({action: 'embeddedToken'});
                window.postMessage({type: 'TOKEN_RESPONSE', token: response.token,
                    color: response.color, platform: 'ios'}, cabinetOrigin);
              } else if (data.type === 'BREADCRUMBS') {
                await send({action: 'breadcrumbs', breadcrumbs: data.breadcrumbs});
              } else if (data.type === 'CABINET_APPEARANCE') {
                await send({action: 'appearance', headerBackground: data.headerBackground}).catch(() => {});
              } else if (data.type === 'ACCOUNT_UNAUTHORIZED') {
                await send({action: 'embeddedUnauthorized'});
                window.location.reload();
              } else if (data.type === 'ACCOUNT_DELETED') {
                await send({action: 'embeddedDeleted'});
              }
            } catch (_) { await send({action: 'embeddedError'}); }
          });
          window.xabberCabinetBack = () => window.postMessage({type: 'BREADCRUMBS_BACK'}, cabinetOrigin);
        })();
        """
    }
}

/// Document titles are build metadata until the cabinet sends route breadcrumbs.
enum ServicesCabinetPresentation {
    enum HeaderBackground: String {
        case surface, grouped

        var color: UIColor {
            switch self {
            case .surface: return .secondarySystemGroupedBackground
            case .grouped: return .systemGroupedBackground
            }
        }
    }

    static func title(for breadcrumb: String?) -> String {
        let value = breadcrumb?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty || value == "Account" ? "Xabber Account" : value
    }
}

struct ServicesSubscriptionOfferCatalog {
    struct Row: Equatable {
        let id: String
        let name: String
        let period: String
        let storePrice: String?
    }
    let name: String
    let description: String?
    let rows: [Row]

    init(product: APIProduct, storePrices: [String: String]) {
        name = product.displayName
        description = product.description
        rows = product.group == "ios" ? product.prices.map { price in
            let id = SubscribtionsManager.storeKitProductIdentifier(productId: product.productId, priceId: price.priceId)
            // API amounts are not authoritative App Store quotes.
            return Row(id: id, name: price.name, period: price.period, storePrice: storePrices[id])
        } : []
    }
}

/// A browse-only fallback while the App Store catalog is unavailable. It has
/// no purchase or restoration action and never changes account entitlements.
final class ServicesSubscriptionOffersViewController: UITableViewController {
    typealias Loader = @MainActor (String) async throws -> ServicesSubscriptionOfferCatalog
    let accountJID: String
    private let loader: Loader
    private var loadTask: Task<Void, Never>?
    private var catalog: ServicesSubscriptionOfferCatalog?
    private(set) var selectedOfferID: String?

    init(accountJID: String, loader: Loader? = nil) {
        self.accountJID = accountJID
        self.loader = loader ?? Self.liveCatalog
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Subscription offers"
        tableView.accessibilityIdentifier = "servicesOffers.table"
        tableView.backgroundColor = .systemGroupedBackground
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(closePreview))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "servicesOffers.done"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Reload", style: .plain, target: self, action: #selector(reloadOffers))
        reloadOffers()
    }

    @objc private func closePreview() { dismiss(animated: true) }

    @objc private func reloadOffers() {
        loadTask?.cancel()
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.startAnimating()
        tableView.backgroundView = indicator
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await loader(accountJID)
                guard !Task.isCancelled else { return }
                catalog = result
                selectedOfferID = result.rows.first?.id
                tableView.backgroundView = nil
                tableView.reloadData()
                if result.rows.isEmpty { showMessage("No subscription offers are configured right now.") }
            } catch {
                guard !Task.isCancelled else { return }
                showMessage("We couldn’t load subscription offers. Please try Reload.")
            }
        }
    }

    private func showMessage(_ text: String) {
        let label = UILabel()
        label.text = text
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        tableView.backgroundView = label
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { catalog?.rows.count ?? 0 }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { catalog?.name }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard let catalog else { return nil }
        var parts = [catalog.description].compactMap { $0 }
        if catalog.rows.allSatisfy({ $0.storePrice == nil }) { parts.append("App Store prices are currently unavailable.") }
        parts.append("Purchases are disabled in this preview.")
        parts.append(accountJID)
        return parts.joined(separator: "\n\n")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        guard let offer = catalog?.rows[indexPath.row] else { return cell }
        cell.textLabel?.text = offer.name
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.detailTextLabel?.text = offer.storePrice ?? "App Store price unavailable"
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .subheadline)
        cell.accessoryType = selectedOfferID == offer.id ? .checkmark : .none
        cell.accessibilityIdentifier = "servicesOffers.\(offer.id)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let offer = catalog?.rows[indexPath.row] else { return }
        selectedOfferID = offer.id
        tableView.deselectRow(at: indexPath, animated: true)
        tableView.reloadData()
    }

    private static func liveCatalog(jid: String) async throws -> ServicesSubscriptionOfferCatalog {
        guard await ServicesPurchaseService.shared.authorize(jid: jid) != nil else { throw ServicesPurchaseService.ServiceError.authorization }
        let manager = SubscribtionsManager.shared
        let result: SubscriptionCatalogFetchResult = await withCheckedContinuation { continuation in
            manager.fetchProducts(jid: jid) { continuation.resume(returning: $0) }
        }
        guard let product = result.product, product.group == "ios" else { throw ServicesPurchaseService.ServiceError.catalog }
        return ServicesSubscriptionOfferCatalog(product: product, storePrices: Dictionary(manager.products.map { ($0.id, $0.displayPrice) }, uniquingKeysWith: { first, _ in first }))
    }
}
