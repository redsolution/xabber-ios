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
import RxCocoa

internal enum ArchivePersistencePriority: Int, Comparable {
    case background = 0
    case interactive = 1

    static func < (lhs: ArchivePersistencePriority, rhs: ArchivePersistencePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum SavedMessageStatePolicy {
    struct Presentation: Equatable {
        let effectiveState: MessageStorageItem.MessageSendingState
        let showsDeliveryIndicator: Bool
        let shouldSendDisplayedMarker: Bool
    }

    static func presentation(
        for item: MessageStorageItem,
        displayAuthorJid: String,
        isSavedForward: Bool,
        isDirectSavedNote: Bool,
        currentUserJid: String
    ) -> Presentation {
        guard item.conversationType == .saved else {
            return Presentation(
                effectiveState: item.state,
                showsDeliveryIndicator: item.outgoing,
                shouldSendDisplayedMarker: shouldSendDisplayedMarker(for: item)
            )
        }

        let authoredByCurrentUser = isDirectSavedNote || isSameBareJid(displayAuthorJid, currentUserJid)
        let hasProof = hasArchiveOrServiceProof(item)
        if !authoredByCurrentUser && hasProof {
            return Presentation(
                effectiveState: .none,
                showsDeliveryIndicator: false,
                shouldSendDisplayedMarker: false
            )
        }

        let effectiveState: MessageStorageItem.MessageSendingState = hasProof
            ? .read
            : pendingState(for: item.state)
        return Presentation(
            effectiveState: effectiveState,
            showsDeliveryIndicator: authoredByCurrentUser || isPendingState(effectiveState),
            shouldSendDisplayedMarker: false
        )
    }

    static func shouldSendDisplayedMarker(for item: MessageStorageItem) -> Bool {
        shouldSendDisplayedMarker(conversationType: item.conversationType)
    }

    static func shouldSendDisplayedMarker(
        conversationType: ClientSynchronizationManager.ConversationType
    ) -> Bool {
        conversationType != .saved
    }

    private static func hasArchiveOrServiceProof(_ item: MessageStorageItem) -> Bool {
        item.mamArchiveId.isNotEmpty ||
        item.archivedId.isNotEmpty ||
        item.state == .none ||
        item.state == .sended ||
        item.state == .deliver ||
        item.state == .read
    }

    private static func pendingState(
        for state: MessageStorageItem.MessageSendingState
    ) -> MessageStorageItem.MessageSendingState {
        switch state {
        case .notSended, .none:
            return .sending
        default:
            return state
        }
    }

    private static func isPendingState(_ state: MessageStorageItem.MessageSendingState) -> Bool {
        state == .sending || state == .uploading || state == .notSended
    }

    private static func isSameBareJid(_ lhs: String, _ rhs: String) -> Bool {
        normalizedBareJid(lhs).caseInsensitiveCompare(normalizedBareJid(rhs)) == .orderedSame
    }

    private static func normalizedBareJid(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return XMPPJID(string: trimmed)?.bare ?? trimmed
    }
}

class MessageManager: AbstractXMPPManager {
    /// Optional explicit protected source for isolated fixtures. Production
    /// resolves the account's existing OMEMO storage when this is nil.
    internal var omemo2OptOutStorage: XabberOMEMO2Storage?

    internal final class ArchivePersistenceRequest {
        let queryId: String
        let sequence: UInt64
        var priority: ArchivePersistencePriority
        var expectedReceivedCount: Int?
        var completions: [(ArchivePersistenceSummary) -> Void]
        /// Opaque process-local instrumentation only. The private query key is
        /// deliberately not part of this context or any emitted record.
        var traceContext: ChatOpenPerformanceTraceContext?
        var didStartPersistence = false
        var isAwaitingIngress = false

        init(
            queryId: String,
            sequence: UInt64,
            priority: ArchivePersistencePriority,
            expectedReceivedCount: Int?,
            traceContext: ChatOpenPerformanceTraceContext?,
            completion: ((ArchivePersistenceSummary) -> Void)?
        ) {
            self.queryId = queryId
            self.sequence = sequence
            self.priority = priority
            self.expectedReceivedCount = expectedReceivedCount
            self.traceContext = traceContext
            self.completions = completion.map { [$0] } ?? []
        }
    }

    internal final class QueuedMutationPersistenceRequest {
        let archivedId: String
        let completion: () -> Void

        init(
            archivedId: String,
            completion: @escaping () -> Void
        ) {
            self.archivedId = archivedId
            self.completion = completion
        }
    }
    
    internal struct ScheduledMessage: Hashable {
        let body: String
        let to: String
    }

    internal struct LastChatReadTarget: Equatable {
        let jid: String
        let conversationType: ClientSynchronizationManager.ConversationType
        let lastMessagePrimary: String?
        let lastMessageId: String
    }

    #if DEBUG || CHAT_PERFORMANCE_LAB
    internal enum ReadMessageDurableMutationPhase: Equatable {
        case attempted
        case committed
    }

    internal struct ReadMessageDurableMutationEvent: Equatable {
        let owner: String
        let primary: String
        let phase: ReadMessageDurableMutationPhase
    }
    #endif
    
    struct PrereadedMessagesItem: Hashable, Equatable {
        static func == (lhs: PrereadedMessagesItem, rhs: PrereadedMessagesItem) -> Bool {
            return lhs.messageId == rhs.messageId && lhs.jid == rhs.jid && lhs.stanzaId == rhs.stanzaId
        }
        let messageId: String
        let stanzaId: String
        let date: Date
        let jid: String
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(messageId)
            hasher.combine(stanzaId)
            hasher.combine(jid)
        }
    }
    
    class PrereadedConversationItem: Hashable, Equatable {
        static func == (lhs: PrereadedConversationItem, rhs: PrereadedConversationItem) -> Bool {
            return lhs.conversationType == rhs.conversationType && lhs.jid == rhs.jid
        }
        
        var conversationType: ClientSynchronizationManager.ConversationType
        var date: Date
        var jid: String
        
        init(conversationType: ClientSynchronizationManager.ConversationType, date: Date, jid: String) {
            self.conversationType = conversationType
            self.date = date
            self.jid = jid
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(conversationType.rawValue)
            hasher.combine(jid)
        }
    }

    /// Proof from one validated plaintext query; never a global skipped ID.
    struct ArchiveLogicalDuplicateProof: Hashable {
        let queryID: String
        let conversation: ArchiveConversationKey
        let canonicalCursor: ArchiveCursor
        let duplicateCursor: ArchiveCursor
        let canonicalPrimaryID: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.queryID.utf8.elementsEqual(rhs.queryID.utf8) &&
                lhs.conversation.owner.utf8.elementsEqual(rhs.conversation.owner.utf8) &&
                lhs.conversation.jid.utf8.elementsEqual(rhs.conversation.jid.utf8) &&
                lhs.conversation.conversationTypeRaw.utf8.elementsEqual(rhs.conversation.conversationTypeRaw.utf8) &&
                lhs.canonicalCursor == rhs.canonicalCursor && lhs.duplicateCursor == rhs.duplicateCursor &&
                lhs.canonicalPrimaryID.utf8.elementsEqual(rhs.canonicalPrimaryID.utf8)
        }

        func hash(into hasher: inout Hasher) {
            for value in [queryID, conversation.owner, conversation.jid,
                conversation.conversationTypeRaw, canonicalPrimaryID] {
                hasher.combine(Data(value.utf8))
            }
            hasher.combine(canonicalCursor)
            hasher.combine(duplicateCursor)
        }
    }

    struct ArchivePersistenceSummary: Equatable {
        private static let separator = "\u{1F}"

        var received: Int = 0
        var queued: Int = 0
        var savedNew: Int = 0
        var updatedExisting: Int = 0
        var skipped: Int = 0
        var failed: Int = 0
        private(set) var skippedArchiveIds: Set<ArchiveCursor> = []
        private(set) var provenLogicalDuplicates: Set<ArchiveLogicalDuplicateProof> = []
        private var visibleRowsByConversationKey: [String: Int] = [:]
        private var persistedArchiveIdsByConversationKey: [String: Set<ArchiveCursor>] = [:]

        var persistedRows: Int {
            savedNew + updatedExisting
        }

        var processedRows: Int {
            savedNew + updatedExisting + skipped + failed
        }

        var visibleRowCount: Int {
            visibleRowsByConversationKey.values.reduce(0, +)
        }

        var visibleConversationCount: Int {
            visibleRowsByConversationKey.count
        }

        var isEmpty: Bool {
            received == 0 &&
            queued == 0 &&
            savedNew == 0 &&
            updatedExisting == 0 &&
            skipped == 0 &&
            failed == 0 &&
            skippedArchiveIds.isEmpty &&
            provenLogicalDuplicates.isEmpty &&
            visibleRowsByConversationKey.isEmpty &&
            persistedArchiveIdsByConversationKey.isEmpty
        }

        mutating func merge(_ other: ArchivePersistenceSummary) {
            received += other.received
            queued += other.queued
            savedNew += other.savedNew
            updatedExisting += other.updatedExisting
            skipped += other.skipped
            failed += other.failed
            skippedArchiveIds.formUnion(other.skippedArchiveIds)
            provenLogicalDuplicates.formUnion(other.provenLogicalDuplicates)
            other.visibleRowsByConversationKey.forEach { key, value in
                visibleRowsByConversationKey[key, default: 0] += value
            }
            other.persistedArchiveIdsByConversationKey.forEach { key, archiveIds in
                persistedArchiveIdsByConversationKey[key, default: []].formUnion(archiveIds)
            }
        }

        mutating func recordProvenLogicalDuplicate(_ proof: ArchiveLogicalDuplicateProof) {
            provenLogicalDuplicates.insert(proof)
        }

        mutating func recordSkippedArchiveId(_ archiveId: String) {
            guard let cursor = ArchiveCursor(rawValue: archiveId) else {
                return
            }
            skippedArchiveIds.insert(cursor)
        }

        mutating func recordVisibleRow(
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) {
            visibleRowsByConversationKey[
                Self.conversationKey(owner: owner, jid: jid, conversationType: conversationType),
                default: 0
            ] += 1
        }

        func visibleRows(
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) -> Int {
            visibleRowsByConversationKey[
                Self.conversationKey(owner: owner, jid: jid, conversationType: conversationType)
            ] ?? 0
        }

        mutating func recordPersistedArchiveId(
            _ archiveId: String,
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) {
            guard let cursor = ArchiveCursor(rawValue: archiveId) else {
                return
            }
            persistedArchiveIdsByConversationKey[
                Self.conversationKey(owner: owner, jid: jid, conversationType: conversationType),
                default: []
            ].insert(cursor)
        }

        func containsPersistedArchiveIds(
            _ archiveIds: Set<ArchiveCursor>,
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) -> Bool {
            guard archiveIds.isNotEmpty else {
                return false
            }
            let persistedArchiveIds = persistedArchiveIds(
                owner: owner,
                jid: jid,
                conversationType: conversationType
            )
            return archiveIds.isSubset(of: persistedArchiveIds)
        }

        func persistedArchiveIds(
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) -> Set<ArchiveCursor> {
            persistedArchiveIdsByConversationKey[
                Self.conversationKey(owner: owner, jid: jid, conversationType: conversationType)
            ] ?? []
        }

        func persistedArchiveIdCount(
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) -> Int {
            persistedArchiveIds(
                owner: owner,
                jid: jid,
                conversationType: conversationType
            ).count
        }

        func performanceSnapshot(
            durationMs: Int = 0,
            referencePrepareMs: Int = 0,
            referenceCount: Int = 0
        ) -> ChatPerformanceMetricSnapshot {
            ChatPerformanceMetricSnapshot(
                phase: .messagePersistence,
                counters: [
                    "received": received,
                    "queued": queued,
                    "savedNew": savedNew,
                    "updatedExisting": updatedExisting,
                    "skipped": skipped,
                    "failed": failed,
                    "persistedRows": persistedRows,
                    "processedRows": processedRows,
                    "visibleRows": visibleRowCount,
                    "visibleConversationCount": visibleConversationCount,
                    "durationMs": durationMs,
                    "referencePrepareMs": referencePrepareMs,
                    "referenceCount": referenceCount
                ]
            )
        }

        private static func conversationKey(
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType
        ) -> String {
            [owner, jid, conversationType.rawValue].joined(separator: separator)
        }
    }
    
    var prereadedMessages: Array<PrereadedMessagesItem> = Array()
    var prereadedConversation: Array<PrereadedConversationItem> = Array()
    
    var queue: DispatchQueue
    internal let queueSpecificKey = DispatchSpecificKey<String>()
    internal let queueSpecificValue: String
    
    
    internal var receiverSubscribtion: Disposable? = nil
    internal var receiverBag: DisposeBag = DisposeBag()
    internal var messagesQueue: BehaviorRelay<Set<MessageQueueItem>> = BehaviorRelay(value: Set<MessageQueueItem>())
    internal var queuedMessages: Set<MessageQueueItem> = Set<MessageQueueItem>()
    internal var isReceiverActive: Bool = false
    internal var isQueuedMessagesDrainScheduled: Bool = false
    internal var queuedMessageCountsByQueryId: [String: Int] = [:]
    internal var inFlightMessageCountsByQueryId: [String: Int] = [:]
    internal var archivePersistenceSummariesByQueryId: [String: ArchivePersistenceSummary] = [:]
    /// Archive queries registered by a consumer that requires a durable page
    /// boundary. Their rows stay in the serialized receiver buffer until the
    /// matching terminal event flushes the whole query in bounded chunks.
    internal var archiveQueryBatchIds: Set<String> = []
    internal let archivePersistenceSchedulingLock = NSLock()
    internal var reconciledArchiveIngressExpectationsByQueryId: [String: Int] = [:]
    internal var archivePersistencePriorityByQueryId: [String: ArchivePersistencePriority] = [:]
    internal var sealedArchivePersistenceRequestsByQueryId: [String: ArchivePersistenceRequest] = [:]
    /// Immutable terminal summaries outlive mutable accumulator cleanup so a
    /// late final/unregister observer receives the same result. A new batch
    /// with the same query id invalidates its entry.
    internal var completedArchiveQueryBatchSummariesByQueryId: [String: ArchivePersistenceSummary] = [:]
    internal var completedArchiveQueryBatchSummaryOrder: [String] = []
    internal var archivePersistenceRequestSequence: UInt64 = 0
    internal var isArchivePersistencePumpScheduled = false
    /// Retract/rewrite notifications may arrive while their target MAM stanza
    /// is still buffered. These requests persist only matching rows and wait
    /// behind every sealed interactive archive chunk.
    internal var deferredQueuedMutationPersistenceRequests: [
        QueuedMutationPersistenceRequest
    ] = []
    internal let completedArchiveQueryBatchSummaryCapacity = 128
    internal var archiveQueryIdPersistenceResolver: ((String?) -> Bool)?
    internal var archiveBatchSaveFailureInjector: (() throws -> Void)?
    internal var archiveBatchAfterCanonicalWritesFailureInjector: (() throws -> Void)?
    internal var messagePersistenceChunkSize: Int = 100
    internal var messagePersistenceChunkSizes: [Int] = []
    internal var messagePersistenceChunkObserver: ((Int, Int) -> Void)?
    internal var ordinaryDrainWillExecuteHook: (() -> Void)?
    /// Optional effects wait here until the matching durable query terminal.
    /// The value contains detached primitives only; Realm objects never cross
    /// from message persistence into background work.
    internal var pendingPostPersistenceEffectsByQueryId: [
        String: PostPersistenceEffects
    ] = [:]
    internal var postPersistenceEffectsHeldForTransportQueryIds: Set<String> = []
    internal let postPersistenceEffectsQueue = DispatchQueue(
        label: "com.xabber.message-persistence.optional-effects",
        qos: .utility,
        autoreleaseFrequency: .workItem
    )
    internal var sensitiveMediaAnalysisScheduler: ([String]) -> Void = {
        primaryKeys in
        SensitiveMediaAnalysisService.shared.checkIsSensitive(
            messageReferencePrimaryKeys: primaryKeys
        )
    }
    internal var videoPreviewScheduler: ([String]) -> Void = { primaryKeys in
        primaryKeys.forEach {
            MessageReferenceStorageItem.videoPreviewScheduler.schedule(
                referencePrimary: $0
            )
        }
    }
    #if DEBUG || CHAT_PERFORMANCE_LAB
    internal var readMessageDurableMutationObserverForTests:
        ((ReadMessageDurableMutationEvent) -> Void)?
    #endif
    
    internal var senderBag: DisposeBag = DisposeBag()

    /// Presentation handoff after an outgoing row commits, including scheduled
    /// sent carbons waiting for archive proof.
    internal var localOutgoingAdmissionPublisher:
        (ChatTimelineLocalOutgoingAdmission) -> Void = { admission in
            guard let account = AccountManager.shared.find(
                for: admission.conversation.owner
            ) else {
                return
            }
            Task { [archiveEngine = account.archiveEngine] in
                await archiveEngine.localOutgoingDidPersist(admission)
            }
        }
    
    internal var stanzaQueue: BehaviorRelay<Array<XMPPMessage>> = BehaviorRelay<Array<XMPPMessage>>(value: Array<XMPPMessage>())
    
    internal var updateSendingMessagesTimer: Timer? = nil
    
    
    init(withOwner owner: String, activeStream: Bool) {
        self.queueSpecificValue = "com.xabber.messages.transmitter.\(owner).\(UUID().uuidString)"
        self.queue = DispatchQueue(
            label: self.queueSpecificValue,
            qos: .default,
            attributes: [],
            autoreleaseFrequency: .never,
            target: nil
        )
        self.queue.setSpecific(key: self.queueSpecificKey, value: self.queueSpecificValue)
        
        super.init(withOwner: owner)
        subscribe(activeStream)
        if activeStream {
            AccountSendCoordinator.restoreRecoverableRegularMessages(owner: self.owner)
        }
    }
    
    deinit {
        
    }
    
    internal func subscribe(_ activeStream: Bool) {
        subscribeReceiver()
        subscribeSender()
        if self.updateSendingMessagesTimer != nil {
            self.updateSendingMessagesTimer?.fire()
            self.updateSendingMessagesTimer?.invalidate()
            self.updateSendingMessagesTimer = nil
        }
        self.updateSendingMessagesTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { (_) in
            do {
                let realm = try  WRealm.safe()
                
                let sendingMessages = realm
                    .objects(MessageStorageItem.self)
                    .filter("owner == %@ AND state_ IN %@", self.owner, [MessageStorageItem.MessageSendingState.sending.rawValue, MessageStorageItem.MessageSendingState.uploading.rawValue])
                var toEdit: Set<String> = Set<String>()
                var toResend: Set<String> = Set<String>()
                sendingMessages.forEach {
                    message in
                    if message.displayAs == .text && message.conversationType == .regular {
                        return
                    }
                    if [.text].contains(message.displayAs) {
                        if Date().timeIntervalSince(message.date) > 10 {
                            let primary = message.primary
                            toResend.insert(primary)
                        } else if Date().timeIntervalSince(message.date) > 60 {
                            let primary = message.primary
                            toEdit.insert(primary)
                        }
                    } else {
                        var totalAttachesSize: Int = 0
                        totalAttachesSize = message.references.toArray().compactMap ({ return $0.sizeInBytesRaw }).reduce(0, +)
                        let totalSeconds = 60 + (totalAttachesSize / 1024 / 32)
                        if Date().timeIntervalSince(message.date) > TimeInterval(totalSeconds) {
                            let primary = message.primary
                            toEdit.insert(primary)
                        }
                    }
                }
                if toResend.isNotEmpty {
                    AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                        toResend.forEach {
                            primary in
                            user.messages.retrySending(item: primary)
                        }
                    })
                }
                if toEdit.isEmpty { return }
                let collection = realm
                    .objects(MessageStorageItem.self)
                    .filter("primary IN %@", Array(toEdit))
                try realm.write {
                    collection.forEach {
                        $0.state = .error
                        $0.messageError = "Stream was disconnected".localizeString(id: "stream_was_disconnected_error", arguments: [])
                        realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(jid: $0.opponent, owner: $0.owner, conversationType: $0.conversationType))?.hasErrorInChat = true
                    }
                }
            } catch {
                DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
            }
        }
        RunLoop.main.add(self.updateSendingMessagesTimer!, forMode: RunLoop.Mode.default)
    }
    
    internal func unsubscribe() {
        
    }
    
    func readAllMessages() {
        do {
            let realm = try WRealm.safe()
            realm
                .objects(LastChatsStorageItem.self)
                .filter("isArchived == false AND owner == %@", self.owner)
                .forEach { self.readLastMessage(jid: $0.jid, conversationType: $0.conversationType) }
        } catch {
            DDLogDebug("MessagesManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    func readLastMessage(jid: String, conversationType: ClientSynchronizationManager.ConversationType) {
        do {
            let realm = try WRealm.safe()
            guard let instance = realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: owner,
                    conversationType: conversationType
                )
            ) else {
                return
            }

            readLastMessage(
                LastChatReadTarget(
                    jid: jid,
                    conversationType: conversationType,
                    lastMessagePrimary: instance.lastMessage?.primary,
                    lastMessageId: instance.lastMessageId
                )
            )
        } catch {
            DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
        }
    }

    func readLastMessage(_ target: LastChatReadTarget) {
        do {
            let realm = try WRealm.safe()
            if let primary = target.lastMessagePrimary,
               realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary) != nil {
                self.readMessage(primary, last: true)
                return
            }

            if let instance = realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: target.jid,
                    owner: owner,
                    conversationType: target.conversationType
                )
            ) {
                let boundaryId = target.lastMessageId.isEmpty ? instance.lastMessageId : target.lastMessageId
                guard !realm.isInWriteTransaction else { return }
                var canSend = false
                try realm.write {
                    guard !instance.isInvalidated else { return }
                    if target.conversationType == .regular,
                       realm.objects(MessageStorageItem.self).filter(
                        "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND liveUnreadMembershipUnknown == true",
                        owner, target.jid, target.conversationType.rawValue
                       ).first != nil { return }
                    LastChatUnreadCounter.clearAll(to: instance, boundaryId: boundaryId, realm: realm)
                    canSend = true
                }
                guard canSend else { return }
                if !boundaryId.isEmpty,
                   SavedMessageStatePolicy.shouldSendDisplayedMarker(conversationType: target.conversationType) {
                    AccountManager.shared.find(for: self.owner)?.action { user, stream in
                        guard AccountManager.shared.find(for: self.owner) === user,
                              user.xmppStream === stream,
                              let currentRealm = try? WRealm.safe() else { return }
                        if target.conversationType == .regular,
                           currentRealm.objects(MessageStorageItem.self).filter(
                            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND liveUnreadMembershipUnknown == true",
                            self.owner, target.jid, target.conversationType.rawValue
                           ).first != nil { return }
                        user.chatMarkers.displayedById(stream, jid: target.jid, messageId: boundaryId,
                            conversationType: target.conversationType)
                    }
                }
            }
        } catch {
            DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    internal enum RangeReadResult: Equatable {
        case committed
        case blockedByUnresolved
        case notPerformed
    }

    @discardableResult
    func readMessage(_ primary: String, last: Bool, sendsDisplayed: Bool = true,
        expectedLastMessagePrimary: String? = nil) -> RangeReadResult {
        do {
            let realm = try WRealm.safe()
            guard !realm.isInWriteTransaction,
                  let message = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
                  message.owner == owner else { return .notPerformed }
            let peer = message.opponent
            let type = message.conversationType
            let stanzaID = message.archivedId
            let shouldSendDisplayed = sendsDisplayed && SavedMessageStatePolicy.shouldSendDisplayedMarker(for: message)
            let requiresDurableReadTransition = !message.outgoing && !message.isRead
#if DEBUG || CHAT_PERFORMANCE_LAB
            if requiresDurableReadTransition {
                readMessageDurableMutationObserverForTests?(
                    ReadMessageDurableMutationEvent(owner: owner, primary: primary, phase: .attempted)
                )
            }
#endif
            var result: RangeReadResult = .notPerformed
            try realm.write {
                guard !message.isInvalidated, message.owner == owner,
                      message.opponent == peer, message.conversationType == type else { return }
                if let expectedLastMessagePrimary {
                    guard let current = realm.object(ofType: LastChatsStorageItem.self,
                        forPrimaryKey: LastChatsStorageItem.genPrimary(jid: peer, owner: owner, conversationType: type)),
                          current.isSynced, current.lastMessage?.primary == expectedLastMessagePrimary else { return }
                }
                if type == .regular, expectedLastMessagePrimary == nil,
                   realm.objects(MessageStorageItem.self).filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND liveUnreadMembershipUnknown == true",
                    owner, peer, type.rawValue
                   ).first != nil {
                    result = .blockedByUnresolved
                    return
                }
                if let chat = realm.object(ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(jid: peer, owner: owner, conversationType: type)),
                   chat.unread > 0 {
                    LastChatUnreadCounter.markRead(through: message, in: chat,
                        clearWholeDialog: last, realm: realm)
                }
                if message.outgoing {
                    result = .committed
                    return
                }
                let collection = realm.objects(MessageStorageItem.self).filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND date <= %@ AND state_ <= %@",
                    owner, peer, type.rawValue, message.date,
                    MessageStorageItem.MessageSendingState.read.rawValue
                )
                collection.forEach {
                    $0.isRead = true
                    $0.state = .read
                    if $0.readDate <= 1 { $0.readDate = Date().timeIntervalSince1970 }
                    if $0.afterburnInterval > 0 && $0.autoDeleteExpiresAt <= 0 && $0.burnDate <= 1 {
                        $0.burnDate = Date().timeIntervalSince1970 + $0.afterburnInterval
                    }
                }
                message.isRead = true
                message.state = .read
                // Persist an ordinary receipt intent atomically with this local
                // transition. A later unknown ingress may block transmission;
                // the normal retry scanner can resume once that gate clears.
                // This is never a deferred/exact-visible read intent.
                if requiresDurableReadTransition, shouldSendDisplayed, type == .regular,
                   message.normalDisplayedStanzaID.isEmpty {
                    _ = DeferredDisplayedMarkerStore.prepareNormalMarker(primary: primary,
                        markerTargetID: message.messageId,
                        stanzaID: "ChatMarkers: \(UUID().uuidString)", owner: owner, in: realm)
                }
                _ = MentionNotificationSync.reconcileMentionNotifications(for: owner, chats: [peer], in: realm)
                result = .committed
            }
            guard result == .committed else { return result }
            if message.outgoing { return .committed }
#if DEBUG || CHAT_PERFORMANCE_LAB
            if requiresDurableReadTransition, !message.isInvalidated, message.isRead {
                readMessageDurableMutationObserverForTests?(
                    ReadMessageDurableMutationEvent(owner: owner, primary: primary, phase: .committed)
                )
            }
#endif
            NotifyManager.shared.clearNotifications(forMessage: [stanzaID])
            if shouldSendDisplayed {
                AccountManager.shared.find(for: owner)?.action { user, stream in
                    guard AccountManager.shared.find(for: self.owner) === user,
                          user.xmppStream === stream,
                          let currentRealm = try? WRealm.safe() else { return }
                    if type == .regular,
                       currentRealm.objects(MessageStorageItem.self).filter(
                        "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND liveUnreadMembershipUnknown == true",
                        self.owner, peer, type.rawValue
                       ).first != nil { return }
                    user.chatMarkers.displayed(stream, message: primary)
                }
            }
            return .committed
        } catch {
            DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
            return .notPerformed
        }
    }

    public final func fail(message: XMPPMessage) {
        guard let elementId = message.elementID,
            let opponent = message.to?.bare,
            opponent != self.owner else {
                return
        }
        
        do {
            let realm = try  WRealm.safe()
            if let instance = realm
                .objects(MessageStorageItem.self)
                .filter("owner == %@ AND opponent == %@ AND messageId == %@", owner, opponent, elementId).first {
               
                try realm.write {
                    if instance.isInvalidated { return }
                    instance.messageError = "Connection error".localizeString(id: "CONNECTION_FAILED", arguments: [])
                    instance.state = .error
                    instance.references.forEach({
                        $0.hasError = true
                    })
                    realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(jid: instance.opponent, owner: instance.owner, conversationType: instance.conversationType))?.hasErrorInChat = true
                }
            }
        } catch {
            DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    public final func read(error message: XMPPMessage) -> Bool {
        guard let error = message.element(forName: "error"),
            let errorMessageRaw = error.children?.first?.name,
            let elementId = message.elementID,
            let opponent = message.to?.bare,
            opponent != self.owner else {
                return false
        }
        var errorMessage: String = "Internal error".localizeString(id: "message_manager_error_internal", arguments: [])
        switch errorMessageRaw {
        case "gone": errorMessage = "Contact unavailable".localizeString(id: "message_manager_error_contact_unavailable", arguments: [])
        case "forbidden": errorMessage = "Forbidden".localizeString(id: "message_manager_error_forbidden", arguments: [])
        case "feature-not-implemented": errorMessage = "Feature not implemented".localizeString(id: "message_manager_error_not_implemented", arguments: [])
        case "conflict": errorMessage = "Conflict".localizeString(id: "message_manager_error_conflict", arguments: [])
        case "bad-request": errorMessage = "Bad request".localizeString(id: "message_maanger_error_bad_request", arguments: [])
        case "internal-server-error": errorMessage = "Internal server error".localizeString(id: "message_manager_error_internal_server", arguments: [])
        case "item-not-found": errorMessage = "Item not found".localizeString(id: "message_manager_error_no_item", arguments: [])
        case "jid-malformed": errorMessage = "JID mailformed".localizeString(id: "message_manager_error_mailformed_jid", arguments: [])
        case "not-acceptable": errorMessage = "Not acceptable".localizeString(id: "message_manager_error_unacceptable", arguments: [])
        case "not-allowed": errorMessage = "Not allowed".localizeString(id: "message_manager_error_unallowed", arguments: [])
        case "not-authorized": errorMessage = "Not authorized".localizeString(id: "message_manager_error_unauthorized", arguments: [])
        case "policy-violation": errorMessage = "Policy violation".localizeString(id: "message_manager_error_policy", arguments: [])
        case "recipient-unavailable": errorMessage = "Recipient unavailable".localizeString(id: "message_manager_error_recipient", arguments: [])
        case "redirect": errorMessage = "Redirect".localizeString(id: "message_manager_error_redirect", arguments: [])
        case "remote-server-not-found": errorMessage = "Remote server not found".localizeString(id: "message_manager_error_no_remote_server", arguments: [])
        case "remote-server-timeout": errorMessage = "Remote server timeout".localizeString(id: "message_manager_error_server_timeout", arguments: [])
        case "subscription-required": errorMessage = "Subscription required".localizeString(id: "message_manager_error_no_subscription", arguments: [])
        case "undefined-condition": errorMessage = "Internal error".localizeString(id: "message_manager_error_internal", arguments: [])
        default: break
        }
        do {
            let realm = try  WRealm.safe()
            if let instance = realm
                .objects(MessageStorageItem.self)
                .filter("owner == %@ AND opponent == %@ AND messageId == %@", owner, opponent, elementId).first {
               
                try realm.write {
                    if instance.isInvalidated { return }
                    instance.messageError = errorMessage
                    instance.state = .error
                    instance.references.forEach({
                        $0.hasError = true
                    })
                    realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(jid: instance.opponent, owner: instance.owner, conversationType: instance.conversationType))?.hasErrorInChat = true
                }
                AccountManager.shared.find(for: self.owner)?.sendCoordinator.terminalFailure(
                    originId: elementId,
                    error: errorMessage
                )
            }
        } catch {
            DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
        }
        
        return true
    }
    
    static func remove(for owner: String, commitTransaction: Bool) {
        do {
            let realm = try  WRealm.safe()
            let messages = realm.objects(MessageStorageItem.self).filter("owner == %@", owner)
            let stanzas = realm.objects(MessageStanzaStorageItem.self).filter("owner == %@", owner)
            let inlines = realm.objects(MessageForwardsInlineStorageItem.self).filter("owner == %@", owner)
            let refs = realm.objects(MessageReferenceStorageItem.self).filter("owner == %@", owner)
            let calls = realm.objects(CallMetadataStorageItem.self).filter("owner == %@", owner)
            let uploadedFiles = realm.objects(ChatAttachmentUploadReceipt.self).filter("owner == %@", owner)

            let defaults  = UserDefaults.init(suiteName: CredentialsManager.uniqueAccessGroup())
            defaults?.removeObject(forKey: "com.xabber.messages.temporary.\(owner)")
            
            if commitTransaction {
                try realm.write {
                    realm.delete(messages)
                    realm.delete(inlines)
                    realm.delete(refs)
                    realm.delete(stanzas)
                    realm.delete(calls)
                    realm.delete(uploadedFiles)
                }
            } else {
                realm.delete(messages)
                realm.delete(inlines)
                realm.delete(refs)
                realm.delete(stanzas)
                realm.delete(calls)
                realm.delete(uploadedFiles)
            }
        } catch {
            DDLogDebug("cant remove messages for account \(owner)")
        }
    }
    
}
