//
//  CredentialsManager.swift
//  xabber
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
import SwiftKeychainWrapper
import Security
//import Realm

private func credentialsDebugLog(_ message: String) {
    #if DEBUG
    NSLog("%@", message)
    #endif
}

private func credentialsDiagnosticHash(_ value: String) -> String {
    var hash: UInt64 = 1469598103934665603
    for byte in value.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 1099511628211
    }
    return String(format: "%016llx", hash)
}

/// The signed bundle selects the maximum scope of this process. XCTest flags can
/// narrow the application scope, but their absence can never promote a test host.
enum StorageIdentity: Equatable {
    case application
    case testHost(String)

    static let extensionSuffix = ".xabber-push-extension"
    static let defaultTestHost = "xabber.ios.codex-hosted-tests"

    init?(bundleIdentifier: String?, isExtension: Bool, primaryIdentifier: String = "xabber.ios") {
        guard let id = bundleIdentifier, primaryIdentifier != Self.defaultTestHost,
              id.hasSuffix(Self.extensionSuffix) == isExtension else { return nil }
        let host = isExtension ? String(id.dropLast(Self.extensionSuffix.count)) : id
        for value in [host, primaryIdentifier] {
            guard !value.isEmpty, !value.hasPrefix("."), !value.hasSuffix("."),
                  !value.contains(".."), !value.hasSuffix(Self.extensionSuffix),
                  value.utf8.allSatisfy({ byte in
                      (48...57).contains(byte) || (65...90).contains(byte) ||
                      (97...122).contains(byte) || byte == 45 || byte == 46
                  }) else { return nil }
        }
        self = host == primaryIdentifier ? .application : .testHost(host)
    }

    static let current: Self = {
        let bundle = Bundle.main
        guard let primary = bundle.object(forInfoDictionaryKey: "XabberPrimaryBundleIdentifier") as? String,
              let value = Self(bundleIdentifier: bundle.bundleIdentifier,
                               isExtension: bundle.bundleURL.pathExtension == "appex",
                               primaryIdentifier: primary) else {
            // A malformed signed product cannot safely select any Keychain service.
            preconditionFailure("Missing or invalid storage identity in signed product")
        }
        return value
    }()

    var testServiceSuffix: String {
        if case .testHost(let host) = self, host != Self.defaultTestHost {
            return ".hosted-xctest." + host
        }
        return ".hosted-xctest"
    }
}

enum HostedXCTestIsolationPolicy {
    static let hostedXCTestEnvironmentKey = "XCTestConfigurationFilePath"
    static let disableAccountAutoconnectEnvironmentKey = "XABBER_DISABLE_ACCOUNT_AUTOCONNECT"
    static let isolatedStorageEnvironmentKey = "XABBER_ISOLATED_STORAGE"

    static func isEnabled(environment: [String: String], identity: StorageIdentity = .current) -> Bool {
        identity != .application || (environment[hostedXCTestEnvironmentKey] != nil
            && environment[disableAccountAutoconnectEnvironmentKey] == "1"
            && environment[isolatedStorageEnvironmentKey] == "1")
    }
}

class CredentialsManager: NSObject {
    static let keychainAccessGroupInfoKey = "XabberKeychainAccessGroup"

    private static var testDataStore: [String: Data] = [:]
    private static var testIntStore: [String: Int] = [:]
    private static let testStoreLock = NSLock()
    
    open class var shared: CredentialsManager {
        struct CredentialsManagerManagerSingleton {
            static let instance = CredentialsManager()
        }
        return CredentialsManagerManagerSingleton.instance
    }
    
    enum StoredKeyType: String {
        case signedPreKey = "signedPreKeySerializedData"
        case identityKeyPublicKey = "identityKeyPublicKey"
        case identityKeyPrivateKey = "identityKeyPrivateKey"
        case preKey = "preKeySerializedData"
    }
    
    enum CredentialsError: Error {
        case itemNotFound
        case pushStorageFailure
    }
    
    public struct CredentialsStore: Codable {
        var uniqueServiceName: String
        var uniqueAccessGroup: String
    }

    static let hostedXCTestServiceSuffix = StorageIdentity.application.testServiceSuffix

    #if DEBUG || CHAT_PERFORMANCE_LAB
    static func isSearchMockFixture(environment: [String: String], arguments: [String]) -> Bool {
        guard environment["XABBER_SEARCH_MOCK_UI_TEST"] == "1",
              environment["XABBER_CHAT_PERFORMANCE_UI_TEST"] == "1",
              environment["XABBER_DISABLE_ACCOUNT_AUTOCONNECT"] == nil,
              environment["XABBER_ISOLATED_STORAGE"] == nil,
              arguments.filter({ $0 == "--xabber-chat-performance-fixture" }).count == 1,
              let index = arguments.firstIndex(of: "--xabber-chat-performance-fixture"),
              arguments.indices.contains(index + 1), arguments[index + 1] == "small" else { return false }
        return true
    }
    #endif

    static func resolvedCredentialsStore(
        base: CredentialsStore,
        identity: StorageIdentity = .current,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        processIdentifier: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> CredentialsStore {
        // The test-only service must be stable between hosted test processes so
        // their cleanup can reach prior test data without ever reaching the app service.
        _ = processIdentifier
        #if DEBUG || CHAT_PERFORMANCE_LAB
        if isSearchMockFixture(environment: environment, arguments: arguments) {
            return CredentialsStore(uniqueServiceName: base.uniqueServiceName + ".search-mock-ui",
                                    uniqueAccessGroup: "xabber.search.mock-ui.preferences")
        }
        #endif
        guard HostedXCTestIsolationPolicy.isEnabled(environment: environment, identity: identity) else {
            return base
        }

        // A dedicated host and its extension share only their own signed container.
        // Flags inside the primary app must still select private test preferences.
        let preferences: String
        switch identity {
        case .testHost(let host): preferences = "group." + host
        case .application: preferences = "xabber.test.preferences" + identity.testServiceSuffix
        }
        return CredentialsStore(
            uniqueServiceName: base.uniqueServiceName + identity.testServiceSuffix,
            uniqueAccessGroup: preferences
        )
    }

    // Bundle resources cannot change during this process. Cache only public
    // service/access-group metadata, never values read from the Keychain.
    private static let cachedBundledCredentialsStore: CredentialsStore? = {
        guard let path = Bundle.main.path(forResource: "credential_store", ofType: "plist"),
              let xml = FileManager.default.contents(atPath: path),
              let value = try? PropertyListDecoder().decode(CredentialsStore.self, from: xml),
              !value.uniqueServiceName.isEmpty, !value.uniqueAccessGroup.isEmpty else {
            return nil
        }
        return value
    }()

    private static func bundledCredentialsStore() -> CredentialsStore? {
        cachedBundledCredentialsStore
    }

    static func uniqueServiceName() -> String {
        guard let base = bundledCredentialsStore() else {
            preconditionFailure("Missing credential store configuration")
        }
        return resolvedCredentialsStore(base: base).uniqueServiceName
    }// = "clandestino.keychain"

    static func uniqueAccessGroup() -> String {
        guard let base = bundledCredentialsStore() else {
            preconditionFailure("Missing credential store configuration")
        }
        return resolvedCredentialsStore(base: base).uniqueAccessGroup
    }

    static func resolvedKeychainAccessGroup(
        infoDictionary: [String: Any],
        legacyAccessGroup: String
    ) -> String {
        guard let configured = infoDictionary[keychainAccessGroupInfoKey] as? String else {
            return legacyAccessGroup
        }
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("$(") else {
            return legacyAccessGroup
        }
        return trimmed
    }

    static func uniqueKeychainAccessGroup() -> String {
        #if DEBUG || CHAT_PERFORMANCE_LAB
        if isSearchMockFixture(environment: ProcessInfo.processInfo.environment, arguments: ProcessInfo.processInfo.arguments),
           let configured = Bundle.main.object(forInfoDictionaryKey: keychainAccessGroupInfoKey) as? String,
           let prefix = configured.split(separator: ".").first,
           let bundleID = Bundle.main.bundleIdentifier {
            return "\(prefix).\(bundleID)"
        }
        #endif
        return resolvedKeychainAccessGroup(
            infoDictionary: Bundle.main.infoDictionary ?? [:],
            legacyAccessGroup: uniqueAccessGroup()
        )
    }
    
//    var uniqueAccessGroup: String = "group.clandestino.shared.data"
    
    class Storage: Hashable, Equatable {
        static func == (lhs: CredentialsManager.Storage, rhs: CredentialsManager.Storage) -> Bool {
            return rhs.jid == lhs.jid
        }
        
        enum Kind: String, Equatable {
            case password = "password"
            case token = "token"
            case secret = "secret"
        }

        enum ReleaseOutcome {
            case authSucceeded
            case authFailedRecoverable
            case credentialRevoked
        }

        struct AuthenticationCounterReservation: Equatable {
            let jid: String
            let attemptID: String
            let counter: UInt64
            let nextCounter: UInt64
            let credentialGeneration: UInt64
        }

        enum CounterReservationError: Error, Equatable {
            case counterOverflow
            case persistenceFailed
        }

        static var counterPersistenceOverride: ((String, UInt64) -> Bool)?
        
        var jid: String
        var counter: UInt64 = 0
        private var credentialGeneration: UInt64 = 0
//        {
//            get {
//                if let counterRaw = self.retrieveCreditionals(for: [jid, "counter"].prp()),
//                   let counter = UInt64(counterRaw) {
//                    return counter
//                }
//                return 1
//            } set {
//                self.storeCreditionals(for: [jid, "counter"].prp(), value: "\(newValue)")
//            }
//        }
        
        var kind: Kind = .password
        
        var isBlocked: Bool = false
        
        var isInvalidate: Bool = false
        
        var creditionalString: String? {
            get {
                let credential = self.retrieveCreditionals(for: [jid, kind.rawValue].prp())
                credentialsDebugLog("CredentialsManager: credential lookup jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) present=\(credential != nil)")
                return credential
            }
            set {
                if let value = newValue {
                    self.storeCreditionals(for: [jid, kind.rawValue].prp(), value: value)
                }
            }
        }
        var validationKey: String? {
            get {
                return self.retrieveCreditionals(for: [jid, "validation_key"].prp())
            } set {
                if let value = newValue {
                    self.storeCreditionals(for: [jid, "validation_key"].prp(), value: value)
                }
            }
        }
        
//        var callbacks: SynchronizedArray<SynchronizedArrayCallbackItem> = SynchronizedArray()
        var callbacks: Array<SynchronizedArrayCallbackItem> = Array()
        private let lock = NSRecursiveLock()
        private var streamManagementEpochKey: String { [jid, "stream-management-credential-epoch"].prp() }

        /// A device-local identifier for this set of credentials. Neither the
        /// credentials nor a digest of a password enter the SM checkpoint.
        func streamManagementCredentialContext() -> String? {
            withLock {
                guard !isInvalidate else { return nil }
                let key = streamManagementEpochKey
                if let epoch = retrieveCreditionals(for: key), UUID(uuidString: epoch) != nil {
                    return kind.rawValue + ":" + epoch
                }
                let epoch = UUID().uuidString
                guard storeCreditionals(for: key, value: epoch) else { return nil }
                return kind.rawValue + ":" + epoch
            }
        }
        var isFirstTokenIssued: Bool = false {
            didSet {
                credentialsDebugLog("CredentialsManager: credential first token state jidHash=\(credentialsDiagnosticHash(jid)) firstIssued=\(isFirstTokenIssued)")
            }
        }
        
        init(jid: String) {
            self.jid = jid
//            do {
//                let realm = try WRealm.safe()
//                if let instance = realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid) {
//                    self.counter = UInt64(instance.counter)!
//                    self.isFirstTokenIssued = false
//                }
//            } catch {
//                
//            }
            if let counterRaw = self.retrieveCreditionals(for: [jid, "counter"].prp()),
               let counter = UInt64(counterRaw) {
                self.isFirstTokenIssued = false
                self.counter = counter
            }
            if self.retrieveCreditionals(for: [jid, Kind.token.rawValue].prp()) != nil {
                self.kind = .token
            }
            if self.retrieveCreditionals(for: [jid, Kind.secret.rawValue].prp()) != nil {
                self.kind = .secret
            }
        }
        
        public final func updateKind(to predefinedKind: Kind? = nil) {
            withLock {
                if let kind = predefinedKind {
                    self.kind = kind
                    credentialsDebugLog("CredentialsManager: credential kind updated jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) predefined=true")
                    return
                }
                self.kind = .password
                if self.retrieveCreditionals(for: [jid, Kind.token.rawValue].prp()) != nil {
                    self.kind = .token
                }
                if self.retrieveCreditionals(for: [jid, Kind.secret.rawValue].prp()) != nil {
                    self.kind = .secret
                }
                credentialsDebugLog("CredentialsManager: credential kind updated jidHash=\(credentialsDiagnosticHash(jid)) kind=\(self.kind.rawValue) predefined=false")
            }
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(jid)
        }
        
        public final func use(_ callback: @escaping ((Bool, Storage) -> Void)) {
            credentialsDebugLog("CredentialsManager: credential use requested jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) blocked=\(isBlocked)")
            let callbackToRun: (() -> Void)? = withLock {
                if isBlocked {
                    callbacks.append(SynchronizedArrayCallbackItem({
                        [weak self] in
                        guard let self = self else { return }
                        let invalidated = self.withLock { () -> Bool in
                            if [.token, .secret].contains(self.kind) {
                                self.isBlocked = true
                            }
                            return self.isInvalidate
                        }
                        callback(invalidated, self)
                    }))
                    return nil
                }
                if [.token, .secret].contains(self.kind) {
                    isBlocked = true
                }
                let invalidated = isInvalidate
                return {
                    callback(invalidated, self)
                }
            }
            callbackToRun?()
        }
        
        public final func release(_ outcome: ReleaseOutcome) {
            credentialsDebugLog("CredentialsManager: credential release jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) outcome=\(outcome)")
            let callbackToRun: (() -> Void)? = withLock {
                switch outcome {
                case .authSucceeded:
                    self.isInvalidate = false
                    self.isBlocked = false
                    return self.callbacks.isNotEmpty ? self.callbacks.removeFirst().callback : nil

                case .authFailedRecoverable:
                    self.isBlocked = false
                    self.callbacks = Array()
                    return nil

                case .credentialRevoked:
                    self.removeCreditionals(for: self.streamManagementEpochKey)
                    self.invalidateCachedCredentials()
                    return nil
                }
            }
            callbackToRun?()
        }

        fileprivate func invalidateCachedCredentials() {
            withLock {
                isInvalidate = true
                isBlocked = false
                callbacks.removeAll()
            }
        }
        
        public func incrementCounter() {
            withLock {
                let newCounter = self.currentCounter() + 1
                self.counter = newCounter
                self.storeCounter(newCounter)
            }
//            self.storeCreditionals(for: [jid, "counter"].prp(), value: "\(newCounter)")
        }
        
        public func decrementCounter() {
            withLock {
                if let counterRaw = self.retrieveCreditionals(for: [jid, "counter"].prp()),
                   let counter = UInt64(counterRaw) {
                    if counter > 1 {
                        let newCounter = counter - 1
                        self.counter = newCounter
                        self.storeCounter(newCounter)
                    }
                } else {
                    credentialsDebugLog("CredentialsManager: credential counter missing on decrement jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue)")
                }
            }
            
        }
        
        public final func getSecret() -> String? {
            let secret = self.retrieveCreditionals(for: [jid, Kind.secret.rawValue].prp())
            credentialsDebugLog("CredentialsManager: credential secret lookup jidHash=\(credentialsDiagnosticHash(jid)) present=\(secret != nil)")
            return secret
        }

        public final func currentCounter() -> UInt64 {
            withLock {
                if let counterRaw = self.retrieveCreditionals(for: [jid, "counter"].prp()),
                   let counter = UInt64(counterRaw),
                   counter > 0 {
                    self.counter = counter
                    return counter
                }
                return max(self.counter, 1)
            }
        }

        public final func reserveCounterForAuthentication() throws -> AuthenticationCounterReservation {
            try withLock {
                let counter = self.currentCounter()
                guard counter < UInt64.max else {
                    credentialsDebugLog("CredentialsManager: counter reservation overflow jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue)")
                    throw CounterReservationError.counterOverflow
                }

                let nextCounter = counter + 1
                let previousCounter = self.counter
                self.counter = nextCounter

                guard self.storeCounter(nextCounter, allowTestOverride: true),
                      let persistedRaw = self.retrieveCreditionals(for: [jid, "counter"].prp()),
                      UInt64(persistedRaw) == nextCounter else {
                    self.counter = previousCounter
                    credentialsDebugLog("CredentialsManager: counter reservation persistence failed jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) counter=\(counter) nextCounter=\(nextCounter)")
                    throw CounterReservationError.persistenceFailed
                }

                let reservation = AuthenticationCounterReservation(
                    jid: jid,
                    attemptID: UUID().uuidString,
                    counter: counter,
                    nextCounter: nextCounter,
                    credentialGeneration: credentialGeneration
                )
                credentialsDebugLog("CredentialsManager: counter reserved jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) attemptID=\(reservation.attemptID) counter=\(counter) nextCounter=\(nextCounter) generation=\(credentialGeneration)")
                return reservation
            }
        }
        
//        func storeCounterToRealm(_ value: UInt64) {
//            do {
//                let realm = try WRealm.safe()
//                try realm.write {
//                    realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid)?.counter = "\(value)"
//                }
//            } catch {
//                
//            }
//        }
        
        public func storeSecret(_ value: String, validationKey: String) {
            withLock {
                self.removeCreditionals(for: self.streamManagementEpochKey)
                self.credentialGeneration += 1
                self.isInvalidate = false
                self.isBlocked = false
                self.callbacks.removeAll()
                self.isFirstTokenIssued = true
                self.counter = 1
                self.kind = .secret
                self.storeCreditionals(for: [jid, "validation_key"].prp(), value: validationKey)
                self.storeCreditionals(for: [jid, Kind.secret.rawValue].prp(), value: value)
                self.storeCounter(self.counter)
//            self.storeCounterToRealm(self.counter)
                self.removeCreditionals(for: [jid, Kind.password.rawValue].prp())
                self.removeCreditionals(for: [jid, Kind.token.rawValue].prp())
            }
        }
        
        public func storeToken(_ value: String) {
            withLock {
                self.removeCreditionals(for: self.streamManagementEpochKey)
                self.credentialGeneration += 1
                self.isInvalidate = false
                self.isBlocked = false
                self.callbacks.removeAll()
                self.isFirstTokenIssued = true
                self.counter = 1
                self.kind = .token
                self.storeCreditionals(for: [jid, Kind.token.rawValue].prp(), value: value)
                self.storeCounter(self.counter)
//            self.storeCounterToRealm(self.counter)
                self.removeCreditionals(for: [jid, Kind.password.rawValue].prp())
                self.removeCreditionals(for: [jid, Kind.secret.rawValue].prp())
            }
        }
        
        public func storePassword(_ value: String, keepSecret: Bool = false) {
            withLock {
                self.removeCreditionals(for: self.streamManagementEpochKey)
                self.credentialGeneration += 1
                self.isInvalidate = false
                self.isBlocked = false
                self.callbacks.removeAll()
                self.kind = .password
                self.storeCreditionals(for: [jid, Kind.password.rawValue].prp(), value: value)
                self.removeCreditionals(for: [jid, Kind.token.rawValue].prp())
                if !keepSecret {
                    self.removeCreditionals(for: [jid, Kind.secret.rawValue].prp())
                }
            }
//            self.removeCreditionals(for: [jid, "counter"].prp())
        }

        private func withLock<T>(_ block: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try block()
        }
        
        @discardableResult
        private func storeCounter(_ value: UInt64, allowTestOverride: Bool = false) -> Bool {
            if allowTestOverride,
               let counterPersistenceOverride = Self.counterPersistenceOverride,
               !counterPersistenceOverride(jid, value) {
                return false
            }
            return self.storeCreditionals(for: [jid, "counter"].prp(), value: "\(value)")
        }

        @discardableResult
        private func storeCreditionals(for key: String, value: String) -> Bool {
            let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                           accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
            let result = keychain.set(value, forKey: key, withAccessibility: .alwaysThisDeviceOnly)
            credentialsDebugLog("CredentialsManager: credential store jidHash=\(credentialsDiagnosticHash(jid)) kind=\(kind.rawValue) success=\(result)")
            return result
        }
        
        private func retrieveCreditionals(for key: String) -> String? {
            let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                           accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
            return keychain.string(forKey: key)
        }
        
        private func removeCreditionals(for key: String) {
            let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                           accessGroup: CredentialsManager.uniqueKeychainAccessGroup())

            _ = keychain.removeObject(forKey: key)
        }
        
    }
    
    var storage: Set<Storage> = Set<Storage>()
    private let storageLock = NSRecursiveLock()
    
    override init() {
        super.init()
    }
    
    // The old KeychainWrapper keys use '_' as a separator, which also occurs in JIDs.
    // Accept only suffixes written by the account stores, including canonical integer IDs.
    private static func ownsWrappedKey(_ key: String, owner: String) -> Bool {
        if key == owner { return true }
        let prefix = owner + "_"
        guard key.hasPrefix(prefix) else { return false }
        let suffix = String(key.dropFirst(prefix.count))
        switch suffix {
        case "password", "token", "secret", "counter", "validation_key", "stream-management-credential-epoch",
             "xabberAccountUUID", "xabberAccountLinked", "xabberAccountToken", "xabberAccountTokenExpire",
             "xabberDeviceId", "pushEndpointRegistration", "deviceId", "registrationId",
             "identityKeyPublicKey", "identityKeyPrivateKey":
            return true
        default:
            let parts = suffix.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let id = Int(parts[0]), String(id) == parts[0] else { return false }
            return parts[1] == StoredKeyType.preKey.rawValue || parts[1] == StoredKeyType.signedPreKey.rawValue
        }
    }

    private static func wrappedCredentialRows(pushOnly: Bool) throws -> [[String: Any]] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.uniqueServiceName(),
            kSecAttrSynchronizable as String: false,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        if pushOnly {
            query[kSecAttrAccessGroup as String] = Self.uniqueKeychainAccessGroup()
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        } else {
            query[kSecReturnPersistentRef as String] = true
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw OMEMO2KeychainError.operationFailed(status) }
        guard let rows = result as? [[String: Any]] else { throw OMEMO2KeychainError.invalidValue }
        return rows
    }

    private static func wrappedKey(in row: [String: Any]) -> String? {
        guard let generic = row[kSecAttrGeneric as String] as? Data,
              let key = String(data: generic, encoding: .utf8),
              row[kSecAttrAccount as String] as? String == key || row[kSecAttrAccount as String] as? Data == generic
        else { return nil }
        return key
    }

    /// Push nodes share the legacy key namespace. Refuse a collision before the
    /// password path can remove an existing node by name, even after a logout.
    final func canWriteLoginCredentials(for owner: String) -> Bool {
        guard let rows = try? Self.wrappedCredentialRows(pushOnly: true) else { return false }
        return !rows.contains { row in
            guard row[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlock as String,
                  let key = Self.wrappedKey(in: row) else { return false }
            return Self.ownsWrappedKey(key, owner: owner)
        }
    }

    /// Old one-time keys and push nodes may outlive their Realm rows. Enumerate metadata
    /// for the current service, including the default group used by legacy fallback writes.
    /// Only individual persistent references and the owner's exact OMEMO namespaces are deleted.
    final func removeAccountCredentials(for owner: String) throws {
        let address = owner.split(separator: "@", omittingEmptySubsequences: false)
        guard address.count == 2, address.allSatisfy({ !$0.isEmpty }), !owner.contains("/") else {
            throw OMEMO2KeychainError.invalidValue
        }
        for row in try Self.wrappedCredentialRows(pushOnly: false) {
            guard let key = Self.wrappedKey(in: row) else { continue }
            guard let reference = row[kSecValuePersistentRef as String] as? Data else {
                throw OMEMO2KeychainError.invalidValue
            }
            let removal: [String: Any] = [kSecValuePersistentRef as String: reference]
            // A push key is an opaque server-issued node, even when it resembles a login key.
            var push: PushCredentialRecord?
            if row[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlock as String {
                var lookup = removal
                lookup[kSecReturnData as String] = true
                var value: CFTypeRef?
                let read = SecItemCopyMatching(lookup as CFDictionary, &value)
                if read == errSecItemNotFound { continue }
                guard read == errSecSuccess else { throw OMEMO2KeychainError.operationFailed(read) }
                guard let data = value as? Data else { throw OMEMO2KeychainError.invalidValue }
                push = try? JSONDecoder().decode(PushCredentialRecord.self, from: data)
            }
            guard push.map({ $0.jid == owner }) ?? Self.ownsWrappedKey(key, owner: owner) else { continue }
            let deleted = SecItemDelete(removal as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
                throw OMEMO2KeychainError.operationFailed(deleted)
            }
            if push != nil { try? PushTokenInvalidationStore.live?.removeAll(node: key) }
        }
        try removeOMEMO2State(for: owner)
        if isRunningTests {
            Self.testStoreLock.lock()
            Self.testDataStore = Self.testDataStore.filter { !Self.ownsWrappedKey($0.key, owner: owner) }
            Self.testIntStore = Self.testIntStore.filter { !Self.ownsWrappedKey($0.key, owner: owner) }
            Self.testStoreLock.unlock()
        }
        storageLock.lock()
        defer { storageLock.unlock() }
        if let item = storage.first(where: { $0.jid == owner }) {
            item.invalidateCachedCredentials()
            storage.remove(item)
        }
    }

    public final func getItem(for jid: String) -> Storage {
        storageLock.lock()
        defer { storageLock.unlock() }

        if let item = storage.first(where: { $0.jid == jid }) {
            return item
        }

        let item = Storage(jid: jid)
        storage.insert(item)
        return item
    }
    
    public func setXabberAccountUUID(for jid: String, uuid uuidString: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.set(uuidString, forKey: [jid, "xabberAccountUUID"].prp(), withAccessibility: .always)
    }
    
    public static func getXabberAccountUUID(for jid: String) -> String? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.string(forKey: [jid, "xabberAccountUUID"].prp())
    }
    
    public func removeXabberAccountUUID(for jid: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.removeObject(forKey: [jid, "xabberAccountUUID"].prp())
    }
    
    public func setXabberAccountLinked(for jid: String, linked: Bool) {
        let keychain = KeychainWrapper(serviceName: Self.uniqueServiceName(), accessGroup: Self.uniqueKeychainAccessGroup())
        keychain.set(linked, forKey: [jid, "xabberAccountLinked"].prp(), withAccessibility: .always)
    }

    public static func getXabberAccountLinked(for jid: String) -> Bool? {
        let keychain = KeychainWrapper(serviceName: uniqueServiceName(), accessGroup: uniqueKeychainAccessGroup())
        return keychain.bool(forKey: [jid, "xabberAccountLinked"].prp())
    }

    public func removeXabberAccountLink(for jid: String) {
        let keychain = KeychainWrapper(serviceName: Self.uniqueServiceName(), accessGroup: Self.uniqueKeychainAccessGroup())
        keychain.removeObject(forKey: [jid, "xabberAccountLinked"].prp())
    }

    public func setXabberAccountToken(for jid: String, token: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.set(token, forKey: [jid, "xabberAccountToken"].prp(), withAccessibility: .always)
    }
    
    public static func getXabberAccountToken(for jid: String) -> String? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.string(forKey: [jid, "xabberAccountToken"].prp())
    }
    
    public func removeXabberAccountToken(for jid: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.removeObject(forKey: [jid, "xabberAccountToken"].prp())
    }
    
    public func setXabberAccountTokenExpire(for jid: String, expire: Double) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.set(expire, forKey: [jid, "xabberAccountTokenExpire"].prp(), withAccessibility: .always)
    }
    
    public static func getXabberAccountTokenExpire(for jid: String) -> Double? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.double(forKey: [jid, "xabberAccountTokenExpire"].prp())
    }
    
    public func removeXabberAccountTokenExpire(for jid: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.removeObject(forKey: [jid, "xabberAccountTokenExpire"].prp())
    }
    
    public func setXabberDeviceId(for jid: String, deviceId: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.set(deviceId, forKey: [jid, "xabberDeviceId"].prp(), withAccessibility: .always)
    }
    
    public static func getXabberDeviceId(for jid: String) -> String? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.string(forKey: [jid, "xabberDeviceId"].prp())
    }
    
    public func removeXabberDeviceId(for jid: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.removeObject(forKey: [jid, "xabberDeviceId"].prp())
    }
    
    public func setItem(for jid: String, validationKey: String? = nil, secret: String? = nil, token: String? = nil, password: String? = nil, keepSecret: Bool = false) {
        let item = getItem(for: jid)
        if let secret = secret {
            item.storeSecret(secret, validationKey: validationKey ?? "")
        } else if let token = token {
            item.storeToken(token)
        } else if let password = password {
            item.storePassword(password, keepSecret: keepSecret)
        }
    }
       
    private final func primaryKeychain() -> KeychainWrapper {
        return KeychainWrapper(
            serviceName: CredentialsManager.uniqueServiceName(),
            accessGroup: CredentialsManager.uniqueKeychainAccessGroup()
        )
    }
    
    private final func fallbackKeychain() -> KeychainWrapper {
        return KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName())
    }
    
    private final var isRunningTests: Bool {
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    
    private final func storeTestData(_ value: Data, for key: String) {
        guard isRunningTests else { return }
        CredentialsManager.testStoreLock.lock()
        CredentialsManager.testDataStore[key] = value
        CredentialsManager.testStoreLock.unlock()
    }
    
    private final func loadTestData(for key: String) -> Data? {
        guard isRunningTests else { return nil }
        CredentialsManager.testStoreLock.lock()
        defer { CredentialsManager.testStoreLock.unlock() }
        return CredentialsManager.testDataStore[key]
    }
    
    private final func removeTestData(for key: String) {
        guard isRunningTests else { return }
        CredentialsManager.testStoreLock.lock()
        CredentialsManager.testDataStore.removeValue(forKey: key)
        CredentialsManager.testStoreLock.unlock()
    }
    
    private final func storeTestInt(_ value: Int, for key: String) {
        guard isRunningTests else { return }
        CredentialsManager.testStoreLock.lock()
        CredentialsManager.testIntStore[key] = value
        CredentialsManager.testStoreLock.unlock()
    }
    
    private final func loadTestInt(for key: String) -> Int? {
        guard isRunningTests else { return nil }
        CredentialsManager.testStoreLock.lock()
        defer { CredentialsManager.testStoreLock.unlock() }
        return CredentialsManager.testIntStore[key]
    }
    
    private final func removeTestInt(for key: String) {
        guard isRunningTests else { return }
        CredentialsManager.testStoreLock.lock()
        CredentialsManager.testIntStore.removeValue(forKey: key)
        CredentialsManager.testStoreLock.unlock()
    }
    
    private final func storeData(value: Data, for key: String) {
        storeTestData(value, for: key)
        let keychain = primaryKeychain()
        let didStore = keychain.set(
            value,
            forKey: key,
            withAccessibility: .always,
            isSynchronizable: false
        )
        
        guard !didStore else { return }
        
        let didStoreFallback = fallbackKeychain().set(
            value,
            forKey: key,
            withAccessibility: .always,
            isSynchronizable: false
        )
        if didStoreFallback {
            credentialsDebugLog("CredentialsManager: stored secure data with fallback keychain service")
        } else {
            credentialsDebugLog("CredentialsManager: failed to store secure data")
        }
    }
    
    private final func loadData(for key: String) -> Data? {
        if let data = primaryKeychain().data(forKey: key) {
            return data
        }
        return fallbackKeychain().data(forKey: key) ?? loadTestData(for: key)
    }
    
    private final func removeData(for key: String) {
        primaryKeychain().removeObject(forKey: key)
        fallbackKeychain().removeObject(forKey: key)
        removeTestData(for: key)
    }
    
//    public final func setKey(for jid: String, type keyType: StoredKeyType, value: Data) {
//        self.storeData(value: value, for: [jid, keyType.rawValue].prp())
//    }
//
//    public final func getKey(for jid: String, type keyType: StoredKeyType) throws -> Data {
//        guard let value = loadData(for: [jid, keyType.rawValue].prp()) else {
//            throw CredentialsError.itemNotFound
//        }
//        return value
//    }
    //OMEMO
    enum OMEMO2KeychainError: Error {
        case operationFailed(OSStatus)
        case invalidValue
    }

    /// A separate account item contains the complete OMEMO2 secret state.
    /// Updating one item commits ratchet advancement and OPK consumption
    /// together. Errors are propagated; no stale fallback or process cache is
    /// allowed to masquerade as a successful durable write.
    static func omemo2KeychainUsesAccessGroup(
        environment: [String: String], identity: StorageIdentity = .current
    ) -> Bool {
        !HostedXCTestIsolationPolicy.isEnabled(environment: environment, identity: identity)
    }

    /// Independent from the retired backend's `state-v1` item: equal-sized
    /// private scalars are never reinterpreted as native Ed25519 seeds.
    static let omemo2StateNamespace = "xabbercryptoswift-state-v2"
    private static let scheduledOMEMO2PreviewNamespace = "scheduled-preview-key-v1"

    private func omemo2StateQuery(for jid: String, namespace: String = CredentialsManager.omemo2StateNamespace) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CredentialsManager.uniqueServiceName(),
            kSecAttrAccount as String: [jid, "urn:xmpp:omemo:2", namespace].prp(),
            kSecAttrSynchronizable as String: false
        ]
        // Unsigned hosted tests use the isolated test service and the default
        // application group. Production always uses the configured group.
        if Self.omemo2KeychainUsesAccessGroup(environment: ProcessInfo.processInfo.environment) {
            query[kSecAttrAccessGroup as String] = CredentialsManager.uniqueKeychainAccessGroup()
        }
        return query
    }

    public final func getOMEMO2State(for jid: String) throws -> Data? {
        try loadOMEMO2State(for: jid, namespace: Self.omemo2StateNamespace)
    }

    /// Internal domain-only cutover source. Crypto consumers cannot use this
    /// retired item as an identity/session fallback.
    final func getRetiredOMEMO2StateForPolicyMigration(for jid: String) throws -> Data? {
        try loadOMEMO2State(for: jid, namespace: "state-v1")
    }

    private func loadOMEMO2State(for jid: String, namespace: String) throws -> Data? {
        var query = omemo2StateQuery(for: jid, namespace: namespace)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw OMEMO2KeychainError.operationFailed(status) }
        guard let data = result as? Data else { throw OMEMO2KeychainError.invalidValue }
        return data
    }

    public final func setOMEMO2State(_ data: Data, for jid: String) throws {
        let query = omemo2StateQuery(for: jid)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0.key] = $0.value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw OMEMO2KeychainError.operationFailed(status) }
    }

    final func scheduledOMEMO2PreviewKey(for jid: String, create: Bool) throws -> Data? {
        let namespace = Self.scheduledOMEMO2PreviewNamespace
        if let existing = try loadOMEMO2State(for: jid, namespace: namespace) { return existing }
        guard create else { return nil }
        var data = Data(count: 32)
        let randomStatus = data.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard randomStatus == errSecSuccess else { throw OMEMO2KeychainError.operationFailed(randomStatus) }
        var item = omemo2StateQuery(for: jid, namespace: namespace)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem { return try loadOMEMO2State(for: jid, namespace: namespace) }
        guard status == errSecSuccess else { throw OMEMO2KeychainError.operationFailed(status) }
        return data
    }

    public final func removeOMEMO2State(for jid: String) throws {
        // Account teardown revokes both generations, while routine reads and
        // writes remain exclusively in the native backend namespace.
        var firstFailure: OSStatus?
        for namespace in [Self.omemo2StateNamespace, "state-v1", Self.scheduledOMEMO2PreviewNamespace] {
            let status = SecItemDelete(omemo2StateQuery(for: jid, namespace: namespace) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound && firstFailure == nil {
                firstFailure = status
            }
        }
        if let firstFailure { throw OMEMO2KeychainError.operationFailed(firstFailure) }
    }

    public final func setPreKey(for jid: String, id preKeyId: Int, key: Data) {
        self.storeData(value: key, for: [jid, "\(preKeyId)", StoredKeyType.preKey.rawValue].prp())
    }
    
    public final func getPreKey(for jid: String, id preKeyId: Int) -> Data? {
        return loadData(for: [jid, "\(preKeyId)", StoredKeyType.preKey.rawValue].prp())
    }
    
    public final func removePreKey(for jid: String, id preKeyId: Int) {
        self.removeData(for:  [jid, "\(preKeyId)", StoredKeyType.preKey.rawValue].prp())
    }
    
    public final func setSignedPreKey(for jid: String, id spkId: Int, key: Data) {
        self.storeData(value: key, for: [jid, "\(spkId)", StoredKeyType.signedPreKey.rawValue].prp())
    }
    
    public final func getSignedPreKey(for jid: String, id spkId: Int) -> Data? {
        return loadData(for: [jid, "\(spkId)", StoredKeyType.signedPreKey.rawValue].prp())
    }
    
    public final func removeSignedPreKey(for jid: String, id spkId: Int) {
        self.removeData(for:  [jid, "\(spkId)", StoredKeyType.signedPreKey.rawValue].prp())
    }
    
    public final func setIdentityKey(for jid: String, publicKey: Data, privateKey: Data) {
        self.storeData(value: publicKey, for: [jid, StoredKeyType.identityKeyPublicKey.rawValue].prp())
        self.storeData(value: privateKey, for: [jid, StoredKeyType.identityKeyPrivateKey.rawValue].prp())
    }
    
    public final func getIdentityKeyPublicKey(for jid: String)  -> Data? {
        return loadData(for: [jid, StoredKeyType.identityKeyPublicKey.rawValue].prp())
    }
    
    public final func getIdentityKeyPrivateKey(for jid: String)  -> Data? {
        return loadData(for: [jid, StoredKeyType.identityKeyPrivateKey.rawValue].prp())
    }
    
    public final func removeIdentityKey(for jid: String) {
        self.removeData(for:  [jid, StoredKeyType.identityKeyPublicKey.rawValue].prp())
        self.removeData(for:  [jid, StoredKeyType.identityKeyPrivateKey.rawValue].prp())
    }
    
    public final func getRegistrationId(for jid: String) -> Int? {
        let key = [jid, "registrationId"].prp()
        return primaryKeychain().integer(forKey: key) ?? fallbackKeychain().integer(forKey: key) ?? loadTestInt(for: key)
    }
    
    public final func getDeviceId(for jid: String) -> Int? {
        let key = [jid, "deviceId"].prp()
        return primaryKeychain().integer(forKey: key) ?? fallbackKeychain().integer(forKey: key) ?? loadTestInt(for: key)
    }
    
    public final func setDeviceId(_ deviceId: Int, for jid: String) {
        let key = [jid, "deviceId"].prp()
        storeTestInt(deviceId, for: key)
        if !primaryKeychain().set(deviceId, forKey: key, withAccessibility: .always) {
            let didStoreFallback = fallbackKeychain().set(deviceId, forKey: key, withAccessibility: .always)
            if didStoreFallback {
                credentialsDebugLog("CredentialsManager: stored device id with fallback keychain service")
            } else {
                credentialsDebugLog("CredentialsManager: failed to store device id")
            }
        }
    }
    
    public final func setRegistrationId(_ registrationId: Int, for jid: String) {
        let key = [jid, "registrationId"].prp()
        storeTestInt(registrationId, for: key)
        if !primaryKeychain().set(registrationId, forKey: key, withAccessibility: .always) {
            let didStoreFallback = fallbackKeychain().set(registrationId, forKey: key, withAccessibility: .always)
            if didStoreFallback {
                credentialsDebugLog("CredentialsManager: stored registration id with fallback keychain service")
            } else {
                credentialsDebugLog("CredentialsManager: failed to store registration id")
            }
        }
    }
    
    public final func removeDeviceId(for jid: String) {
        let deviceIdKey = [jid, "deviceId"].prp()
        let registrationIdKey = [jid, "registrationId"].prp()
        primaryKeychain().removeObject(forKey: deviceIdKey)
        primaryKeychain().removeObject(forKey: registrationIdKey)
        fallbackKeychain().removeObject(forKey: deviceIdKey)
        fallbackKeychain().removeObject(forKey: registrationIdKey)
        removeTestInt(for: deviceIdKey)
        removeTestInt(for: registrationIdKey)
    }
    
    //END OMEMO
    
    public final func storeCertificate(_ data: CFData) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.set(data as Data, forKey: "yubiko_certificate", withAccessibility: .always)
    }
    
    public final func loadCertificate() -> CFData? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.data(forKey: "yubiko_certificate") as CFData?
    }
    
    public final func getSignature() -> String? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.string(forKey: "time_signature")
    }
    
    public final func getSignatureTimestamp() -> Double? {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.double(forKey: "time_signature_timestamp")
    }
    
//    public final func setSignature(_ signature: String, for timestamp: TimeInterval, deviceType: YUDeviceType) {
//        
//        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
//                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
//        _ = keychain.set(signature, forKey: "time_signature", withAccessibility: .always)
//        _ = keychain.set(timestamp, forKey: "time_signature_timestamp", withAccessibility: .always)
//        _ = keychain.set(deviceType.rawValue, forKey: "time_signature_device_type", withAccessibility: .always)
//    }
    
    
    
//    public final func getSignatureDeviceType() -> YUDeviceType? {
//        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
//                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
//        guard let raw = keychain.string(forKey: "time_signature_device_type"),
//              let out = YUDeviceType(rawValue: raw) else {
//                  return nil
//              }
//        return out
//        return nil
//    }
    
    public final func clearSignature()  {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.remove(forKey: "time_signature")
        keychain.remove(forKey: "time_signature_timestamp")
        keychain.remove(forKey: "time_signature_device_type")
        keychain.remove(forKey: "yubiko_certificate")
    }
    
    public final func clearPincodes() {
        do {
            try PasscodeCredentialStore.shared.clear()
        } catch {
            credentialsDebugLog("CredentialsManager: failed to clear passcode credentials")
        }
    }
    
    public final func isPincodeSetted() -> Bool {
        // The old Bool API is still used by settings and launch paths. An unavailable
        // Keychain must be interpreted as locked, never as an absent PIN.
        guard let state = try? PasscodeCredentialStore.shared.enrollmentState() else {
            return true
        }
        return state != .notEnrolled
    }
    
    public final func setPincode(_ value: String) {
        do {
            let existingLimit = try? PasscodeCredentialStore.shared.attemptLimit()
            try PasscodeCredentialStore.shared.enroll(value, attempts: existingLimit ?? 5)
        } catch {
            credentialsDebugLog("CredentialsManager: failed to enroll passcode")
        }
    }
    
    public final func setPasscodeAttemptsLeft(_ value: Int) {
        do {
            try PasscodeCredentialStore.shared.setAttemptLimit(value == 0 ? nil : value)
        } catch {
            credentialsDebugLog("CredentialsManager: failed to update passcode attempt limit")
        }
    }
    
    public final func getPasscodeAttemptsLeft() -> Int {
        // Zero also represents a fail-closed read error for legacy consumers.
        return (try? PasscodeCredentialStore.shared.remainingAttempts()) ?? 0
    }
    
    public final func getPincodeTimestamp() -> TimeInterval {
        let keychain = KeychainWrapper(
            serviceName: CredentialsManager.uniqueServiceName(),
            accessGroup: CredentialsManager.uniqueKeychainAccessGroup()
        )
        
        return keychain.double(forKey: "pincode_timestamp") ?? 0.0
    }
    
    public final func validatePincode(_ value: String) -> Bool {
        guard (try? PasscodeCredentialStore.shared.enrollmentState()) == .enrolled,
              (try? PasscodeCredentialStore.shared.verify(value)) == .matched else {
            return false
        }
        return true
    }
    
    public final func updatePincode(_ value: String) -> Bool {
        return validatePincode(value)
    }
    
    public final func updateOnlyPincodeTimestamp() {
        // Auto-Lock now records the scene's background time, not the last PIN entry.
    }
    
    typealias PushSecretData = PushCredentialRecord

    public final func storePushCredentials(node: String, jid: String, host: String, secret: String,
                                          service: String, jwt: String,
                                          keyEncoding: PushCredentialKeyEncoding = .utf8,
                                          grantRevision: String? = nil,
                                          httpArchive: PushHTTPArchiveGrant? = nil) throws {
        let record = PushCredentialRecord(host: host, secret: secret, jid: jid, service: service,
                                          jwt: jwt, keyEncoding: keyEncoding, grantRevision: grantRevision,
                                          httpArchive: httpArchive)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(record)
        guard let json = String(data: data, encoding: .utf8), writePushCredential(json, node: node) else {
            throw CredentialsError.pushStorageFailure
        }
        credentialsDebugLog("CredentialsManager: push credential stored hostPresent=\(host.isEmpty == false) servicePresent=\(service.isEmpty == false) httpArchivePresent=\(httpArchive != nil)")
    }

    /// Overridable transport boundary for deterministic storage-failure tests.
    func writePushCredential(_ json: String, node: String) -> Bool {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        return keychain.set(json, forKey: node, withAccessibility: .afterFirstUnlock)
    }

    public final func getPushCredentials(for node: String) throws -> PushSecretData {
        try Self.staticGetPushCredentials(for: node)
    }

    public final func removePushCredentials(for node: String) {
        let keychain = KeychainWrapper(serviceName: CredentialsManager.uniqueServiceName(),
                                       accessGroup: CredentialsManager.uniqueKeychainAccessGroup())
        keychain.removeObject(forKey: node)
        try? PushTokenInvalidationStore.live?.removeAll(node: node)
    }

    public static func staticGetPushCredentials(for node: String) throws -> PushSecretData {
        // Match SwiftKeychainWrapper's account/generic encoding while retaining OSStatus.
        // An inaccessible existing key must never be mistaken for a missing registration.
        let encoded = Data(node.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: uniqueServiceName(),
            kSecAttrAccessGroup as String: uniqueKeychainAccessGroup(),
            kSecAttrAccount as String: encoded,
            kSecAttrGeneric as String: encoded,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: kCFBooleanTrue as Any
        ]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { throw CredentialsError.itemNotFound }
        guard status == errSecSuccess, let data = value as? Data, data.count <= 512 * 1024 else {
            throw CredentialsError.pushStorageFailure
        }
        return try JSONDecoder().decode(PushCredentialRecord.self, from: data)
    }

}
