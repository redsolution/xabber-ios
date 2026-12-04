//
//  SubscribtionsManager.swift
//  clandestino
//
//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import Foundation
import RxSwift
import RxCocoa
import StoreKit
import CocoaLumberjack
import Alamofire
import RealmSwift
import UIKit

public struct SubscribtionsSecretStore: Codable {
    var uuid_ns: String
    var api_url: String
    var product_list: Array<String>

    static var bundle: SubscribtionsSecretStore? {
        get {
            guard let path = Bundle.main.path(forResource: "subscribtions_secret", ofType: "plist"),
                  let xml = FileManager.default.contents(atPath: path),
                  let instance = try? PropertyListDecoder().decode(SubscribtionsSecretStore.self, from: xml) else {
                  return nil
            }
            return instance
        }
    }
}

struct APIProductPrice {
    let name: String
    let price: String
    let priceId: String
    let priceDescription: String?
    let period: String
}

enum CloudStorageSubscriptionTier: Int, CaseIterable {
    case gb3 = 3
    case gb50 = 50
    case gb100 = 100
}

struct CloudStorageSubscriptionPlan {
    enum BillingPeriod: String, CaseIterable {
        case monthly
        case yearly
    }

    let tier: CloudStorageSubscriptionTier
    let billingPeriod: BillingPeriod

    static let productIDPrefix = "com_xabber_cloud_storage."
    static let catalogGroup = "ios_storage"

    var productID: String {
        "\(Self.productIDPrefix)\(tier.rawValue)gb.\(billingPeriod.rawValue)"
    }

    static func isStorageProduct(_ productID: String) -> Bool {
        productID.lowercased().hasPrefix(productIDPrefix)
    }
}

enum SubscriptionPurchaseOutcome {
    case submitted(Transaction)
    case pending
    case cancelled
    case alreadyActive
    case accountUnavailable
    case failed(Transaction?)
}

enum SubscriptionCatalogSource: Equatable {
    case remote
    case fallback
    case empty
}

enum SubscribtionsRemovalIdentity: Equatable {
    case skip
    case jidOnly
    case jidAndAccountUUID(String)
}

struct APIProduct {
    let id: Int
    let productId: String
    let displayName: String
    let group: String
    let weight: Int
    let description: String?
    let priceDescription: String?
    let isDefault: Bool
    let includes: [String]?
    let prices: [APIProductPrice]
}

struct SubscriptionCatalogFetchResult: Equatable {
    let product: APIProduct?
    let source: SubscriptionCatalogSource
    let warningMessage: String?
    let errorMessage: String?
}

struct AccountProductEntitlement {
    let accountProductId: Int
    let productId: String
    let storeKitProductId: String
    let expires: Date
}

enum PremiumPurchasePreflightDecision: Equatable {
    case proceed
    case blockDuplicateActivePlan
}

struct SubscriptionDiagnosticEvent {
    enum Event: String {
        case purchaseRequested = "purchase_requested"
        case productLookupCompleted = "product_lookup_completed"
        case accountProductsRefreshStarted = "account_products_refresh_started"
        case accountProductsRefreshCompleted = "account_products_refresh_completed"
        case accountProductsRequestStarted = "account_products_request_started"
        case accountProductsRequestCompleted = "account_products_request_completed"
        case purchasePreflightCompleted = "purchase_preflight_completed"
        case storeKitPurchaseStarted = "storekit_purchase_started"
        case storeKitFlowLifecycle = "storekit_flow_lifecycle"
        case storeKitResult = "storekit_result"
        case storeKitError = "storekit_error"
        case purchaseCompleted = "purchase_completed"
        case transactionEvaluated = "transaction_evaluated"
        case transactionPersistenceCompleted = "transaction_persistence_completed"
        case transactionFinishCompleted = "transaction_finish_completed"
        case accountProductsReconciliationStarted = "account_products_reconciliation_started"
        case restoreStarted = "restore_started"
        case restoreCompleted = "restore_completed"
    }

    enum Source: String {
        case purchase
        case transactionUpdates = "transaction_updates"
        case currentEntitlements = "current_entitlements"
        case accountProductsRefresh = "account_products_refresh"
    }

    enum Outcome: String {
        case requested
        case available
        case unavailable
        case started
        case proceed
        case blocked
        case verified
        case unverified
        case userCancelled = "user_cancelled"
        case pending
        case active
        case rejected
        case persisted
        case persistenceFailed = "persistence_failed"
        case terminalRemoved = "terminal_removed"
        case finished
        case completed
        case superseded
        case unknown
        case error
    }

    enum Reason: String {
        case localDuplicateActivePlan = "local_duplicate_active_plan"
        case backendDuplicateActivePlan = "backend_duplicate_active_plan"
        case productNotLoaded = "product_not_loaded"
        case accountContextUnavailable = "account_context_unavailable"
        case managerDeallocated = "manager_deallocated"
        case awaitingApproval = "awaiting_approval"
        case verificationFailed = "verification_failed"
        case unsupportedResult = "unsupported_result"
        case activeEntitlement = "active_entitlement"
        case revoked
        case missingExpiration = "missing_expiration"
        case expired
        case missingAccountBinding = "missing_account_binding"
        case unknownAccountBinding = "unknown_account_binding"
        case realmPersistenceFailed = "realm_persistence_failed"
        case invalidEntitlement = "invalid_entitlement"
        case apiConfigurationMissing = "api_configuration_missing"
        case authenticationUnavailable = "authentication_unavailable"
        case duplicateConnectionRefresh = "duplicate_connection_refresh"
        case staleRefresh = "stale_refresh"
        case httpFailure = "http_failure"
        case malformedResponse = "malformed_response"
        case networkFailure = "network_failure"
        case reconciled
    }

    enum AccountBinding: String {
        case attached
        case missing
        case invalid
        case resolved
        case unresolved
    }

    enum ExpirationState: String {
        case active
        case expired
        case missing
    }

    enum Lifecycle: String {
        case willResignActive = "will_resign_active"
        case didEnterBackground = "did_enter_background"
        case willEnterForeground = "will_enter_foreground"
        case didBecomeActive = "did_become_active"
    }

    enum ApplicationState: String {
        case active
        case inactive
        case background
        case unknown
    }

    enum SceneState: String {
        case foregroundActive = "foreground_active"
        case foregroundInactive = "foreground_inactive"
        case background
        case unattached
        case mixed
        case unavailable
    }

    enum StoreEnvironment: String {
        case sandbox
        case production
        case missing
        case unknown
    }

    static func message(
        event: Event,
        attemptID: UUID? = nil,
        source: Source? = nil,
        productID: String? = nil,
        outcome: Outcome? = nil,
        reason: Reason? = nil,
        accountBinding: AccountBinding? = nil,
        expirationState: ExpirationState? = nil,
        entitlementActive: Bool? = nil,
        persisted: Bool? = nil,
        lifecycle: Lifecycle? = nil,
        applicationState: ApplicationState? = nil,
        sceneState: SceneState? = nil,
        storeEnvironment: StoreEnvironment? = nil,
        canMakePayments: Bool? = nil,
        elapsedMilliseconds: Int? = nil,
        endpoint: String? = nil,
        requestOrdinal: Int? = nil,
        authorizationAttached: Bool? = nil,
        httpStatus: Int? = nil,
        error: NSError? = nil
    ) -> String {
        var fields = [
            "SUBSCRIPTION_DIAGNOSTICS",
            "event=\(event.rawValue)"
        ]
        if let attemptID {
            fields.append("attempt=\(attemptID.uuidString)")
        }
        if let source {
            fields.append("source=\(source.rawValue)")
        }
        if let productID {
            fields.append("product_id=\(String(reflecting: productID))")
        }
        if let outcome {
            fields.append("outcome=\(outcome.rawValue)")
        }
        if let reason {
            fields.append("reason=\(reason.rawValue)")
        }
        if let accountBinding {
            fields.append("account_binding=\(accountBinding.rawValue)")
        }
        if let expirationState {
            fields.append("expiration_state=\(expirationState.rawValue)")
        }
        if let entitlementActive {
            fields.append("entitlement_active=\(entitlementActive)")
        }
        if let persisted {
            fields.append("persisted=\(persisted)")
        }
        if let lifecycle {
            fields.append("lifecycle=\(lifecycle.rawValue)")
        }
        if let applicationState {
            fields.append("application_state=\(applicationState.rawValue)")
        }
        if let sceneState {
            fields.append("scene_state=\(sceneState.rawValue)")
        }
        if let storeEnvironment {
            fields.append("store_environment=\(storeEnvironment.rawValue)")
        }
        if let canMakePayments {
            fields.append("can_make_payments=\(canMakePayments)")
        }
        if let elapsedMilliseconds {
            fields.append("elapsed_ms=\(max(0, elapsedMilliseconds))")
        }
        if let endpoint {
            fields.append("endpoint=\(String(reflecting: endpoint))")
        }
        if let requestOrdinal {
            fields.append("request_ordinal=\(requestOrdinal)")
        }
        if let authorizationAttached {
            fields.append("authorization_attached=\(authorizationAttached)")
        }
        if let httpStatus {
            fields.append("http_status=\(httpStatus)")
        }
        if let error {
            fields.append("error_category=\(errorCategory(for: error))")
            fields.append("error_domain=\(String(reflecting: error.domain))")
            fields.append("error_code=\(error.code)")
            fields.append("error_description=\(String(reflecting: bounded(error.localizedDescription)))")
            if let failureReason = error.localizedFailureReason, failureReason.isNotEmpty {
                fields.append("error_failure_reason=\(String(reflecting: bounded(failureReason)))")
            }
            if let recoverySuggestion = error.localizedRecoverySuggestion, recoverySuggestion.isNotEmpty {
                fields.append("error_recovery_suggestion=\(String(reflecting: bounded(recoverySuggestion)))")
            }
            underlyingErrors(for: error).enumerated().forEach { index, underlyingError in
                let ordinal = index + 1
                fields.append("underlying_error_\(ordinal)_domain=\(String(reflecting: underlyingError.domain))")
                fields.append("underlying_error_\(ordinal)_code=\(underlyingError.code)")
            }
        }
        return fields.joined(separator: " ")
    }

    private static func bounded(_ value: String, limit: Int = 240) -> String {
        String(value.prefix(limit))
    }

    private static func errorCategory(for error: NSError) -> String {
        let normalizedDomain = error.domain.lowercased()
        if normalizedDomain.contains("storekit") || normalizedDomain == "skerrordomain" {
            return "storekit"
        }
        if error.domain == NSURLErrorDomain || normalizedDomain.contains("network") {
            return "network"
        }
        return "other"
    }

    private static func underlyingErrors(for rootError: NSError, limit: Int = 3) -> [NSError] {
        var result: [NSError] = []
        var queue: [NSError] = [rootError]
        var visited = Set<ObjectIdentifier>()

        while let current = queue.first, result.count < limit {
            queue.removeFirst()
            let identifier = ObjectIdentifier(current)
            guard visited.insert(identifier).inserted else { continue }

            var children: [NSError] = []
            if let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError {
                children.append(underlying)
            }
            if let multiple = current.userInfo["NSMultipleUnderlyingErrors"] as? [NSError] {
                children.append(contentsOf: multiple)
            }

            for child in children where result.count < limit {
                let childIdentifier = ObjectIdentifier(child)
                guard !visited.contains(childIdentifier) else { continue }
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }
}

private func logSubscriptionDiagnostic(
    event: SubscriptionDiagnosticEvent.Event,
    attemptID: UUID? = nil,
    source: SubscriptionDiagnosticEvent.Source? = nil,
    productID: String? = nil,
    outcome: SubscriptionDiagnosticEvent.Outcome? = nil,
    reason: SubscriptionDiagnosticEvent.Reason? = nil,
    accountBinding: SubscriptionDiagnosticEvent.AccountBinding? = nil,
    expirationState: SubscriptionDiagnosticEvent.ExpirationState? = nil,
    entitlementActive: Bool? = nil,
    persisted: Bool? = nil,
    lifecycle: SubscriptionDiagnosticEvent.Lifecycle? = nil,
    applicationState: SubscriptionDiagnosticEvent.ApplicationState? = nil,
    sceneState: SubscriptionDiagnosticEvent.SceneState? = nil,
    storeEnvironment: SubscriptionDiagnosticEvent.StoreEnvironment? = nil,
    canMakePayments: Bool? = nil,
    elapsedMilliseconds: Int? = nil,
    endpoint: String? = nil,
    requestOrdinal: Int? = nil,
    authorizationAttached: Bool? = nil,
    httpStatus: Int? = nil,
    error: Error? = nil
) {
    let message = SubscriptionDiagnosticEvent.message(
        event: event,
        attemptID: attemptID,
        source: source,
        productID: productID,
        outcome: outcome,
        reason: reason,
        accountBinding: accountBinding,
        expirationState: expirationState,
        entitlementActive: entitlementActive,
        persisted: persisted,
        lifecycle: lifecycle,
        applicationState: applicationState,
        sceneState: sceneState,
        storeEnvironment: storeEnvironment,
        canMakePayments: canMakePayments,
        elapsedMilliseconds: elapsedMilliseconds,
        endpoint: endpoint,
        requestOrdinal: requestOrdinal,
        authorizationAttached: authorizationAttached,
        httpStatus: httpStatus,
        error: error as NSError?
    )
    if error == nil {
        DDLogInfo(message)
    } else {
        DDLogError(message)
    }
}

@MainActor
private final class StoreKitPurchaseFlowDiagnostics: NSObject {
    private let attemptID: UUID
    private let productID: String
    private let accountBinding: SubscriptionDiagnosticEvent.AccountBinding
    private let startedAt: TimeInterval
    private let storeEnvironment: SubscriptionDiagnosticEvent.StoreEnvironment
    private var isObserving = false

    init(
        attemptID: UUID,
        productID: String,
        accountBinding: SubscriptionDiagnosticEvent.AccountBinding,
        startedAt: TimeInterval
    ) {
        self.attemptID = attemptID
        self.productID = productID
        self.accountBinding = accountBinding
        self.startedAt = startedAt
        self.storeEnvironment = Self.currentStoreEnvironment()
        super.init()

        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(willResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(didEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(willEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(didBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        isObserving = true

        logSubscriptionDiagnostic(
            event: .storeKitPurchaseStarted,
            attemptID: attemptID,
            source: .purchase,
            productID: productID,
            outcome: .started,
            accountBinding: accountBinding,
            applicationState: Self.currentApplicationState(),
            sceneState: Self.currentSceneState(),
            storeEnvironment: storeEnvironment,
            canMakePayments: SKPaymentQueue.canMakePayments(),
            elapsedMilliseconds: 0
        )
    }

    func finish() {
        guard isObserving else { return }
        NotificationCenter.default.removeObserver(self)
        isObserving = false
    }

    func finishAndSnapshot() -> (
        applicationState: SubscriptionDiagnosticEvent.ApplicationState,
        sceneState: SubscriptionDiagnosticEvent.SceneState,
        storeEnvironment: SubscriptionDiagnosticEvent.StoreEnvironment
    ) {
        finish()
        return (
            Self.currentApplicationState(),
            Self.currentSceneState(),
            storeEnvironment
        )
    }

    @objc private func willResignActive() {
        logLifecycle(.willResignActive)
    }

    @objc private func didEnterBackground() {
        logLifecycle(.didEnterBackground)
    }

    @objc private func willEnterForeground() {
        logLifecycle(.willEnterForeground)
    }

    @objc private func didBecomeActive() {
        logLifecycle(.didBecomeActive)
    }

    private func logLifecycle(_ lifecycle: SubscriptionDiagnosticEvent.Lifecycle) {
        logSubscriptionDiagnostic(
            event: .storeKitFlowLifecycle,
            attemptID: attemptID,
            source: .purchase,
            productID: productID,
            lifecycle: lifecycle,
            applicationState: Self.currentApplicationState(),
            sceneState: Self.currentSceneState(),
            storeEnvironment: storeEnvironment,
            elapsedMilliseconds: Self.elapsedMilliseconds(since: startedAt)
        )
    }

    nonisolated static func elapsedMilliseconds(since startedAt: TimeInterval) -> Int {
        Int(max(0, (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000).rounded())
    }

    private static func currentApplicationState() -> SubscriptionDiagnosticEvent.ApplicationState {
        switch UIApplication.shared.applicationState {
        case .active:
            return .active
        case .inactive:
            return .inactive
        case .background:
            return .background
        @unknown default:
            return .unknown
        }
    }

    private static func currentSceneState() -> SubscriptionDiagnosticEvent.SceneState {
        let states = Set(UIApplication.shared.connectedScenes.map { scene -> String in
            switch scene.activationState {
            case .foregroundActive:
                return SubscriptionDiagnosticEvent.SceneState.foregroundActive.rawValue
            case .foregroundInactive:
                return SubscriptionDiagnosticEvent.SceneState.foregroundInactive.rawValue
            case .background:
                return SubscriptionDiagnosticEvent.SceneState.background.rawValue
            case .unattached:
                return SubscriptionDiagnosticEvent.SceneState.unattached.rawValue
            @unknown default:
                return SubscriptionDiagnosticEvent.SceneState.unavailable.rawValue
            }
        })
        guard let onlyState = states.first else {
            return .unavailable
        }
        guard states.count == 1 else {
            return .mixed
        }
        return SubscriptionDiagnosticEvent.SceneState(rawValue: onlyState) ?? .unavailable
    }

    private static func currentStoreEnvironment() -> SubscriptionDiagnosticEvent.StoreEnvironment {
        guard let receiptURL = Bundle.main.appStoreReceiptURL else {
            return .missing
        }
        switch receiptURL.lastPathComponent {
        case "sandboxReceipt":
            return .sandbox
        case "receipt":
            return .production
        default:
            return .unknown
        }
    }
}

struct PremiumGalleryAvailability: Equatable {
    let isAvailable: Bool
    let storageURL: String?
    let metadata: AccountGalleryPremiumMetadata?

    init(isAvailable: Bool, storageURL: String?, metadata: AccountGalleryPremiumMetadata? = nil) {
        self.isAvailable = isAvailable
        self.storageURL = storageURL
        self.metadata = metadata
    }
}

private struct XMPPAccountStateConnectionCheckKey: Hashable {
    let jid: String
    let connectionAttemptID: UInt64?
}

struct AccountProductsHTTPResponse {
    let statusCode: Int?
    let result: Result<Any, Error>

    var isAuthorizationFailure: Bool {
        statusCode == 401 || statusCode == 403
    }

    static func success(statusCode: Int?, value: Any) -> AccountProductsHTTPResponse {
        AccountProductsHTTPResponse(statusCode: statusCode, result: .success(value))
    }

    static func failure(statusCode: Int?, error: Error) -> AccountProductsHTTPResponse {
        AccountProductsHTTPResponse(statusCode: statusCode, result: .failure(error))
    }
}

enum AccountProductsAuthenticatedRequestResult {
    case response(AccountProductsHTTPResponse)
    case authenticationUnavailable
}

private final class AccountProductsSingleInvocation {
    private let lock = NSLock()
    private var didInvoke = false

    func perform(_ block: () -> Void) {
        lock.lock()
        guard !didInvoke else {
            lock.unlock()
            return
        }
        didInvoke = true
        lock.unlock()
        block()
    }
}

private final class SubscriptionDiagnosticOrdinalCounter {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

final class AccountProductsAuthenticatedRequestExecutor {
    typealias TokenProvider = () -> String?
    typealias ClearStoredToken = () -> Void
    typealias FreshTokenRequest = (@escaping (String?) -> Void) -> Bool
    typealias AuthenticatedRequest = (
        _ token: String,
        _ completion: @escaping (AccountProductsHTTPResponse) -> Void
    ) -> Void

    private let allowInitialTokenRequest: Bool
    private let tokenProvider: TokenProvider
    private let clearStoredToken: ClearStoredToken
    private let freshTokenRequest: FreshTokenRequest
    private let authenticatedRequest: AuthenticatedRequest
    private let completionLock = NSLock()
    private var completionHandler: ((AccountProductsAuthenticatedRequestResult) -> Void)?
    private var didComplete = false
    private var authorizationRetryCount = 0

    init(
        allowInitialTokenRequest: Bool = true,
        tokenProvider: @escaping TokenProvider,
        clearStoredToken: @escaping ClearStoredToken,
        requestFreshToken: @escaping FreshTokenRequest,
        request: @escaping AuthenticatedRequest
    ) {
        self.allowInitialTokenRequest = allowInitialTokenRequest
        self.tokenProvider = tokenProvider
        self.clearStoredToken = clearStoredToken
        self.freshTokenRequest = requestFreshToken
        self.authenticatedRequest = request
    }

    func execute(completion: @escaping (AccountProductsAuthenticatedRequestResult) -> Void) {
        completionLock.lock()
        guard completionHandler == nil, !didComplete else {
            completionLock.unlock()
            return
        }
        completionHandler = completion
        completionLock.unlock()

        if let token = usableToken(tokenProvider()) {
            performRequest(token: token)
            return
        }

        guard allowInitialTokenRequest else {
            complete(.authenticationUnavailable)
            return
        }
        acquireFreshToken { [self] token in
            guard let token else {
                complete(.authenticationUnavailable)
                return
            }
            performRequest(token: token)
        }
    }

    private func performRequest(token: String) {
        let responseGate = AccountProductsSingleInvocation()
        authenticatedRequest(token) { [self] response in
            responseGate.perform {
                handle(response)
            }
        }
    }

    private func handle(_ response: AccountProductsHTTPResponse) {
        guard response.isAuthorizationFailure else {
            complete(.response(response))
            return
        }

        // The server is authoritative: neither the rejected token nor its
        // expiry may remain available to another account-products request.
        clearStoredToken()
        guard authorizationRetryCount < 1 else {
            complete(.response(response))
            return
        }

        authorizationRetryCount += 1
        acquireFreshToken { [self] token in
            guard let token else {
                complete(.authenticationUnavailable)
                return
            }
            performRequest(token: token)
        }
    }

    private func acquireFreshToken(completion: @escaping (String?) -> Void) {
        let callbackGate = AccountProductsSingleInvocation()
        let didStart = freshTokenRequest { [self] token in
            callbackGate.perform {
                completion(usableToken(token))
            }
        }
        if !didStart {
            callbackGate.perform {
                completion(nil)
            }
        }
    }

    private func usableToken(_ token: String?) -> String? {
        guard let token, !token.isEmpty else {
            return nil
        }
        return token
    }

    private func complete(_ result: AccountProductsAuthenticatedRequestResult) {
        let completion: ((AccountProductsAuthenticatedRequestResult) -> Void)?
        completionLock.lock()
        if didComplete {
            completion = nil
        } else {
            didComplete = true
            completion = completionHandler
            completionHandler = nil
        }
        completionLock.unlock()
        completion?(result)
    }
}

final class AccountProductsRefreshGenerationTracker {
    private let lock = NSLock()
    private var generations: [String: Int] = [:]

    func begin(for jid: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let generation = (generations[jid] ?? 0) + 1
        generations[jid] = generation
        return generation
    }

    func isCurrent(for jid: String, generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generations[jid] == generation
    }
}

private struct ActiveAccountProduct {
    let item: [String: Any]
    let productData: [String: Any]
    let expires: Date
}

private struct PremiumGalleryAccountProductCandidate {
    let storageURL: String
    let metadata: AccountGalleryPremiumMetadata?
}

struct SubscriptionPresentationState: Equatable {
    let activeProductId: String?
    let activeExpires: Date?
    let scheduledProductId: String?
    let scheduledEffectiveDate: Date?
    let hasActiveEntitlement: Bool

    var isExternallyManaged: Bool {
        hasActiveEntitlement
            && activeProductId?.hasPrefix(SubscribtionsManager.webPremiumPrefix) == true
    }
}

extension APIProductPrice: Equatable {}
extension APIProduct: Equatable {}

class SubscribtionsManager: NSObject {

    static let premiumProductId = "com_xabber_premium_account"
    fileprivate static let webPremiumPrefix = "services."

    struct AppSubscribtions: Hashable {
        static func == (lhs: AppSubscribtions, rhs: AppSubscribtions) -> Bool {
            return lhs.product_id == rhs.product_id && lhs.uuid == rhs.uuid
        }

        let product_id: String
        let expires: Date
        let uuid: UUID

        func hash(into hasher: inout Hasher) {
            hasher.combine(product_id)
            hasher.combine(uuid.uuidString)
        }
    }

    struct AccountSubscriptions: Hashable {
        static func == (lhs: AccountSubscriptions, rhs: AccountSubscriptions) -> Bool {
            return lhs.jid == rhs.jid
        }

        let jid: String
        let date: Date

        func hash(into hasher: inout Hasher) {
            hasher.combine(jid)
        }
    }

    open class var shared: SubscribtionsManager {
        struct SubscribtionsManagerSingleton {
            static let instance = SubscribtionsManager()
        }
        return SubscribtionsManagerSingleton.instance
    }

    enum AccountState: Equatable {
        case active
        case expired
        case trial
    }

    open var subscribtionsList: Set<AppSubscribtions> = Set()

    open var accounts: Set<AccountSubscriptions> = Set()

    var products: [Product] = []
    var apiProduct: APIProduct? = nil
    private let xmppAccountStateConnectionCheckLock = NSLock()
    private var xmppAccountStateConnectionCheckKeys: Set<XMPPAccountStateConnectionCheckKey> = Set()
    private let accountProductsRefreshGenerationTracker = AccountProductsRefreshGenerationTracker()
    private let postStoreKitRefreshGenerationTracker = AccountProductsRefreshGenerationTracker()
    static let postStoreKitAccountProductsRetryDelays: [TimeInterval] = [2, 5]

    static func startBoundedAccountProductsRefresh(
        jid: String,
        retryDelays: [TimeInterval] = postStoreKitAccountProductsRetryDelays,
        refresh: @escaping (String) -> Void,
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void
    ) {
        guard jid.trimmingCharacters(in: .whitespacesAndNewlines).isNotEmpty else {
            return
        }

        refresh(jid)
        retryDelays.prefix(2).forEach { delay in
            guard delay.isFinite, delay > 0 else { return }
            schedule(delay) {
                refresh(jid)
            }
        }
    }

    override init() {
        super.init()
        Task.detached { [weak self] in
            guard let self = self else { return }
            for await result in Transaction.updates {
                let attemptID = UUID()
                switch result {
                case .verified(let transaction):
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: attemptID,
                        source: .transactionUpdates,
                        productID: transaction.productID,
                        outcome: .verified
                    )
                    let persisted = await self.handleVerifiedTransaction(
                        transaction,
                        fallbackJid: nil,
                        diagnosticAttemptID: attemptID,
                        diagnosticSource: .transactionUpdates
                    )
                    if persisted {
                        await transaction.finish()
                        logSubscriptionDiagnostic(
                            event: .transactionFinishCompleted,
                            attemptID: attemptID,
                            source: .transactionUpdates,
                            productID: transaction.productID,
                            outcome: .finished,
                            persisted: true
                        )
                    }
                case .unverified(let transaction, let verificationError):
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: attemptID,
                        source: .transactionUpdates,
                        productID: transaction.productID,
                        outcome: .unverified,
                        reason: .verificationFailed,
                        error: verificationError
                    )
                }
            }
        }
    }

    func remove(for owner: String, commitTransaction: Bool) {
        let removalIdentity = Self.removalIdentity(for: owner)
        guard removalIdentity != .skip else {
            return
        }

        do {
            let realm = try WRealm.safe()
            let objects = realm.objects(SubsriptionInfoRealmStorage.self)
            let collection: Results<SubsriptionInfoRealmStorage>
            switch removalIdentity {
            case .skip:
                return
            case .jidOnly:
                collection = objects.filter("jid == %@", owner)
            case .jidAndAccountUUID(let accountUUID):
                collection = objects.filter(
                    "jid == %@ OR accountUUID == %@",
                    owner,
                    accountUUID
                )
            }
            if commitTransaction {
                try realm.write {
                    realm.delete(collection)
                }
            } else {
                realm.delete(collection)
            }
        } catch {
            DDLogDebug("XMPPNotificationsManager: \(#function). \(error.localizedDescription)")
        }
    }

    func prepare() {
        self.loadProductList()
        self.restoreSubscriptions()
    }

    private static let unboundSubscriptionOwnerLock = NSLock()
    private static let unboundSubscriptionOwnersKey = "xabber.unboundAppleSubscriptionOwners"

    static func unboundSubscriptionOwner(
        originalID: String,
        orderedAccounts: [String],
        defaults: UserDefaults = .standard
    ) -> String? {
        unboundSubscriptionOwnerLock.lock()
        defer { unboundSubscriptionOwnerLock.unlock() }
        var owners = defaults.dictionary(forKey: unboundSubscriptionOwnersKey) as? [String: String] ?? [:]
        if let existing = owners[originalID], !existing.isEmpty { return existing }
        guard let owner = orderedAccounts.first(where: { !$0.isEmpty }) else { return nil }
        owners[originalID] = owner
        defaults.set(owners, forKey: unboundSubscriptionOwnersKey)
        return owner
    }

    static func removeUnboundSubscriptionOwners(for owner: String, defaults: UserDefaults = .standard) {
        unboundSubscriptionOwnerLock.lock()
        defer { unboundSubscriptionOwnerLock.unlock() }
        let owners = defaults.dictionary(forKey: unboundSubscriptionOwnersKey) as? [String: String] ?? [:]
        defaults.set(owners.filter { $0.value.caseInsensitiveCompare(owner) != .orderedSame }, forKey: unboundSubscriptionOwnersKey)
    }

    private static func storedUnboundSubscriptionOwner(originalID: String) -> String? {
        unboundSubscriptionOwnerLock.lock()
        defer { unboundSubscriptionOwnerLock.unlock() }
        return (UserDefaults.standard.dictionary(forKey: unboundSubscriptionOwnersKey) as? [String: String])?[originalID]
    }

    private func localOwnerForUnboundSubscription(originalID: String) -> String? {
        do {
            let realm = try WRealm.safe()
            let accounts = realm.objects(AccountStorageItem.self)
                .filter("enabled == true")
                .sorted(byKeyPath: "order", ascending: true)
                .map { $0.jid }
            return Self.unboundSubscriptionOwner(originalID: originalID, orderedAccounts: Array(accounts))
        } catch {
            DDLogError("SubscribtionsManager: could not resolve unbound Apple subscription owner")
            return nil
        }
    }

    static func appAccountToken(for jid: String) -> UUID {
        return jid.uuid()
    }

    static func removalIdentity(
        for owner: String,
        namespace: String = UUID.getNSForXMPPUUIDV5()
    ) -> SubscribtionsRemovalIdentity {
        guard owner.trimmingCharacters(in: .whitespacesAndNewlines).isNotEmpty else {
            return .skip
        }
        guard let accountUUID = UUID(namespaceString: namespace, name: owner) else {
            return .jidOnly
        }
        return .jidAndAccountUUID(accountUUID.uuidString)
    }

    static func storeKitProductIdentifier(productId: String, priceId: String) -> String {
        guard priceId.isNotEmpty else {
            return productId
        }
        guard productId.isNotEmpty else {
            return priceId
        }
        if priceId.contains(".") || priceId.hasPrefix(productId) {
            return priceId
        }
        return "\(productId).\(priceId)"
    }

    static func normalizedPremiumPlanKey(for productId: String?) -> String? {
        guard let productId else {
            return nil
        }

        let normalized = productId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.isNotEmpty else {
            return nil
        }

        let premiumPrefix = "\(premiumProductId)."
        let planComponent: String
        if normalized.hasPrefix(premiumPrefix) {
            planComponent = String(normalized.dropFirst(premiumPrefix.count))
        } else if normalized == premiumProductId {
            planComponent = normalized
        } else {
            planComponent = normalized.components(separatedBy: ".").last ?? normalized
        }

        if planComponent.contains("year") || planComponent.contains("annual") {
            return "yearly"
        }
        if planComponent.contains("month") {
            return "monthly"
        }
        return normalized
    }

    static func isSamePremiumSubscriptionPlan(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhsKey = normalizedPremiumPlanKey(for: lhs),
              let rhsKey = normalizedPremiumPlanKey(for: rhs) else {
            return false
        }
        return lhsKey == rhsKey
    }

    static func premiumPlanRank(for productId: String?) -> Int {
        switch normalizedPremiumPlanKey(for: productId) {
        case "yearly":
            return 2
        case "monthly":
            return 1
        default:
            return 0
        }
    }

    func isDuplicateActivePremiumPurchase(targetProductId: String, jid: String?) -> Bool {
        premiumPurchasePreflightDecision(targetProductId: targetProductId, jid: jid) == .blockDuplicateActivePlan
    }

    func premiumPurchasePreflightDecision(targetProductId: String, jid: String?) -> PremiumPurchasePreflightDecision {
        guard let jid, jid.isNotEmpty else {
            return .proceed
        }
        let state = subscriptionPresentationState(for: jid)
        if state.isExternallyManaged || Self.isSamePremiumSubscriptionPlan(targetProductId, state.activeProductId) {
            return .blockDuplicateActivePlan
        }
        return .proceed
    }

    func isDuplicateActiveSubscriptionPurchase(productId: String, jid: String?) -> Bool {
        if CloudStorageSubscriptionPlan.isStorageProduct(productId) {
            guard let jid, jid.isNotEmpty else { return false }
            return getPurchasedProductIds(for: jid).contains(productId)
        }
        return isDuplicateActivePremiumPurchase(targetProductId: productId, jid: jid)
    }

    static func accountProductsRequestParameters() -> Parameters {
        // The account snapshot includes Apple and Web grants. Status and product group are validated locally.
        [:]
    }

    static func accountProductsHTTPHeaders(accountAPIToken: String) -> HTTPHeaders {
        HTTPHeaders([
            "Cache-Control": "no-cache",
            "Authorization": "Bearer \(accountAPIToken)"
        ])
    }

    static func subscriptionDiagnosticEndpoint(_ value: String) -> String {
        guard var components = URLComponents(string: value),
              components.scheme != nil,
              components.host != nil else {
            return "invalid"
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? "invalid"
    }

    static func storeKitProductIdentifiers(for product: APIProduct, fallbackIds: [String]) -> [String] {
        let apiIds = product.prices.map {
            storeKitProductIdentifier(productId: product.productId, priceId: $0.priceId)
        }
        var seen = Set<String>()
        return (apiIds + fallbackIds).filter { seen.insert($0).inserted }
    }

    static func apiProductFromFallbackProductIds(_ productIds: [String]) -> APIProduct? {
        let prices = productIds.compactMap { productId -> APIProductPrice? in
            guard productId.hasPrefix("\(premiumProductId).") else {
                return nil
            }

            let priceId = String(productId.dropFirst(premiumProductId.count + 1))
            guard priceId.isNotEmpty else {
                return nil
            }

            let period = priceId.lowercased()
            return APIProductPrice(
                name: period.capitalized,
                price: "",
                priceId: priceId,
                priceDescription: nil,
                period: period
            )
        }

        guard !prices.isEmpty else {
            return nil
        }

        return APIProduct(
            id: 0,
            productId: premiumProductId,
            displayName: L10n.text("settings__title__premium", fallback: "Premium"),
            group: "ios",
            weight: 0,
            description: nil,
            priceDescription: nil,
            isDefault: false,
            includes: nil,
            prices: prices
        )
    }

    static func apiProduct(from value: Any, preferredProductId: String = SubscribtionsManager.premiumProductId) -> APIProduct? {
        guard let root = dictionary(from: value),
              let results = dictionaries(from: root["results"]) else {
            return nil
        }

        let products = results
            .compactMap { apiProduct(fromDictionary: $0) }
            .filter { !$0.isDefault && !$0.prices.isEmpty }

        return products.first(where: { $0.productId == preferredProductId }) ?? products.first
    }

    static func hasEmptyCatalogResponse(_ value: Any) -> Bool {
        guard let root = dictionary(from: value),
              let results = dictionaries(from: root["results"]) else {
            return false
        }
        return results.isEmpty
    }

    private static func apiProduct(fromDictionary item: [String: Any]) -> APIProduct? {
        let prices = dictionaries(from: item["prices"])?.compactMap { priceDictionary -> APIProductPrice? in
            guard let name = nonEmptyString(from: priceDictionary["name"]),
                  let priceId = nonEmptyString(from: priceDictionary["price_id"]),
                  let period = nonEmptyString(from: priceDictionary["period"]) else {
                return nil
            }
            return APIProductPrice(
                name: name,
                price: priceText(from: priceDictionary["price"]),
                priceId: priceId,
                priceDescription: string(from: priceDictionary["price_description"]),
                period: period
            )
        } ?? []

        return APIProduct(
            id: int(from: item["id"]) ?? 0,
            productId: string(from: item["product_id"]) ?? "",
            displayName: string(from: item["display_name"]) ?? "",
            group: string(from: item["group"]) ?? "",
            weight: int(from: item["weight"]) ?? 0,
            description: string(from: item["description"]),
            priceDescription: string(from: item["price_description"]),
            isDefault: bool(from: item["default"]) ?? false,
            includes: stringArray(from: item["includes"]),
            prices: prices
        )
    }

    private static func dictionary(from value: Any?) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            return dictionary
        }
        guard let dictionary = value as? NSDictionary else {
            return nil
        }
        var result: [String: Any] = [:]
        dictionary.forEach { key, value in
            if let key = key as? String {
                result[key] = value
            }
        }
        return result
    }

    private static func dictionaries(from value: Any?) -> [[String: Any]]? {
        if let dictionaries = value as? [[String: Any]] {
            return dictionaries
        }
        if let array = value as? [NSDictionary] {
            return array.compactMap { dictionary(from: $0) }
        }
        if let array = value as? NSArray {
            return array.compactMap { dictionary(from: $0) }
        }
        return nil
    }

    private static func stringArray(from value: Any?) -> [String]? {
        if let strings = value as? [String] {
            return strings
        }
        if let array = value as? NSArray {
            return array.compactMap { $0 as? String }
        }
        return nil
    }

    private static func string(from value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        if let int = value as? Int {
            return "\(int)"
        }
        if let double = value as? Double {
            return "\(double)"
        }
        return nil
    }

    private static func nonEmptyString(from value: Any?) -> String? {
        guard let value = string(from: value), value.isNotEmpty else {
            return nil
        }
        return value
    }

    private static func int(from value: Any?) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let double = value as? Double {
            return Int(double)
        }
        if let string = value as? String {
            return Int(string)
        }
        return nil
    }

    private static func bool(from value: Any?) -> Bool? {
        if let bool = value as? Bool {
            return bool
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        if let string = value as? String {
            return Bool(string)
        }
        return nil
    }

    private static func priceText(from value: Any?) -> String {
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 2
            return formatter.string(from: number) ?? number.stringValue
        }
        if let double = value as? Double {
            return priceText(from: NSNumber(value: double))
        }
        if let int = value as? Int {
            return priceText(from: NSNumber(value: int))
        }
        return ""
    }

    private static func activeAccountProduct(
        from item: [String: Any],
        now: Date
    ) -> ActiveAccountProduct? {
        guard accountProductStatusIsActive(item["status"]),
              let productData = dictionary(from: item["product_data"]),
              nonEmptyString(from: productData["product_id"]) != nil,
              let expiresString = nonEmptyString(from: item["expires"]),
              let expires = Date.parseXMPPFormattedString(expiresString),
              expires > now else {
            return nil
        }
        if let quantity = int(from: item["quantity"]), quantity <= 0 {
            return nil
        }
        return ActiveAccountProduct(item: item, productData: productData, expires: expires)
    }

    private static func activeWebPremiumProducts(from items: [[String: Any]], now: Date) -> [ActiveAccountProduct] {
        let plans = items.compactMap { item -> ActiveAccountProduct? in
            guard let product = activeAccountProduct(from: item, now: now),
                  let quantity = int(from: item["quantity"]), quantity > 0 else {
                return nil
            }
            switch (string(from: product.productData["group"])?.lowercased(),
                    string(from: product.productData["product_id"])?.lowercased()) {
            case ("basic", "premium"), ("basic", "premium_multiple"),
                 ("third_party", "tp_premium"), ("third_party", "tp_premium_multiple"):
                return product
            default:
                return nil
            }
        }
        let highestWeight = plans.map { int(from: $0.productData["weight"]) ?? 0 }.max()
        return plans.filter { (int(from: $0.productData["weight"]) ?? 0) == highestWeight }
    }

    static func activePremiumAccountProducts(from value: Any, now: Date = Date()) -> [AccountProductEntitlement]? {
        activeAccountProducts(from: value, group: "ios", now: now)
    }

    private static func activeAccountProducts(
        from value: Any,
        group: String,
        now: Date
    ) -> [AccountProductEntitlement]? {
        guard let products = dictionaries(from: value) else {
            return nil
        }

        return products.compactMap { item in
            guard let activeProduct = activeAccountProduct(from: item, now: now),
                  string(from: activeProduct.productData["group"])?.lowercased() == group,
                  let productId = nonEmptyString(from: activeProduct.productData["product_id"]),
                  let priceData = dictionary(from: item["price_data"]),
                  let priceId = nonEmptyString(from: priceData["price_id"]) else {
                return nil
            }

            let storeKitProductId = storeKitProductIdentifier(productId: productId, priceId: priceId)
            guard storeKitProductId.isNotEmpty,
                  CloudStorageSubscriptionPlan.isStorageProduct(storeKitProductId)
                    == (group == CloudStorageSubscriptionPlan.catalogGroup) else {
                return nil
            }

            return AccountProductEntitlement(
                accountProductId: int(from: item["id"]) ?? 0,
                productId: productId,
                storeKitProductId: storeKitProductId,
                expires: activeProduct.expires
            )
        }
    }

    static func activePremiumGalleryAvailability(from value: Any, now: Date = Date()) -> PremiumGalleryAvailability? {
        guard let products = dictionaries(from: value) else {
            return nil
        }

        let apple = products.compactMap { item -> ActiveAccountProduct? in
            guard let activeProduct = activeAccountProduct(from: item, now: now),
                  string(from: activeProduct.productData["group"])?.lowercased() == "ios",
                  let productId = nonEmptyString(from: activeProduct.productData["product_id"]),
                  productId == premiumProductId,
                  let priceData = dictionary(from: item["price_data"]),
                  nonEmptyString(from: priceData["price_id"]) != nil else {
                return nil
            }
            return activeProduct
        }

        for activeProduct in activeWebPremiumProducts(from: products, now: now) + apple {
            if let candidate = topLevelPremiumGalleryCandidate(from: activeProduct)
                ?? servicePremiumGalleryCandidate(from: activeProduct) {
                return PremiumGalleryAvailability(
                    isAvailable: true,
                    storageURL: candidate.storageURL,
                    metadata: candidate.metadata
                )
            }
        }

        return PremiumGalleryAvailability(isAvailable: false, storageURL: nil)
    }

    private static func topLevelPremiumGalleryCandidate(from activeProduct: ActiveAccountProduct) -> PremiumGalleryAccountProductCandidate? {
        guard let attributes = dictionary(from: activeProduct.item["attributes"]),
              let storageURL = validStorageURL(from: attributes) else {
            return nil
        }

        return PremiumGalleryAccountProductCandidate(
            storageURL: storageURL,
            metadata: premiumGalleryMetadata(
                from: attributes,
                productData: activeProduct.productData,
                expires: activeProduct.expires
            )
        )
    }

    private static func servicePremiumGalleryCandidate(from activeProduct: ActiveAccountProduct) -> PremiumGalleryAccountProductCandidate? {
        let services = (dictionaries(from: activeProduct.productData["services"]) ?? [])
            + (dictionaries(from: activeProduct.item["services"]) ?? [])

        for service in services {
            guard string(from: service["service"])?.lowercased() == "gallery" else {
                continue
            }
            let attributes = dictionary(from: service["attributes"]) ?? dictionary(from: activeProduct.item["attributes"])
            guard let storageURL = validStorageURL(from: attributes) else {
                continue
            }
            return PremiumGalleryAccountProductCandidate(
                storageURL: storageURL,
                metadata: premiumGalleryMetadata(
                    from: attributes,
                    productData: activeProduct.productData,
                    expires: activeProduct.expires
                )
            )
        }
        return nil
    }

    private static func validStorageURL(from attributes: [String: Any]?) -> String? {
        guard let rawStorageURL = nonEmptyString(from: attributes?["storage_url"]),
              AccountGalleryConfiguration.normalizedBaseURLString(from: rawStorageURL) != nil else {
            return nil
        }
        return rawStorageURL
    }

    private static func premiumGalleryMetadata(
        from attributes: [String: Any]?,
        productData: [String: Any],
        expires: Date
    ) -> AccountGalleryPremiumMetadata? {
        guard let attributes = attributes else {
            return nil
        }

        let metadata = AccountGalleryPremiumMetadata(
            storageMegabytes: int(from: attributes["storage"]),
            storageDescription: nonEmptyString(from: attributes["storage_description"]),
            storageIncludes: stringArray(from: attributes["storage_includes"]) ?? [],
            messageRetention: nonEmptyString(from: attributes["message_retention"]),
            expires: expires,
            displayName: nonEmptyString(from: productData["display_name"])
        )

        guard metadata.storageMegabytes != nil
            || metadata.storageDescription != nil
            || metadata.storageIncludes.isNotEmpty
            || metadata.messageRetention != nil else {
            return nil
        }
        return metadata
    }

    private static func accountProductStatusIsActive(_ value: Any?) -> Bool {
        if let number = value as? NSNumber {
            return number.intValue == 2
        }
        if let int = value as? Int {
            return int == 2
        }
        guard let string = string(from: value)?.uppercased() else {
            return false
        }
        return string == "ACTIVE" || string == "2"
    }

    /// Sync active App Store entitlements into Realm so the app knows about
    /// subscriptions purchased outside the current session (e.g. on another device,
    /// or when no Xabber Account was used).
    func restoreSubscriptions() {
        Task {
            let restoreAttemptID = UUID()
            var verifiedCount = 0
            logSubscriptionDiagnostic(
                event: .restoreStarted,
                attemptID: restoreAttemptID,
                source: .currentEntitlements,
                outcome: .started
            )
            for await result in Transaction.currentEntitlements {
                switch result {
                case .verified(let transaction):
                    verifiedCount += 1
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: restoreAttemptID,
                        source: .currentEntitlements,
                        productID: transaction.productID,
                        outcome: .verified
                    )
                    _ = await self.handleVerifiedTransaction(
                        transaction,
                        fallbackJid: nil,
                        diagnosticAttemptID: restoreAttemptID,
                        diagnosticSource: .currentEntitlements
                    )
                case .unverified(let transaction, let verificationError):
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: restoreAttemptID,
                        source: .currentEntitlements,
                        productID: transaction.productID,
                        outcome: .unverified,
                        reason: .verificationFailed,
                        error: verificationError
                    )
                }
            }
            logSubscriptionDiagnostic(
                event: .restoreCompleted,
                attemptID: restoreAttemptID,
                source: .currentEntitlements,
                outcome: .completed,
                entitlementActive: verifiedCount > 0 && !self.getPurchasedProductIds().isEmpty
            )
        }
    }



    func getState(account jid: String) -> AccountState {
        if hasActiveSubsription(for: jid) {
            return .active
        }

        do {
            let realm = try WRealm.safe()
            realm.refresh()
            let accountUUID = Self.appAccountToken(for: jid).uuidString
            let expired = realm.objects(SubsriptionInfoRealmStorage.self)
                .filter("(jid == %@ OR accountUUID == %@) AND expires <= %@", jid, accountUUID, Date())
                .filter("NOT (productId BEGINSWITH[c] %@)", CloudStorageSubscriptionPlan.productIDPrefix)
            return expired.isEmpty ? .trial : .expired
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
        }
        return .trial
    }

    /// Fallback: load product IDs from plist. Only used if fetchProducts() hasn't run yet.
    fileprivate func loadProductList() {
        guard self.products.isEmpty,
              let products_ids = SubscribtionsSecretStore.bundle?.product_list else {
            return
        }
        Task {
            let fetched = try await Product.products(for: products_ids)
            // Only set if fetchProducts() hasn't populated them in the meantime
            if self.products.isEmpty {
                self.products = fetched
            }
        }
    }

    static func cloudStoragePlans(
        for tier: CloudStorageSubscriptionTier,
        in catalog: Any
    ) -> [CloudStorageSubscriptionPlan] {
        let products = dictionaries(from: dictionary(from: catalog)?["results"]) ?? []
        let productIDs = Set(products.flatMap { product -> [String] in
            guard string(from: product["group"]) == CloudStorageSubscriptionPlan.catalogGroup else {
                return []
            }
            return (dictionaries(from: product["prices"]) ?? []).compactMap {
                nonEmptyString(from: $0["price_id"])
            }
        })
        return CloudStorageSubscriptionPlan.BillingPeriod.allCases
            .map { CloudStorageSubscriptionPlan(tier: tier, billingPeriod: $0) }
            .filter { productIDs.contains($0.productID) }
    }

    func fetchCloudStorageProducts(
        for tier: CloudStorageSubscriptionTier
    ) async throws -> [(plan: CloudStorageSubscriptionPlan, product: Product)] {
        guard SubscribtionsSecretStore.bundle != nil else { return [] }
        let catalog = try await fetchAccountProductCatalog(group: CloudStorageSubscriptionPlan.catalogGroup)
        let plans = Self.cloudStoragePlans(for: tier, in: catalog)
        guard !plans.isEmpty else { return [] }

        let products = try await Product.products(for: plans.map(\.productID))
        return plans.compactMap { plan in
            guard let product = products.first(where: { $0.id == plan.productID && $0.type == .autoRenewable }) else {
                return nil
            }
            return (plan, product)
        }
    }

    func fetchProducts(jid: String, completion: @escaping (SubscriptionCatalogFetchResult) -> Void) {
        guard let apiUrl = SubscribtionsSecretStore.bundle?.api_url else {
            let fallbackIds = SubscribtionsSecretStore.bundle?.product_list ?? []
            let fallbackProduct = Self.apiProductFromFallbackProductIds(fallbackIds)
            completion(
                SubscriptionCatalogFetchResult(
                    product: fallbackProduct,
                    source: fallbackProduct == nil ? .empty : .fallback,
                    warningMessage: nil,
                    errorMessage: fallbackProduct == nil ? L10n.text("premium_subscribtion__message__no_subscriptions_available_right_now", fallback: "No subscriptions available right now.") : nil
                )
            )
            return
        }

        let url = apiUrl + "accounts/products/"
        let fallbackIds = SubscribtionsSecretStore.bundle?.product_list ?? []
        let fallbackProduct = Self.apiProductFromFallbackProductIds(fallbackIds)

        AF.request(
            url,
            method: .get,
            parameters: ["group": "ios"],
            encoding: URLEncoding.default,
            headers: HTTPHeaders(["Cache-Control": "no-cache"])
        ).responseJSON { [weak self] response in
            guard let self = self else { return }
            switch response.result {
            case .success(let value):
                if Self.hasEmptyCatalogResponse(value) {
                    completion(
                        SubscriptionCatalogFetchResult(
                            product: nil,
                            source: .empty,
                            warningMessage: nil,
                            errorMessage: nil
                        )
                    )
                    return
                }

                guard let foundProduct = Self.apiProduct(from: value) else {
                    completion(
                        SubscriptionCatalogFetchResult(
                            product: fallbackProduct,
                            source: fallbackProduct == nil ? .empty : .fallback,
                            warningMessage: fallbackProduct == nil ? nil : L10n.text("premium__catalog__fallback_warning", fallback: "We couldn't refresh subscriptions. Showing fallback catalog."),
                            errorMessage: fallbackProduct == nil ? L10n.text("premium__catalog__load_failed_message", fallback: "We couldn't load subscriptions. Please try again.") : nil
                        )
                    )
                    return
                }

                self.apiProduct = foundProduct

                // Extract price_ids and fetch StoreKit products
                let priceIds = Self.storeKitProductIdentifiers(for: foundProduct, fallbackIds: fallbackIds)
                Task {
                    do {
                        self.products = try await Product.products(for: priceIds)
                    } catch {
                        self.products = []
                        DDLogDebug("SubscribtionsManager: Failed to fetch StoreKit products: \(error.localizedDescription)")
                    }
                    completion(
                        SubscriptionCatalogFetchResult(
                            product: foundProduct,
                            source: .remote,
                            warningMessage: nil,
                            errorMessage: nil
                        )
                    )
                }

            case .failure(let error):
                DDLogDebug("SubscribtionsManager: fetchProducts failed: \(error.localizedDescription)")
                completion(
                    SubscriptionCatalogFetchResult(
                        product: fallbackProduct,
                        source: fallbackProduct == nil ? .empty : .fallback,
                        warningMessage: fallbackProduct == nil ? nil : L10n.text("premium__catalog__fallback_warning", fallback: "We couldn't refresh subscriptions. Showing fallback catalog."),
                        errorMessage: fallbackProduct == nil ? L10n.text("premium__catalog__load_failed_message", fallback: "We couldn't load subscriptions. Please try again.") : nil
                    )
                )
            }
        }
    }

    public final func updateXMPPAccountsState() {
        AccountManager.shared.users.forEach {
            user in
            self.checkXMPPAccountState(jid: user.jid)
        }
    }

    @discardableResult
    func reserveXMPPAccountStateCheckAfterConnection(jid: String, connectionAttemptID: UInt64?) -> Bool {
        let key = XMPPAccountStateConnectionCheckKey(jid: jid, connectionAttemptID: connectionAttemptID)
        xmppAccountStateConnectionCheckLock.lock()
        defer { xmppAccountStateConnectionCheckLock.unlock() }

        guard !xmppAccountStateConnectionCheckKeys.contains(key) else {
            return false
        }
        xmppAccountStateConnectionCheckKeys.insert(key)
        return true
    }

    func resetXMPPAccountStateConnectionCheckReservations() {
        xmppAccountStateConnectionCheckLock.lock()
        xmppAccountStateConnectionCheckKeys.removeAll()
        xmppAccountStateConnectionCheckLock.unlock()
    }

    @discardableResult
    public final func checkXMPPAccountStateAfterConnection(jid: String, connectionAttemptID: UInt64?) -> Bool {
        guard reserveXMPPAccountStateCheckAfterConnection(jid: jid, connectionAttemptID: connectionAttemptID) else {
            logSubscriptionDiagnostic(
                event: .accountProductsRefreshCompleted,
                source: .accountProductsRefresh,
                outcome: .blocked,
                reason: .duplicateConnectionRefresh
            )
            return false
        }

        // Startup restore may precede loading the XMPP owner for a verified transaction.
        restoreSubscriptions()
        if !getPurchasedProductIds(for: jid).isEmpty {
            XabberAccountManager.shared.prepareAccount(for: jid) { [weak self] token in
                guard token != nil else { return }
                self?.checkXMPPAccountState(jid: jid)
            }
        } else {
            checkXMPPAccountState(jid: jid)
        }
        return true
    }

    public func checkXMPPAccountState(
        jid: String,
        retry: Int? = nil,
        callback: ((Bool) -> Void)? = nil
    ) {
        checkXMPPAccountState(
            jid: jid,
            retry: retry,
            diagnosticAttemptID: nil,
            diagnosticSource: .accountProductsRefresh,
            diagnosticProductID: nil
        ) { active, _ in callback?(active) }
    }

    func refreshAccountProducts(for jid: String, completion: @escaping (Bool) -> Void) {
        checkXMPPAccountState(jid: jid, diagnosticSource: .accountProductsRefresh) { _, rows in
            completion(rows != nil)
        }
    }

    private func checkXMPPAccountState(
        jid: String,
        retry: Int? = nil,
        diagnosticAttemptID: UUID? = nil,
        diagnosticSource: SubscriptionDiagnosticEvent.Source,
        diagnosticProductID: String? = nil,
        completion: ((Bool, [[String: Any]]?) -> Void)? = nil
    ) {
        logSubscriptionDiagnostic(
            event: .accountProductsRefreshStarted,
            attemptID: diagnosticAttemptID,
            source: diagnosticSource,
            productID: diagnosticProductID,
            outcome: .started
        )
        guard let api_url = SubscribtionsSecretStore.bundle?.api_url else {
            let hasActiveEntitlement = hasActiveSubsription(for: jid)
            logSubscriptionDiagnostic(
                event: .accountProductsRefreshCompleted,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: diagnosticProductID,
                outcome: .error,
                reason: .apiConfigurationMissing,
                entitlementActive: hasActiveEntitlement
            )
            completion?(hasActiveEntitlement, nil)
            return
        }
        let refreshGeneration = beginAccountProductsRefresh(for: jid)
        self.loadProductList()
        let url = api_url + "accounts/account-products/"
        let diagnosticEndpoint = Self.subscriptionDiagnosticEndpoint(url)
        let requestDiagnosticOrdinal = SubscriptionDiagnosticOrdinalCounter()
        let accountManager = XabberAccountManager.shared
        let executor = AccountProductsAuthenticatedRequestExecutor(
            // Preserve the legacy retry argument's behavior for any external
            // caller while keeping 401/403 renewal independently bounded.
            allowInitialTokenRequest: retry == nil,
            tokenProvider: {
                accountManager.token(for: jid)
            },
            clearStoredToken: {
                accountManager.clearToken(for: jid)
            },
            requestFreshToken: { completion in
                accountManager.requestToken(for: jid, callback: completion)
            },
            request: { token, completion in
                let requestOrdinal = requestDiagnosticOrdinal.next()
                let requestStartedAt = ProcessInfo.processInfo.systemUptime
                logSubscriptionDiagnostic(
                    event: .accountProductsRequestStarted,
                    attemptID: diagnosticAttemptID,
                    source: diagnosticSource,
                    productID: diagnosticProductID,
                    outcome: .started,
                    elapsedMilliseconds: 0,
                    endpoint: diagnosticEndpoint,
                    requestOrdinal: requestOrdinal,
                    authorizationAttached: token.isNotEmpty
                )
                AF.request(
                    url,
                    method: .get,
                    parameters: Self.accountProductsRequestParameters(),
                    encoding: URLEncoding.default,
                    headers: Self.accountProductsHTTPHeaders(
                        accountAPIToken: token
                    )
                ).responseJSON { response in
                    let elapsedMilliseconds = Int(max(
                        0,
                        (ProcessInfo.processInfo.systemUptime - requestStartedAt) * 1_000
                    ).rounded())
                    let httpStatus = response.response?.statusCode
                    switch response.result {
                    case .success(let value):
                        let isHTTPFailure = (httpStatus ?? 500) >= 300
                        logSubscriptionDiagnostic(
                            event: .accountProductsRequestCompleted,
                            attemptID: diagnosticAttemptID,
                            source: diagnosticSource,
                            productID: diagnosticProductID,
                            outcome: isHTTPFailure ? .error : .completed,
                            reason: isHTTPFailure ? .httpFailure : nil,
                            elapsedMilliseconds: elapsedMilliseconds,
                            endpoint: diagnosticEndpoint,
                            requestOrdinal: requestOrdinal,
                            httpStatus: httpStatus
                        )
                        completion(.success(statusCode: httpStatus, value: value))
                    case .failure(let error):
                        let reason: SubscriptionDiagnosticEvent.Reason = (httpStatus ?? 0) >= 300
                            ? .httpFailure
                            : .networkFailure
                        logSubscriptionDiagnostic(
                            event: .accountProductsRequestCompleted,
                            attemptID: diagnosticAttemptID,
                            source: diagnosticSource,
                            productID: diagnosticProductID,
                            outcome: .error,
                            reason: reason,
                            elapsedMilliseconds: elapsedMilliseconds,
                            endpoint: diagnosticEndpoint,
                            requestOrdinal: requestOrdinal,
                            httpStatus: httpStatus,
                            error: error
                        )
                        completion(.failure(statusCode: httpStatus, error: error))
                    }
                }
            }
        )

        executor.execute { [self] executionResult in
            guard isCurrentAccountProductsRefresh(
                for: jid,
                generation: refreshGeneration
            ) else {
                let hasActiveEntitlement = hasActiveSubsription(for: jid)
                logSubscriptionDiagnostic(
                    event: .accountProductsRefreshCompleted,
                    attemptID: diagnosticAttemptID,
                    source: diagnosticSource,
                    productID: diagnosticProductID,
                    outcome: .superseded,
                    reason: .staleRefresh,
                    entitlementActive: hasActiveEntitlement
                )
                completion?(hasActiveEntitlement, nil)
                return
            }
            switch executionResult {
            case .authenticationUnavailable:
                let hasActiveEntitlement = hasActiveSubsription(for: jid)
                logSubscriptionDiagnostic(
                    event: .accountProductsRefreshCompleted,
                    attemptID: diagnosticAttemptID,
                    source: diagnosticSource,
                    productID: diagnosticProductID,
                    outcome: .error,
                    reason: .authenticationUnavailable,
                    entitlementActive: hasActiveEntitlement
                )
                completion?(hasActiveEntitlement, nil)

            case .response(let response):
                guard (200..<300).contains(response.statusCode ?? 500) else {
                    let hasActiveEntitlement = hasActiveSubsription(for: jid)
                    logSubscriptionDiagnostic(
                        event: .accountProductsRefreshCompleted,
                        attemptID: diagnosticAttemptID,
                        source: diagnosticSource,
                        productID: diagnosticProductID,
                        outcome: .error,
                        reason: .httpFailure,
                        entitlementActive: hasActiveEntitlement,
                        httpStatus: response.statusCode
                    )
                    completion?(hasActiveEntitlement, nil)
                    return
                }
                switch response.result {
                case .success(let value):
                    guard let isActive = reconcileAccountProductsRefresh(value, for: jid) else {
                        let hasActiveEntitlement = hasActiveSubsription(for: jid)
                        logSubscriptionDiagnostic(
                            event: .accountProductsRefreshCompleted,
                            attemptID: diagnosticAttemptID,
                            source: diagnosticSource,
                            productID: diagnosticProductID,
                            outcome: .error,
                            reason: .malformedResponse,
                            entitlementActive: hasActiveEntitlement,
                            httpStatus: response.statusCode
                        )
                        completion?(hasActiveEntitlement, nil)
                        return
                    }
                    logSubscriptionDiagnostic(
                        event: .accountProductsRefreshCompleted,
                        attemptID: diagnosticAttemptID,
                        source: diagnosticSource,
                        productID: diagnosticProductID,
                        outcome: .completed,
                        reason: .reconciled,
                        entitlementActive: isActive,
                        httpStatus: response.statusCode
                    )
                    completion?(isActive, value as? [[String: Any]])

                case .failure(let error):
                    DDLogDebug(error.localizedDescription)
                    let hasActiveEntitlement = hasActiveSubsription(for: jid)
                    logSubscriptionDiagnostic(
                        event: .accountProductsRefreshCompleted,
                        attemptID: diagnosticAttemptID,
                        source: diagnosticSource,
                        productID: diagnosticProductID,
                        outcome: .error,
                        reason: .networkFailure,
                        entitlementActive: hasActiveEntitlement,
                        httpStatus: response.statusCode,
                        error: error
                    )
                    completion?(hasActiveEntitlement, nil)
                }
            }
        }
    }

    private func beginAccountProductsRefresh(for jid: String) -> Int {
        accountProductsRefreshGenerationTracker.begin(for: jid)
    }

    private func isCurrentAccountProductsRefresh(for jid: String, generation: Int) -> Bool {
        accountProductsRefreshGenerationTracker.isCurrent(for: jid, generation: generation)
    }

    // MARK: - Purchase

    public final func purchase(
        subscribtion id: String,
        accountUUID: String? = nil,
        jid: String? = nil,
        callback: ((Bool, Transaction?) -> Void)?
    ) {
        purchase(id: id, storeProduct: products.first { $0.id == id }, accountUUID: accountUUID, jid: jid) { outcome in
            switch outcome {
            case .submitted(let transaction):
                callback?(true, transaction)
            case .failed(let transaction):
                callback?(false, transaction)
            case .pending, .cancelled, .alreadyActive, .accountUnavailable:
                callback?(false, nil)
            }
        }
    }

    final func purchase(product: Product, jid: String, completion: @escaping (SubscriptionPurchaseOutcome) -> Void) {
        purchase(id: product.id, storeProduct: product, accountUUID: nil, jid: jid, completion: completion)
    }

    private func purchase(
        id: String,
        storeProduct: Product?,
        accountUUID: String?,
        jid: String?,
        authorize: (@MainActor ([[String: Any]]) -> Bool)? = nil,
        completion: @escaping (SubscriptionPurchaseOutcome) -> Void
    ) {
        let attemptID = UUID()
        let accountBinding: SubscriptionDiagnosticEvent.AccountBinding
        if let accountUUID {
            accountBinding = UUID(uuidString: accountUUID) == nil ? .invalid : .attached
        } else {
            accountBinding = .missing
        }
        logSubscriptionDiagnostic(
            event: .purchaseRequested,
            attemptID: attemptID,
            source: .purchase,
            productID: id,
            outcome: .requested,
            accountBinding: accountBinding
        )

        if isDuplicateActiveSubscriptionPurchase(productId: id, jid: jid) {
            logSubscriptionDiagnostic(
                event: .purchasePreflightCompleted,
                attemptID: attemptID,
                source: .purchase,
                productID: id,
                outcome: .blocked,
                reason: .localDuplicateActivePlan,
                accountBinding: accountBinding,
                entitlementActive: true
            )
            completion(.alreadyActive)
            return
        }

        guard let product = storeProduct else {
            logSubscriptionDiagnostic(
                event: .productLookupCompleted,
                attemptID: attemptID,
                source: .purchase,
                productID: id,
                outcome: .unavailable,
                reason: .productNotLoaded,
                accountBinding: accountBinding
            )
            completion(.failed(nil))
            return
        }
        logSubscriptionDiagnostic(
            event: .productLookupCompleted,
            attemptID: attemptID,
            source: .purchase,
            productID: id,
            outcome: .available,
            accountBinding: accountBinding
        )

        guard let purchaseJid = jid, purchaseJid.isNotEmpty else {
            completion(.failed(nil))
            return
        }
        let ownerAccountUUID = Self.appAccountToken(for: purchaseJid).uuidString
        guard accountUUID == nil || accountUUID?.lowercased() == ownerAccountUUID.lowercased() else {
            completion(.failed(nil))
            return
        }
        XabberAccountManager.shared.prepareAccount(for: purchaseJid) { [weak self] token in
            guard let self = self, token != nil else {
                logSubscriptionDiagnostic(
                    event: .purchasePreflightCompleted,
                    attemptID: attemptID,
                    source: .purchase,
                    productID: id,
                    outcome: .blocked,
                    reason: .authenticationUnavailable,
                    accountBinding: accountBinding
                )
                completion(.accountUnavailable)
                return
            }
            self.checkXMPPAccountState(
                jid: purchaseJid,
                diagnosticAttemptID: attemptID,
                diagnosticSource: .purchase,
                diagnosticProductID: id
            ) { [weak self] hasActiveEntitlement, rows in
                guard let self = self else {
                    logSubscriptionDiagnostic(
                        event: .purchasePreflightCompleted,
                        attemptID: attemptID,
                        source: .purchase,
                        productID: id,
                        outcome: .error,
                        reason: .managerDeallocated,
                        accountBinding: accountBinding,
                        entitlementActive: hasActiveEntitlement
                    )
                    completion(.failed(nil))
                    return
                }
                if self.isDuplicateActiveSubscriptionPurchase(productId: id, jid: purchaseJid) {
                    logSubscriptionDiagnostic(
                        event: .purchasePreflightCompleted,
                        attemptID: attemptID,
                        source: .purchase,
                        productID: id,
                        outcome: .blocked,
                        reason: .backendDuplicateActivePlan,
                        accountBinding: accountBinding,
                        entitlementActive: true
                    )
                    completion(.alreadyActive)
                    return
                }
                logSubscriptionDiagnostic(
                    event: .purchasePreflightCompleted,
                    attemptID: attemptID,
                    source: .purchase,
                    productID: id,
                    outcome: .proceed,
                    accountBinding: accountBinding,
                    entitlementActive: hasActiveEntitlement
                )
                let canStart: (@MainActor () -> Bool)?
                if let authorize {
                    canStart = {
                        guard let rows else { return false }
                        return authorize(rows)
                    }
                } else {
                    canStart = nil
                }
                self.performStoreKitPurchase(
                    product: product,
                    accountUUID: ownerAccountUUID,
                    jid: purchaseJid,
                    diagnosticAttemptID: attemptID,
                    canStart: canStart,
                    completion: completion
                )
            }
        }
    }

    private func performStoreKitPurchase(
        product: Product,
        accountUUID: String?,
        jid: String?,
        diagnosticAttemptID: UUID,
        canStart: (@MainActor () -> Bool)?,
        completion: @escaping (SubscriptionPurchaseOutcome) -> Void
    ) {
        var options: Set<Product.PurchaseOption> = []
        let accountBinding: SubscriptionDiagnosticEvent.AccountBinding
        if let accountUUID = accountUUID, let uuid = UUID(uuidString: accountUUID) {
            options.insert(.appAccountToken(uuid))
            accountBinding = .attached
        } else if accountUUID == nil {
            accountBinding = .missing
        } else {
            accountBinding = .invalid
        }
        Task {
            guard await canStart?() != false else {
                completion(.accountUnavailable)
                return
            }
            let storeKitStartedAt = ProcessInfo.processInfo.systemUptime
            let flowDiagnostics = await MainActor.run {
                StoreKitPurchaseFlowDiagnostics(
                    attemptID: diagnosticAttemptID,
                    productID: product.id,
                    accountBinding: accountBinding,
                    startedAt: storeKitStartedAt
                )
            }
            do {
                let result = try await product.purchase(options: options)
                let elapsedMilliseconds = StoreKitPurchaseFlowDiagnostics.elapsedMilliseconds(
                    since: storeKitStartedAt
                )
                let completionSnapshot = await flowDiagnostics.finishAndSnapshot()
                switch result {
                case .success(let verification):
                    switch verification {
                    case .verified(let transaction):
                        logSubscriptionDiagnostic(
                            event: .storeKitResult,
                            attemptID: diagnosticAttemptID,
                            source: .purchase,
                            productID: transaction.productID,
                            outcome: .verified,
                            accountBinding: accountBinding,
                            applicationState: completionSnapshot.applicationState,
                            sceneState: completionSnapshot.sceneState,
                            storeEnvironment: completionSnapshot.storeEnvironment,
                            elapsedMilliseconds: elapsedMilliseconds
                        )
                        let persisted = await self.handleVerifiedTransaction(
                            transaction,
                            fallbackJid: jid,
                            diagnosticAttemptID: diagnosticAttemptID,
                            diagnosticSource: .purchase
                        )
                        if persisted {
                            await transaction.finish()
                            logSubscriptionDiagnostic(
                                event: .transactionFinishCompleted,
                                attemptID: diagnosticAttemptID,
                                source: .purchase,
                                productID: transaction.productID,
                                outcome: .finished,
                                persisted: true
                            )
                        }
                        let storageOwnershipMatches = !CloudStorageSubscriptionPlan.isStorageProduct(product.id)
                            || transaction.appAccountToken?.uuidString == accountUUID
                        let entitlementActive = persisted && storageOwnershipMatches
                            && (transaction.expirationDate?.timeIntervalSince1970 ?? 0) > Date().timeIntervalSince1970
                        logSubscriptionDiagnostic(
                            event: .purchaseCompleted,
                            attemptID: diagnosticAttemptID,
                            source: .purchase,
                            productID: transaction.productID,
                            outcome: entitlementActive ? .active : .rejected,
                            reason: entitlementActive ? .activeEntitlement : .invalidEntitlement,
                            entitlementActive: entitlementActive,
                            persisted: persisted
                        )
                        if entitlementActive {
                            completion(.submitted(transaction))
                        } else {
                            completion(.failed(transaction))
                        }
                    case .unverified(let transaction, let verificationError):
                        logSubscriptionDiagnostic(
                            event: .storeKitResult,
                            attemptID: diagnosticAttemptID,
                            source: .purchase,
                            productID: transaction.productID,
                            outcome: .unverified,
                            reason: .verificationFailed,
                            accountBinding: accountBinding,
                            entitlementActive: false,
                            persisted: false,
                            applicationState: completionSnapshot.applicationState,
                            sceneState: completionSnapshot.sceneState,
                            storeEnvironment: completionSnapshot.storeEnvironment,
                            elapsedMilliseconds: elapsedMilliseconds,
                            error: verificationError
                        )
                        completion(.failed(nil))
                    }
                case .userCancelled:
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: diagnosticAttemptID,
                        source: .purchase,
                        productID: product.id,
                        outcome: .userCancelled,
                        entitlementActive: false,
                        persisted: false,
                        applicationState: completionSnapshot.applicationState,
                        sceneState: completionSnapshot.sceneState,
                        storeEnvironment: completionSnapshot.storeEnvironment,
                        elapsedMilliseconds: elapsedMilliseconds
                    )
                    completion(.cancelled)
                case .pending:
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: diagnosticAttemptID,
                        source: .purchase,
                        productID: product.id,
                        outcome: .pending,
                        reason: .awaitingApproval,
                        entitlementActive: false,
                        persisted: false,
                        applicationState: completionSnapshot.applicationState,
                        sceneState: completionSnapshot.sceneState,
                        storeEnvironment: completionSnapshot.storeEnvironment,
                        elapsedMilliseconds: elapsedMilliseconds
                    )
                    completion(.pending)
                @unknown default:
                    logSubscriptionDiagnostic(
                        event: .storeKitResult,
                        attemptID: diagnosticAttemptID,
                        source: .purchase,
                        productID: product.id,
                        outcome: .unknown,
                        reason: .unsupportedResult,
                        entitlementActive: false,
                        persisted: false,
                        applicationState: completionSnapshot.applicationState,
                        sceneState: completionSnapshot.sceneState,
                        storeEnvironment: completionSnapshot.storeEnvironment,
                        elapsedMilliseconds: elapsedMilliseconds
                    )
                    completion(.failed(nil))
                }
            } catch {
                let elapsedMilliseconds = StoreKitPurchaseFlowDiagnostics.elapsedMilliseconds(
                    since: storeKitStartedAt
                )
                let completionSnapshot = await flowDiagnostics.finishAndSnapshot()
                logSubscriptionDiagnostic(
                    event: .storeKitError,
                    attemptID: diagnosticAttemptID,
                    source: .purchase,
                    productID: product.id,
                    outcome: .error,
                    entitlementActive: false,
                    persisted: false,
                    applicationState: completionSnapshot.applicationState,
                    sceneState: completionSnapshot.sceneState,
                    storeEnvironment: completionSnapshot.storeEnvironment,
                    elapsedMilliseconds: elapsedMilliseconds,
                    error: error
                )
                completion(.failed(nil))
            }
        }
    }

    // MARK: - Realm Persistence

    @discardableResult
    func handleVerifiedTransaction(
        _ transaction: Transaction,
        fallbackJid: String?,
        diagnosticAttemptID: UUID = UUID(),
        diagnosticSource: SubscriptionDiagnosticEvent.Source = .transactionUpdates
    ) async -> Bool {
        let transactionId = "\(transaction.id)"
        let terminalAccountUUID = transaction.appAccountToken?.uuidString
            ?? Self.storedUnboundSubscriptionOwner(originalID: "\(transaction.originalID)")
                .map { Self.appAccountToken(for: $0).uuidString }
        let expirationState: SubscriptionDiagnosticEvent.ExpirationState
        if let expiration = transaction.expirationDate {
            expirationState = expiration > Date() ? .active : .expired
        } else {
            expirationState = .missing
        }

        if transaction.revocationDate != nil {
            logSubscriptionDiagnostic(
                event: .transactionEvaluated,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: .rejected,
                reason: .revoked,
                accountBinding: transaction.appAccountToken == nil ? .missing : .attached,
                expirationState: expirationState,
                entitlementActive: false
            )
            let removed = handleTerminalSubscriptionRemoval(
                transactionId: transactionId,
                productId: transaction.productID,
                accountUUID: terminalAccountUUID,
                fallbackJid: fallbackJid
            )
            logSubscriptionDiagnostic(
                event: .transactionPersistenceCompleted,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: removed ? .terminalRemoved : .persistenceFailed,
                reason: removed ? .revoked : .realmPersistenceFailed,
                expirationState: expirationState,
                entitlementActive: false,
                persisted: removed
            )
            return removed
        }

        guard let expiration = transaction.expirationDate else {
            logSubscriptionDiagnostic(
                event: .transactionEvaluated,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: .rejected,
                reason: .missingExpiration,
                accountBinding: transaction.appAccountToken == nil ? .missing : .attached,
                expirationState: .missing,
                entitlementActive: false
            )
            let removed = handleTerminalSubscriptionRemoval(
                transactionId: transactionId,
                productId: transaction.productID,
                accountUUID: terminalAccountUUID,
                fallbackJid: fallbackJid
            )
            logSubscriptionDiagnostic(
                event: .transactionPersistenceCompleted,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: removed ? .terminalRemoved : .persistenceFailed,
                reason: removed ? .missingExpiration : .realmPersistenceFailed,
                expirationState: .missing,
                entitlementActive: false,
                persisted: removed
            )
            return removed
        }

        guard expiration.timeIntervalSince1970 > Date().timeIntervalSince1970 else {
            logSubscriptionDiagnostic(
                event: .transactionEvaluated,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: .rejected,
                reason: .expired,
                accountBinding: transaction.appAccountToken == nil ? .missing : .attached,
                expirationState: .expired,
                entitlementActive: false
            )
            let removed = handleTerminalSubscriptionRemoval(
                transactionId: transactionId,
                productId: transaction.productID,
                accountUUID: terminalAccountUUID,
                fallbackJid: fallbackJid
            )
            logSubscriptionDiagnostic(
                event: .transactionPersistenceCompleted,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: removed ? .terminalRemoved : .persistenceFailed,
                reason: removed ? .expired : .realmPersistenceFailed,
                expirationState: .expired,
                entitlementActive: false,
                persisted: removed
            )
            return removed
        }

        let resolvedJid: String?
        let transactionToken: String
        if let appleToken = transaction.appAccountToken?.uuidString {
            transactionToken = appleToken
            resolvedJid = self.resolvedJid(forAccountUUID: appleToken, fallbackJid: fallbackJid)
        } else if let localOwner = localOwnerForUnboundSubscription(originalID: "\(transaction.originalID)") {
            resolvedJid = localOwner
            transactionToken = Self.appAccountToken(for: localOwner).uuidString
            DDLogInfo("SUBSCRIPTION_DIAGNOSTICS event=unbound_subscription_local_owner outcome=assigned")
        } else {
            resolvedJid = nil
            transactionToken = ""
        }
        guard let resolvedJid = resolvedJid else {
            logSubscriptionDiagnostic(
                event: .transactionEvaluated,
                attemptID: diagnosticAttemptID,
                source: diagnosticSource,
                productID: transaction.productID,
                outcome: .rejected,
                reason: transaction.appAccountToken == nil ? .missingAccountBinding : .unknownAccountBinding,
                accountBinding: .unresolved,
                expirationState: .active,
                entitlementActive: false,
                persisted: false
            )
            return false
        }

        logSubscriptionDiagnostic(
            event: .transactionEvaluated,
            attemptID: diagnosticAttemptID,
            source: diagnosticSource,
            productID: transaction.productID,
            outcome: .active,
            reason: .activeEntitlement,
            accountBinding: .resolved,
            expirationState: .active,
            entitlementActive: true
        )

        let persisted = saveSubscriptionInfo(
            productId: transaction.productID,
            jid: resolvedJid,
            accountUUID: transactionToken,
            expires: expiration,
            purchaseDate: transaction.purchaseDate,
            transactionId: transactionId
        )
        logSubscriptionDiagnostic(
            event: .transactionPersistenceCompleted,
            attemptID: diagnosticAttemptID,
            source: diagnosticSource,
            productID: transaction.productID,
            outcome: persisted ? .persisted : .persistenceFailed,
            reason: persisted ? .activeEntitlement : .realmPersistenceFailed,
            accountBinding: .resolved,
            expirationState: .active,
            entitlementActive: persisted,
            persisted: persisted
        )
        if persisted {
            startAccountProductsRefreshAfterStoreKitChange(
                for: resolvedJid,
                diagnosticAttemptID: diagnosticAttemptID,
                diagnosticSource: diagnosticSource,
                productID: transaction.productID
            )
        }
        return persisted
    }

    private func startAccountProductsRefreshAfterStoreKitChange(
        for jid: String,
        diagnosticAttemptID: UUID,
        diagnosticSource: SubscriptionDiagnosticEvent.Source,
        productID: String
    ) {
        let generation = postStoreKitRefreshGenerationTracker.begin(for: jid)
        logSubscriptionDiagnostic(
            event: .accountProductsReconciliationStarted,
            attemptID: diagnosticAttemptID,
            source: diagnosticSource,
            productID: productID,
            outcome: .started,
            entitlementActive: true,
            persisted: true
        )
        XabberAccountManager.shared.prepareAccount(for: jid) { [weak self] token in
            guard let self = self, token != nil else { return }
            Self.startBoundedAccountProductsRefresh(
            jid: jid,
            refresh: { [weak self] jid in
                guard let self,
                      self.postStoreKitRefreshGenerationTracker.isCurrent(
                        for: jid,
                        generation: generation
                      ) else {
                    return
                }
                self.checkXMPPAccountState(
                    jid: jid,
                    diagnosticAttemptID: diagnosticAttemptID,
                    diagnosticSource: diagnosticSource,
                    diagnosticProductID: productID
                )
            },
            schedule: { delay, work in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
            )
        }
    }

    func hasActiveSubsription(for jid: String? = nil) -> Bool {
        do {
            let realm = try WRealm.safe()
            realm.refresh()
            return !activePremiumSubscriptionRows(in: realm, for: jid).isEmpty
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
        }
        return false
    }

    func getExpiresDate(for jid: String? = nil) -> Date? {
        do {
            let realm = try WRealm.safe()
            realm.refresh()
            let instances = activePremiumSubscriptionRows(in: realm, for: jid)
                .sorted(byKeyPath: "expires", ascending: false)
            return instances.first?.expires
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
        }
        return nil
    }

    func getPurchasedProductIds(for jid: String? = nil) -> Set<String> {
        do {
            let realm = try WRealm.safe()
            realm.refresh()
            let instances = activeSubscriptionRows(in: realm, for: jid)
                .filter("NOT (productId BEGINSWITH %@)", Self.webPremiumPrefix)
            return Set(instances.map { $0.productId })
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
        }
        return Set()
    }

    func subscriptionPresentationState(
        for jid: String? = nil,
        scheduledProductId: String? = nil,
        scheduledEffectiveDate: Date? = nil
    ) -> SubscriptionPresentationState {
        do {
            let realm = try WRealm.safe()
            realm.refresh()
            let activeRow = preferredActiveSubscriptionRow(in: realm, for: jid)
            let normalizedScheduledProductId: String?
            if let scheduledProductId,
               scheduledProductId.isNotEmpty,
               activeRow?.productId.hasPrefix(Self.webPremiumPrefix) != true,
               !Self.isSamePremiumSubscriptionPlan(scheduledProductId, activeRow?.productId) {
                normalizedScheduledProductId = scheduledProductId
            } else {
                normalizedScheduledProductId = nil
            }
            return SubscriptionPresentationState(
                activeProductId: activeRow?.productId,
                activeExpires: activeRow?.expires,
                scheduledProductId: normalizedScheduledProductId,
                scheduledEffectiveDate: normalizedScheduledProductId == nil ? nil : scheduledEffectiveDate,
                hasActiveEntitlement: activeRow != nil
            )
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
        }
        return SubscriptionPresentationState(
            activeProductId: nil,
            activeExpires: nil,
            scheduledProductId: nil,
            scheduledEffectiveDate: nil,
            hasActiveEntitlement: false
        )
    }

    private func activeSubscriptionRows(in realm: Realm, for jid: String?) -> Results<SubsriptionInfoRealmStorage> {
        let rows = realm.objects(SubsriptionInfoRealmStorage.self)
            .filter("expires > %@", Date())
        if let jid = jid, jid.isNotEmpty {
            let accountUUID = Self.appAccountToken(for: jid).uuidString
            return rows.filter("jid == %@ OR accountUUID == %@", jid, accountUUID)
        }

        let accountJids = locallyKnownAccountJids(in: realm)
        let accountUUIDs = accountJids.map { Self.appAccountToken(for: $0).uuidString }
        guard accountJids.isNotEmpty || accountUUIDs.isNotEmpty else {
            return rows.filter("jid == %@", "__no_local_account__")
        }
        return rows.filter("jid IN %@ OR accountUUID IN %@", accountJids, accountUUIDs)
    }

    private func activePremiumSubscriptionRows(in realm: Realm, for jid: String?) -> Results<SubsriptionInfoRealmStorage> {
        activeSubscriptionRows(in: realm, for: jid)
            .filter("NOT (productId BEGINSWITH[c] %@)", CloudStorageSubscriptionPlan.productIDPrefix)
    }

    private func preferredActiveSubscriptionRow(in realm: Realm, for jid: String?) -> SubsriptionInfoRealmStorage? {
        Array(activePremiumSubscriptionRows(in: realm, for: jid))
            .sorted { lhs, rhs in
                let lhsWeb = lhs.productId.hasPrefix(Self.webPremiumPrefix)
                let rhsWeb = rhs.productId.hasPrefix(Self.webPremiumPrefix)
                if lhsWeb != rhsWeb {
                    return lhsWeb
                }
                let lhsRank = Self.premiumPlanRank(for: lhs.productId)
                let rhsRank = Self.premiumPlanRank(for: rhs.productId)
                if lhsRank != rhsRank {
                    return lhsRank > rhsRank
                }
                if lhs.purchaseDate != rhs.purchaseDate {
                    return lhs.purchaseDate > rhs.purchaseDate
                }
                if lhs.expires != rhs.expires {
                    return lhs.expires > rhs.expires
                }
                return lhs.transactionId > rhs.transactionId
            }
            .first
    }

    private func locallyKnownAccountJids(in realm: Realm) -> [String] {
        var jids = Set(AccountManager.shared.users.map { $0.jid })
        realm.objects(AccountStorageItem.self).forEach { item in
            if item.jid.isNotEmpty {
                jids.insert(item.jid)
            }
        }
        return Array(jids)
    }

    private func resolvedJid(forAccountUUID accountUUID: String, fallbackJid: String?) -> String? {
        let normalized = accountUUID.lowercased()
        if let fallbackJid = fallbackJid,
           Self.appAccountToken(for: fallbackJid).uuidString.lowercased() == normalized {
            return fallbackJid
        }

        if let user = AccountManager.shared.users.first(where: { Self.appAccountToken(for: $0.jid).uuidString.lowercased() == normalized }) {
            return user.jid
        }

        do {
            let realm = try WRealm.safe()
            return realm.objects(AccountStorageItem.self).first(where: { item in
                Self.appAccountToken(for: item.jid).uuidString.lowercased() == normalized
            })?.jid
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
        }
        return nil
    }

    @discardableResult
    func handleTerminalSubscriptionRemoval(
        transactionId: String,
        productId: String,
        accountUUID: String?,
        fallbackJid: String?
    ) -> Bool {
        do {
            let realm = try WRealm.safe()
            let storedItem = realm.object(
                ofType: SubsriptionInfoRealmStorage.self,
                forPrimaryKey: transactionId
            )
            let storedJid = storedItem?.jid
            let storedAccountUUID = storedItem?.accountUUID
            let removedProductId = storedItem.flatMap { item in
                item.productId.isNotEmpty ? item.productId : nil
            } ?? productId
            let resolvedJid: String?
            if let storedJid, storedJid.isNotEmpty {
                resolvedJid = storedJid
            } else if let storedAccountUUID, storedAccountUUID.isNotEmpty {
                resolvedJid = self.resolvedJid(
                    forAccountUUID: storedAccountUUID,
                    fallbackJid: fallbackJid
                )
            } else if let accountUUID, accountUUID.isNotEmpty {
                resolvedJid = self.resolvedJid(
                    forAccountUUID: accountUUID,
                    fallbackJid: fallbackJid
                )
            } else {
                resolvedJid = nil
            }

            var rowsToDelete: [SubsriptionInfoRealmStorage] = []
            if let storedItem {
                rowsToDelete.append(storedItem)
            }
            if Self.isPremiumEntitlementProductId(removedProductId),
               let resolvedJid,
               resolvedJid.isNotEmpty {
                let resolvedAccountUUID = Self.appAccountToken(for: resolvedJid).uuidString
                let accountRows = realm.objects(SubsriptionInfoRealmStorage.self)
                    .filter(
                        "jid == %@ OR accountUUID == %@",
                        resolvedJid,
                        resolvedAccountUUID
                    )
                let backendMirrors = Array(accountRows).filter { item in
                    item.transactionId.hasPrefix("backend-account-product-")
                        && Self.isSameCanonicalPremiumProductPlan(
                            item.productId,
                            removedProductId
                        )
                }
                rowsToDelete.append(contentsOf: backendMirrors)
            }

            if rowsToDelete.isNotEmpty {
                var seenTransactionIds = Set<String>()
                let uniqueRows = rowsToDelete.filter {
                    seenTransactionIds.insert($0.transactionId).inserted
                }
                try realm.write {
                    realm.delete(uniqueRows)
                }
            }

            guard Self.isPremiumEntitlementProductId(removedProductId),
                  let resolvedJid,
                  resolvedJid.isNotEmpty else {
                return true
            }
            let hasAnotherActivePremiumEntitlement = activeSubscriptionRows(
                in: realm,
                for: resolvedJid
            ).contains { row in
                Self.isPremiumEntitlementProductId(row.productId) || row.productId.hasPrefix(Self.webPremiumPrefix)
            }
            guard !hasAnotherActivePremiumEntitlement else {
                return true
            }

            accounts = accounts.filter { $0.jid != resolvedJid }
            subscribtionsList = subscribtionsList.filter {
                $0.uuid != Self.appAccountToken(for: resolvedJid)
            }
            AccountGalleryConfiguration(owner: resolvedJid)
                .reconcilePremiumGalleryAvailability(
                    isAvailable: false,
                    storageURL: nil
                )
            postPremiumEntitlementDidChange(for: resolvedJid)
            return true
        } catch {
            DDLogDebug("SubscribtionsManager: \(#function). \(error.localizedDescription)")
            return false
        }
    }

    private static func isPremiumEntitlementProductId(_ productId: String) -> Bool {
        let normalized = productId
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized == premiumProductId
            || normalized.hasPrefix("\(premiumProductId).")
    }

    private static func isSameCanonicalPremiumProductPlan(
        _ lhs: String,
        _ rhs: String
    ) -> Bool {
        return isPremiumEntitlementProductId(lhs)
            && isPremiumEntitlementProductId(rhs)
            && isSamePremiumSubscriptionPlan(lhs, rhs)
    }

    @discardableResult
    func reconcileAccountProductsRefresh(_ value: Any, for jid: String) -> Bool? {
        let now = Date()
        guard let rows = value as? [[String: Any]],
              rows.allSatisfy({ item in
                  guard let product = Self.dictionary(from: item["product_data"]) else { return false }
                  return Self.nonEmptyString(from: product["product_id"]) != nil
                      && Self.nonEmptyString(from: product["group"]) != nil
                      && Self.nonEmptyString(from: item["status"]) != nil
              }),
              let applePremiumProducts = Self.activePremiumAccountProducts(from: rows, now: now),
              let storageProducts = Self.activeAccountProducts(
                from: rows,
                group: CloudStorageSubscriptionPlan.catalogGroup,
                now: now
              ),
              let galleryAvailability = Self.activePremiumGalleryAvailability(from: rows, now: now) else {
            return nil
        }

        let premiumReconciled = reconcilePremiumProducts(
            apple: applePremiumProducts.isEmpty ? nil : applePremiumProducts,
            web: Self.activeWebPremiumProducts(from: rows, now: now),
            galleryAvailability: galleryAvailability,
            for: jid
        )
        reconcileCloudStorageAccountProducts(storageProducts, for: jid)
        // The XMPP subscription gate depends on Premium. Gallery reads its quota separately.
        return premiumReconciled ? hasActiveSubsription(for: jid) : nil
    }

    private func reconcileCloudStorageAccountProducts(_ products: [AccountProductEntitlement], for jid: String) {
        do {
            let realm = try WRealm.safe()
            let accountUUID = Self.appAccountToken(for: jid).uuidString
            let serverRows = realm.objects(SubsriptionInfoRealmStorage.self)
                .filter("jid == %@ OR accountUUID == %@", jid, accountUUID)
                .filter("productId BEGINSWITH[c] %@", CloudStorageSubscriptionPlan.productIDPrefix)
                .filter("transactionId BEGINSWITH %@", "backend-account-product-")
            guard !serverRows.isEmpty || !products.isEmpty else { return }

            try realm.write {
                realm.delete(serverRows)
                for product in products {
                    realm.add(
                        Self.accountProductRow(
                            accountProductId: product.accountProductId,
                            productId: product.storeKitProductId,
                            expires: product.expires,
                            jid: jid,
                            accountUUID: accountUUID
                        ),
                        update: .modified
                    )
                }
            }
            CloudStorageQuotaRefreshCoordinator.shared.refresh(
                owner: jid,
                reason: .storageSubscriptionChanged,
                force: true
            )
        } catch {
            DDLogError("SubscribtionsManager: Failed to reconcile Cloud Storage subscriptions")
        }
    }

    private static func accountProductRow(
        accountProductId: Int,
        productId: String,
        expires: Date,
        jid: String,
        accountUUID: String
    ) -> SubsriptionInfoRealmStorage {
        let row = SubsriptionInfoRealmStorage()
        row.transactionId = "backend-account-product-\(accountProductId)-\(productId)"
        row.productId = productId
        row.jid = jid
        row.accountUUID = accountUUID
        row.expires = expires
        row.purchaseDate = Date()
        return row
    }

    @discardableResult
    func reconcileAccountProducts(_ activeProducts: [AccountProductEntitlement], for jid: String) -> Bool {
        reconcilePremiumProducts(apple: activeProducts, web: nil, galleryAvailability: nil, for: jid)
    }

    private func reconcilePremiumProducts(
        apple: [AccountProductEntitlement]?,
        web: [ActiveAccountProduct]?,
        galleryAvailability: PremiumGalleryAvailability?,
        for jid: String
    ) -> Bool {
        do {
            let realm = try WRealm.safe()
            let accountUUID = Self.appAccountToken(for: jid)
            let premiumRows = realm.objects(SubsriptionInfoRealmStorage.self)
                .filter("jid == %@ OR accountUUID == %@", jid, accountUUID.uuidString)
                .filter("NOT (productId BEGINSWITH[c] %@)", CloudStorageSubscriptionPlan.productIDPrefix)
            let webRows = premiumRows.filter("productId BEGINSWITH %@", Self.webPremiumPrefix)
            let hadWebPremium = !webRows.isEmpty
            let updatesWeb = web != nil && (hadWebPremium || web?.isEmpty == false)
            guard apple != nil || updatesWeb else { return true }

            try realm.write {
                if let apple {
                    realm.delete(premiumRows.filter("NOT (productId BEGINSWITH %@)", Self.webPremiumPrefix))
                    for product in apple {
                        realm.add(
                            Self.accountProductRow(
                                accountProductId: product.accountProductId,
                                productId: product.storeKitProductId,
                                expires: product.expires,
                                jid: jid,
                                accountUUID: accountUUID.uuidString
                            ),
                            update: .modified
                        )
                    }
                }
                if let web, updatesWeb {
                    realm.delete(webRows)
                    for product in web {
                        guard let productId = Self.nonEmptyString(from: product.productData["product_id"]) else { continue }
                        let row = Self.accountProductRow(
                            accountProductId: Self.int(from: product.item["id"]) ?? 0,
                            productId: Self.webPremiumPrefix + productId.lowercased(),
                            expires: product.expires,
                            jid: jid,
                            accountUUID: accountUUID.uuidString
                        )
                        // DXS can return the same shared grant for several account owners.
                        row.transactionId += "-\(accountUUID.uuidString)"
                        realm.add(row, update: .modified)
                    }
                }
            }

            let activeRows = activePremiumSubscriptionRows(in: realm, for: jid)
            accounts = accounts.filter { $0.jid != jid }
            subscribtionsList = subscribtionsList.filter { $0.uuid != accountUUID }
            if let expires = activeRows.map(\.expires).max() {
                accounts.insert(AccountSubscriptions(jid: jid, date: expires))
            }
            for row in activeRows {
                subscribtionsList.insert(AppSubscribtions(product_id: row.productId, expires: row.expires, uuid: accountUUID))
            }
            if let galleryAvailability {
                let configuration = AccountGalleryConfiguration(owner: jid)
                if apple?.isEmpty == false || web?.isEmpty == false {
                    configuration.reconcilePremiumGalleryAvailability(
                        isAvailable: galleryAvailability.isAvailable,
                        storageURL: galleryAvailability.storageURL,
                        metadata: galleryAvailability.metadata
                    )
                } else if activeRows.isEmpty || hadWebPremium {
                    configuration.reconcilePremiumGalleryAvailability(isAvailable: false, storageURL: nil)
                }
            }
            postPremiumEntitlementDidChange(for: jid)
            return true
        } catch {
            DDLogDebug("SubscribtionsManager: Failed to reconcile account products: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func saveSubscriptionInfo(
        productId: String,
        jid: String,
        accountUUID: String,
        expires: Date,
        purchaseDate: Date,
        transactionId: String
    ) -> Bool {
        do {
            let realm = try WRealm.safe()
            let item = SubsriptionInfoRealmStorage()
            item.transactionId = transactionId
            item.productId = productId
            item.jid = jid
            item.accountUUID = accountUUID
            item.expires = expires
            item.purchaseDate = purchaseDate
            let isStorageSubscription = CloudStorageSubscriptionPlan.isStorageProduct(productId)
            var storageEntitlementChanged = false
            try realm.write {
                if isStorageSubscription {
                    let previous = realm.object(ofType: SubsriptionInfoRealmStorage.self, forPrimaryKey: transactionId)
                    storageEntitlementChanged = previous?.jid != jid
                        || previous?.productId != productId
                        || previous?.expires != expires
                }
                realm.add(item, update: .modified)
            }
            if jid.isNotEmpty, expires > Date() {
                if storageEntitlementChanged {
                    CloudStorageQuotaRefreshCoordinator.shared.refresh(
                        owner: jid,
                        reason: .storageSubscriptionChanged,
                        force: true
                    )
                } else if !isStorageSubscription {
                    postPremiumEntitlementDidChange(for: jid)
                }
            }
            return true
        } catch {
            DDLogDebug("SubscribtionsManager: Failed to save subscription info: \(error.localizedDescription)")
            return false
        }
    }

    private func postPremiumEntitlementDidChange(for jid: String) {
        guard jid.isNotEmpty else { return }
        if CommonConfigManager.shared.config.privacyProxyPolicy == .payed {
            PrivacyProxyPushRouting.live.publishPremiumExpiration(getExpiresDate(for: jid), owner: jid)
        }
        NotificationCenter.default.post(
            name: .premiumEntitlementDidChange,
            object: self,
            userInfo: ["jid": jid]
        )
    }

}

// The cabinet uses the same account refresh and StoreKit purchase paths as the native app.
extension SubscribtionsManager {
    private enum CabinetCatalogError: Error {
        case configurationMissing
        case invalidResponse
    }

    private func fetchAccountProductCatalog(group: String) async throws -> Any {
        guard let apiURL = SubscribtionsSecretStore.bundle?.api_url else { throw CabinetCatalogError.configurationMissing }
        let data = try await AF.request(
            apiURL + "accounts/products/",
            parameters: ["group": group],
            headers: ["Cache-Control": "no-cache"]
        )
        .validate(statusCode: 200..<300)
        .serializingData().value
        return try JSONSerialization.jsonObject(with: data)
    }

    func cabinetStoreKitCatalog(group: String) async throws -> [(offer: XabberAccountStoreKitOffer, product: Product)] {
        let catalog = try await fetchAccountProductCatalog(group: group)
        guard let offers = Self.cabinetStoreKitOffers(from: catalog, group: group) else {
            throw CabinetCatalogError.invalidResponse
        }
        guard !offers.isEmpty else { return [] }
        let products = try await Product.products(for: Set(offers.map(\.storeProductID)))

        return offers.compactMap { offer in
            guard let product = products.first(where: { $0.id == offer.storeProductID }),
                  product.type == .autoRenewable,
                  let period = product.subscription?.subscriptionPeriod, period.value == 1,
                  (period.unit == .month && offer.period == "monthly")
                    || (period.unit == .year && offer.period == "yearly") else { return nil }
            return (offer, product)
        }
    }

    static func cabinetStoreKitOffers(from catalog: Any, group: String) -> [XabberAccountStoreKitOffer]? {
        guard let rows = dictionaries(from: dictionary(from: catalog)?["results"]) else { return nil }
        var seen = Set<String>()
        return rows.compactMap(apiProduct(fromDictionary:)).filter { !$0.isDefault && $0.group == group }
            .flatMap { product in
                product.prices.compactMap {
                    cabinetStoreKitOffer(group: group, productID: product.productId, priceID: $0.priceId, period: $0.period)
                }
            }
            .filter { seen.insert($0.storeProductID).inserted }
    }

    static func cabinetStoreKitGroup(for storeID: String) -> String? {
        if CloudStorageSubscriptionPlan.BillingPeriod.allCases.contains(where: {
            storeID == "\(premiumProductId).\($0.rawValue)"
        }) { return "ios" }
        return cabinetStoreKitStoragePlan(for: storeID) == nil ? nil : CloudStorageSubscriptionPlan.catalogGroup
    }

    static func cabinetStoreKitAccount(from rows: [[String: Any]], now: Date = Date()) -> XabberAccountStoreKitAccount {
        let plans = rows.compactMap { row -> XabberAccountStoreKitAccount.ActivePlan? in
            guard accountProductStatusIsActive(row["status"]),
                  let product = dictionary(from: row["product_data"]),
                  let group = nonEmptyString(from: product["group"]),
                  let productID = nonEmptyString(from: product["product_id"]),
                  !["free", "tp_free"].contains(productID), bool(from: product["default"]) != true,
                  (int(from: row["quantity"]) ?? 1) > 0 else { return nil }
            if let expires = nonEmptyString(from: row["expires"]).flatMap(Date.parseXMPPFormattedString(_:)),
               expires <= now { return nil }

            let price = dictionary(from: row["price_data"])
            let priceID = string(from: price?["price_id"]) ?? ""
            let premiumPlans = ["premium", "premium_multiple", "tp_premium", "tp_premium_multiple"]
            guard ["ios", "ios_storage", "storage", "android"].contains(group) || premiumPlans.contains(productID)
                    || (Decimal(string: priceText(from: price?["price"])) ?? 0) > 0 else { return nil }

            let billingProvider = string(from: row["billing_provider"]) ?? string(from: product["billing_provider"])
            let legacyAppleStorage = group == "storage" && cabinetStoreKitStoragePlan(for: priceID) != nil
            let isApple = billingProvider.map { $0 == "app_store" }
                ?? (group == "ios" || group == CloudStorageSubscriptionPlan.catalogGroup || legacyAppleStorage)
            let offer: XabberAccountStoreKitOffer?
            if isApple, (int(from: row["quantity"]) ?? 1) == 1, activeAccountProduct(from: row, now: now) != nil {
                offer = cabinetStoreKitOffer(group: group, productID: productID, priceID: priceID,
                                             period: string(from: price?["period"]) ?? "")
            } else {
                offer = nil
            }
            return .init(isApple: isApple, shared: bool(from: row["is_shared"]) == true, confirmedOffer: offer)
        }
        return XabberAccountStoreKitAccount(activePlans: plans)
    }

    private static func cabinetStoreKitOffer(
        group: String, productID: String, priceID: String, period: String
    ) -> XabberAccountStoreKitOffer? {
        guard let billingPeriod = CloudStorageSubscriptionPlan.BillingPeriod(rawValue: period) else { return nil }
        let storeID = storeKitProductIdentifier(productId: productID, priceId: priceID)
        if group == "ios", productID == premiumProductId, storeID == "\(premiumProductId).\(period)" {
            return .init(productID: productID, priceID: priceID, storeProductID: storeID, period: period, storageGB: nil)
        }
        guard let plan = cabinetStoreKitStoragePlan(for: storeID), plan.billingPeriod == billingPeriod,
              priceID == storeID else { return nil }

        let storageGB = plan.tier.rawValue
        let isAppleStorage = group == CloudStorageSubscriptionPlan.catalogGroup && productID == "ios_add_quota_\(storageGB)"
        let isLegacyStorage = group == "storage" && productID == "add_quota_\(storageGB)"
        guard isAppleStorage || isLegacyStorage else { return nil }
        return .init(productID: productID, priceID: priceID, storeProductID: storeID, period: period, storageGB: storageGB)
    }

    private static func cabinetStoreKitStoragePlan(for storeID: String) -> CloudStorageSubscriptionPlan? {
        for tier in CloudStorageSubscriptionTier.allCases {
            for billingPeriod in CloudStorageSubscriptionPlan.BillingPeriod.allCases {
                let plan = CloudStorageSubscriptionPlan(tier: tier, billingPeriod: billingPeriod)
                if plan.productID == storeID { return plan }
            }
        }
        return nil
    }

    func cabinetStoreKitAccount(for owner: String) async -> XabberAccountStoreKitAccount? {
        await withCheckedContinuation { continuation in
            checkXMPPAccountState(jid: owner, diagnosticSource: .accountProductsRefresh) { _, rows in
                continuation.resume(returning: rows.map { Self.cabinetStoreKitAccount(from: $0) })
            }
        }
    }

    func purchaseFromCabinet(
        _ product: Product, owner: String, authorize: @escaping @MainActor ([[String: Any]]) -> Bool
    ) async -> SubscriptionPurchaseOutcome {
        await withCheckedContinuation { continuation in
            purchase(id: product.id, storeProduct: product, accountUUID: nil, jid: owner, authorize: authorize) {
                continuation.resume(returning: $0)
            }
        }
    }

    func ownsCabinetStoreKitTransaction(_ transaction: Transaction, owner: String) -> Bool {
        if let token = transaction.appAccountToken {
            return token == Self.appAccountToken(for: owner)
        }
        return localOwnerForUnboundSubscription(originalID: String(transaction.originalID)) == owner
    }
}
