//
//  XabberAccountManager.swift
//  xabber
//
//  Created by Игорь Болдин on 05.03.2026.
//  Copyright © 2026 Igor Boldin. All rights reserved.
//
import Foundation
import UIKit
import Alamofire
import XMPPFramework
import CocoaLumberjack

/// Ensures a Services account exists without treating unrelated 404s as consent to create.
final class XabberAccountProvisioner {
    typealias Request = (String, @escaping (Int?, String?) -> Void) -> Void
    private let request: Request

    init(request: @escaping Request) { self.request = request }

    func prepare(completion: @escaping (Bool) -> Void) {
        request("GET") { [request] status, detail in
            if let status = status, (200..<300).contains(status) {
                completion(true)
            } else if status == 404 && detail == "Account does not exist" {
                request("POST") { status, _ in
                    if let status = status, (200..<300).contains(status) || status == 400 {
                        // Verify creation, including a concurrent create by another client.
                        request("GET") { status, _ in
                            completion(status.map { (200..<300).contains($0) } ?? false)
                        }
                    } else {
                        completion(false)
                    }
                }
            } else {
                completion(false)
            }
        }
    }
}

class XabberAccountManager: NSObject {
    static let authorizationDidChange = Notification.Name("xabberAccountAuthorizationDidChange")
    open class var shared: XabberAccountManager {
        struct XabberAccountManagerSingleton {
            static let instance: XabberAccountManager = {
                let manager = XabberAccountManager()
                manager.startAutomaticRecovery()
                return manager
            }()
        }
        return XabberAccountManagerSingleton.instance
    }
    
    override init() {
        super.init()
        _ = authorizationRecovery
    }

    class AuthTaskItem: NSObject {
        var requestId: String
        let account: String
        var callback: ((String?) -> Void)?
        var requestDate: Date = Date()
        var timeoutWorkItem: DispatchWorkItem?
        var credentialCallback: ((AccountAuthorizationRecovery.Credential) -> Void)?
        
        init(
            requestId: String,
            account: String = "",
            callback: ((String?) -> Void)? = nil
        ) {
            self.requestId = requestId
            self.account = account
            self.callback = callback
        }
    }

    struct TokenConfirmation: Equatable {
        let requestId: String
        let code: String
        let account: String
    }

    final class TokenCorrelationStore {
        enum RegistrationResult {
            case waiting
            case matched(TokenConfirmation)
            case accountMismatch
            case duplicate
        }

        enum ConfirmationResult {
            case buffered
            case matched(AuthTaskItem)
            case accountMismatch(AuthTaskItem)
            case duplicate
        }

        private enum State {
            case task(AuthTaskItem)
            case confirmation(TokenConfirmation)
        }

        private let lock = NSLock()
        private var states: [String: State] = [:]
        private var terminalRequestIds: [String] = []
        private var terminalRequestIdSet = Set<String>()
        private let terminalCapacity = 256

        func register(_ task: AuthTaskItem) -> RegistrationResult {
            lock.lock()
            defer { lock.unlock() }

            guard !terminalRequestIdSet.contains(task.requestId) else {
                return .duplicate
            }
            switch states[task.requestId] {
            case nil:
                states[task.requestId] = .task(task)
                return .waiting
            case .confirmation(let confirmation):
                markTerminalLocked(task.requestId)
                guard accountsMatch(task.account, confirmation.account) else {
                    return .accountMismatch
                }
                return .matched(confirmation)
            case .task:
                return .duplicate
            }
        }

        func receive(_ confirmation: TokenConfirmation) -> ConfirmationResult {
            var taskToCancel: AuthTaskItem?
            let result: ConfirmationResult

            lock.lock()
            if terminalRequestIdSet.contains(confirmation.requestId) {
                result = .duplicate
            } else {
                switch states[confirmation.requestId] {
                case nil:
                    states[confirmation.requestId] = .confirmation(confirmation)
                    result = .buffered
                case .confirmation:
                    result = .duplicate
                case .task(let task):
                    markTerminalLocked(confirmation.requestId)
                    taskToCancel = task
                    if !accountsMatch(task.account, confirmation.account) {
                        result = .accountMismatch(task)
                    } else {
                        result = .matched(task)
                    }
                }
            }
            lock.unlock()

            taskToCancel?.timeoutWorkItem?.cancel()
            return result
        }

        func timeoutTask(requestId: String) -> AuthTaskItem? {
            lock.lock()
            guard case .task(let task) = states[requestId] else {
                lock.unlock()
                return nil
            }
            markTerminalLocked(requestId)
            lock.unlock()
            task.timeoutWorkItem?.cancel()
            return task
        }

        func discardPendingConfirmation(requestId: String) {
            lock.lock()
            if case .confirmation = states[requestId] {
                markTerminalLocked(requestId)
            }
            lock.unlock()
        }

        private func accountsMatch(_ lhs: String, _ rhs: String) -> Bool {
            lhs.caseInsensitiveCompare(rhs) == .orderedSame
        }

        private func markTerminalLocked(_ requestId: String) {
            states.removeValue(forKey: requestId)
            guard terminalRequestIdSet.insert(requestId).inserted else {
                return
            }
            terminalRequestIds.append(requestId)
            if terminalRequestIds.count > terminalCapacity {
                let evicted = terminalRequestIds.removeFirst()
                terminalRequestIdSet.remove(evicted)
            }
        }
    }
    
    private let provisioningLock = NSLock()
    private var provisioningCallbacks: [String: [(String?) -> Void]] = [:]

    /// Coalesces concurrent account preparation for the same XMPP owner.
    func prepareAccount(for account: String, completion: @escaping (String?) -> Void) {
        guard let owner = XMPPJID(string: account)?.bare, !owner.isEmpty else {
            completion(nil)
            return
        }
        let key = owner.lowercased()
        provisioningLock.lock()
        if provisioningCallbacks[key] != nil {
            provisioningCallbacks[key]?.append(completion)
            provisioningLock.unlock()
            return
        }
        provisioningCallbacks[key] = [completion]
        provisioningLock.unlock()

        let finish: (String?) -> Void = { [weak self] token in
            guard let self = self else { return }
            self.provisioningLock.lock()
            let callbacks = self.provisioningCallbacks.removeValue(forKey: key) ?? []
            self.provisioningLock.unlock()
            callbacks.forEach { $0(token) }
        }
        let start: (String) -> Void = { [weak self] token in
            self?.provisionAccount(owner: owner, token: token, mayRefresh: true, completion: finish)
        }
        if let token = token(for: owner), !token.isEmpty {
            start(token)
        } else {
            requestToken(for: owner) { token in
                guard let token = token, !token.isEmpty else { finish(nil); return }
                start(token)
            }
        }
    }

    static func accountResponseMatchesOwner(_ body: [String: Any]?, owner: String) -> Bool {
        guard let jid = body?["jid"] as? String else { return false }
        return jid.caseInsensitiveCompare(owner) == .orderedSame
    }

    private func provisionAccount(owner: String, token: String, mayRefresh: Bool,
                                  completion: @escaping (String?) -> Void) {
        let base = CommonConfigManager.shared.config.xabber_account_api_url
        var rejectedToken = false
        let provisioner = XabberAccountProvisioner { method, callback in
            let path = method == "GET" ? "api/v1/accounts/current/" : "api/v1/accounts/create/"
            guard let url = URL(string: base + path), url.scheme?.lowercased() == "https",
                  url.host == URL(string: base)?.host else {
                callback(nil, nil)
                return
            }
            AF.request(url, method: method == "GET" ? .get : .post,
                       headers: HTTPHeaders(["Authorization": "Bearer \(token)"]))
                .responseJSON { response in
                    let status = response.response?.statusCode
                    if method == "GET" && status == 401 { rejectedToken = true }
                    let body = response.value as? [String: Any]
                    if method == "GET", let status = status, (200..<300).contains(status) {
                        guard Self.accountResponseMatchesOwner(body, owner: owner) else {
                            callback(nil, nil)
                            return
                        }
                    }
                    callback(status, body?["detail"] as? String)
                }
        }
        provisioner.prepare { [weak self] success in
            guard let self = self else { completion(nil); return }
            if success { completion(token); return }
            if rejectedToken && mayRefresh {
                self.clearToken(for: owner)
                self.requestToken(for: owner) { newToken in
                    guard let newToken = newToken, !newToken.isEmpty else { completion(nil); return }
                    self.provisionAccount(owner: owner, token: newToken, mayRefresh: false, completion: completion)
                }
            } else {
                DDLogInfo("ACCOUNT_API_AUTH event=account_provisioning outcome=failed")
                completion(nil)
            }
        }
    }

    private let tokenRequestTimeout: TimeInterval = 15
    private let tokenCorrelationStore = TokenCorrelationStore()

    private func scheduleTokenRequestTimeout(for task: AuthTaskItem) {
        let workItem = DispatchWorkItem { [weak self, weak task] in
            guard let self = self,
                  let task = task,
                  let timedOutTask = self.tokenCorrelationStore.timeoutTask(
                    requestId: task.requestId
                  ) else {
                return
            }
            DDLogInfo("ACCOUNT_API_AUTH event=token_request_completed outcome=timeout")
            timedOutTask.callback?(nil)
        }
        task.timeoutWorkItem = workItem
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + tokenRequestTimeout, execute: workItem)
    }

    private func schedulePendingConfirmationExpiration(requestId: String) {
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + tokenRequestTimeout
        ) { [weak self] in
            self?.tokenCorrelationStore.discardPendingConfirmation(
                requestId: requestId
            )
        }
    }
    
    private let credentialsLock = NSRecursiveLock()

    func token(
        for account: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> String? {
        credentialsLock.lock()
        guard let token = CredentialsManager.getXabberAccountToken(for: account) else {
            credentialsLock.unlock()
            return nil
        }

        if CredentialsManager.getXabberAccountLinked(for: account) == nil {
            CredentialsManager.shared.setXabberAccountLinked(for: account, linked: true)
        }
        // Tokens written by older app versions did not persist an expiry. Keep
        // those usable until the service explicitly rejects them.
        if let expiresAt = CredentialsManager.getXabberAccountTokenExpire(for: account), !(expiresAt > now) {
            removeStoredToken(for: account)
            credentialsLock.unlock()
            NotificationCenter.default.post(name: Self.authorizationDidChange, object: self, userInfo: ["jid": account])
            return nil
        }
        credentialsLock.unlock()
        return token
    }
    
    func storeToken(for account: String, token: String, expire: Double) {
        credentialsLock.lock()
        CredentialsManager.shared.setXabberAccountLinked(for: account, linked: true)
        CredentialsManager.shared.setXabberAccountToken(for: account, token: token)
        CredentialsManager.shared.setXabberAccountTokenExpire(for: account, expire: expire)
        credentialsLock.unlock()
        scheduleExpiryRenewal(for: account, expires: expire)
        NotificationCenter.default.post(name: Self.authorizationDidChange, object: self, userInfo: ["jid": account])
    }

    func hasLinkedAccount(for account: String, previouslyVerified: Bool = false) -> Bool {
        credentialsLock.lock()
        defer { credentialsLock.unlock() }
        if let linked = CredentialsManager.getXabberAccountLinked(for: account) { return linked }
        guard previouslyVerified || CredentialsManager.getXabberAccountToken(for: account) != nil else { return false }
        CredentialsManager.shared.setXabberAccountLinked(for: account, linked: true)
        return true
    }

    func unlink(for account: String) {
        cancelAuthorizationForLogout(for: account) {
            credentialsLock.lock()
            CredentialsManager.shared.setXabberAccountLinked(for: account, linked: false)
            removeStoredToken(for: account)
            credentialsLock.unlock()
        }
        NotificationCenter.default.post(name: Self.authorizationDidChange, object: self, userInfo: ["jid": account])
    }

    // Logout cancels in-flight renewal without modifying credentials before
    // Realm commits. Standalone unlink still invalidates just this product.
    func cancelAuthorizationForLogout(for account: String, invalidating: () -> Void = {}) {
        authorizationRecovery.cancel(for: account, invalidating: invalidating)
        DispatchQueue.main.async { [weak self] in
            self?.expiryRenewals.removeValue(forKey: account.lowercased())?.cancel()
        }
    }

    func clearToken(for account: String) {
        credentialsLock.lock()
        _ = hasLinkedAccount(for: account)
        removeStoredToken(for: account)
        credentialsLock.unlock()
        NotificationCenter.default.post(name: Self.authorizationDidChange, object: self, userInfo: ["jid": account])
    }

    private func removeStoredToken(for account: String) {
        CredentialsManager.shared.removeXabberAccountToken(for: account)
        CredentialsManager.shared.removeXabberAccountTokenExpire(for: account)
    }
    
    @discardableResult
    func requestTokenIfNeeded(for account: String) -> Bool {
        guard !account.isEmpty, CredentialsManager.getXabberAccountLinked(for: account) != false,
              token(for: account) == nil else {
            return false
        }
        return requestToken(for: account)
    }

    private let lifecycleLock = NSLock()
    private var applicationActive = true
    private var lifecycleObservers = [NSObjectProtocol]()
    private var recoveryNetworkMonitor: AccountNetworkPathMonitoring?
    private var automaticRecoveryEnabled = false
    private var expiryRenewals = [String: DispatchWorkItem]()
    private lazy var authorizationRecovery = AccountAuthorizationRecovery(
        token: { [weak self] in self?.token(for: $0) },
        linked: { [weak self] account in
            AccountManager.shared.find(for: account) != nil && self?.hasLinkedAccount(for: account) == true
        },
        canAttempt: { [weak self] in
            guard let self else { return false }
            self.lifecycleLock.lock()
            defer { self.lifecycleLock.unlock() }
            return self.automaticRecoveryEnabled && self.applicationActive
        },
        request: { [weak self] account, reply in self?.requestCredential(for: account, completion: reply) ?? false },
        store: { [weak self] account, credential in self?.storeToken(for: account, token: credential.token, expire: credential.expires) },
        schedule: { delay, action in
            let item = DispatchWorkItem(block: action)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        }
    )

    private func startAutomaticRecovery() {
        guard !HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment) else { return }
        automaticRecoveryEnabled = true
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.didEnterBackgroundNotification] {
            lifecycleObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self else { return }
                self.lifecycleLock.lock()
                self.applicationActive = notification.name == UIApplication.didBecomeActiveNotification
                self.lifecycleLock.unlock()
                if notification.name == UIApplication.didBecomeActiveNotification { self.recoverLinkedAccounts() }
            })
        }
        lifecycleObservers.append(NotificationCenter.default.addObserver(forName: AccountManagerRegistryMutationSignal.notification, object: nil, queue: .main) { [weak self] _ in
            self?.recoverLinkedAccounts()
        })
        let monitor = AccountNWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] snapshot in
            guard snapshot.status == .satisfied else { return }
            DispatchQueue.main.async { self?.recoverLinkedAccounts() }
        }
        monitor.start(queue: DispatchQueue(label: "xabber.services.authorization-network"))
        recoveryNetworkMonitor = monitor
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lifecycleLock.lock()
            self.applicationActive = UIApplication.shared.applicationState != .background
            self.lifecycleLock.unlock()
            self.recoverLinkedAccounts()
        }
    }

    private func recoverLinkedAccounts() {
        guard CommonConfigManager.shared.config.support_xabber_account else { return }
        for account in AccountManager.shared.users { recoverAuthorization(for: account.jid) }
    }

    func recoverAuthorization(for account: String) {
        guard automaticRecoveryEnabled,
              CommonConfigManager.shared.config.support_xabber_account,
              AccountManager.shared.find(for: account) != nil,
              hasLinkedAccount(for: account, previouslyVerified: SubscribtionsManager.shared.hasActiveSubsription(for: account)) else {
            return
        }
        if token(for: account) != nil {
            if let expiry = CredentialsManager.getXabberAccountTokenExpire(for: account) {
                scheduleExpiryRenewal(for: account, expires: expiry)
            }
        } else {
            authorizationRecovery.authorize(for: account, automatically: true)
        }
    }

    private func scheduleExpiryRenewal(for account: String, expires: TimeInterval) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.automaticRecoveryEnabled, self.hasLinkedAccount(for: account),
                  CredentialsManager.getXabberAccountTokenExpire(for: account) == expires else { return }
            let key = account.lowercased()
            self.expiryRenewals.removeValue(forKey: key)?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.expiryRenewals[key] = nil
                self?.recoverAuthorization(for: account)
            }
            self.expiryRenewals[key] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, expires - Date().timeIntervalSince1970 + 1), execute: item)
        }
    }

    @discardableResult
    func requestToken(for account: String, callback: ((String?) -> Void)? = nil) -> Bool {
        guard let owner = XMPPJID(string: account)?.bare, !owner.isEmpty else {
            callback?(nil)
            return false
        }
        return authorizationRecovery.authorize(for: owner, completion: callback)
    }

    private func requestCredential(for account: String, completion: @escaping (AccountAuthorizationRecovery.Credential?) -> Void) -> Bool {
        let callback: ((String?) -> Void)? = { token in if token == nil { completion(nil) } }
        let accountAPIBaseURL = CommonConfigManager.shared.config.xabber_account_api_url
        let stringUrl = accountAPIBaseURL + "xmpp_auth/code_request/"
        guard let requestedAccount = XMPPJID(string: account)?.bare,
              let accountStreamJID = AccountManager.shared
                .find(for: requestedAccount)?
                .xmppStream
                .myJID,
              accountStreamJID.bare.caseInsensitiveCompare(requestedAccount) == .orderedSame else {
            callback?(nil)
            return false
        }

        let params: [String: String] = [
            "jid": accountStreamJID.full,
            "type": "iq"
        ]
        guard let url = URL(string: stringUrl) else {
            callback?(nil)
            return false
        }

        AF.request(
            url,
            method: .post,
            parameters: params,
            encoding: JSONEncoding.default,
            headers: HTTPHeaders(),
            requestModifier: { $0.timeoutInterval = 15 }
        ).responseJSON { [weak self] response in
            guard let self else {
                callback?(nil)
                return
            }
            let statusCode = response.response?.statusCode
            switch response.result {
            case .success(let value):
                guard let statusCode,
                      (200..<300).contains(statusCode),
                      let data = value as? NSDictionary,
                      let requestId = data["request_id"] as? String,
                      requestId.isNotEmpty else {
                    DDLogInfo(
                        "ACCOUNT_API_AUTH event=code_request_completed outcome=invalid_response http_status=\(statusCode ?? -1)"
                    )
                    callback?(nil)
                    return
                }
                let task = AuthTaskItem(
                    requestId: requestId,
                    account: requestedAccount,
                    callback: callback
                )
                task.credentialCallback = { completion($0) }
                switch self.tokenCorrelationStore.register(task) {
                case .waiting:
                    DDLogInfo(
                        "ACCOUNT_API_AUTH event=code_request_completed outcome=waiting_for_confirmation http_status=\(statusCode)"
                    )
                    self.scheduleTokenRequestTimeout(for: task)
                case .matched(let confirmation):
                    DDLogInfo(
                        "ACCOUNT_API_AUTH event=confirmation_correlated order=confirmation_first outcome=matched"
                    )
                    self.exchangeTokenCode(confirmation, task: task)
                case .accountMismatch:
                    DDLogError(
                        "ACCOUNT_API_AUTH event=confirmation_correlated outcome=account_mismatch"
                    )
                    callback?(nil)
                case .duplicate:
                    DDLogInfo(
                        "ACCOUNT_API_AUTH event=code_request_completed outcome=duplicate"
                    )
                    callback?(nil)
                }

            case .failure(let error):
                let nsError = (error.underlyingError ?? error) as NSError
                DDLogError(
                    "ACCOUNT_API_AUTH event=code_request_completed outcome=network_error error_domain=\(String(reflecting: nsError.domain)) error_code=\(nsError.code)"
                )
                callback?(nil)
            }
        }
        return true
    }

    static func isAccountTokenConfirmationURL(
        _ rawURL: String?,
        accountAPIBaseURL: String
    ) -> Bool {
        guard let rawURL,
              let actual = URLComponents(string: rawURL) else {
            return false
        }
        let separator = accountAPIBaseURL.hasSuffix("/") ? "" : "/"
        let expectedRawURL = accountAPIBaseURL
            + separator
            + "xmpp_auth/code_request/confirm"
        guard let expected = URLComponents(string: expectedRawURL) else {
            return false
        }

        func normalizedPath(_ path: String) -> String {
            "/" + path
                .split(separator: "/", omittingEmptySubsequences: true)
                .joined(separator: "/")
        }

        func effectivePort(_ components: URLComponents) -> Int? {
            if let port = components.port {
                return port
            }
            switch components.scheme?.lowercased() {
            case "https": return 443
            case "http": return 80
            default: return nil
            }
        }

        return actual.scheme?.lowercased() == expected.scheme?.lowercased()
            && actual.host?.lowercased() == expected.host?.lowercased()
            && effectivePort(actual) == effectivePort(expected)
            && normalizedPath(actual.path) == normalizedPath(expected.path)
            && actual.query == nil
            && actual.fragment == nil
    }

    private func onCodeResponse(_ xmppStream: XMPPStream, with iq: XMPPIQ) -> Bool {
        guard iq.iqType == .get,
              let requestId = iq.elementID,
              let confirm = iq.element(
                forName: "confirm",
                xmlns: "http://jabber.org/protocol/http-auth"
              ),
              let code = confirm.attributeStringValue(forName: "id"),
              Self.isAccountTokenConfirmationURL(
                confirm.attributeStringValue(forName: "url"),
                accountAPIBaseURL: CommonConfigManager.shared.config.xabber_account_api_url
              ),
              let account = xmppStream.myJID?.bare else {
            return false
        }

        let acknowledgement = XMPPIQ(
            iqType: .result,
            to: iq.from,
            elementID: requestId
        )
        xmppStream.send(acknowledgement)

        let confirmation = TokenConfirmation(
            requestId: requestId,
            code: code,
            account: account
        )
        switch tokenCorrelationStore.receive(confirmation) {
        case .buffered:
            DDLogInfo(
                "ACCOUNT_API_AUTH event=confirmation_received order=confirmation_first outcome=buffered"
            )
            schedulePendingConfirmationExpiration(requestId: requestId)
        case .matched(let task):
            DDLogInfo(
                "ACCOUNT_API_AUTH event=confirmation_correlated order=registration_first outcome=matched"
            )
            exchangeTokenCode(confirmation, task: task)
        case .accountMismatch(let task):
            DDLogError(
                "ACCOUNT_API_AUTH event=confirmation_correlated outcome=account_mismatch"
            )
            task.callback?(nil)
        case .duplicate:
            DDLogInfo(
                "ACCOUNT_API_AUTH event=confirmation_received outcome=duplicate"
            )
        }
        return true
    }

    private func exchangeTokenCode(
        _ confirmation: TokenConfirmation,
        task: AuthTaskItem
    ) {
        guard confirmation.account.caseInsensitiveCompare(task.account) == .orderedSame,
              let url = URL(
                string: CommonConfigManager.shared.config.xabber_account_api_url
                    + "xmpp_auth/confirm/"
              ) else {
            task.callback?(nil)
            return
        }
        let params: [String: String] = [
            "jid": task.account,
            "code": confirmation.code
        ]

        AF.request(
            url,
            method: .post,
            parameters: params,
            encoding: JSONEncoding.default,
            headers: HTTPHeaders(),
            requestModifier: { $0.timeoutInterval = 15 }
        ).responseJSON { [weak self] response in
            guard self != nil else {
                task.callback?(nil)
                return
            }
            let statusCode = response.response?.statusCode
            switch response.result {
            case .success(let value):
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                guard let statusCode,
                      (200..<300).contains(statusCode),
                      let data = value as? NSDictionary,
                      let token = data["token"] as? String,
                      token.isNotEmpty,
                      let expires = data["expires"] as? String,
                      let expiresTS = formatter.date(from: expires)?.timeIntervalSince1970,
                      expiresTS > Date().timeIntervalSince1970 else {
                    DDLogInfo(
                        "ACCOUNT_API_AUTH event=token_exchange_completed outcome=invalid_response http_status=\(statusCode ?? -1)"
                    )
                    task.callback?(nil)
                    return
                }
                task.credentialCallback?(.init(token: token, expires: expiresTS))
                DDLogInfo(
                    "ACCOUNT_API_AUTH event=token_exchange_completed outcome=success http_status=\(statusCode)"
                )
                task.callback?(token)

            case .failure(let error):
                let nsError = (error.underlyingError ?? error) as NSError
                DDLogError(
                    "ACCOUNT_API_AUTH event=token_exchange_completed outcome=network_error error_domain=\(String(reflecting: nsError.domain)) error_code=\(nsError.code)"
                )
                task.callback?(nil)
            }
        }
    }
    
    func read(_ stream: XMPPStream, with iq: XMPPIQ) -> Bool {
        onCodeResponse(stream, with: iq)
    }
}

/// Single renewal per account; transient failure preserves linkage and retries
/// only while the application can use the network. Dependencies keep time and
/// transport deterministic in tests without touching real accounts.
final class AccountAuthorizationRecovery {
    struct Credential {
        let token: String
        let expires: TimeInterval
    }

    private struct Attempt {
        let id: UUID
        var callbacks: [(String?) -> Void]
    }

    private struct Retry {
        let id: UUID
        let cancel: () -> Void
    }

    private let lock = NSRecursiveLock()
    private let token: (String) -> String?
    private let linked: (String) -> Bool
    private let canAttempt: () -> Bool
    private let request: (String, @escaping (Credential?) -> Void) -> Bool
    private let store: (String, Credential) -> Void
    private let schedule: (TimeInterval, @escaping () -> Void) -> (() -> Void)
    private var attempts = [String: Attempt]()
    private var retries = [String: Retry]()
    private var failures = [String: Int]()

    init(
        token: @escaping (String) -> String?,
        linked: @escaping (String) -> Bool,
        canAttempt: @escaping () -> Bool,
        request: @escaping (String, @escaping (Credential?) -> Void) -> Bool,
        store: @escaping (String, Credential) -> Void,
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> (() -> Void)
    ) {
        self.token = token
        self.linked = linked
        self.canAttempt = canAttempt
        self.request = request
        self.store = store
        self.schedule = schedule
    }

    @discardableResult
    func authorize(
        for account: String,
        automatically: Bool = false,
        completion: ((String?) -> Void)? = nil
    ) -> Bool {
        let key = account.lowercased()
        lock.lock()
        guard !account.isEmpty, !automatically || (linked(account) && canAttempt()) else {
            lock.unlock()
            completion?(nil)
            return false
        }
        if let value = token(account) {
            lock.unlock()
            completion?(value)
            return true
        }
        if var attempt = attempts[key] {
            if let completion {
                attempt.callbacks.append(completion)
                attempts[key] = attempt
            }
            lock.unlock()
            return true
        }
        retries.removeValue(forKey: key)?.cancel()
        let id = UUID()
        attempts[key] = Attempt(id: id, callbacks: completion.map { [$0] } ?? [])
        lock.unlock()
        let started = request(account) { [weak self] credential in
            self?.finish(account: account, id: id, credential: credential)
        }
        if !started { finish(account: account, id: id, credential: nil) }
        return started
    }

    func cancel(for account: String, invalidating: () -> Void = {}) {
        let key = account.lowercased()
        lock.lock()
        let callbacks = attempts.removeValue(forKey: key)?.callbacks ?? []
        retries.removeValue(forKey: key)?.cancel()
        failures[key] = nil
        invalidating()
        lock.unlock()
        callbacks.forEach { $0(nil) }
    }

    private func finish(account: String, id: UUID, credential: Credential?) {
        let key = account.lowercased()
        lock.lock()
        guard let attempt = attempts[key], attempt.id == id else {
            lock.unlock()
            return
        }
        attempts[key] = nil
        if let credential {
            store(account, credential)
            failures[key] = nil
        } else if linked(account), canAttempt() {
            let count = failures[key, default: 0]
            let delays: [TimeInterval] = [2, 5, 15, 30, 60]
            failures[key] = min(count + 1, delays.count - 1)
            let retryID = UUID()
            let cancel = schedule(delays[count]) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard self.retries[key]?.id == retryID else {
                    self.lock.unlock()
                    return
                }
                self.retries[key] = nil
                self.lock.unlock()
                self.authorize(for: account, automatically: true)
            }
            retries[key] = Retry(id: retryID, cancel: cancel)
        }
        lock.unlock()
        attempt.callbacks.forEach { $0(credential?.token) }
    }
}
