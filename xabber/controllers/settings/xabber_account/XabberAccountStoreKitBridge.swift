import StoreKit
import UIKit
import WebKit

@MainActor
final class XabberAccountStoreKitBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "xabberServices"

    private static var operationInProgress = false
    // Keep an unresolved Apple transaction protected even when the cabinet is reopened.
    private static var pendingByOwner: [String: [String: XabberAccountStoreKitStatus]] = [:]

    private weak var controller: XabberAccountWebViewController?
    private let owner: String
    private let origin: XabberAccountCabinetOrigin
    private let subscriptions = SubscribtionsManager.shared

    init(controller: XabberAccountWebViewController, owner: String, origin: XabberAccountCabinetOrigin) {
        self.controller = controller
        self.owner = owner
        self.origin = origin
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        let frame = message.frameInfo
        let source = frame.securityOrigin
        guard message.name == Self.name,
              origin.allowsFrame(isMainFrame: frame.isMainFrame, scheme: source.protocol, host: source.host, port: source.port),
              origin.matches(frame.request.url),
              let webView = message.webView, webView === controller?.webView,
              isCurrentCabinet else { return (nil, "Open Xabber Account in the iOS app to use App Store subscriptions.") }
        guard let action = XabberAccountStoreKitAction(body: message.body) else {
            return (nil, "Unsupported App Store request.")
        }

        switch action {
        case .capabilities:
            return (["storageCatalog": true, "premiumOffers": false], nil)
        case .catalog:
            return await catalog(group: "ios")
        case .storageCatalog:
            return await catalog(group: CloudStorageSubscriptionPlan.catalogGroup)
        case .purchase(let productID):
            return await perform(productID: productID) { await purchase(productID: productID) }
        case .refresh(let productID):
            return await perform(productID: productID) { await refresh(productID: productID) }
        case .restore:
            return await perform { await restore() }
        case .manageSubscriptions:
            guard !Self.operationInProgress else { return (nil, "Finish the current App Store operation and try again.") }
            Self.operationInProgress = true
            defer { Self.operationInProgress = false }
            return await manageSubscriptions()
        }
    }

    private var isCurrentCabinet: Bool {
        controller?.owner == owner && AccountManager.shared.find(for: owner) != nil
    }

    private var hasPendingPurchase: Bool {
        Self.pendingByOwner[owner]?.isEmpty == false
    }

    private var presentationScene: UIWindowScene? {
        guard isCurrentCabinet, let controller,
              controller.navigationController?.topViewController === controller,
              controller.presentedViewController == nil,
              let scene = controller.viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive,
              origin.matches(controller.webView?.url) else { return nil }
        return scene
    }

    private func catalog(group: String) async -> (Any?, String?) {
        do {
            let offers = try await subscriptions.cabinetStoreKitCatalog(group: group)
            return (offers.map { $0.offer.payload(displayPrice: $0.product.displayPrice) }, nil)
        } catch {
            return (nil, "Couldn’t load App Store subscriptions. Try again.")
        }
    }

    private func perform(
        productID: String? = nil, operation: () async -> XabberAccountStoreKitStatus
    ) async -> (Any?, String?) {
        guard !Self.operationInProgress else { return (XabberAccountStoreKitStatus.busy.payload(owner: owner, productID: productID), nil) }
        Self.operationInProgress = true
        defer { Self.operationInProgress = false }
        let status = await operation()
        return (status.payload(owner: owner, productID: productID), nil)
    }

    private func purchase(productID: String) async -> XabberAccountStoreKitStatus {
        guard presentationScene != nil,
              let group = SubscribtionsManager.cabinetStoreKitGroup(for: productID) else { return .failed }
        if hasPendingPurchase {
            let status = await refresh(productID: productID)
            guard status == .readyToRetry else { return status }
        }
        guard let catalog = try? await subscriptions.cabinetStoreKitCatalog(group: group),
              let option = catalog.first(where: { $0.product.id == productID }) else { return .failed }

        // StoreKit can return an existing subscription for this Apple Account.
        // Avoid opening a purchase that would change a different XMPP account's plan.
        let related = await currentTransactions().filter { SubscribtionsManager.cabinetStoreKitGroup(for: $0.productID) == group }
        guard related.allSatisfy({ subscriptions.ownsCabinetStoreKitTransaction($0, owner: owner) }) else { return .failed }
        if related.contains(where: { $0.productID == productID }) {
            return await refresh(productID: productID, transactions: related)
        }

        let outcome = await subscriptions.purchaseFromCabinet(option.product, owner: owner) { [weak self] rows in
            self?.presentationScene != nil
                && SubscribtionsManager.cabinetStoreKitAccount(from: rows).permitsPurchase(of: option.offer)
        }
        switch outcome {
        case .submitted(let transaction), .failed(.some(let transaction)):
            guard transaction.productID == productID,
                  transaction.appAccountToken == SubscribtionsManager.appAccountToken(for: owner) else { return .failed }
            Self.pendingByOwner[owner, default: [:]][productID] = .verificationPending
            return await refresh(productID: productID)
        case .alreadyActive:
            return await refresh(productID: productID, otherwise: .verificationPending)
        case .pending:
            Self.pendingByOwner[owner, default: [:]][productID] = .pending
            return .pending
        case .cancelled: return .cancelled
        case .accountUnavailable: return .failed
        case .failed(nil): return await refresh(productID: productID, otherwise: .failed)
        }
    }

    private func refresh(
        productID: String, transactions: [Transaction]? = nil, otherwise: XabberAccountStoreKitStatus = .readyToRetry
    ) async -> XabberAccountStoreKitStatus {
        guard SubscribtionsManager.cabinetStoreKitGroup(for: productID) != nil else { return .failed }
        let account = await subscriptions.cabinetStoreKitAccount(for: owner)
        if let account {
            clearConfirmedPurchases(from: account)
            if account.confirms(productID) { return .confirmed }
        }
        let current: [Transaction]
        if let transactions {
            current = transactions
        } else {
            current = await currentTransactions()
        }
        if current.contains(where: { $0.productID == productID && subscriptions.ownsCabinetStoreKitTransaction($0, owner: owner) }) {
            Self.pendingByOwner[owner, default: [:]][productID] = .verificationPending
            return .verificationPending
        }
        if let pending = Self.pendingByOwner[owner]?[productID] { return pending }
        if hasPendingPurchase { return .busy }
        return account == nil ? .verificationPending : otherwise
    }

    private func restore() async -> XabberAccountStoreKitStatus {
        guard let account = await subscriptions.cabinetStoreKitAccount(for: owner),
              account.permitsApplePurchases, presentationScene != nil else { return .failed }
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return .failed
        }
        let restored = await currentTransactions().filter { subscriptions.ownsCabinetStoreKitTransaction($0, owner: owner) }
        for transaction in restored {
            await subscriptions.handleVerifiedTransaction(transaction, fallbackJid: nil, diagnosticSource: .currentEntitlements)
        }
        guard let refreshed = await subscriptions.cabinetStoreKitAccount(for: owner) else { return .verificationPending }
        clearConfirmedPurchases(from: refreshed)
        if restored.contains(where: { refreshed.confirms($0.productID) }) { return .confirmed }
        return restored.isEmpty && !hasPendingPurchase ? .readyToRetry : .verificationPending
    }

    private func clearConfirmedPurchases(from account: XabberAccountStoreKitAccount) {
        guard var pending = Self.pendingByOwner[owner] else { return }
        for offer in account.ownedOffers {
            pending[offer.storeProductID] = nil
        }
        Self.pendingByOwner[owner] = pending.isEmpty ? nil : pending
    }

    private func currentTransactions() async -> [Transaction] {
        var transactions: [Transaction] = []
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.revocationDate == nil, !transaction.isUpgraded,
               SubscribtionsManager.cabinetStoreKitGroup(for: transaction.productID) != nil {
                transactions.append(transaction)
            }
        }
        return transactions
    }

    private func manageSubscriptions() async -> (Any?, String?) {
        guard let account = await subscriptions.cabinetStoreKitAccount(for: owner),
              account.permitsApplePurchases, !account.ownedOffers.isEmpty else {
            return (nil, "No App Store subscription is managed by this Xabber account.")
        }
        do {
            let ids = Set(account.ownedOffers.map(\.storeProductID))
            let products = (try? await Product.products(for: ids)) ?? []
            let groups = Set(products.compactMap { $0.subscription?.subscriptionGroupID })
            guard let scene = presentationScene else { return (nil, "Reopen Xabber Account and try again.") }
            if #available(iOS 17.0, *), Set(products.map(\.id)) == ids, groups.count == 1, let group = groups.first {
                try await AppStore.showManageSubscriptions(in: scene, subscriptionGroupID: group)
            } else {
                try await AppStore.showManageSubscriptions(in: scene)
            }
            return (["jid": owner, "status": "opened"], nil)
        } catch {
            return (nil, "Couldn’t open Apple subscriptions. Try again.")
        }
    }
}
