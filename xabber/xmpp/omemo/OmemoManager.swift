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
import XMPPFramework
import RealmSwift
import RxSwift
import SwiftKeychainWrapper

struct OMEMO2BundleRequest: Equatable {
    let jid: String
    let deviceID: Int
    let generation: UInt64
    let isOwnLocalDevice: Bool
}

open class OmemoManager: AbstractXMPPManager {
    override func namespaces() -> [String] {
        return [
            OmemoManager.xmlns,
            [NodeType.device.rawValue, "notify"].joined(separator: "+"),
            [NodeType.bundle.rawValue, "notify"].joined(separator: "+"),
//            [NodeType.update.rawValue, "notify"].joined(separator: "+")
        ]
    }

    override func getPrimaryNamespace() -> String {
        return namespaces().first!
    }
    
    static let xmlns: String = "urn:xmpp:omemo:2"
    static let signalPreKeysMaxVal: UInt32 = 16777215
    static let signedPreKeyRotationPeriod: TimeInterval = 604800
    static let omemo2MaintenanceCheckInterval: TimeInterval = 60
    static let omemo2PublicationRetryInterval: TimeInterval = 60
    static let omemo2PublicationIQTimeout: TimeInterval = 120
    
//    public var deviceId: UInt32!
    
    internal var shouldPublicate: Bool = false
    
    internal var deviceName: String = [[UIDevice.modelName, ","].joined(),  "iOS", UIDevice.current.systemVersion].joined(separator: " ")
    
    private var localOMEMO2Prepared: Bool
    internal var isOmemoPrepared: Bool {
        get {
            omemo2MaintenanceLock.lock()
            defer { omemo2MaintenanceLock.unlock() }
            return localOMEMO2Prepared && (!usesServerManagedOMEMO2Nodes || isManagedDevicesReady)
        }
        set {
            omemo2MaintenanceLock.lock()
            localOMEMO2Prepared = newValue
            omemo2MaintenanceLock.unlock()
        }
    }
    
    internal var omemo2Storage: XabberOMEMO2Storage?
    private let omemo2CleanupInitializationLock = NSLock()
    private var omemo2CleanupCoordinator: OMEMO2PreKeyCleanupCoordinator?
    internal var omemo2PreKeyCleanup: OMEMO2PreKeyCleanupCoordinator {
        omemo2CleanupInitializationLock.lock()
        defer { omemo2CleanupInitializationLock.unlock() }
        if let omemo2CleanupCoordinator { return omemo2CleanupCoordinator }
        let coordinator = OMEMO2PreKeyCleanupCoordinator(
            consumedIDs: { [weak self] in
                guard let storage = self?.omemo2Storage else { return [] }
                return try storage.consumedPreKeyIDs()
            }, removeConsumed: { [weak self] ids in
                guard let storage = self?.omemo2Storage else { throw OMEMO2StorageError.stateUnavailable }
                try storage.removeConsumedPreKeys(ids: ids)
            })
        omemo2CleanupCoordinator = coordinator
        return coordinator
    }
    internal let omemo2OutgoingProofLock = NSLock()
    internal var omemo2OutgoingProofs: [Data: OMEMO2OutgoingTransportProof] = [:]
    internal var omemo2OutgoingProofReservations = Set<UUID>()
    internal var omemo2OutgoingTransmitted: [String: [[Data]]] = [:]
    internal var omemo2OutgoingQueued: [ObjectIdentifier: OMEMO2QueuedTransportAttempt] = [:]
    internal var omemo2ControlSender: ((XMPPMessage) -> Void)?
    internal var omemo2FreshBundleRequester: ((String, Int, String) -> Void)?
    internal var omemo2FreshBundleRequests: [OMEMO2PeerAddress: OMEMO2FreshBundleRequest] = [:]
    internal var omemo2MissingSessionCandidates: [OMEMO2PeerAddress: Date] = [:]
    let inboundQueue = DispatchQueue(label: "com.xabber.omemo.inbound", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let inboundKey = DispatchSpecificKey<Void>()
    private var deviceListRequests: [String: OMEMO2DeviceListRequest] = [:]
    var omemo2DeviceListRequests: [String: OMEMO2DeviceListRequest] {
        omemo2BundleRequestLock.withLock { deviceListRequests }
    }

    // Requests can originate on the UI action stream or the account queue.
    // Keep this lock local to bookkeeping, outside Realm and transport calls.
    func withDeviceListRequests<T>(_ body: (inout [String: OMEMO2DeviceListRequest]) -> T) -> T {
        omemo2BundleRequestLock.withLock { body(&deviceListRequests) }
    }

    private let omemo2BundleRequestLock = NSLock()
    private var omemo2BundleRequestStorage: [String: OMEMO2BundleRequest] = [:]
    private var omemo2BundleRequestStartedAt: [String: Date] = [:]
    private var omemo2BundleRequestTimeouts: [String: DispatchWorkItem] = [:]
    private var omemo2BundleForcedRequestIDs = Set<String>()
    private var omemo2BundleProjectingRequestIDs = Set<String>()
    private static let maximumOrdinaryBundleRequests = 256
    internal var omemo2BundleRequests: [String: OMEMO2BundleRequest] {
        omemo2BundleRequestLock.lock()
        defer { omemo2BundleRequestLock.unlock() }
        return omemo2BundleRequestStorage
    }
    private var omemo2BundleRequestGeneration: UInt64 = 0
    private var omemo2BundlePEPGeneration: UInt64 = 0
    internal var omemo2DeviceListRequester: ((String) -> Void)?
    internal var omemo2FreshDeviceIDGenerator: (() -> Int)?
    internal weak var omemo2RegistrationStream: XMPPStream?
    internal var omemo2FreshRegistrationPending = false
    internal let omemo2ManagedDevicesPublication = OMEMO2ManagedDevicesPublication()
    internal var omemo2BundlePublications: [String: Data] = [:]
    internal var omemo2BundlePublicationStartedAt: [String: Date] = [:]
    internal var omemo2PublicationReconfigured = false
    internal var omemo2BundleConfigurationRequestID: String?
    internal var omemo2BundleConfigurationStartedAt: Date?
    internal var omemo2PublicationRetryAt: Date?
    internal var omemo2MaintenanceNow: () -> Date = Date.init
    internal var omemo2LastMaintenanceAt: Date?
    internal let omemo2MaintenanceLock = NSRecursiveLock()
    internal weak var omemo2MaintenancePublicationStream: XMPPStream?
    internal var omemo2MaintenanceScheduler: ((TimeInterval, DispatchWorkItem) -> Void)?
    internal var omemo2MaintenanceWorkItem: DispatchWorkItem?
    internal var omemo2MaintenanceWorkDeadline: Date?
    internal var omemo2MaintenanceWorkID: UUID?

    internal var localStore: XabberAxolotlStorage
    
    private var refreshRequested = false
    var isRefreshRequest: Bool {
        get { omemo2BundleRequestLock.withLock { refreshRequested } }
        set { omemo2BundleRequestLock.withLock { refreshRequested = newValue } }
    }

    func takeRefreshRequest() -> Bool {
        omemo2BundleRequestLock.withLock {
            defer { refreshRequested = false }
            return refreshRequested
        }
    }
    
//    internal var preKeys: [PreKeyStoreItem] = []
    
    override init(withOwner owner: String) {
        self.omemo2Storage = try? XabberOMEMO2Storage(owner: owner)
        self.localStore = XabberAxolotlStorage(withOwner: owner)
        self.localOMEMO2Prepared = (try? self.omemo2Storage?.validatedLocalDeviceID()) != nil
        super.init(withOwner: owner)
        inboundQueue.setSpecific(key: inboundKey, value: ())
    }
    
    override func onStreamPrepared(_ stream: XMPPStream) {
        if stream.isDisconnected {
            return
        }
        // Extension preparation follows initial presence and may run after
        // complete PEP bundles have already queued their cache projection.
        resetBundleRequestOwnership(invalidatePEP: false)
        beginOMEMO2Registration(stream)
    }

    override func clearSession() {
        omemo2MaintenanceLock.lock()
        resetManagedDevicesPublication()
        omemo2MaintenanceLock.unlock()
        super.clearSession()
        resetBundleRequestOwnership(invalidatePEP: true)
    }

    private func resetBundleRequestOwnership(invalidatePEP: Bool) {
        omemo2BundleRequestLock.lock()
        let ids = Array(omemo2BundleRequestStorage.keys)
            + (invalidatePEP ? Array(deviceListRequests.keys) : [])
        if invalidatePEP { deviceListRequests.removeAll() }
        for timeout in omemo2BundleRequestTimeouts.values { timeout.cancel() }
        omemo2BundleRequestStorage.removeAll()
        omemo2BundleRequestStartedAt.removeAll()
        omemo2BundleRequestTimeouts.removeAll()
        omemo2BundleForcedRequestIDs.removeAll()
        omemo2BundleProjectingRequestIDs.removeAll()
        omemo2BundleRequestGeneration &+= 1
        if invalidatePEP { omemo2BundlePEPGeneration &+= 1 }
        omemo2BundleRequestLock.unlock()
        // SynchronizedArray enters its own queue. Never enter that queue,
        // transport, Realm or protected storage while holding this lock.
        for id in ids { queryIds.remove(id) }
    }

    internal func beginOMEMO2Registration(_ stream: XMPPStream) {
        omemo2RegistrationStream = stream
        if usesServerManagedOMEMO2Nodes {
            beginManagedDevicesRegistration(on: stream)
            return
        }
        do {
            if let existingID = try existingOMEMO2DeviceID() {
                omemo2FreshRegistrationPending = false
                configureLocal(stream, for: existingID)
            } else {
                isOmemoPrepared = false
                guard isOwnOMEMOEnabled else { return }
                // Even a known persisted snapshot can predate a fresh installation.
                // No SID, identity or prekey is committed before this current fetch.
                omemo2FreshRegistrationPending = true
                getContactDevices(stream, jid: owner, force: true)
            }
        } catch {
            self.isOmemoPrepared = false
            DDLogDebug("OMEMO2 state could not be prepared")
        }
    }
    
    public final func configureLocal(_ stream: XMPPStream, for deviceId: Int) {
        omemo2MaintenanceLock.lock()
        var maintenanceLocked = true
        defer { if maintenanceLocked { omemo2MaintenanceLock.unlock() } }
        do {
            if usesServerManagedOMEMO2Nodes && !consumeManagedDevicesSetup(on: stream, localSID: deviceId) {
                beginManagedDevicesRegistration(on: stream)
                return
            }
            guard try existingOMEMO2DeviceID() != nil else {
                beginOMEMO2Registration(stream)
                return
            }
            omemo2RegistrationStream = stream
            let realm = try WRealm.safe()
            let collection = realm.objects(SignalDeviceStorageItem.self).filter("owner == %@", self.owner)
            try realm.write {
                collection.forEach {
                    $0.freshlyUpdated = false
                }
            }
            guard let storage = self.omemo2Storage else { throw OMEMO2StorageError.stateUnavailable }
            let bundle = try storage.localBundle()
            guard bundle.deviceID == deviceId else { throw OMEMO2StorageError.invalidDeviceID }
            try self.localStore.bindExistingDevice(deviceID: bundle.deviceID)
            let managed = usesServerManagedOMEMO2Nodes
            _ = try storage.prepare(deviceID: bundle.deviceID, isCurrent: { [weak self, weak stream] in
                guard managed else { return true }
                guard let self, let stream else { return false }
                return self.managedDevicesSetupStateIsCurrent(on: stream)
            })
            if managed { self.reconcileLocalOMEMO2Metadata() }
            else { _ = try self.ensureOMEMO2Prepared(attemptPublication: false) }
            if managed {
                guard managedDevicesSetupStateIsCurrent(on: stream) else { throw OMEMO2StorageError.staleRegistration }
                omemo2ManagedDevicesPublication.setupAuthorization = nil
            }
            // The server device-registration mirror follows committed native
            // state, including a fresh cutover from an earlier device ID.
            if CredentialsManager.shared.getDeviceId(for: owner) != deviceId {
                CredentialsManager.shared.setDeviceId(deviceId, for: owner)
            }
            self.isOmemoPrepared = true
            if !usesServerManagedOMEMO2Nodes { self.resetManagedDevicesPublication() }
            self.omemo2PublicationReconfigured = false
            for requestID in self.omemo2BundlePublications.keys { self.queryIds.remove(requestID) }
            self.omemo2BundlePublications.removeAll()
            self.omemo2BundlePublicationStartedAt.removeAll()
            if let requestID = self.omemo2BundleConfigurationRequestID { self.queryIds.remove(requestID) }
            self.omemo2BundleConfigurationRequestID = nil
            self.omemo2BundleConfigurationStartedAt = nil
            self.omemo2PublicationRetryAt = nil
            self.omemo2MaintenanceWorkItem?.cancel()
            self.omemo2MaintenanceWorkItem = nil
            self.omemo2MaintenanceWorkDeadline = nil
            self.omemo2MaintenanceWorkID = nil
            self.shouldPublicate = true
            if usesServerManagedOMEMO2Nodes { try self.publicateOwnDevice(stream, createNode: false) }
            else { self.updateMyDevice(stream) }
            // Control preparation enters sessionQueue before acquiring this
            // lock. Preserve that order when registration finishes.
            omemo2MaintenanceLock.unlock()
            maintenanceLocked = false
            if isOwnOMEMOEnabled, stream.isAuthenticated {
                omemo2PreKeyCleanup.retryEligibleCleanup()
            }
            if !usesServerManagedOMEMO2Nodes {
                self.flushOMEMO2Controls()
                AccountManager.shared.find(for: self.owner)?.trustSharingManager.publicOwnTrustedDevices(publisherDeviceId: String(deviceId))
            }
        } catch {
            self.isOmemoPrepared = false
            DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
        }
    }

    /// A stored protected SID or an existing migration credential is never
    /// regenerated as part of registration or a PEP collision check.
    private func existingOMEMO2DeviceID() throws -> Int? {
        guard let storage = omemo2Storage, storage.owner == owner else { throw OMEMO2StorageError.stateUnavailable }
        do { return try storage.validatedLocalDeviceID() }
        catch OMEMO2StorageError.stateUnavailable {
            let realm = try WRealm.safe()
            guard realm.objects(SignalIdentityStorageItem.self)
                .filter("owner == %@ AND jid == %@ AND cryptoBackend == %@", owner, owner, XabberOMEMO2Storage.backend).isEmpty else {
                throw OMEMO2StorageError.stateUnavailable
            }
            return nil
        }
    }
    
    internal func checkInfo() {
        if let account = AccountManager.shared.find(for: owner),
           account.deferWorkUntilStartupSynchronizationCompletes(
            key: "omemo.check-info",
            work: { user, _ in user.omemo.checkInfo() }
           ) { return }
        // XMPP session registration and OMEMO SID creation may complete in
        // either order, and a server list may omit the current omemo-id.
        reconcileLocalOMEMO2Metadata()
        AccountManager.shared.find(for: self.owner)?.action({ user, stream in
            user.omemo.getContactBundle(stream, jid: self.owner, deviceId: self.localStore.localDeviceId())
        })
    }
 
    public final func prepareSecretChat(wit jid: String, success: (() -> Void)?, fail: (() -> Void)?) {
        XMPPUIActionManager.shared.performRequest(owner: self.owner) { stream, _ in
            self.getContactDevices(stream, jid: jid, force: true, requestBundles: true)
        } fail: {
            AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                user.omemo.getContactDevices(stream, jid: jid, force: true, requestBundles: true)
            })
        }
    }
    
    public final func initChat(jid: String) {
        do {
            let realm = try WRealm.safe()
            if realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: self.owner, conversationType: .omemo)) == nil {

                let instance = LastChatsStorageItem()
                instance.owner = self.owner
                instance.jid = jid
                instance.conversationType = .omemo
                instance.messageDate = Date()
                instance.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: self.owner, conversationType: .omemo)
                instance.isFreshNotEmptyEncryptedChat = true
                instance.rosterItem = realm.object(ofType: RosterStorageItem.self, forPrimaryKey: RosterStorageItem.genPrimary(jid: jid, owner: self.owner))
                
                try realm.write {
                    realm.add(instance, update: .modified)
                }
            }
            XMPPUIActionManager.shared.performRequest(owner: self.owner) { stream, _ in
                AccountManager.shared.find(for: self.owner)?.omemo.getContactDevices(stream, jid: jid, requestBundles: true)
            } fail: {
                AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                    user.omemo.getContactDevices(stream, jid: jid, requestBundles: true)
                })
            }

        } catch {
            DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    /// Avoid taking the maintenance or session lock for unrelated IQs.
    /// Ownership is advisory here. The worker revalidates the original
    /// request, sender and authentication before applying the response.
    func enqueue(_ iq: XMPPIQ, on stream: XMPPStream) -> Bool {
        guard iq.iqType == .result || iq.iqType == .error,
              let id = iq.elementID, queryIds.contains(id) else { return false }
        let copy = XMPPIQ(from: iq.copy() as! DDXMLElement)
        enqueueInbound { manager in
            guard manager.queryIds.contains(id) else { return }
            _ = manager.read(withIQ: copy, on: stream, finishInline: true)
        }
        return true
    }

    func enqueueHeadline(_ message: XMPPMessage) -> Bool {
        guard message.from?.bare != nil,
              let event = message.element(forName: "event", xmlns: OMEMO2DeviceListCodec.event),
              event.children?.contains(where: { child in
                  guard let element = child as? DDXMLElement,
                        let node = element.attributeStringValue(forName: "node") else { return false }
                  switch element.localName {
                  case "items": return node == NodeType.device.rawValue || node == NodeType.bundle.rawValue || node == NodeType.update.rawValue
                  case "purge", "delete": return node == NodeType.device.rawValue
                  default: return false
                  }
              }) == true else { return false }
        let copy = XMPPMessage(from: message.copy() as! DDXMLElement)
        enqueueInbound { manager in
            if manager.onContactDeviceListReceiveHeadline(copy) { return }
            if manager.onContactDeviceReceiveHeadline(copy) { return }
            _ = manager.onEncryptionUpdateReceiveHeadline(copy)
        }
        return true
    }

    private func enqueueInbound(_ work: @escaping (OmemoManager) -> Void) {
        let session = omemo2BundleRequestLock.withLock { omemo2BundlePEPGeneration }
        inboundQueue.async { [weak self] in
            guard let self, self.omemo2BundleRequestLock.withLock({ self.omemo2BundlePEPGeneration == session }) else { return }
            work(self)
        }
    }

    // The stream worker already owns the detached XML. Finish the projection
    // before consuming the next IQ or PEP for the same device.
    private func projectBundle(_ work: @escaping () -> Void) {
        if DispatchQueue.getSpecific(key: inboundKey) != nil { work() }
        else { RunLoop.main.perform { work() } }
    }

    internal func read(withIQ iq: XMPPIQ, on stream: XMPPStream, finishInline: Bool = false) -> Bool {
        if handleManagedDevicesPublicationReply(iq, on: stream, finishInline: finishInline) { return true }
        if onOMEMO2PublicationResult(iq, on: stream) { return true }
        return read(withIQ: iq)
    }

    override func read(withIQ iq: XMPPIQ) -> Bool {
        switch true {
        case handleOMEMO2FreshBundleResponse(iq): return true
        case onOMEMO2PublicationResult(iq): return true
        case onContactDeviceListErrorReceive(iq): return true
        case onContactDeviceListReceive(iq): return true
        case onContactBundleErrorReceive(iq): return true
        case onContactBundleReceive(iq): return true
        default: return false
        }
    }
    
    public final func prepareStanzaContent(message: String, date: Date, jid: String, additionalContent: [DDXMLElement], ignoreTimeSignature: Bool) -> String? {
        
        let envelope = DDXMLElement(name: "envelope", xmlns: "urn:xmpp:sce:1")
        let content = DDXMLElement(name: "content", xmlns: "urn:xmpp:sce:1")
        let body = DDXMLElement(name: "body", xmlns: "jabber:client")
        body.stringValue = message
        envelope.addChild(content)
        additionalContent.forEach { content.addChild($0) }
        if !ignoreTimeSignature {
            if let signature = SignatureManager.shared.signatureElement {
                content.addChild(signature)
            }
        }
        content.addChild(body)
        let from = DDXMLElement(name: "from", xmlns: "urn:xmpp:sce:1")
        from.addAttribute(withName: "jid", stringValue: self.owner)
        let to = DDXMLElement(name: "to", xmlns: "urn:xmpp:sce:1")
        to.addAttribute(withName: "jid", stringValue: jid)
        let time = DDXMLElement(name: "time", xmlns: "urn:xmpp:sce:1")
        // Queue creation time is not encryption time. The final writer refreshes
        // this again immediately before producing new ciphertext.
        time.addAttribute(withName: "stamp", stringValue: Date().XMPPFormattedDate)
        envelope.addChild(from)
        envelope.addChild(to)
        envelope.addChild(time)
        let rpad = DDXMLElement(name: "rpad", xmlns: "urn:xmpp:sce:1")
        envelope.addChild(rpad)
        do {
            try Omemo2PayloadCodec.applyPadding(to: envelope)
        } catch {
            return nil
        }
        return envelope.compactXMLString
    }
    
    static func remove(for owner: String, commitTransaction: Bool) {
        do {
            try removeAccountData(for: owner, commitTransaction: commitTransaction)
        } catch {
            DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
        }
    }

    /// Account deletion must propagate protected-store failures so its Realm
    /// transaction can roll back and the UI cannot report successful cleanup.
    static func removeAccountData(
        for owner: String,
        commitTransaction: Bool,
        removeProtectedState: (String) throws -> Void = {
            try CredentialsManager.shared.removeOMEMO2State(for: $0)
        }
    ) throws {
        let realm = try WRealm.safe()
        let preKeys = realm.objects(SignalPreKeysStorageItem.self).filter("owner == %@", owner)
        try removeProtectedState(owner)
        CredentialsManager.shared.removeIdentityKey(for: owner)
        CredentialsManager.shared.removeDeviceId(for: owner)
        preKeys.forEach {
            CredentialsManager.shared.removePreKey(for: owner, id: $0.pkId)
        }
        CredentialsManager.shared.removeSignedPreKey(for: owner, id: 1)
        try removeAccountRows(for: owner, commitTransaction: commitTransaction)
    }

    /// Full logout commits these rows together with a receipt before touching credentials.
    static func removeAccountRows(for owner: String, commitTransaction: Bool) throws {
        let realm = try WRealm.safe()
        let identitys = realm.objects(SignalIdentityStorageItem.self).filter("owner == %@", owner)
        let devices = realm.objects(SignalDeviceStorageItem.self).filter("owner == %@", owner)
        let preKeys = realm.objects(SignalPreKeysStorageItem.self).filter("owner == %@", owner)
        let sessions = realm.objects(SessionRecordStorageItem.self).filter("owner == %@", owner)
        let deviceLists = realm.objects(OMEMO2DeviceListStorageItem.self).filter("owner == %@", owner)
        let optOutDecisions = realm.objects(OMEMO2OptOutStorageItem.self).filter("owner == %@", owner)
        let trustedIdentity = realm.objects(SignalTrustedIdentityStoreageItem.self).filter("owner == %@", owner)
        let senderKeys = realm.objects(SignalSenderKeyStoreageItem.self).filter("owner == %@", owner)
        let removeRows = {
            identitys.forEach { realm.delete($0) }
            deviceLists.forEach { realm.delete($0) }
            optOutDecisions.forEach { realm.delete($0) }
            devices.forEach { realm.delete($0) }
            preKeys.forEach { realm.delete($0) }
            sessions.forEach { realm.delete($0) }
            trustedIdentity.forEach { realm.delete($0) }
            senderKeys.forEach { realm.delete($0) }
        }
        if commitTransaction {
            try realm.write { removeRows() }
        } else {
            removeRows()
        }
    }
}

extension OmemoManager {
    
    public enum NodeType: String {
        case device = "urn:xmpp:omemo:2:devices"
        case bundle = "urn:xmpp:omemo:2:bundles"
        case update = "urn:xmpp:omemo:2:bundles:update"
        case trustList = "urn:xmpp:trustsharing:0"
    }
    
    public final func subscribeNode(_ xmppStream: XMPPStream, jid: String, node: NodeType) {
        let pubsub = DDXMLElement(name: "pubsub", xmlns: "http://jabber.org/protocol/pubsub")
        let subscribe = DDXMLElement(name: "subscribe", xmlns: "http://jabber.org/protocol/pubsub")
        subscribe.addAttribute(withName: "node", stringValue: node.rawValue)
        subscribe.addAttribute(withName: "jid", stringValue: self.owner)
        pubsub.addChild(subscribe)
        let elementId = xmppStream.generateUUID
        let iq = XMPPIQ(iqType: .set, to: XMPPJID(string: jid), elementID: elementId, child: pubsub)
        xmppStream.send(iq)
        self.queryIds.append(elementId)
    }
    
    public final func unsubscribeNode(_ xmppStream: XMPPStream, jid: String, node: NodeType) {
        let pubsub = DDXMLElement(name: "pubsub", xmlns: "http://jabber.org/protocol/pubsub")
        let subscribe = DDXMLElement(name: "unsubscribe", xmlns: "http://jabber.org/protocol/pubsub")
        subscribe.addAttribute(withName: "node", stringValue: node.rawValue)
        subscribe.addAttribute(withName: "jid", stringValue: self.owner)
        pubsub.addChild(subscribe)
        let elementId = xmppStream.generateUUID
        let iq = XMPPIQ(iqType: .set, to: XMPPJID(string: jid), elementID: elementId, child: pubsub)
        xmppStream.send(iq)
    }
     
    public final func getAllContactsBundle(_ xmppStream: XMPPStream, jid: String) {
        do {
            let realm = try WRealm.safe()
            realm
                .objects(SignalIdentityStorageItem.self)
                .filter("owner == %@ AND jid == %@", self.owner, jid)
                .compactMap { return $0.deviceId }
                .forEach { self.getContactBundle(xmppStream, jid: jid, deviceId: $0, force: true) }
        } catch {
            DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    internal func requestContactBundles(jid: String, ids: [Int], force: Bool) {
        omemo2BundleRequestLock.lock()
        let generation = omemo2BundlePEPGeneration
        omemo2BundleRequestLock.unlock()
        for id in ids {
            AccountManager.shared.find(for: owner)?.action { user, stream in
                user.omemo.omemo2BundleRequestLock.lock()
                let isCurrentDemand = user.omemo.omemo2BundlePEPGeneration == generation
                user.omemo.omemo2BundleRequestLock.unlock()
                guard isCurrentDemand else { return }
                user.omemo.getContactBundle(stream, jid: jid, deviceId: id, force: force)
            }
        }
    }

    public func getContactBundle(_ xmppStream: XMPPStream, jid: String, deviceId: Int, force: Bool = false, requestID: String? = nil) {
        guard let targetJID = XMPPJID(string: jid)?.bare, deviceId > 0 else { return }
        if !force && hasCachedBundleIdentity(jid: targetJID, deviceID: deviceId) { return }

        let elementID = requestID ?? xmppStream.generateUUID
        let request: OMEMO2BundleRequest?
        if requestID == nil {
            // Reserve before either queueing or sending. Repeated PEP/device
            // activity and callers on other streams share the same ownership.
            guard let reserved = recordBundleRequest(elementID, jid: targetJID, deviceID: deviceId,
                isOwnLocalDevice: targetJID == owner && localStore.localDeviceId() == deviceId, force: force) else { return }
            request = reserved
        } else {
            // Session reset/recovery owns a separate, freshly correlated IQ.
            request = nil
        }
        if let account = AccountManager.shared.find(for: owner),
           account.xmppStream === xmppStream,
           account.deferWorkUntilStartupSynchronizationCompletes(
            key: "omemo.bundle.\(targetJID).\(deviceId).\(requestID ?? "ordinary")",
            onCancel: { [weak self] in
                if let request { _ = self?.consumeBundleRequest(elementID, expected: request) }
            },
            work: { user, currentStream in
                user.omemo.sendBundleRequest(currentStream, jid: targetJID, deviceID: deviceId,
                                             elementID: elementID, ordinaryRequest: request)
            }
           ) { return }
        sendBundleRequest(xmppStream, jid: targetJID, deviceID: deviceId,
                          elementID: elementID, ordinaryRequest: request)
    }

    private func hasCachedBundleIdentity(jid: String, deviceID: Int) -> Bool {
        do {
            let realm = try WRealm.safe()
            guard let cached = realm.object(ofType: SignalIdentityStorageItem.self,
                forPrimaryKey: SignalIdentityStorageItem.genRpimary(owner: owner, jid: jid, deviceId: deviceID)) else { return false }
            return cached.protocolProfile == OMEMO2BundleCodec.namespace
                && cached.identityKey.flatMap({ Data(base64Encoded: $0) })?.count == 32
        } catch {
            DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
            return false
        }
    }

    private func sendBundleRequest(_ stream: XMPPStream, jid: String, deviceID: Int,
                                   elementID: String, ordinaryRequest: OMEMO2BundleRequest?) {
        if let request = ordinaryRequest {
            guard bundleRequest(elementID) == request else { return }
            omemo2BundleRequestLock.lock()
            let forced = omemo2BundleForcedRequestIDs.contains(elementID)
            omemo2BundleRequestLock.unlock()
            // PEP may have supplied the complete item while startup work waited.
            if !forced && hasCachedBundleIdentity(jid: jid, deviceID: deviceID) {
                _ = consumeBundleRequest(elementID, expected: request)
                return
            }
            queryIds.append(elementID)
            guard bundleRequest(elementID) == request else {
                queryIds.remove(elementID)
                return
            }
        }
        let pubsub = DDXMLElement(name: "pubsub", xmlns: "http://jabber.org/protocol/pubsub")
        let items = DDXMLElement(name: "items")
        items.addAttribute(withName: "node", stringValue: NodeType.bundle.rawValue)
        let item = DDXMLElement(name: "item")
        item.addAttribute(withName: "id", integerValue: deviceID)
        items.addChild(item)
        pubsub.addChild(items)
        stream.send(XMPPIQ(iqType: .get, to: jid == owner ? nil : XMPPJID(string: jid), elementID: elementID, child: pubsub))
    }

    public final func onEncryptionUpdateReceiveHeadline(_ message: XMPPMessage) -> Bool {
        guard let jid = message.from?.bare,
              let event = message.element(forName: "event", xmlns: "http://jabber.org/protocol/pubsub#event"),
              let items = event.element(forName: "items"),
              items.attributeStringValue(forName: "node") == NodeType.update.rawValue else {
            return false
        }
        
        guard let item = items.element(forName: "item") else {
            return true
        }
        
        let itemId = item.attributeDoubleValue(forName: "id")
        if itemId > 0 {
            do {
                let realm = try WRealm.safe()
                
                if jid == self.owner {
                    let instance = realm.object(ofType: AccountStorageItem.self, forPrimaryKey: jid)
                    if (instance?.encryptionUpdatedTS ?? 0) <= 1 { return true }
                    if (instance?.encryptionUpdatedTS ?? 0) < itemId {
                        XMPPUIActionManager.shared.performRequest(owner: self.owner) { stream, _ in
                            self.getAllContactsBundle(stream, jid: jid)
                        } fail: {
                            AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                                user.omemo.getAllContactsBundle(stream, jid: jid)
                            })
                        }
                    }
                } else {
                    let instance = realm.object(ofType: RosterStorageItem.self, forPrimaryKey: RosterStorageItem.genPrimary(jid: jid, owner: self.owner))
                    if (instance?.encryptionUpdatedTS ?? 0) <= 1 { return true }
                    if (instance?.encryptionUpdatedTS ?? 0) < itemId {
                        XMPPUIActionManager.shared.performRequest(owner: self.owner) { stream, _ in
                            self.getAllContactsBundle(stream, jid: jid)
                        } fail: {
                            AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                                user.omemo.getAllContactsBundle(stream, jid: jid)
                            })
                        }
                    }
                }
            } catch {
                DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
            }
            
        }
        
        return true
    }
    
    private final func onContactBundleErrorReceive(_ iq: XMPPIQ) -> Bool {
        guard iq.iqType == .error,
              let id = iq.elementID, let request = bundleRequest(id),
              validBundleSender(iq, request: request) else { return false }
        return consumeBundleRequest(id, expected: request)
    }

    private func validBundleSender(_ iq: XMPPIQ, request: OMEMO2BundleRequest) -> Bool {
        if let from = iq.from?.bare { return from == request.jid }
        // A senderless reply to our own PEP is permitted. The recorded request
        // supplies its owner; a senderless peer reply cannot do that.
        return iq.attributeStringValue(forName: "from") == nil && request.jid == owner
    }

    private func recordBundleRequest(_ id: String, jid: String, deviceID: Int,
                                     isOwnLocalDevice: Bool, force: Bool) -> OMEMO2BundleRequest? {
        let now = omemo2MaintenanceNow()
        omemo2BundleRequestLock.lock()
        let expired = omemo2BundleRequestStartedAt.compactMap { id, startedAt in
            now.timeIntervalSince(startedAt) >= Self.omemo2PublicationIQTimeout ? id : nil
        }
        for id in expired { removeBundleRequestLocked(id) }
        if let existing = omemo2BundleRequestStorage.first(where: { $0.value.jid == jid && $0.value.deviceID == deviceID }) {
            if force { omemo2BundleForcedRequestIDs.insert(existing.key) }
            omemo2BundleRequestLock.unlock()
            for id in expired { queryIds.remove(id) }
            return nil
        }
        guard omemo2BundleRequestStorage.count < Self.maximumOrdinaryBundleRequests else {
            omemo2BundleRequestLock.unlock()
            for id in expired { queryIds.remove(id) }
            return nil
        }
        let request = OMEMO2BundleRequest(jid: jid, deviceID: deviceID, generation: omemo2BundleRequestGeneration,
                                        isOwnLocalDevice: isOwnLocalDevice)
        let timeout = DispatchWorkItem { [weak self] in
            _ = self?.consumeBundleRequest(id, expected: request)
        }
        omemo2BundleRequestStorage[id] = request
        omemo2BundleRequestStartedAt[id] = now
        omemo2BundleRequestTimeouts[id] = timeout
        if force { omemo2BundleForcedRequestIDs.insert(id) }
        omemo2BundleRequestLock.unlock()
        for id in expired { queryIds.remove(id) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.omemo2PublicationIQTimeout, execute: timeout)
        return request
    }

    // The caller owns omemo2BundleRequestLock. Queue/Realm/transport work must
    // stay outside it, including SynchronizedArray query-token removal.
    private func removeBundleRequestLocked(_ id: String) {
        omemo2BundleRequestStorage.removeValue(forKey: id)
        omemo2BundleRequestStartedAt.removeValue(forKey: id)
        omemo2BundleRequestTimeouts.removeValue(forKey: id)?.cancel()
        omemo2BundleForcedRequestIDs.remove(id)
        omemo2BundleProjectingRequestIDs.remove(id)
    }

    private func claimBundleProjection(_ id: String, expected: OMEMO2BundleRequest) -> Bool {
        omemo2BundleRequestLock.lock()
        defer { omemo2BundleRequestLock.unlock() }
        guard omemo2BundleRequestStorage[id] == expected,
              omemo2BundleRequestGeneration == expected.generation,
              !omemo2BundleProjectingRequestIDs.contains(id) else { return false }
        omemo2BundleProjectingRequestIDs.insert(id)
        return true
    }

    private func bundleRequest(_ id: String) -> OMEMO2BundleRequest? {
        omemo2BundleRequestLock.lock()
        defer { omemo2BundleRequestLock.unlock() }
        return omemo2BundleRequestStorage[id]
    }

    private func consumeBundleRequest(_ id: String, expected: OMEMO2BundleRequest) -> Bool {
        omemo2BundleRequestLock.lock()
        guard omemo2BundleRequestStorage[id] == expected,
              omemo2BundleRequestGeneration == expected.generation else {
            omemo2BundleRequestLock.unlock()
            return false
        }
        removeBundleRequestLocked(id)
        omemo2BundleRequestLock.unlock()
        queryIds.remove(id)
        return true
    }

    private func beginBundleProjection(generation: UInt64) -> Bool {
        omemo2BundleRequestLock.lock()
        defer { omemo2BundleRequestLock.unlock() }
        // Projection start and reset have one ordering point. A reset rejects
        // queued work; a projection already started may finish. Its crypto and
        // Realm operations run without this lock to preserve storage ordering.
        return omemo2BundleRequestGeneration == generation
    }
    
    public final func deleteDevice(deviceId: Int) {
        do {
            let realm = try WRealm.safe()
            if let instance = realm.object(ofType: SignalDeviceStorageItem.self, forPrimaryKey: SignalDeviceStorageItem.genPrimary(owner: self.owner, jid: self.owner, deviceId: deviceId)) {
                try realm.write {
                    realm.delete(instance)
                }
            }
            
            if let instance = realm.object(ofType: SignalIdentityStorageItem.self, forPrimaryKey: SignalIdentityStorageItem.genRpimary(owner: self.owner, jid: self.owner, deviceId: deviceId)) {
                try realm.write {
                    realm.delete(instance)
                }
            }
            AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                try? user.omemo.sendOwnDevice(stream, createNode: false, excludingIDs: [deviceId])
                user.omemo.deleteDeviceOrBundle(stream, jid: nil, itemId: deviceId, node: .bundle)
            })
        } catch {
            DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    public final func deleteDeviceOrBundle(_ xmppStream: XMPPStream, jid: XMPPJID?, itemId: Int, node: NodeType) {
        if node == .device {
            do {
                let realm = try WRealm.safe()
                try realm.write {
                    realm.delete(
                        realm
                            .objects(SignalDeviceStorageItem.self)
                            .filter("owner == %@ AND jid == %@ AND deviceId == %@", self.owner, self.owner, itemId)
                    )
                }
                try self.sendOwnDevice(xmppStream, createNode: false, excludingIDs: [itemId])
            } catch {
                DDLogDebug("OmemoManager: \(#function). \(error.localizedDescription)")
            }
            return
        } else {
            let pubsub = DDXMLElement(name: "pubsub", xmlns: "http://jabber.org/protocol/pubsub")
            let retract = DDXMLElement(name: "retract")
            retract.addAttribute(withName: "node", stringValue: node.rawValue)
            let item = DDXMLElement(name: "item")
            item.addAttribute(withName: "id", integerValue: itemId)
            retract.addChild(item)
            pubsub.addChild(retract)
            let elementId = xmppStream.generateUUID
            xmppStream.send(XMPPIQ(iqType: .set, to: jid?.bareJID, elementID: elementId, child: pubsub))
            self.queryIds.insert(elementId)
        }
    }
    
    public final func onContactBundleReceive(_ iq: XMPPIQ) -> Bool {
        if handleOMEMO2FreshBundleResponse(iq) { return true }
        guard iq.iqType == .result, let elementId = iq.elementID,
              let request = bundleRequest(elementId), validBundleSender(iq, request: request),
              let pubsub = iq.element(forName: "pubsub", xmlns: "http://jabber.org/protocol/pubsub"),
              let items = pubsub.element(forName: "items"),
              items.attributeStringValue(forName: "node") == "\(getPrimaryNamespace()):bundles" else {
                  return false
              }
        
        guard let item = items.element(forName: "item") else {
            guard consumeBundleRequest(elementId, expected: request) else { return false }
            if request.isOwnLocalDevice {
                AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                    user.omemo.updateMyDevice(stream)
                })
            }
            return true
        }
        guard items.elements(forName: "item").count == 1,
              (try? OMEMO2BundleCodec.keyID(item.attributeStringValue(forName: "id"))).map(Int.init) == request.deviceID else { return false }
        guard claimBundleProjection(elementId, expected: request) else { return false }

        projectBundle {
            defer { _ = self.consumeBundleRequest(elementId, expected: request) }
            guard self.bundleRequest(elementId) == request,
                  self.beginBundleProjection(generation: request.generation) else { return }
            do {
                try _ = self.onContactBundleReceive(items: items, jid: request.jid)
            } catch {
                DDLogDebug("OmemoManager: rejected OMEMO2 bundle publication \(OMEMO2BundleCodec.rejectionDiagnostics(item: item, error: error))")
            }
        }
        
        return true
    }
    
    public final func onContactDeviceReceiveHeadline(_ message: XMPPMessage) -> Bool {
        guard let from = message.from?.bare,
              let event = message.element(forName: "event", xmlns: "http://jabber.org/protocol/pubsub#event"),
              let items = event.element(forName: "items"),
              items.attributeStringValue(forName: "node") == NodeType.bundle.rawValue else { return false }
        let entries = items.elements(forName: "item")
        guard !entries.isEmpty else { return false }
        omemo2BundleRequestLock.lock()
        let generation = omemo2BundlePEPGeneration
        omemo2BundleRequestLock.unlock()
        projectBundle {
            self.omemo2BundleRequestLock.lock()
            let isCurrentPublication = self.omemo2BundlePEPGeneration == generation
            self.omemo2BundleRequestLock.unlock()
            guard isCurrentPublication else { return }
            // A PEP delivery can contain several device bundles. Validate each
            // independently so an incompatible item cannot hide valid siblings.
            for item in entries {
                let publication = DDXMLElement(name: "items", xmlns: "http://jabber.org/protocol/pubsub#event")
                publication.addAttribute(withName: "node", stringValue: NodeType.bundle.rawValue)
                publication.addChild(item.copy() as! DDXMLElement)
                do {
                    try _ = self.onContactBundleReceive(items: publication, jid: from)
                } catch {
                    DDLogDebug("OmemoManager: rejected OMEMO2 bundle publication \(OMEMO2BundleCodec.rejectionDiagnostics(item: item, error: error))")
                }
            }
        }
        return true
    }

    internal final func onContactBundleReceive(items: DDXMLElement, jid: String) throws -> Bool {
        guard items.attributeStringValue(forName: "node") == OMEMO2BundleCodec.namespace + ":bundles",
              let item = items.element(forName: "item") else { throw OmemoManagerError.bundleNotFound }
        // The codec authenticates the SPK and validates all public fields before
        // a malformed PEP publication is allowed to affect cached keys or trust.
        let published = try OMEMO2BundleCodec.decode(item: item)
        guard let bundle = item.element(forName: "bundle", xmlns: getPrimaryNamespace()) else {
            throw OmemoManagerError.bundleNotFound
        }
        let cDeviceId = published.deviceID
        var signedInfo: SignatureManager.BundleSignedInfo?
        if let signature = bundle.element(forName: "time-signature", xmlns: SignatureManager.xmlns) {
            signedInfo = try SignatureManager.shared.checkBundleSignature(owner: self.owner, for: jid, signature: signature)
        }
        let realm = try WRealm.safe()
        let identityPrimary = SignalIdentityStorageItem.genRpimary(owner: self.owner, jid: jid, deviceId: cDeviceId)
        let devicePrimary = SignalDeviceStorageItem.genPrimary(owner: self.owner, jid: jid, deviceId: cDeviceId)
        let sessionPrimary = SessionRecordStorageItem.genPrimary(owner: self.owner, jid: jid, deviceId: cDeviceId)
        let trustedIdentityPrimary = SignalTrustedIdentityStoreageItem.genPrimary(owner: self.owner, jid: jid, deviceId: cDeviceId)
        let previousIdentity = realm.object(ofType: SignalIdentityStorageItem.self, forPrimaryKey: identityPrimary)
        let oldIdentityData = previousIdentity?.identityKey.flatMap { Data(base64Encoded: $0) }
        let oldCurveKey = oldIdentityData.flatMap { try? OMEMO2BundleCodec.fingerprintPublicKey(storedIdentityKey: $0) }
        let trustedIdentity = realm.object(ofType: SignalTrustedIdentityStoreageItem.self, forPrimaryKey: trustedIdentityPrimary)
        let trustedCurveKey = trustedIdentity?.identity.flatMap { try? OMEMO2BundleCodec.fingerprintPublicKey(storedIdentityKey: $0) }
        let identityChanged = (oldIdentityData != nil && oldCurveKey != published.fingerprintPublicKey)
            || (trustedIdentity?.identity != nil && trustedCurveKey != published.fingerprintPublicKey)
        if identityChanged, let storage = self.omemo2Storage {
            do {
                _ = try storage.localBundle()
                // Invalidate the affected OMEMO2 peer before changing the
                // public identity/trust cache. Storage failures cannot leave a
                // trusted replacement pointing at an old outgoing session.
                try storage.deleteSessions(jid: jid, deviceID: cDeviceId)
            } catch OMEMO2StorageError.stateUnavailable {
                // An account whose OMEMO2 migration has not prepared local
                // state has no new-profile session to invalidate.
            }
        }
        let signatureXML = bundle.element(forName: "time-signature", xmlns: SignatureManager.xmlns)?.xmlString
        let pkcollection = published.preKeys.map { preKey -> SignalPreKeysStorageItem in
            let instance = SignalPreKeysStorageItem()
            instance.owner = self.owner
            instance.jid = jid
            instance.pkId = Int(preKey.id)
            instance.preKey = preKey.publicKey.base64EncodedString()
            instance.deviceId = cDeviceId
            instance.keyUUID = UUID().uuidString
            instance.primary = SignalPreKeysStorageItem.genPrimary(keyUUID: instance.keyUUID)
            return instance
        }
        try realm.write {
            let identity = previousIdentity ?? SignalIdentityStorageItem()
            if identity.primary.isEmpty {
                identity.primary = identityPrimary
                identity.owner = self.owner
                identity.jid = jid
                identity.deviceId = cDeviceId
            }
            identity.protocolProfile = OMEMO2BundleCodec.namespace
            identity.signedPreKey = published.signedPreKey.base64EncodedString()
            identity.signedPreKeySignature = published.signature.base64EncodedString()
            identity.identityKey = published.identityKey.base64EncodedString()
            identity.signedPreKeyId = Int(published.signedPreKeyID)
            identity.signedPreKeyTimestamp = Date().timeIntervalSince1970
            realm.add(identity, update: .modified)
            realm.delete(realm.objects(SignalPreKeysStorageItem.self)
                .filter("owner == %@ AND jid == %@ AND deviceId == %@", self.owner, jid, cDeviceId))
            realm.add(pkcollection, update: .modified)
            let device = realm.object(ofType: SignalDeviceStorageItem.self, forPrimaryKey: devicePrimary) ?? SignalDeviceStorageItem()
            if device.primary.isEmpty {
                device.owner = self.owner
                device.jid = jid
                device.primary = devicePrimary
                device.deviceId = cDeviceId
                device.state = .unknown
            }
            device.freshlyUpdated = true
            device.updateDate = Date()
            device.fingerprint = try Omemo2IdentityRepresentation.fingerprint(for: published.identityKey)
            device.signature = signatureXML
            if identityChanged {
                device.state = .fingerprintChanged
                device.isTrustedByCertificate = false
                device.signedAt = -1
                device.signedBy = nil
                device.trustedByDeviceId = nil
                device.trustDate = Date(timeIntervalSince1970: -1)
                if let trustedIdentity = trustedIdentity, !trustedIdentity.isInvalidated { realm.delete(trustedIdentity) }
            } else {
                // Equivalent Curve25519 identity keeps the user's trust while
                // moving from a prefixed legacy key to raw Ed25519 wire data.
                if device.state == .trusted, device.isTrustedByCertificate,
                   device.trustedByDeviceId == nil {
                    // Cached timestamp-only certificate trust is not a manual
                    // identity decision and cannot survive the profile change.
                    device.state = .unknown
                    device.trustDate = Date(timeIntervalSince1970: -1)
                }
                if let trustedIdentity = trustedIdentity { trustedIdentity.identity = published.identityKey }
                if let signedInfo = signedInfo, signedInfo.signedBy == jid {
                    // The legacy certificate signature authenticates a timestamp,
                    // not this identity key. It is metadata, never a trust proof.
                    device.isTrustedByCertificate = false
                    device.signedAt = signedInfo.signedAt
                    device.signedBy = signedInfo.signedBy
                } else {
                    device.isTrustedByCertificate = false
                    device.signedAt = -1
                    device.signedBy = nil
                }
            }
            if identityChanged,
               let legacySession = realm.object(ofType: SessionRecordStorageItem.self, forPrimaryKey: sessionPrimary),
               !legacySession.isInvalidated { realm.delete(legacySession) }
            realm.add(device, update: .modified)
            realm.object(ofType: LastChatsStorageItem.self,
                         forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: self.owner, conversationType: .omemo))?.updateTS = Date().timeIntervalSince1970
        }
        if jid == self.owner {
            AccountManager.shared.find(for: self.owner)?.action { user, stream in user.devices.requestList(stream) }
        }
        AccountManager.shared.find(for: owner)?.trustSharingManager.didCommitContactBundle(jid: jid, deviceID: cDeviceId)
        return true
    }

    func prepareSyncConversations(_ query: DDXMLElement, serverContext: OMEMOReceiveServerContext = .unverified) -> [ClientSyncConversationValue] {
        let cleanup = omemo2PreKeyCleanup
        let ingress = cleanup.beginIngress()
        defer { cleanup.finishIngress(id: ingress) }
        return query.elements(forName: "conversation").map { prepareSyncConversation($0, serverContext: serverContext) }
    }

    func prepareSyncConversation(
        _ conversation: DDXMLElement,
        prepareMessage: ((XMPPMessage) -> OMEMOReceiveResult)? = nil,
        serverContext: OMEMOReceiveServerContext = .unverified
    ) -> ClientSyncConversationValue {
        let copy = conversation.copy() as! DDXMLElement
        guard let metadata = copy.elements(forName: "metadata").first(where: {
            $0.attributeStringValue(forName: "node") == "https://xabber.com/protocol/synchronization"
        }), let last = metadata.element(forName: "last-message") else {
            return ClientSyncConversationValue(copy)
        }
        let messages = SCEReceivePolicy.children(of: last, named: "message", xmlns: "jabber:client")
        guard messages.count == 1, let message = messages.first,
              !SCEReceivePolicy.hasRewriteControl(message) else {
            last.detach()
            return ClientSyncConversationValue(copy, consumed: true)
        }
        let result = (prepareMessage ?? { self.prepareIncoming($0, context: .syncPreview, serverContext: serverContext) })(XMPPMessage(from: message))
        if let reconstructed = result.message {
            message.detach()
            last.addChild(reconstructed.copy() as! DDXMLElement)
        } else {
            // Controls/replays cannot replace a previously visible last message.
            last.detach()
        }
        return ClientSyncConversationValue(copy, encryption: result.provenance, consumed: result.message == nil,
                                           authenticatedSender: result.authenticatedSender)
    }

    /// Compatibility XML adapter. Authentication is intentionally not serialized.
    func modifySyncQuery(_ query: DDXMLElement) -> DDXMLElement {
        let copy = query.copy() as! DDXMLElement
        let conversations = prepareSyncConversations(query)
        copy.elements(forName: "conversation").forEach { $0.detach() }
        conversations.compactMap { $0.materializedElement() }.forEach { copy.addChild($0.copy() as! DDXMLElement) }
        return copy
    }

    internal func modifySyncQuery(
        _ query: DDXMLElement,
        decryptMessage: @escaping (XMPPMessage) throws -> DDXMLElement?
    ) -> DDXMLElement {
        let copy = query.copy() as! DDXMLElement
        let conversations = query.elements(forName: "conversation").map { conversation in
            prepareSyncConversation(conversation, prepareMessage: { message in
                guard SCEReceivePolicy.hasOMEMO2(message) else {
                    return .notEncrypted(XMPPMessage(from: SCEReceivePolicy.droppingUnprotectedSCE(message)))
                }
                do {
                    guard let envelope = try decryptMessage(message) else { return .consumed(.control) }
                    guard let content = SCEReceivePolicy.children(of: envelope, named: "content", xmlns: SCEReceivePolicy.sce).first else {
                        throw OmemoManagerError.invalidDecryptedPayload
                    }
                    return .verified(XMPPMessage(from: SCEReceivePolicy.sanitized(message, content: content)), .authenticatedSCE(profile: .omemo2))
                } catch { return .failed(XMPPMessage(from: SCEReceivePolicy.sanitized(message)), error) }
            })
        }
        copy.elements(forName: "conversation").forEach { $0.detach() }
        conversations.compactMap { $0.materializedElement() }.forEach { copy.addChild($0.copy() as! DDXMLElement) }
        return copy
    }

    func modifyOmemoStanza(message: XMPPMessage) -> OMEMOReceiveResult {
        prepareIncoming(message, context: .modify)
    }

    func didReceiveOmemoMessageFromPush(_ message: XMPPMessage) -> OMEMOReceiveResult {
        prepareIncoming(message, context: .push)
    }

    internal static func persistDecryptedArchivedMessage(
        _ message: XMPPMessage,
        preferredReceiver: MessageManager?,
        fallbackReceiver: MessageManager?,
        encryption: MessageEncryptionProvenance = .plaintext,
        authenticatedSender: OMEMOAuthenticatedSender? = nil
    ) {
        (preferredReceiver ?? fallbackReceiver)?.receiveArchived(message, encryption: encryption, authenticatedSender: authenticatedSender)
    }

    /// Compatibility receiver; stream delegates use preparation before dispatch.
    func didReceiveOmemoMessage(
        _ message: XMPPMessage,
        fromCCC: Bool = false,
        archivedMessageReceiver: MessageManager? = nil
    ) -> Bool {
        let result = prepareIncoming(message)
        if case .notEncrypted = result { return false }
        guard let message = result.message else { return true }
        let receiver = archivedMessageReceiver ?? AccountManager.shared.find(for: owner)?.messages
        if isArchivedMessage(message) {
            receiver?.receiveArchived(message, encryption: result.provenance, authenticatedSender: result.authenticatedSender)
        } else if isCarbonCopy(message) {
            receiver?.receiveCarbon(message, encryption: result.provenance, authenticatedSender: result.authenticatedSender)
        } else if isCarbonForwarded(message) {
            receiver?.receiveCarbonForwarded(message, encryption: result.provenance, authenticatedSender: result.authenticatedSender)
        } else {
            receiver?.receiveRuntime(message, encryption: result.provenance, authenticatedSender: result.authenticatedSender)
        }
        return true
    }

    private enum IncomingDateAdmissionError: Error {
        case missingUserMessageDate
    }

    private static func isEmptyControlBody(_ element: DDXMLElement) -> Bool {
        SCEReceivePolicy.matches(element, name: "body", namespace: "jabber:client") &&
        (element.stringValue ?? "").isEmpty && (element.attributes ?? []).isEmpty &&
        !(element.children ?? []).contains(where: { $0 is DDXMLElement })
    }

    private static func hasUserMessageContent(_ content: DDXMLElement) -> Bool {
        let elements = content.children?.compactMap { $0 as? DDXMLElement } ?? []
        let hasControl = elements.contains {
            SCEReceivePolicy.matches($0, name: "opt-out", namespace: Self.xmlns) ||
            SCEReceivePolicy.matches($0, name: "share", namespace: "urn:xmpp:trustsharing:0")
        }
        return elements.contains {
            !SCEReceivePolicy.matches($0, name: "opt-out", namespace: Self.xmlns) &&
            !SCEReceivePolicy.matches($0, name: "share", namespace: "urn:xmpp:trustsharing:0") &&
            !SCEReceivePolicy.matches($0, name: "origin-id", namespace: "urn:xmpp:sid:0") &&
            !(hasControl && Self.isEmptyControlBody($0))
        }
    }

    private enum DecryptedIncoming {
        case content(Omemo2PayloadCodec.OpenedPayload, OMEMOReceiveProfile, OMEMOAuthenticatedSender? = nil)
        case control
        case duplicate
    }

    func prepareIncoming(
        _ message: XMPPMessage,
        context: OMEMOReceiveContext = .live,
        originalSendingTime suppliedTime: OMEMOOriginalSendingTime? = nil,
        serverContext: OMEMOReceiveServerContext = .unverified,
        authenticatedScheduleDelivery: Bool = false
    ) -> OMEMOReceiveResult {
        let timestampAuthority: OMEMOReceiveServerContext
        if case .syncPreview = context { timestampAuthority = serverContext }
        else { timestampAuthority = .unverified }
        do {
            let copy = XMPPMessage(from: SCEReceivePolicy.droppingUnprotectedSCE(message))
            let path = try Self.incomingPath(copy, owner: owner)
            guard let bare = path.last, SCEReceivePolicy.hasOMEMO2(bare) else {
                return SCEReceivePolicy.hasRewriteControl(copy) && SCEReceivePolicy.containsOMEMO2(copy)
                    ? .consumed(.invalidTransport) : .notEncrypted(copy)
            }
            let isCorrection = path.contains {
                SCEReceivePolicy.matches($0, name: "replace", namespace: SCEReceivePolicy.rewrite)
            }
            // A peer can deliver a valid ciphertext in a forged correction.
            // Reject that envelope before touching protected ratchet state.
            if isCorrection, !Self.isOwnedRewrite(copy, owner: owner) {
                return .consumed(.invalidTransport)
            }
            do {
                let originalSendingTime = try Self.originalSendingTime(in: path, supplied: suppliedTime, owner: owner, serverContext: timestampAuthority)
                let receivedMessageDate = getReceivedMessageDate(copy, owner: owner)
                let isDatedCorrection = isCorrection && originalSendingTime?.source == .rewriteReplacement
                if authenticatedScheduleDelivery, receivedMessageDate != nil,
                   let previews = AccountManager.shared.find(for: owner)?.messageSchedule.omemo2Previews,
                   let local = ScheduledOMEMO2.localDeliveryContent(for: XMPPMessage(from: bare), owner: owner,
                       originalTime: originalSendingTime, previews: previews) {
                    Self.reconstruct(path, content: local, owner: owner, serverContext: timestampAuthority)
                    return .verified(
                        XMPPMessage(from: SCEReceivePolicy.canonicalElementCopy(copy)),
                        .authenticatedSCE(profile: .omemo2)
                    )
                }
                switch try decryptIncoming(XMPPMessage(from: bare), originalSendingTime: originalSendingTime, optOutContext: context, validatingUserContent: {
                    // Classify authenticated SCE content before committing a
                    // native candidate. Pure controls do not create dated rows.
                    guard receivedMessageDate != nil || isDatedCorrection else {
                        throw IncomingDateAdmissionError.missingUserMessageDate
                    }
                }) {
                case .content(let opened, let profile, let sender):
                    let contentElements = opened.content.children?.compactMap { $0 as? DDXMLElement } ?? []
                    let hasOptOut = contentElements.contains { SCEReceivePolicy.matches($0, name: "opt-out", namespace: Self.xmlns) }
                    let onlyOptOut = contentElements.allSatisfy {
                        SCEReceivePolicy.matches($0, name: "opt-out", namespace: Self.xmlns) ||
                        SCEReceivePolicy.matches($0, name: "origin-id", namespace: "urn:xmpp:sid:0") ||
                        Self.isEmptyControlBody($0)
                    }
                    if profile == .omemo2, hasOptOut, onlyOptOut { return .consumed(.control) }
                    Self.reconstruct(path, content: opened.content, owner: owner, serverContext: timestampAuthority)
                    return .verified(XMPPMessage(from: SCEReceivePolicy.canonicalElementCopy(copy)), .authenticatedSCE(profile: profile), sender: sender)
                case .control: return .consumed(.control)
                case .duplicate: return .consumed(.duplicate)
                }
            } catch IncomingDateAdmissionError.missingUserMessageDate {
                return .consumed(.invalidTransport)
            } catch {
                Self.reconstruct(path, content: nil)
                return .failed(XMPPMessage(from: SCEReceivePolicy.canonicalElementCopy(copy)), error)
            }
        } catch {
            return SCEReceivePolicy.containsOMEMO2(message) ? .consumed(.invalidTransport) : .notEncrypted(XMPPMessage(from: SCEReceivePolicy.droppingUnprotectedSCE(message)))
        }
    }

    /// Auxiliary ingress can fail closed without creating/loading secret state.
    static func prepareUnverifiedIncoming(_ message: XMPPMessage, owner: String? = nil) -> OMEMOReceiveResult {
        let copy = XMPPMessage(from: SCEReceivePolicy.droppingUnprotectedSCE(message))
        do {
            let path = try incomingPath(copy, owner: owner)
            guard let bare = path.last, SCEReceivePolicy.hasOMEMO2(bare) else {
                return SCEReceivePolicy.hasRewriteControl(copy) && SCEReceivePolicy.containsOMEMO2(copy)
                    ? .consumed(.invalidTransport) : .notEncrypted(copy)
            }
            reconstruct(path, content: nil)
        } catch {
            return SCEReceivePolicy.containsOMEMO2(message) ? .consumed(.invalidTransport) : .notEncrypted(copy)
        }
        return .failed(XMPPMessage(from: SCEReceivePolicy.canonicalElementCopy(copy)), OmemoManagerError.invalidEncryptedPayload)
    }

    /// Only recognized transport wrappers may supply an inner encrypted stanza.
    internal static func incomingPath(_ root: DDXMLElement, owner: String?) throws -> [DDXMLElement] {
        var path = [root]
        var current = root
        for _ in 0..<3 {
            let children = current.children?.compactMap { $0 as? DDXMLElement } ?? []
            let wrappers = children.filter {
                ($0.localName == "result" && SCEReceivePolicy.mamNamespaces.contains($0.uri ?? "")) ||
                (["sent", "received"].contains($0.localName ?? "") && SCEReceivePolicy.carbonNamespaces.contains($0.uri ?? "")) ||
                SCEReceivePolicy.matches($0, name: "forwarded", namespace: "urn:xmpp:forward:0") ||
                SCEReceivePolicy.matches($0, name: "priority-message", namespace: "https://xabber.com/protocol/priority") ||
                SCEReceivePolicy.matches($0, name: "replace", namespace: SCEReceivePolicy.rewrite)
            }
            guard wrappers.count <= 1 else { throw OmemoManagerError.invalidEncryptedPayload }
            guard let wrapper = wrappers.first else { return path }
            // Ciphertext may only occur at the leaf, and receivers unwrap a
            // single transport layer. Reject ambiguity before ratchet commit.
            guard path.count == 1, !SCEReceivePolicy.hasOMEMO2(current) else {
                throw OmemoManagerError.invalidEncryptedPayload
            }
            if SCEReceivePolicy.carbonNamespaces.contains(wrapper.uri ?? "") {
                let from = current.attributeStringValue(forName: "from").flatMap { XMPPJID(string: $0)?.bare }
                let to = current.attributeStringValue(forName: "to").flatMap { XMPPJID(string: $0)?.bare }
                guard let from, let to, from == to, owner == nil || from == owner else {
                    throw OmemoManagerError.invalidEncryptedPayload
                }
            }
            if SCEReceivePolicy.matches(wrapper, name: "replace", namespace: SCEReceivePolicy.rewrite) {
                guard RewriteV3.decodeHeadline(current)?.kind == .replace,
                      let replacement = SCEReceivePolicy.rewriteReplacement(in: wrapper),
                      !SCEReceivePolicy.hasOMEMO2(wrapper) else { throw OmemoManagerError.invalidEncryptedPayload }
                path += [wrapper, replacement.container, replacement.message]
                current = replacement.message
                continue
            }
            let isDirectForward = SCEReceivePolicy.matches(wrapper, name: "forwarded", namespace: "urn:xmpp:forward:0")
            let forwarded = isDirectForward ? [wrapper] : SCEReceivePolicy.children(of: wrapper, named: "forwarded", xmlns: "urn:xmpp:forward:0")
            guard forwarded.count == 1, !SCEReceivePolicy.hasOMEMO2(wrapper), !SCEReceivePolicy.hasOMEMO2(forwarded[0]) else { throw OmemoManagerError.invalidEncryptedPayload }
            let messages = SCEReceivePolicy.children(of: forwarded[0], named: "message", xmlns: "jabber:client")
            guard messages.count == 1 else { throw OmemoManagerError.invalidEncryptedPayload }
            path += isDirectForward ? [wrapper, messages[0]] : [wrapper, forwarded[0], messages[0]]
            current = messages[0]
        }
        throw OmemoManagerError.invalidEncryptedPayload
    }

    /// Only metadata attached to the validated original stanza can bind SCE
    /// time. A wrapper's receipt time or conversation/query stamp is unrelated.
    internal static func originalSendingTime(
        for message: XMPPMessage,
        owner: String? = nil,
        supplied: OMEMOOriginalSendingTime? = nil
    ) throws -> OMEMOOriginalSendingTime? {
        try originalSendingTime(in: incomingPath(message, owner: owner), supplied: supplied, owner: owner)
    }

    private static func originalSendingTime(
        in path: [DDXMLElement],
        supplied: OMEMOOriginalSendingTime?,
        owner: String? = nil,
        serverContext: OMEMOReceiveServerContext = .unverified
    ) throws -> OMEMOOriginalSendingTime? {
        guard let original = path.last else { throw OmemoManagerError.invalidEncryptedPayload }
        var times: [OMEMOOriginalSendingTime] = []
        func readTime(_ metadata: DDXMLElement, source: OMEMOOriginalSendingTime.Source) throws -> OMEMOOriginalSendingTime {
            let stamps = metadata.attributes?.filter {
                $0.name == "stamp" && ($0.uri ?? "").isEmpty
            } ?? []
            guard stamps.count == 1, let stamp = stamps[0].stringValue,
                  !(metadata.children ?? []).contains(where: { $0 is DDXMLElement }) else {
                throw OmemoManagerError.invalidDecryptedPayload
            }
            return OMEMOOriginalSendingTime(date: try Omemo2PayloadCodec.timestamp(stamp), source: source)
        }
        func appendTime(
            from element: DDXMLElement,
            name: String,
            namespace: String,
            source: OMEMOOriginalSendingTime.Source,
            fallbackOnly: Bool = false
        ) throws {
            let elements = SCEReceivePolicy.children(of: element, named: name, xmlns: namespace)
            guard elements.count <= 1 else { throw OmemoManagerError.invalidDecryptedPayload }
            guard let metadata = elements.first else { return }
            let time = try readTime(metadata, source: source)
            if !fallbackOnly || times.isEmpty { times.append(time) }
        }

        // A stanza can carry delivery timestamps from several servers. The
        // archive's forwarded delay identifies the matching one when present;
        // without it, keep the first marker in stanza order. `by` does not
        // affect parsing or the selected timestamp.
        let delivery = try SCEReceivePolicy.children(of: original, named: "time", xmlns: "https://xabber.com/protocol/delivery").map {
            try readTime($0, source: .xabberDelivery)
        }
        if let forwarded = path.dropLast().last(where: {
            SCEReceivePolicy.matches($0, name: "forwarded", namespace: "urn:xmpp:forward:0")
        }) {
            try appendTime(from: forwarded, name: "delay", namespace: "urn:xmpp:delay", source: .forwardedDelay)
        }
        if let archiveTime = times.first, !delivery.isEmpty {
            guard let matching = delivery.first(where: { $0.date == archiveTime.date }) else {
                throw OmemoManagerError.invalidDecryptedPayload
            }
            times.insert(matching, at: 0)
        } else if let first = delivery.first {
            times.insert(first, at: 0)
        }
        // A direct delay may be a resend/offline queue timestamp, rather than
        // this account archive's timestamp. Validate it even when not selected.
        try appendTime(from: original, name: "delay", namespace: "urn:xmpp:delay", source: .stanzaDelay, fallbackOnly: true)
        if let supplied {
            guard supplied.date.timeIntervalSince1970.isFinite else { throw OmemoManagerError.invalidDecryptedPayload }
            times.append(supplied)
        }
        let replacement = try serverReplacement(in: path, owner: owner, serverContext: serverContext)
        guard let selected = times.first else { return replacement?.time }
        // Xabber Delivery requires its timestamp to equal the archive delay.
        // The SCE clock margin is checked separately against this one value.
        guard times.allSatisfy({ $0.date == selected.date }) else { throw OmemoManagerError.invalidDecryptedPayload }
        // Rewriting retains creation/archive dates, but the new ciphertext
        // belongs to the server-confirmed replacement version's timestamp.
        return replacement?.time ?? selected
    }

    private static func serverReplacement(
        in path: [DDXMLElement], owner: String?, serverContext: OMEMOReceiveServerContext = .unverified
    ) throws -> (element: DDXMLElement, time: OMEMOOriginalSendingTime)? {
        guard let root = path.first, let leaf = path.last else { return nil }
        if path.count == 1 && serverContext == .accountServer {
            return try replacementMetadata(in: leaf)
        }
        guard path.count > 1 else { return nil }
        let isRewrite = path.contains { SCEReceivePolicy.matches($0, name: "replace", namespace: SCEReceivePolicy.rewrite) }
        let isArchive = path.contains { $0.localName == "result" && SCEReceivePolicy.mamNamespaces.contains($0.uri ?? "") }
        if isRewrite {
            guard isOwnedRewrite(root, owner: owner) else { return nil }
            return try replacementMetadata(in: leaf)
        }
        guard isArchive,
              let to = root.attributeStringValue(forName: "to").flatMap({ XMPPJID(string: $0)?.bare }),
              owner == nil || to == owner else { return nil }
        let fromValue = root.attributeStringValue(forName: "from")
        let from = fromValue.flatMap { XMPPJID(string: $0) }
        // Only the account authority may supply an edit timestamp for the
        // protected direct-chat archive. A resource does not share that authority.
        guard from?.full == to || (fromValue == nil && owner == to) else { return nil }
        return try replacementMetadata(in: leaf)
    }

    private static func isOwnedRewrite(_ root: DDXMLElement, owner: String?) -> Bool {
        guard let from = root.attributeStringValue(forName: "from").flatMap({ XMPPJID(string: $0) }),
              let to = root.attributeStringValue(forName: "to").flatMap({ XMPPJID(string: $0) }),
              owner == nil || to.bare == owner,
              RewriteV3.decodeHeadline(root)?.target?.by == to.bare else { return false }
        return from.full == to.bare || from.full == to.domain
    }

    private static func replacementMetadata(in leaf: DDXMLElement) throws -> (element: DDXMLElement, time: OMEMOOriginalSendingTime)? {
        let markers = SCEReceivePolicy.children(of: leaf, named: "replaced", xmlns: "https://xabber.com/protocol/rewrite")
        guard markers.count <= 1 else { throw OmemoManagerError.invalidDecryptedPayload }
        guard let marker = markers.first else { return nil }
        let attributes = marker.attributes ?? []
        guard attributes.count == 1, attributes[0].localName == "stamp", (attributes[0].uri ?? "").isEmpty,
              let stamp = attributes[0].stringValue,
              !(marker.children ?? []).contains(where: { $0 is DDXMLElement }),
              (marker.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OmemoManagerError.invalidDecryptedPayload
        }
        return (marker, OMEMOOriginalSendingTime(date: try Omemo2PayloadCodec.timestamp(stamp), source: .rewriteReplacement))
    }

    private static func reconstruct(_ path: [DDXMLElement], content: DDXMLElement?, owner: String? = nil, serverContext: OMEMOReceiveServerContext = .unverified) {
        guard let target = path.last else { return }
        let reconstructed = SCEReceivePolicy.sanitized(target, content: content)
        if content != nil {
            let correction = path.contains { SCEReceivePolicy.matches($0, name: "replace", namespace: SCEReceivePolicy.rewrite) }
            let markers = SCEReceivePolicy.children(of: reconstructed, named: "replaced", xmlns: SCEReceivePolicy.rewrite)
            if correction {
                // The V3 archive chooses the correction timestamp. A marker
                // inside peer-authored protected content cannot override it.
                markers.forEach { $0.detach() }
            }
            if (correction || markers.isEmpty),
               let replacement = try? serverReplacement(in: path, owner: owner, serverContext: serverContext) {
                reconstructed.addChild(SCEReceivePolicy.canonicalElementCopy(replacement.element))
            }
        }
        for child in target.children ?? [] { child.detach() }
        for child in reconstructed.children ?? [] { target.addChild(child.copy() as! DDXMLNode) }
        for index in 0..<(path.count - 1) {
            let parent = path[index]
            let retained = path[index + 1]
            for child in parent.children?.compactMap({ $0 as? DDXMLElement }) ?? [] {
                // KissXML can expose different wrappers for the same XML node.
                // incomingPath already checked uniqueness of this expanded QName.
                let isRetained = child.localName == retained.localName && child.uri == retained.uri
                if !isRetained && !SCEReceivePolicy.isServerProcessed(child) { child.detach() }
            }
        }
    }

    /// Existing TrustSharing/history callers retain the validated envelope API.
    func decryptMessage(
        _ message: XMPPMessage,
        originalSendingTime suppliedTime: OMEMOOriginalSendingTime? = nil
    ) throws -> DDXMLElement? {
        let path = try Self.incomingPath(message, owner: owner)
        guard let original = path.last else { throw OmemoManagerError.invalidEncryptedPayload }
        let originalSendingTime = try Self.originalSendingTime(in: path, supplied: suppliedTime, owner: owner)
        switch try decryptIncoming(XMPPMessage(from: original), originalSendingTime: originalSendingTime) {
        case .content(let opened, _, _): return opened.envelope
        case .control, .duplicate: return nil
        }
    }

    private func decryptIncoming(
        _ message: XMPPMessage,
        originalSendingTime: OMEMOOriginalSendingTime?,
        optOutContext: OMEMOReceiveContext? = nil,
        validatingUserContent: (() throws -> Void)? = nil
    ) throws -> DecryptedIncoming {
        guard let from = message.from?.bare else { throw OmemoManagerError.invalidEncryptedPayload }
        let encryptedElements = message.children?.compactMap { $0 as? DDXMLElement }.filter { $0.localName == "encrypted" && $0.uri == Self.xmlns } ?? []
        guard encryptedElements.count == 1 else { throw OmemoManagerError.invalidEncryptedPayload }
        let encrypted = encryptedElements[0]
        func children(_ parent: DDXMLElement, _ name: String) -> [DDXMLElement] {
            parent.children?.compactMap { $0 as? DDXMLElement }.filter { $0.localName == name && $0.uri == Self.xmlns } ?? []
        }
        let headers = children(encrypted, "header")
        guard headers.count == 1 else { throw OmemoManagerError.invalidEncryptedPayload }
        let header = headers[0]
        let sid = Int(try OMEMO2BundleCodec.keyID(header.attributeStringValue(forName: "sid")))
        let storage = try retainedOMEMO2StorageForReceive()
        let localID = try storage.localBundle().deviceID
        let keyGroups = children(header, "keys").filter { $0.attributeStringValue(forName: "jid") == owner }
        guard keyGroups.count <= 1 else { throw OmemoManagerError.invalidEncryptedPayload }
        let matches = keyGroups.first.map { children($0, "key").filter { $0.attributeStringValue(forName: "rid") == String(localID) } } ?? []
        guard !matches.isEmpty else { throw OmemoManagerError.missingRecipientKey }
        guard matches.count == 1, let encoded = matches[0].stringValue else { throw OmemoManagerError.invalidEncryptedPayload }
        let kex = matches[0].attributeStringValue(forName: "kex")
        guard kex == nil || ["true", "false", "1", "0"].contains(kex!) else { throw OmemoManagerError.invalidEncryptedPayload }
        let keyExchange = kex == "true" || kex == "1"
        let data = try Omemo2PayloadCodec.decodeBase64(encoded)
        let payloads = children(encrypted, "payload")
        guard payloads.count <= 1 else { throw OmemoManagerError.invalidEncryptedPayload }
        let payload = try payloads.first.map { try Omemo2PayloadCodec.decodeBase64($0.stringValue ?? "") }
        if let payload, payload.isEmpty || !payload.count.isMultiple(of: 16) {
            throw OmemoManagerError.invalidEncryptedPayload
        }
        let ciphertext = try OMEMO2Ciphertext(data: data, keyExchange: keyExchange)
        guard let replayFingerprint = OMEMO2ReplayProtection.fingerprint(for: message, owner: owner, localDeviceID: localID) else {
            throw OmemoManagerError.invalidEncryptedPayload
        }
        refreshDevicesForUnknownSender(jid: from, deviceID: sid)
        let previousSessionIdentity = try storage.sessionMetadata(jid: from, deviceID: sid)?.remoteIdentityKey
        var opened: Omemo2PayloadCodec.OpenedPayload?
        var authenticatedIdentity: Data?
        var materializationID: String?
        do {
            _ = try storage.decrypt(ciphertext, jid: from, deviceID: sid, replayFingerprint: replayFingerprint, previouslyAuthenticated: {
                OMEMO2ReplayProtection.hasVerifiedHistory(fingerprint: replayFingerprint, owner: self.owner)
            }, retainingSyncContent: optOutContext == .syncPreview,
            recoveringSyncContent: optOutContext == .archive,
            materializationIdentity: { materializationID }, updatingIdentity: { identity in
                try self.updateAuthenticatedOMEMO2Identity(identity, jid: from, deviceID: sid, previousSessionIdentity: previousSessionIdentity)
            }, recordingOptOut: {
                guard let opened, let context = optOutContext, from != self.owner, message.type != "groupchat",
                      let request = SCEReceivePolicy.children(of: opened.content, named: "opt-out", xmlns: Self.xmlns).first else { return nil }
                let protectedDate = try SCEReceivePolicy.children(of: opened.envelope, named: "time", xmlns: "urn:xmpp:sce:1")
                    .first?.attributeStringValue(forName: "stamp").map { try Omemo2PayloadCodec.timestamp($0) }
                let reason = SCEReceivePolicy.children(of: request, named: "reason", xmlns: Self.xmlns)
                    .first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                let historical: Bool
                switch context {
                case .archive, .carbon, .syncPreview: historical = true
                case .live, .push, .modify: historical = false
                }
                return OMEMO2OptOutRequest(jid: from, fingerprint: replayFingerprint, protectedDate: protectedDate,
                                          reason: reason, historical: historical)
            }, authenticatedIdentity: { identity in
                authenticatedIdentity = identity
            }) { plaintext in
                opened = try Omemo2PayloadCodec.openVerified(payload, keyAndMAC: plaintext, expectedFrom: from, expectedTo: message.to?.bare ?? owner, requireTo: message.type == "groupchat", originalSendingTime: originalSendingTime)
                if let opened {
                    if Self.hasUserMessageContent(opened.content) {
                        try validatingUserContent?()
                        let clean = XMPPMessage(from: SCEReceivePolicy.sanitized(message, content: opened.content))
                        let identifier = getUniqueMessageId(clean, owner: owner)
                        materializationID = identifier.isEmpty ? nil : identifier
                    }
                }
            }
        } catch OMEMO2StorageError.authenticatedDuplicate {
            return .duplicate
        } catch OMEMO2StorageError.missingSession {
            if !keyExchange { recoverMissingOMEMO2Session(jid: from, deviceID: sid) }
            throw OMEMO2StorageError.missingSession
        }
        // Public identity projection has also succeeded before committing the
        // secret state. Receiving an identity never grants device trust.
        do { try OMEMO2OptOutPolicy.mirror(storage, in: WRealm.safe()) }
        catch { DDLogDebug("OMEMO2 opt-out projection will be retried") }
        if keyExchange {
            omemo2MaintenanceLock.lock()
            _ = try? storage.replenishPreKeys()
            shouldPublicate = true
            omemo2MaintenanceLock.unlock()
            AccountManager.shared.find(for: owner)?.action { _, stream in
                self.retryOMEMO2BundlePublication(on: stream)
            }
        }
        flushOMEMO2Controls()
        guard let opened else { return .control }
        guard let authenticatedIdentity else { throw OmemoManagerError.invalidDecryptedPayload }
        let sender = try authenticatedOMEMO2Sender(identity: authenticatedIdentity, jid: from, deviceID: sid)
        return .content(opened, .omemo2, sender)
    }

    /// An archived snapshot may authenticate a different identity than the
    /// current session. Compare only its actual key to the existing scoped
    /// device projection; history membership does not grant or revoke trust.
    private func authenticatedOMEMO2Sender(identity: Data, jid: String, deviceID: Int) throws -> OMEMOAuthenticatedSender {
        let fingerprint = try Omemo2IdentityRepresentation.fingerprint(for: identity)
        let isTrusted: Bool
        do {
            let realm = try WRealm.safe()
            let primary = SignalDeviceStorageItem.genPrimary(owner: owner, jid: jid, deviceId: deviceID)
            let device = realm.object(ofType: SignalDeviceStorageItem.self, forPrimaryKey: primary)
            isTrusted = device?.owner == owner && device?.jid == jid && device?.deviceId == deviceID &&
                device?.state == .trusted && device?.fingerprint == fingerprint
        } catch {
            isTrusted = false
        }
        return OMEMOAuthenticatedSender(owner: owner, jid: jid, deviceID: deviceID,
                                        identityFingerprint: fingerprint, isTrusted: isTrusted)
    }

    private func updateAuthenticatedOMEMO2Identity(_ identity: Data, jid: String, deviceID: Int, previousSessionIdentity: Data?) throws {
        let realm = try WRealm.safe()
        let primary = SignalDeviceStorageItem.genPrimary(owner: owner, jid: jid, deviceId: deviceID)
        let device = realm.object(ofType: SignalDeviceStorageItem.self, forPrimaryKey: primary) ?? SignalDeviceStorageItem()
        let trustedPrimary = SignalTrustedIdentityStoreageItem.genPrimary(owner: owner, jid: jid, deviceId: deviceID)
        let trusted = realm.object(ofType: SignalTrustedIdentityStoreageItem.self, forPrimaryKey: trustedPrimary)
        let old = trusted?.identity ?? realm.object(ofType: SignalIdentityStorageItem.self, forPrimaryKey: primary)?.identityKey.flatMap { Data(base64Encoded: $0) } ?? previousSessionIdentity
        let same = old.flatMap { try? Omemo2IdentityRepresentation.canonicalRawX25519(storedIdentityKey: $0) } == (try Omemo2IdentityRepresentation.rawX25519(identityKey: identity))
        try realm.write {
            if device.realm == nil { device.owner = owner; device.jid = jid; device.deviceId = deviceID; device.primary = primary }
            if !same && (old != nil || device.state == .trusted) {
                device.state = .fingerprintChanged; device.trustedByDeviceId = nil; device.isTrustedByCertificate = false
                if let trusted { realm.delete(trusted) }
            }
            device.fingerprint = try Omemo2IdentityRepresentation.fingerprint(for: identity)
            realm.add(device, update: .modified)
            if same, let trusted { trusted.identity = identity }
        }
    }
}
