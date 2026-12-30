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
import RealmSwift
import RxSwift
import RxCocoa
import CocoaLumberjack
import SwiftKeychainWrapper
import Kingfisher
import XMPPFramework

enum AccountDeletionDiagnosticsEventName: String, Equatable {
    case started = "account_deletion_started"
    case finished = "account_deletion_finished"
    case failed = "account_deletion_failed"
}

enum AccountDeletionCleanupStage: String, Equatable {
    case preRealmCleanup
    case storageCleanup
    case postCleanup
}

enum AccountDeletionUIActionClosePolicy {
    static func closeSoftFlag(hard: Bool) -> Bool {
        !hard
    }
}

enum AccountDeletionCredentialCleanupPolicy {
    static func shouldClearApplicationLock(remainingStoredAccountCount: Int) -> Bool {
        remainingStoredAccountCount == 0
    }
}

/// The row is committed together with account removal. Its device-only receipt
/// prevents a restored database from authorizing deletion in another Keychain.
final class PendingAccountCredentialDeletion: Object {
    @Persisted(primaryKey: true) var jid: String
    @Persisted var receipt: String
    @Persisted var wasLastAccount: Bool
}

struct AccountCredentialDeletionJournal {
    enum Failure: Error { case accountChanged }
    let store: PasscodeSecretStorage

    private func key(_ jid: String) -> String { "account-deletion-v1:" + jid }

    func commit(in realm: Realm, jid: String, createdAt: Date, removeRows: () throws -> Void) throws {
        try realm.write {
            guard !jid.isEmpty, realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid)?.createdAt == createdAt
            else { throw Failure.accountChanged }
            try removeRows()
            guard realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid) == nil
            else { throw Failure.accountChanged }
            let pending = PendingAccountCredentialDeletion()
            pending.jid = jid
            pending.receipt = UUID().uuidString
            pending.wasLastAccount = realm.objects(AccountStorageItem.self).isEmpty
            try store.write(Data(pending.receipt.utf8), for: key(jid))
            realm.add(pending, update: .modified)
        }
    }

    /// The Realm write lock serializes validation with changes to account rows.
    /// On a protected-store error, keep both receipts and retry idempotently.
    func resume(in realm: Realm, removeCredentials: (String) throws -> Void, clearLock: () throws -> Void) throws {
        let pending = realm.objects(PendingAccountCredentialDeletion.self)
        guard !pending.isEmpty else { return }
        for jid in Array(pending.map({ $0.jid })) {
            try XabberOMEMO2Storage.withAccountDeletionLock(for: jid) {
                try realm.write {
                    guard let intent = realm.object(ofType: PendingAccountCredentialDeletion.self, forPrimaryKey: jid)
                    else { return }
                    defer { realm.delete(intent) }
                    guard UUID(uuidString: intent.receipt) != nil,
                          try store.read(key(jid)) == Data(intent.receipt.utf8) else { return }
                    if realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid) == nil {
                        try removeCredentials(jid)
                        XabberOMEMO2Storage.retireAccountStorage(for: jid)
                        if intent.wasLastAccount && AccountDeletionCredentialCleanupPolicy.shouldClearApplicationLock(
                            remainingStoredAccountCount: realm.objects(AccountStorageItem.self).count
                        ) {
                            try clearLock()
                        }
                    }
                    try store.remove(key(jid))
                }
            }
        }
    }
}

public enum AccountCreationResult: Equatable {
    case created
    case alreadyExists
    case blockedByPasscodeWipe
    case accountStoreUnavailable
}

enum AccountStorePresence: Equatable {
    case empty
    case hasAccounts
    case unavailable
}

struct AccountDeletionCleanupResult: Equatable {
    let jid: String
    let hard: Bool
    let succeeded: Bool
    let failedStage: AccountDeletionCleanupStage?
    let errorDescription: String?
    let storageInvokedOnMainThread: Bool?

    static func success(
        jid: String,
        hard: Bool,
        storageInvokedOnMainThread: Bool
    ) -> AccountDeletionCleanupResult {
        AccountDeletionCleanupResult(
            jid: jid,
            hard: hard,
            succeeded: true,
            failedStage: nil,
            errorDescription: nil,
            storageInvokedOnMainThread: storageInvokedOnMainThread
        )
    }

    static func failure(
        jid: String,
        hard: Bool,
        failedStage: AccountDeletionCleanupStage,
        error: Error,
        storageInvokedOnMainThread: Bool?
    ) -> AccountDeletionCleanupResult {
        AccountDeletionCleanupResult(
            jid: jid,
            hard: hard,
            succeeded: false,
            failedStage: failedStage,
            errorDescription: Self.errorDescription(from: error),
            storageInvokedOnMainThread: storageInvokedOnMainThread
        )
    }

    private static func errorDescription(from error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return error.localizedDescription
    }
}

struct AccountDeletionCleanupOperations {
    let preRealmCleanup: () throws -> Void
    let storageCleanup: () throws -> Void
    let postCleanup: () throws -> Void
}

final class AccountDeletionCleanupCoordinator {
    typealias Queue = (@escaping () -> Void) -> Void

    private static let defaultStorageQueue = DispatchQueue(
        label: "com.xabber.account-deletion.storage",
        qos: .userInitiated
    )

    private let storageQueue: Queue
    private let completionQueue: Queue

    init(
        storageQueue: @escaping Queue = { work in
            AccountDeletionCleanupCoordinator.defaultStorageQueue.async(execute: work)
        },
        completionQueue: @escaping Queue = { work in
            DispatchQueue.main.async(execute: work)
        }
    ) {
        self.storageQueue = storageQueue
        self.completionQueue = completionQueue
    }

    func runSynchronously(
        jid: String,
        hard: Bool,
        operations: AccountDeletionCleanupOperations
    ) -> AccountDeletionCleanupResult {
        do {
            try operations.preRealmCleanup()
        } catch {
            return .failure(
                jid: jid,
                hard: hard,
                failedStage: .preRealmCleanup,
                error: error,
                storageInvokedOnMainThread: nil
            )
        }

        let storageInvokedOnMainThread = Thread.isMainThread
        do {
            try operations.storageCleanup()
        } catch {
            return .failure(
                jid: jid,
                hard: hard,
                failedStage: .storageCleanup,
                error: error,
                storageInvokedOnMainThread: storageInvokedOnMainThread
            )
        }

        do {
            try operations.postCleanup()
        } catch {
            return .failure(
                jid: jid,
                hard: hard,
                failedStage: .postCleanup,
                error: error,
                storageInvokedOnMainThread: storageInvokedOnMainThread
            )
        }

        return .success(
            jid: jid,
            hard: hard,
            storageInvokedOnMainThread: storageInvokedOnMainThread
        )
    }

    func runAsync(
        jid: String,
        hard: Bool,
        operations: AccountDeletionCleanupOperations,
        completion: @escaping (AccountDeletionCleanupResult) -> Void
    ) {
        do {
            try operations.preRealmCleanup()
        } catch {
            completionQueue {
                completion(
                    .failure(
                        jid: jid,
                        hard: hard,
                        failedStage: .preRealmCleanup,
                        error: error,
                        storageInvokedOnMainThread: nil
                    )
                )
            }
            return
        }

        storageQueue { [completionQueue] in
            let storageInvokedOnMainThread = Thread.isMainThread
            do {
                try operations.storageCleanup()
            } catch {
                completionQueue {
                    completion(
                        .failure(
                            jid: jid,
                            hard: hard,
                            failedStage: .storageCleanup,
                            error: error,
                            storageInvokedOnMainThread: storageInvokedOnMainThread
                        )
                    )
                }
                return
            }

            completionQueue {
                do {
                    try operations.postCleanup()
                } catch {
                    completion(
                        .failure(
                            jid: jid,
                            hard: hard,
                            failedStage: .postCleanup,
                            error: error,
                            storageInvokedOnMainThread: storageInvokedOnMainThread
                        )
                    )
                    return
                }

                completion(
                    .success(
                        jid: jid,
                        hard: hard,
                        storageInvokedOnMainThread: storageInvokedOnMainThread
                    )
                )
            }
        }
    }
}

enum AccountDeletionStorageCleanupKind: Equatable {
    case account
    case vCards
    case messages
    case presence
    case deviceSessionCredentials
    case groupchats
    case recentChats
    case clientSynchronization
    case blocks
    case serverDiscovery
    case roster
    case messageDeletes
    case reliableDelivery
    case omemo
    case certificates
    case notifications
    case favorites
    case authenticatedKeyExchange
    case subscriptions
    case remainingAccountData

    static var defaultOrder: [AccountDeletionStorageCleanupKind] {
        AccountDeletionStorageCleanupStep.defaultSteps.map(\.kind)
    }
}

struct AccountDeletionStorageCleanupStep {
    let kind: AccountDeletionStorageCleanupKind
    let perform: (_ jid: String) throws -> Void

    static let defaultSteps: [AccountDeletionStorageCleanupStep] = [
        AccountDeletionStorageCleanupStep(kind: .account) {
            Account.remove(for: $0, commitTransaction: false)
            let realm = try WRealm.safe()
            realm.delete(realm.objects(AccountQuotaStorageItem.self).filter("jid == %@", $0))
        },
        AccountDeletionStorageCleanupStep(kind: .vCards) {
            VCardManager.remove(for: $0, commitTransaction: false)
            let realm = try WRealm.safe()
            // The roster-based cleanup does not include the account's own
            // profile when the account is absent from its contact list.
            if let profile = realm.object(ofType: vCardStorageItem.self, forPrimaryKey: $0) {
                realm.delete(profile)
            }
            realm.delete(realm.objects(AvatarStorageItem.self).filter("owner == %@", $0))
        },
        AccountDeletionStorageCleanupStep(kind: .messages) {
            MessageManager.remove(for: $0, commitTransaction: false)
            let realm = try WRealm.safe()
            realm.delete(realm.objects(MessageMediaAttachmentStorageItem.self).filter("owner == %@", $0))
            realm.delete(realm.objects(TemporaryMessageStanzaStorageItem.self).filter("owner == %@", $0))
            realm.delete(realm.objects(ChatLocalHistoryIndexStorageItem.self).filter("owner == %@", $0))
            realm.delete(realm.objects(XMPPMessageScheduleStorageItem.self).filter("owner == %@", $0))
        },
        AccountDeletionStorageCleanupStep(kind: .presence) {
            PresenceManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .deviceSessionCredentials) {
            XTokenManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .groupchats) {
            guard let realm = try? WRealm.safe() else { return }
            let owner = GroupStorageKey.bareJID($0)
            realm.delete(
                realm.objects(GroupPermissionStorageItem.self)
                    .filter("owner == %@", owner)
            )
            realm.delete(
                realm.objects(GroupPermissionSetStorageItem.self)
                    .filter("owner == %@", owner)
            )
            realm.delete(
                realm.objects(GroupMemberStorageItem.self)
                    .filter("owner == %@", owner)
            )
            realm.delete(
                realm.objects(GroupInviteStorageItem.self)
                    .filter("owner == %@", owner)
            )
            realm.delete(
                realm.objects(GroupSnapshotStorageItem.self)
                    .filter("owner == %@", owner)
            )
            realm.delete(
                realm.objects(GroupSelfMembershipStorageItem.self)
                    .filter("owner == %@", owner)
            )
        },
        AccountDeletionStorageCleanupStep(kind: .recentChats) {
            LastChats.remove(for: $0, commitTransaction: false)
            let realm = try WRealm.safe()
            realm.delete(realm.objects(ConversationArchiveCoverageStorageItem.self).filter("owner == %@", $0))
            realm.delete(realm.objects(RegularChatArchiveSyncStateStorageItem.self).filter("owner == %@", $0))
        },
        AccountDeletionStorageCleanupStep(kind: .clientSynchronization) {
            ClientSynchronizationManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .blocks) {
            BlockManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .serverDiscovery) {
            ServerDiscoManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .roster) {
            RosterManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .messageDeletes) {
            MessageDeleteManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .reliableDelivery) {
            ReliableMessageDeliveryManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .omemo) {
            try OmemoManager.removeAccountRows(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .certificates) {
            X509XMPPManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .notifications) {
            XMPPNotificationsManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .favorites) {
            XMPPFavoritesManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .authenticatedKeyExchange) {
            AuthenticatedKeyExchangeManager.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .subscriptions) {
            SubscribtionsManager.shared.remove(for: $0, commitTransaction: false)
        },
        AccountDeletionStorageCleanupStep(kind: .remainingAccountData) { owner in
            let realm = try WRealm.safe()
            // A scalar owner string is the local account JID throughout the
            // Realm schema. Keep this final sweep after manager-specific
            // teardown so newly added account tables cannot survive logout.
            for schema in realm.schema.objectSchema {
                guard !schema.isEmbedded,
                      let property = schema.properties.first(where: { $0.name == "owner" }),
                      property.type == .string,
                      !property.isArray, !property.isSet, !property.isMap else { continue }
                realm.delete(realm.dynamicObjects(schema.className).filter("owner == %@", owner))
            }
        }
    ]
}

struct AccountDeletionDiagnosticsEvent {
    let name: AccountDeletionDiagnosticsEventName
    let jid: String
    let hard: Bool
    let invokedOnMainThread: Bool
    let totalDurationMs: Int?
    let preRealmCleanupMs: Int?
    let realmWriteMs: Int?
    let postCleanupMs: Int?
    let succeeded: Bool?
    let failedStage: AccountDeletionCleanupStage?
    let storageInvokedOnMainThread: Bool?

    init(
        name: AccountDeletionDiagnosticsEventName,
        jid: String,
        hard: Bool,
        invokedOnMainThread: Bool,
        totalDurationMs: Int?,
        preRealmCleanupMs: Int?,
        realmWriteMs: Int?,
        postCleanupMs: Int?,
        succeeded: Bool? = nil,
        failedStage: AccountDeletionCleanupStage? = nil,
        storageInvokedOnMainThread: Bool? = nil
    ) {
        self.name = name
        self.jid = jid
        self.hard = hard
        self.invokedOnMainThread = invokedOnMainThread
        self.totalDurationMs = totalDurationMs
        self.preRealmCleanupMs = preRealmCleanupMs
        self.realmWriteMs = realmWriteMs
        self.postCleanupMs = postCleanupMs
        self.succeeded = succeeded
        self.failedStage = failedStage
        self.storageInvokedOnMainThread = storageInvokedOnMainThread
    }

    func diagnosticLine() -> String {
        ConnectionDiagnosticsLogger.line(
            event: name.rawValue,
            stream: .accountDelete,
            jid: jid,
            details: details
        )
    }

    func log() {
        ConnectionDiagnosticsLogger.log(
            event: name.rawValue,
            stream: .accountDelete,
            jid: jid,
            details: details
        )
    }

    private var details: [String: Any?] {
        [
            "failedStage": failedStage?.rawValue,
            "hard": hard,
            "invokedOnMainThread": invokedOnMainThread,
            "postCleanupMs": postCleanupMs,
            "preRealmCleanupMs": preRealmCleanupMs,
            "realmWriteMs": realmWriteMs,
            "storageInvokedOnMainThread": storageInvokedOnMainThread,
            "succeeded": succeeded,
            "totalDurationMs": totalDurationMs
        ]
    }
}

final class AccountDeletionDiagnosticsRecorder {
    typealias Clock = () -> TimeInterval
    typealias Sink = (AccountDeletionDiagnosticsEvent) -> Void

    static let live = AccountDeletionDiagnosticsRecorder(
        clock: { ProcessInfo.processInfo.systemUptime },
        sink: { $0.log() }
    )

    private let clock: Clock
    private let sink: Sink

    init(
        clock: @escaping Clock = { ProcessInfo.processInfo.systemUptime },
        sink: @escaping Sink = { $0.log() }
    ) {
        self.clock = clock
        self.sink = sink
    }

    func begin(
        jid: String,
        hard: Bool,
        invokedOnMainThread: Bool = Thread.isMainThread
    ) -> AccountDeletionDiagnosticsSession {
        let startedAt = now()
        emit(
            AccountDeletionDiagnosticsEvent(
                name: .started,
                jid: jid,
                hard: hard,
                invokedOnMainThread: invokedOnMainThread,
                totalDurationMs: nil,
                preRealmCleanupMs: nil,
                realmWriteMs: nil,
                postCleanupMs: nil
            )
        )
        return AccountDeletionDiagnosticsSession(
            recorder: self,
            jid: jid,
            hard: hard,
            invokedOnMainThread: invokedOnMainThread,
            startedAt: startedAt
        )
    }

    fileprivate func now() -> TimeInterval {
        clock()
    }

    fileprivate func emit(_ event: AccountDeletionDiagnosticsEvent) {
        sink(event)
    }
}

struct AccountDeletionDiagnosticsSession {
    private let recorder: AccountDeletionDiagnosticsRecorder
    private let jid: String
    private let hard: Bool
    private let invokedOnMainThread: Bool
    private let startedAt: TimeInterval

    private var lastStageAt: TimeInterval
    private var preRealmCleanupMs: Int?
    private var realmWriteMs: Int?
    private var storageInvokedOnMainThread: Bool?
    private var didFinish: Bool = false

    init(
        recorder: AccountDeletionDiagnosticsRecorder,
        jid: String,
        hard: Bool,
        invokedOnMainThread: Bool,
        startedAt: TimeInterval
    ) {
        self.recorder = recorder
        self.jid = jid
        self.hard = hard
        self.invokedOnMainThread = invokedOnMainThread
        self.startedAt = startedAt
        self.lastStageAt = startedAt
    }

    mutating func markPreRealmCleanupFinished() {
        guard !didFinish else { return }
        let now = recorder.now()
        preRealmCleanupMs = Self.milliseconds(from: now - lastStageAt)
        lastStageAt = now
    }

    mutating func markRealmWriteFinished(invokedOnMainThread: Bool = Thread.isMainThread) {
        guard !didFinish else { return }
        let now = recorder.now()
        realmWriteMs = Self.milliseconds(from: now - lastStageAt)
        storageInvokedOnMainThread = invokedOnMainThread
        lastStageAt = now
    }

    mutating func finish() {
        guard !didFinish else { return }
        didFinish = true
        let now = recorder.now()
        recorder.emit(
            AccountDeletionDiagnosticsEvent(
                name: .finished,
                jid: jid,
                hard: hard,
                invokedOnMainThread: invokedOnMainThread,
                totalDurationMs: Self.milliseconds(from: now - startedAt),
                preRealmCleanupMs: preRealmCleanupMs,
                realmWriteMs: realmWriteMs,
                postCleanupMs: Self.milliseconds(from: now - lastStageAt),
                succeeded: true,
                storageInvokedOnMainThread: storageInvokedOnMainThread
            )
        )
    }

    mutating func fail(stage: AccountDeletionCleanupStage) {
        guard !didFinish else { return }
        didFinish = true
        let now = recorder.now()
        recorder.emit(
            AccountDeletionDiagnosticsEvent(
                name: .failed,
                jid: jid,
                hard: hard,
                invokedOnMainThread: invokedOnMainThread,
                totalDurationMs: Self.milliseconds(from: now - startedAt),
                preRealmCleanupMs: preRealmCleanupMs,
                realmWriteMs: realmWriteMs,
                postCleanupMs: Self.milliseconds(from: now - lastStageAt),
                succeeded: false,
                failedStage: stage,
                storageInvokedOnMainThread: storageInvokedOnMainThread
            )
        )
    }

    private static func milliseconds(from seconds: TimeInterval) -> Int {
        Int((max(0, seconds) * 1000).rounded())
    }
}

private final class AccountDeletionDiagnosticsSessionBox {
    private let lock = NSLock()
    private var session: AccountDeletionDiagnosticsSession

    init(session: AccountDeletionDiagnosticsSession) {
        self.session = session
    }

    func markPreRealmCleanupFinished() {
        update { $0.markPreRealmCleanupFinished() }
    }

    func markRealmWriteFinished(invokedOnMainThread: Bool) {
        update { $0.markRealmWriteFinished(invokedOnMainThread: invokedOnMainThread) }
    }

    func finish() {
        update { $0.finish() }
    }

    func fail(stage: AccountDeletionCleanupStage) {
        update { $0.fail(stage: stage) }
    }

    private func update(_ body: (inout AccountDeletionDiagnosticsSession) -> Void) {
        lock.lock()
        body(&session)
        lock.unlock()
    }
}

/// Identity-free notification that the in-memory Account registry snapshot is
/// now different. It deliberately carries no object or userInfo: observers may
/// re-resolve their own scoped state, but the signal cannot disclose account
/// identity, credentials, service endpoints, tokens, or mutation details.
enum AccountManagerRegistryMutationSignal {
    static let notification = Notification.Name(
        "com.xabber.account-manager.registry-did-mutate"
    )

    static func publish(center: NotificationCenter = .default) {
        let post = {
            center.post(
                name: notification,
                object: nil,
                userInfo: nil
            )
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }
}

final class AccountManagerSnapshotStorage<Element> {
    private let lock = NSLock()
    private var elements: [Element]
    private let didMutate: () -> Void

    init(
        _ elements: [Element] = [],
        didMutate: @escaping () -> Void = {}
    ) {
        self.elements = elements
        self.didMutate = didMutate
    }

    func snapshot() -> [Element] {
        lock.lock()
        let result = elements
        lock.unlock()
        return result
    }

    func replace(with newElements: [Element]) {
        lock.lock()
        let displacedElements = elements
        elements = newElements
        lock.unlock()
        didMutate()

        // Account teardown may re-enter AccountManager.find(for:). Keep removed
        // accounts alive until after the registry lock has been released.
        withExtendedLifetime(displacedElements) {}
    }

    func append(_ element: Element) {
        lock.lock()
        elements.append(element)
        lock.unlock()
        didMutate()
    }

    @discardableResult
    func removeFirst(where predicate: (Element) -> Bool) -> Element? {
        lock.lock()
        let removedElement: Element?
        let didRemove: Bool
        if let index = elements.firstIndex(where: predicate) {
            removedElement = elements.remove(at: index)
            didRemove = true
        } else {
            removedElement = nil
            didRemove = false
        }
        lock.unlock()
        if didRemove {
            didMutate()
        }

        // Returning the removed element guarantees that its destruction, which
        // may re-enter AccountManager, happens after the lock is released.
        return removedElement
    }
}

public class AccountManager: NSObject {
    
    enum Pipeline {
        case short
        case full
    }

    struct BackgroundChatUpdateTaskItem {
        let owner: String
        let jid: String
        let conversationType: ClientSynchronizationManager.ConversationType
    }
    
    struct UserObserver {
        
        enum State {
            case none
            case startConnection
            case connect
            case auth
            case capsReceived([String])
            case dataLoaded
            case failure(String)
            case streamError(String)

            var diagnosticName: String {
                switch self {
                case .none: return "none"
                case .startConnection: return "startConnection"
                case .connect: return "connect"
                case .auth: return "auth"
                case .capsReceived: return "capsReceived"
                case .dataLoaded: return "dataLoaded"
                case .failure: return "failure"
                case .streamError: return "streamError"
                }
            }

            var isTerminalSignInState: Bool {
                switch self {
                case .capsReceived, .failure, .streamError:
                    return true
                case .none, .startConnection, .connect, .auth, .dataLoaded:
                    return false
                }
            }
        }
        
        let jid: String
        let state: State
        
    }
    
    static let defaultResource = "\(CommonConfigManager.shared.config.app_name.lowercased())-ios-\(String(describing: String(describing: UIDevice.current.identifierForVendor!).split(separator: "-").first!))"
    
    var newAccountJid: String = ""
    var newAccountObservable: BehaviorRelay<UserObserver> = BehaviorRelay(value: UserObserver(jid: "", state: .none))
    
    private let userStorage = AccountManagerSnapshotStorage<Account>(
        didMutate: { AccountManagerRegistryMutationSignal.publish() }
    )
    var users: [Account] {
        get { userStorage.snapshot() }
        set { userStorage.replace(with: newValue) }
    }
    var accountDeletionDiagnosticsRecorder: AccountDeletionDiagnosticsRecorder = .live
    
    var bag: DisposeBag = DisposeBag()
    var activeUsers: BehaviorRelay<Set<String>> = BehaviorRelay(value: Set<String>())
    
    var xmppBackgroundTasks: [XMPPBackgroundTask] = []

    var authenticatedUsers: BehaviorRelay<Set<String>> = BehaviorRelay(value: Set<String>())
    var connectingUsers: BehaviorRelay<Set<String>> = BehaviorRelay(value: Set<String>())
    
    var backgroundUpdateTask: UIBackgroundTaskIdentifier = UIBackgroundTaskIdentifier(rawValue: 0)
    
    private var backgroundChatUpdateTaskItem: BackgroundChatUpdateTaskItem? = nil
    
    var alreadyLoaded: Bool = false
    
    open class var shared: AccountManager {
        struct AccountManagerSingleton {
            static let instance = AccountManager()
        }
        return AccountManagerSingleton.instance
    }

    override init() {
        super.init()
        addObservers()
    }

    private func updateActiveUsers(_ transform: @escaping (inout Set<String>) -> Void) {
        let apply = {
            var value = self.activeUsers.value
            transform(&value)
            self.activeUsers.accept(value)
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func updateConnectingUsers(_ transform: @escaping (inout Set<String>) -> Void) {
        let apply = {
            var value = self.connectingUsers.value
            transform(&value)
            self.connectingUsers.accept(value)
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private func updateAuthenticatedUsers(_ transform: @escaping (inout Set<String>) -> Void) {
        let apply = {
            var value = self.authenticatedUsers.value
            transform(&value)
            self.authenticatedUsers.accept(value)
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
    
    private func addObservers() {
        NotificationCenter
            .default
            .addObserver(self,
                         selector: #selector(willEnterForeground),
                         name: UIApplication.willEnterForegroundNotification,
                         object: UIApplication.shared)

        NotificationCenter
            .default
            .addObserver(self,
                         selector: #selector(willEnterBackground),
                         name: UIApplication.didEnterBackgroundNotification,
                         object: UIApplication.shared)
    }
    
    public final func prepare() {
        
    }
    
    @objc
    private func willEnterForeground() {
        self.prepareForForeground()
//        let appDelegate = UIApplication.shared.delegate as? AppDelegate
//        appDelegate?.presentPasscodeOrRemoveBlurredScreen()
    }
    
    @objc
    private func willEnterBackground() {
        PushExtensionDiagnostics.log("event=host_background_begin accounts=\(self.users.count) logFile=\(PushExtensionDiagnostics.shared.fileURL.path)")
        self.prepareForBackground()
//        let appDelegate = UIApplication.shared.delegate as? AppDelegate
//        appDelegate?.addBlurredScreen()
        self.users.forEach {
            $0.disconnect(hard: true, cause: .backgroundSuspension)
        }
        XMPPUIActionManager.shared.close(disconnect: true)
        let primary = self.users.map { "\($0.jid):connected=\($0.xmppStream.isConnected),disconnected=\($0.xmppStream.isDisconnected)" }
        PushExtensionDiagnostics.log("event=host_background_streams primary=\(primary) uiConnected=\(XMPPUIActionManager.shared.stream.isConnected) uiDisconnected=\(XMPPUIActionManager.shared.stream.isDisconnected)")
    }
    
    private func removeObservers() {
        NotificationCenter.default.removeObserver(self)
    }
    
    var updatedChats: Set<String> = Set()
    
    func addUpdatedChat(jid: String, owner: String, conversationType: ClientSynchronizationManager.ConversationType) {
        self.updatedChats.insert([jid, owner, conversationType.rawValue].prp())
    }
    
    func checkIsChatUpdated(jid: String, owner: String, conversationType: ClientSynchronizationManager.ConversationType) -> Bool {
        return false//self.updatedChats.contains([jid, owner, conversationType.rawValue].prp())
    }
    
    func subscribe() {
        bag = DisposeBag()
        do {
            let realm = try WRealm.safe()
            Observable
                .collection(from: realm.objects(AccountStorageItem.self))
                .debounce(.seconds(1), scheduler: ConcurrentDispatchQueueScheduler(qos: .default))
                .subscribe(onNext: { (results) in
                    results.forEach {
                        let jid = $0.jid
                        if $0.enabled {
                            if !self.activeUsers.value.contains(jid) {
                                self.updateActiveUsers { value in
                                    value.insert(jid)
                                }
                            }
                        } else {
                            if self.activeUsers.value.contains(jid) {
                                self.updateActiveUsers { value in
                                    value.remove(jid)
                                }
                            }
                        }
                    }
                })
                .disposed(by: bag)
        } catch {
            DDLogDebug("cant create observer on account list")
        }
    }
    
    func emptyAccountsList() -> Bool {
        accountStorePresence() == .empty
    }

    func accountStorePresence(
        recoveringDeletions: Bool = false,
        openRealm: () throws -> Realm = { try WRealm.safe() }
    ) -> AccountStorePresence {
        if recoveringDeletions && Realm.Configuration.defaultConfiguration.readOnly { return .unavailable }
        do {
            let realm = try openRealm()
            if recoveringDeletions && realm.isInWriteTransaction { return .unavailable }
            if !realm.isInWriteTransaction {
                realm.refresh()
            }
            if recoveringDeletions { try resumeCredentialDeletions(in: realm) }
            return realm.objects(AccountStorageItem.self).isEmpty ? .empty : .hasAccounts
        } catch {
            DDLogError("AccountManager: account store unavailable")
            return .unavailable
        }
    }
    
    func load(_ autoConnect: Bool = true) {
        guard !PasscodeWipeCoordinator.shared.isPending else { return }
        do {
            let realm = try WRealm.safe()
            try resumeCredentialDeletions(in: realm)
            let jids = realm
                .objects(AccountStorageItem.self)
                .filter("enabled == %@", true)
                .toArray()
                .compactMap { return $0.jid }
            DDLogDebug("account manager load enabledCount=\(jids.count) autoConnect=\(autoConnect) existingUsers=\(self.users.count)")
            jids
                .forEach {
                    DDLogDebug("account manager load account jid=\($0) autoConnect=\(autoConnect) alreadyLoaded=\(self.find(for: $0) != nil)")
                    self.add(withJid: $0, autoConnect: autoConnect)
                }
        } catch {
            DDLogDebug("cant load accounts list from db")
        }
    }
    
    func find(for jid: String) -> Account? {
        return users.first(where: { $0.jid == jid })
    }
    
    // Creation writes the password before inserting its Realm row. Do not let a
    // previously queued logout commit in that gap, even for a disabled account.
    private let accountMutationLock = NSRecursiveLock()

    @discardableResult
    public final func create(
        jid: String,
        password: String,
        nickname: String?,
        isFromRegister: Bool
    ) -> AccountCreationResult {
        accountMutationLock.lock()
        defer { accountMutationLock.unlock() }
        guard !PasscodeWipeCoordinator.shared.isPending else {
            return .blockedByPasscodeWipe
        }
        guard !users.contains(where: { $0.jid == jid }) else {
            return .alreadyExists
        }

        // Finish a committed logout before writing credentials for another generation.
        guard accountStorePresence(recoveringDeletions: true) != .unavailable,
              CredentialsManager.shared.canWriteLoginCredentials(for: jid) else {
            return .accountStoreUnavailable
        }
        self.newAccountJid = jid
        SettingManager.shared.clear(for: jid)
        self.changeNewUserState(for: jid, to: .none)
        let uniqueServiceName = CredentialsManager.uniqueServiceName()
        let uniqueAccessGroup = CredentialsManager.uniqueKeychainAccessGroup()
        let keychain = KeychainWrapper(serviceName: uniqueServiceName,
                                       accessGroup: uniqueAccessGroup)

        _ = keychain.removeObject(forKey: jid)
        _ = keychain.removeObject(forKey: [jid, "token"].prp())
        
        let queue = DispatchQueue(
            label: "com.xabber.stream.\(UUID().uuidString)",
            qos: .userInitiated,
            attributes: [],//[.concurrent],
            autoreleaseFrequency: .workItem,
            target: nil
        )
        
        CredentialsManager.shared.setItem(for: jid, password: password)
        
        self.markAsConnecting(jid: jid)
        let newAccount = Account(jid: jid, queue: queue)
        self.userStorage.append(newAccount)
        newAccount.asyncConnect(trigger: .initialLoad)

        if let nickname = nickname {
            newAccount.username = nickname
        }
        newAccount.savePassword = true
        newAccount.useSecureConnection = true
        newAccount.resource = AccountManager.defaultResource
        newAccount.create()
        newAccount.isNewAccount = isFromRegister
        return .created
    }
    
    func reloadAccount(withJid jid: String, autoConnect: Bool = true) {
        guard !PasscodeWipeCoordinator.shared.isPending else { return }
        if let account = self.userStorage.removeFirst(where: { $0.jid == jid }) {
            account.disconnect(hard: true, cause: .intentionalShutdown)
        }
        self.add(withJid: jid, autoConnect: autoConnect)
    }
    
    func add(withJid jid: String, autoConnect: Bool = true) {
        guard !PasscodeWipeCoordinator.shared.isPending else { return }
        if find(for: jid) != nil {
            if autoConnect {
                find(for: jid)?.restore()
            }
            return
        }
        
        self.markAsConnecting(jid: jid)
        let queue = DispatchQueue(
            label: "com.xabber.stream.\(jid).\(UUID().uuidString)",
            qos: .userInitiated,
            attributes: [],//[.concurrent],
            autoreleaseFrequency: .workItem,
            target: nil
        )

        let newAccount = Account(jid: jid, queue: queue)
        self.userStorage.append(newAccount)
        if autoConnect {
            newAccount.asyncConnect(trigger: .addExistingAccount)
        }
        let jids = Set(self.users.compactMap { $0.jid })
        let connectingUsers = self.connectingUsers.value
        connectingUsers.forEach {
            jid in
            if !jids.contains(jid) {
                self.markAsConnected(jid: jid)
            }
        }
    }
    
    func isExist(jid: String) -> Bool {
        do {
            let realm = try WRealm.safe()
            if realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid) != nil {
                return false
            }
        } catch {
            DDLogDebug("cant get information about new user \(jid)")
        }
        return true
    }
    
    func enable(jid: String) {
        guard !PasscodeWipeCoordinator.shared.isPending else { return }
        add(withJid: jid)
        do {
            let realm = try WRealm.safe()
            try realm.write {
                realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid)?.enabled = true
            }
        } catch {
            DDLogDebug("AccountManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    func disable(jid: String) {
        PrimaryStreamManagementCheckpointStore.shared.invalidate(forOwner: jid)
        self.find(for: jid)?.disable()
        NotifyManager.shared.clearNotificationsFor(account: jid)
        do {
            _ = userStorage.removeFirst(where: { $0.jid == jid })
            let realm = try WRealm.safe()
            if let instance = realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid) {
                try realm.write {
                    instance.enabled = false
                    instance.node = ""
                    instance.service = ""
                }
            }
        } catch {
            DDLogDebug("AccountManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    @discardableResult
    func deleteAccount(by jid: String, hard: Bool = true) -> AccountDeletionCleanupResult {
        let diagnosticsSession = AccountDeletionDiagnosticsSessionBox(
            session: accountDeletionDiagnosticsRecorder.begin(jid: jid, hard: hard)
        )
        let result = AccountDeletionCleanupCoordinator().runSynchronously(
            jid: jid,
            hard: hard,
            operations: accountDeletionCleanupOperations(
                jid: jid,
                hard: hard,
                diagnosticsSession: diagnosticsSession
            )
        )
        finishAccountDeletion(result, diagnosticsSession: diagnosticsSession)
        return result
    }

    func deleteAccountAsync(
        by jid: String,
        hard: Bool = true,
        completion: @escaping (AccountDeletionCleanupResult) -> Void
    ) {
        let diagnosticsSession = AccountDeletionDiagnosticsSessionBox(
            session: accountDeletionDiagnosticsRecorder.begin(jid: jid, hard: hard)
        )
        AccountDeletionCleanupCoordinator().runAsync(
            jid: jid,
            hard: hard,
            operations: accountDeletionCleanupOperations(
                jid: jid,
                hard: hard,
                diagnosticsSession: diagnosticsSession
            )
        ) { [weak self] result in
            self?.finishAccountDeletion(result, diagnosticsSession: diagnosticsSession)
            completion(result)
        }
    }

    private func accountDeletionCleanupOperations(
        jid: String,
        hard: Bool,
        diagnosticsSession: AccountDeletionDiagnosticsSessionBox
    ) -> AccountDeletionCleanupOperations {
        var generation: Date?
        return AccountDeletionCleanupOperations(
            preRealmCleanup: {
                let realm = try WRealm.safe()
                realm.refresh()
                generation = realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid)?.createdAt
                guard generation != nil else {
                    try self.resumeCredentialDeletions(in: realm)
                    return
                }
                self.performPreRealmAccountDeletionCleanup(jid: jid, hard: hard)
                diagnosticsSession.markPreRealmCleanupFinished()
            },
            storageCleanup: {
                if let generation {
                    try self.performStorageAccountDeletionCleanup(jid: jid, createdAt: generation)
                }
                diagnosticsSession.markRealmWriteFinished(invokedOnMainThread: Thread.isMainThread)
            },
            postCleanup: {
                try self.performPostRealmAccountDeletionCleanup(jid: jid)
            }
        )
    }

    private func performPreRealmAccountDeletionCleanup(jid: String, hard: Bool) {
        self.find(for: jid)?.notifications.invalidatePendingNotificationPersistence()
        self.find(for: jid)?.presences.invalidatePendingPresencePersistence()
        if XMPPUIActionManager.shared.currentJid == jid {
            XMPPUIActionManager.shared.close(
                soft: AccountDeletionUIActionClosePolicy.closeSoftFlag(hard: hard),
                disconnect: true
            )
            XMPPUIActionManager.shared.currentJid = nil
        }
        self.xmppBackgroundTasks.filter { $0.jid == jid }.forEach {
            $0.disconnect()
            $0.endBackgroundUpdateTask()
        }
        self.find(for: jid)?.unsafeAction({ user, stream in
            user.devices.revoke(stream, uids: [user.devices.deviceId ?? ""])
            user.disconnect(hard: hard, cause: .accountDeletion)
        })
        changeNewUserState(for: jid, to: .none)
        NotifyManager.shared.clearNotificationsFor(account: jid)
        SettingManager.shared.clear(for: jid)
        APNSManager.shared.sendDeleteRequest(jid: jid, voip: false)
        APNSManager.shared.sendDeleteRequest(jid: jid, voip: true)
        self.find(for: jid)?.dropData()
        
        XabberAccountManager.shared.cancelAuthorizationForLogout(for: jid)
        XabberUploadManager.removeToken(for: jid)
        
        self.updateConnectingUsers { value in
            value.remove(jid)
        }
        
        CommonContactsMetadataManager.shared.clear(for: jid)
    }

    private var credentialDeletions: AccountCredentialDeletionJournal {
        AccountCredentialDeletionJournal(store: PasscodeKeychainStorage())
    }

    private func performStorageAccountDeletionCleanup(jid: String, createdAt: Date) throws {
        accountMutationLock.lock()
        defer { accountMutationLock.unlock() }
        let realm = try WRealm.safe()
        try credentialDeletions.commit(in: realm, jid: jid, createdAt: createdAt) {
            for step in AccountDeletionStorageCleanupStep.defaultSteps {
                try step.perform(jid)
            }
        }
    }

    private func resumeCredentialDeletions(in realm: Realm) throws {
        try credentialDeletions.resume(in: realm, removeCredentials: { jid in
            // Retry durable outboxes as well. A later login must not send jobs
            // left behind by a crash immediately after the Realm commit.
            try ScheduledMessageActionJournal.shared.invalidate(forOwner: jid)
            try ScheduledOMEMO2.removePreviews(owner: jid)
            try CallRecordingOutbox.discardForLogout(owner: jid)
            CallRecordingIndex.shared.remove(owner: jid)
            MiniAppOriginBindings().removeAccount(jid)
            SubscribtionsManager.removeUnboundSubscriptionOwners(for: jid)
            try CredentialsManager.shared.removeAccountCredentials(for: jid)
        }, clearLock: {
            try PasscodeCredentialStore.shared.clear()
            CredentialsManager.shared.clearSignature()
            SignatureManager.shared.clear()
            ApplicationStateManager.shared.clearApplicationBlockedState()
        })
    }

    private func performPostRealmAccountDeletionCleanup(jid: String) throws {
        let realm = try WRealm.safe()
        realm.refresh()
        guard realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid) == nil else {
            throw AccountCredentialDeletionJournal.Failure.accountChanged
        }
        removeAccountFromMemory(jid: jid)
        Task { @MainActor in ChatStickerCatalogue.shared.removeAccount(jid) }
        if let index = ApplicationStateManager.shared.expiredTokenAccountsList.firstIndex(where: { $0.jid == jid }) {
            ApplicationStateManager.shared.expiredTokenAccountsList.remove(at: index)
        }
        try resumeCredentialDeletions(in: realm)
        NotificationCenter.default.post(name: XabberAccountManager.authorizationDidChange,
            object: XabberAccountManager.shared, userInfo: ["jid": jid])
    }

    /// The terminal PIN path has no network prerequisite and never calls the
    /// normal per-account deletion pipeline. Its explicit wipe covers the whole installation.
    func prepareForPasscodeWipe(sendAttemptNotice: Bool = true) {
        precondition(Thread.isMainThread)
        bag = DisposeBag()
        NotifyManager.shared.clearPendingRoutesForPasscodeWipe()
        let loadedAccounts = users
        loadedAccounts.forEach { account in
            // Preserve the previous self-alert behavior without making local
            // deletion depend on Realm device rows or network completion.
            if sendAttemptNotice, !account.xmppStream.isDisconnected,
               let recipient = XMPPJID(string: account.jid) {
                let elementID = UUID().uuidString
                let message = XMPPMessage(
                    messageType: .chat,
                    to: recipient,
                    elementID: elementID,
                    child: nil
                )
                message.addOriginId(elementID)
                message.addBody(L10n.text(
                    "passcode__content__too_many_unlock_attempts_wipe_started",
                    fallback: "Too many unlock attempts. A local data wipe was started."
                ))
                message.addAttribute(withName: "from", stringValue: account.jid)
                account.unsafeAction { _, stream in stream.send(message) }
            }
            account.notifications.invalidatePendingNotificationPersistence()
            account.presences.invalidatePendingPresencePersistence()
            account.xmppStream.removeDelegate(account)
            account.disconnect(hard: true, cause: .accountDeletion)
        }
        xmppBackgroundTasks.forEach {
            $0.disconnect()
            $0.endBackgroundUpdateTask()
        }
        xmppBackgroundTasks.removeAll()
        userStorage.replace(with: [])
        activeUsers.accept([])
        authenticatedUsers.accept([])
        connectingUsers.accept([])
        newAccountJid = ""
        XMPPUIActionManager.shared.close(disconnect: true)
        XMPPUIActionManager.shared.currentJid = nil
    }

    private func removeAccountFromMemory(jid: String) {
        autoreleasepool { () -> Void in
            _ = userStorage.removeFirst(where: { $0.jid == jid })
        }
    }

    private func finishAccountDeletion(
        _ result: AccountDeletionCleanupResult,
        diagnosticsSession: AccountDeletionDiagnosticsSessionBox
    ) {
        if result.succeeded {
            diagnosticsSession.finish()
            return
        }

        if let failedStage = result.failedStage {
            diagnosticsSession.fail(stage: failedStage)
        }
        DDLogDebug("AccountManager: deleteAccount failed for \(result.jid) at \(result.failedStage?.rawValue ?? "unknown")")
//        ApplicationStateManager.shared.expiredTokenAccountsList.remove(jid)
    }
    
    func changeNewUserState(for jid: String, to state: UserObserver.State) {
        guard newAccountJid.isNotEmpty,
              jid == newAccountJid else {
            if newAccountJid.isNotEmpty || state.isTerminalSignInState {
                ConnectionDiagnosticsLogger.log(
                    event: "account_manager_new_user_state_ignored",
                    stream: .primary,
                    jid: jid,
                    details: [
                        "state": state.diagnosticName,
                        "activeNewAccountJid": newAccountJid.isEmpty ? "none" : newAccountJid
                    ]
                )
            }
            return
        }

        newAccountObservable.accept(UserObserver(jid: jid, state: state))
        if state.isTerminalSignInState {
            newAccountJid = ""
        }
    }
    
    final func markAsConnected(jid: String) {
        ConnectionDiagnosticsLogger.log(
            event: "account_manager_mark_connected_requested",
            stream: .primary,
            jid: jid,
            details: [
                "connectingContains": self.connectingUsers.value.contains(jid),
                "connectingCount": self.connectingUsers.value.count,
                "authenticatedContains": self.authenticatedUsers.value.contains(jid),
                "authenticatedCount": self.authenticatedUsers.value.count
            ]
        )
        self.updateConnectingUsers { value in
            let wasPresent = value.contains(jid)
            value.remove(jid)
            ConnectionDiagnosticsLogger.log(
                event: "account_manager_mark_connected",
                stream: .primary,
                jid: jid,
                details: [
                    "set": "connectingUsers",
                    "wasPresent": wasPresent,
                    "isPresent": value.contains(jid),
                    "count": value.count
                ]
            )
        }
    }

    final func markAsNotConnecting(
        jid: String,
        reason: String,
        clearAuthentication: Bool = false
    ) {
        ConnectionDiagnosticsLogger.log(
            event: "account_manager_mark_not_connecting_requested",
            stream: .primary,
            jid: jid,
            details: [
                "reason": reason,
                "clearAuthentication": clearAuthentication,
                "connectingContains": self.connectingUsers.value.contains(jid),
                "connectingCount": self.connectingUsers.value.count,
                "authenticatedContains": self.authenticatedUsers.value.contains(jid),
                "authenticatedCount": self.authenticatedUsers.value.count
            ]
        )
        self.updateConnectingUsers { value in
            let wasPresent = value.contains(jid)
            value.remove(jid)
            ConnectionDiagnosticsLogger.log(
                event: "account_manager_mark_not_connecting",
                stream: .primary,
                jid: jid,
                details: [
                    "set": "connectingUsers",
                    "reason": reason,
                    "wasPresent": wasPresent,
                    "isPresent": value.contains(jid),
                    "count": value.count
                ]
            )
        }
        guard clearAuthentication else { return }
        self.updateAuthenticatedUsers { value in
            let wasPresent = value.contains(jid)
            value.remove(jid)
            ConnectionDiagnosticsLogger.log(
                event: "account_manager_mark_not_connecting",
                stream: .primary,
                jid: jid,
                details: [
                    "set": "authenticatedUsers",
                    "reason": reason,
                    "wasPresent": wasPresent,
                    "isPresent": value.contains(jid),
                    "count": value.count
                ]
            )
        }
    }
    
    final func markAsAuthencticated(jid: String) {
        ConnectionDiagnosticsLogger.log(
            event: "account_manager_mark_authenticated_requested",
            stream: .primary,
            jid: jid,
            details: [
                "connectingContains": self.connectingUsers.value.contains(jid),
                "connectingCount": self.connectingUsers.value.count,
                "authenticatedContains": self.authenticatedUsers.value.contains(jid),
                "authenticatedCount": self.authenticatedUsers.value.count
            ]
        )
        self.updateAuthenticatedUsers { value in
            let wasPresent = value.contains(jid)
            value.remove(jid)
            ConnectionDiagnosticsLogger.log(
                event: "account_manager_mark_authenticated",
                stream: .primary,
                jid: jid,
                details: [
                    "set": "authenticatedUsers",
                    "wasPresent": wasPresent,
                    "isPresent": value.contains(jid),
                    "count": value.count
                ]
            )
        }
    }
    
    final func markAsConnecting(jid: String) {
        ConnectionDiagnosticsLogger.log(
            event: "account_manager_mark_connecting_requested",
            stream: .primary,
            jid: jid,
            details: [
                "connectingContains": self.connectingUsers.value.contains(jid),
                "connectingCount": self.connectingUsers.value.count,
                "authenticatedContains": self.authenticatedUsers.value.contains(jid),
                "authenticatedCount": self.authenticatedUsers.value.count
            ]
        )
        self.updateConnectingUsers { value in
            let wasPresent = value.contains(jid)
            value.insert(jid)
            ConnectionDiagnosticsLogger.log(
                event: "account_manager_mark_connecting",
                stream: .primary,
                jid: jid,
                details: [
                    "set": "connectingUsers",
                    "wasPresent": wasPresent,
                    "isPresent": value.contains(jid),
                    "count": value.count
                ]
            )
        }
        self.updateAuthenticatedUsers { value in
            let wasPresent = value.contains(jid)
            value.insert(jid)
            ConnectionDiagnosticsLogger.log(
                event: "account_manager_mark_connecting",
                stream: .primary,
                jid: jid,
                details: [
                    "set": "authenticatedUsers",
                    "wasPresent": wasPresent,
                    "isPresent": value.contains(jid),
                    "count": value.count
                ]
            )
        }
    }
    
    final func prepareForForeground() {
        self.users.forEach {
            $0.connectionResilience.setForegroundActive(true)
            $0.action { account, stream in
                account.omemo.performOMEMO2KeyMaintenance(stream, force: true)
            }
        }
        load()
    }
    
    final func prepareForBackground() {
        self.users.forEach {
            $0.connectionResilience.setForegroundActive(false)
        }
        NotifyManager.shared.clearConversationNotifications()
        NotifyManager.shared.setLastChats(displayed: false)
    }
    
    public final func tokenCounterIsIncorrect(jid: String) {
        
    }
    
    public final func tokenRevoked(jid: String) {
        
    }
}
