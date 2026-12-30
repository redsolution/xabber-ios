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
import RxRealm


extension MessageManager {

    private func routeCanonicalGroupMessage(
        _ message: XMPPMessage
    ) -> Account.CanonicalGroupMessageRouting {
        if let account = AccountManager.shared.find(for: owner) {
            return account.routeCanonicalGroupMessage(message)
        }

        // A detached message manager has no repository owner. It may validate
        // and classify canonical traffic, but must never recreate legacy group
        // storage as a fallback.
        do {
            guard let event = try GroupStanzaRouter.route(message) else {
                return .notGroup
            }
            switch event {
            case .message:
                return .validatedMessage
            case .invite, .reducer, .iq:
                return .consumed
            }
        } catch {
            return .consumed
        }
    }

    @discardableResult
    internal func performMessageQueueSync<T>(_ block: () -> T) -> T {
        if DispatchQueue.getSpecific(key: self.queueSpecificKey) == self.queueSpecificValue {
            return block()
        }
        return self.queue.sync(execute: block)
    }

    internal func publishQueuedMessagesSnapshot() {
        self.messagesQueue.accept(self.queuedMessages)
    }

    private func adjustPendingMessageCount(
        _ storage: inout [String: Int],
        for queryId: String?,
        delta: Int
    ) {
        guard let queryId, queryId.isNotEmpty else {
            return
        }

        let nextValue = (storage[queryId] ?? 0) + delta
        if nextValue > 0 {
            storage[queryId] = nextValue
        } else {
            storage.removeValue(forKey: queryId)
        }
    }

    private func adjustQueuedMessageCounts(for items: some Sequence<MessageQueueItem>, delta: Int) {
        items.forEach { item in
            self.adjustPendingMessageCount(&self.queuedMessageCountsByQueryId, for: item.queryId, delta: delta)
        }
    }

    private func adjustInFlightMessageCounts(for items: some Sequence<MessageQueueItem>, delta: Int) {
        items.forEach { item in
            self.adjustPendingMessageCount(&self.inFlightMessageCountsByQueryId, for: item.queryId, delta: delta)
        }
    }

    private enum ArchivePersistenceOutcome: Equatable {
        case savedNew
        case updatedExisting
        case skipped
        case logicalDuplicate
        case failed
    }

    private struct ArchivePersistenceOutcomeItem {
        let queryIds: [String]
        let primaryID: String
        let owner: String
        let opponent: String
        let conversationType: ClientSynchronizationManager.ConversationType
        let archiveCursorID: String
        let isDeleted: Bool
        let outcome: ArchivePersistenceOutcome
        var scheduledDeliveryID: String? = nil
        var logicalDuplicateProof: ArchiveLogicalDuplicateProof? = nil
        var isSentCarbon = false
        var isLiveIncomingForTimeline = false
        var liveIncomingConnectionGeneration: UInt64?
        var resolvedPendingLocalDeletion = false
    }

    private func updateArchivePersistenceSummary(
        for queryId: String?,
        _ update: (inout ArchivePersistenceSummary) -> Void
    ) {
        guard let queryId,
              queryId.isNotEmpty else {
            return
        }

        var summary = self.archivePersistenceSummariesByQueryId[queryId] ?? ArchivePersistenceSummary()
        update(&summary)
        self.archivePersistenceSummariesByQueryId[queryId] = summary
    }

    private func queryIds(from message: MessageStorageItem) -> [String] {
        message.queryIds?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.isNotEmpty } ?? []
    }

    private func recordArchivePersistenceOutcomes(_ outcomes: [ArchivePersistenceOutcomeItem]) {
        self.performMessageQueueSync {
            outcomes.forEach { item in
                item.queryIds.forEach { queryId in
                    self.updateArchivePersistenceSummary(for: queryId) { summary in
                        switch item.outcome {
                        case .savedNew:
                            summary.savedNew += 1
                        case .updatedExisting:
                            summary.updatedExisting += 1
                        case .skipped:
                            summary.skipped += 1
                            if item.isDeleted { summary.recordSkippedArchiveId(item.archiveCursorID) }
                        case .logicalDuplicate:
                            if let proof = item.logicalDuplicateProof,
                               Data(proof.queryID.utf8) == Data(queryId.utf8) {
                                summary.skipped += 1
                                summary.recordProvenLogicalDuplicate(proof)
                            } else {
                                summary.failed += 1
                            }
                        case .failed:
                            summary.failed += 1
                        }

                        if (item.outcome == .savedNew || item.outcome == .updatedExisting),
                           !item.isDeleted {
                            summary.recordVisibleRow(
                                owner: item.owner,
                                jid: item.opponent,
                                conversationType: item.conversationType
                            )
                        }
                        if item.outcome == .savedNew || item.outcome == .updatedExisting {
                            summary.recordPersistedArchiveId(
                                item.archiveCursorID,
                                owner: item.owner,
                                jid: item.opponent,
                                conversationType: item.conversationType
                            )
                        }
                    }
                }
            }
        }
        if outcomes.contains(where: { $0.resolvedPendingLocalDeletion }) {
            AccountManager.shared.find(for: owner)?.action { account, stream in
                account.msgDeleteManager.drainPendingLocalDeletes(stream)
            }
        }
        let account = AccountManager.shared.find(for: owner)
        let incomingRows = outcomes.filter {
            $0.isLiveIncomingForTimeline && $0.queryIds.isEmpty &&
                ($0.outcome == .savedNew || $0.outcome == .updatedExisting) && !$0.isDeleted &&
                $0.liveIncomingConnectionGeneration != nil
        }
        let incomingByGeneration = Dictionary(grouping: incomingRows) { $0.liveIncomingConnectionGeneration! }
        if let account, !incomingByGeneration.isEmpty {
            Task { [archiveEngine = account.archiveEngine] in
                for (generation, generationRows) in incomingByGeneration {
                    let byConversation = Dictionary(grouping: generationRows) {
                        ArchiveConversationKey(owner: $0.owner, jid: $0.opponent, conversationType: $0.conversationType)
                    }
                    for (conversation, rows) in byConversation {
                        await archiveEngine.liveIncomingDidPersist(ChatTimelineLiveIncomingAdmission(
                            conversation: conversation, primaryIDs: rows.map(\.primaryID),
                            connectionGeneration: generation
                        ))
                    }
                }
            }
        }
        let liveRows = outcomes.filter {
            $0.queryIds.isEmpty &&
                ($0.outcome == .savedNew || $0.outcome == .updatedExisting) &&
                !$0.isDeleted
        }
        liveRows.forEach { row in
            let conversation = ArchiveConversationKey(
                owner: row.owner,
                jid: row.opponent,
                conversationType: row.conversationType
            )
            if let id = row.scheduledDeliveryID {
                localOutgoingAdmissionPublisher(.init(
                    conversation: conversation, primaryID: row.primaryID,
                    source: .scheduledDelivery(id: id)
                ))
            } else if row.isSentCarbon, let generation = row.liveIncomingConnectionGeneration {
                localOutgoingAdmissionPublisher(.init(
                    conversation: conversation, primaryID: row.primaryID,
                    source: .sentCarbon(generation: generation)
                ))
            }
            guard ArchiveCursor(rawValue: row.archiveCursorID) != nil, let account else { return }
            Task { [archiveEngine = account.archiveEngine] in
                await archiveEngine.liveMessageDidPersist(
                    conversation: conversation,
                    primaryID: row.primaryID
                )
            }
        }
    }

    private func stagePostPersistenceEffects(
        _ effects: PostPersistenceEffects,
        archiveQueryIdsByPrimary: [String: [String]]
    ) {
        guard !effects.isEmpty else {
            return
        }
        let queryIds = Set(
            archiveQueryIdsByPrimary.values.flatMap { $0 }
                .filter { $0.isNotEmpty }
        ).sorted()
        let terminalQueryId = self.performMessageQueueSync {
            queryIds.first { self.archiveQueryBatchIds.contains($0) }
        }
        guard let terminalQueryId else {
            self.schedulePostPersistenceEffects(effects)
            return
        }
        if queryIds.count > 1 {
            DDLogDebug(
                "MessageManager: optional effects received multiple archive query IDs; staging behind \(terminalQueryId)"
            )
        }
        self.performMessageQueueSync {
            self.pendingPostPersistenceEffectsByQueryId[
                terminalQueryId,
                default: PostPersistenceEffects()
            ].merge(effects)
        }
    }

    private func schedulePostPersistenceEffectsAfterTerminal(queryId: String) {
        let effects: PostPersistenceEffects? = self.performMessageQueueSync {
            guard !self.postPersistenceEffectsHeldForTransportQueryIds
                .contains(queryId) else {
                return nil
            }
            return self.pendingPostPersistenceEffectsByQueryId.removeValue(
                forKey: queryId
            )
        }
        guard let effects else {
            return
        }
        self.schedulePostPersistenceEffects(effects)
    }

    internal func holdPostPersistenceEffectsUntilArchiveTransportTerminal(
        queryId: String
    ) {
        guard queryId.isNotEmpty else { return }
        self.performMessageQueueSync {
            self.postPersistenceEffectsHeldForTransportQueryIds.insert(queryId)
        }
    }

    internal func releasePostPersistenceEffectsAfterArchiveTransportTerminal(
        queryId: String
    ) {
        guard queryId.isNotEmpty else { return }
        let effects = self.performMessageQueueSync {
            self.postPersistenceEffectsHeldForTransportQueryIds.remove(queryId)
            return self.pendingPostPersistenceEffectsByQueryId.removeValue(
                forKey: queryId
            )
        }
        guard let effects else { return }
        self.schedulePostPersistenceEffects(effects)
    }

    private func schedulePostPersistenceEffects(
        _ effects: PostPersistenceEffects
    ) {
        self.postPersistenceEffectsQueue.async { [weak self] in
            self?.executePostPersistenceEffects(effects)
        }
    }

    private func executePostPersistenceEffects(
        _ effects: PostPersistenceEffects
    ) {
        autoreleasepool {
            var clearedStanzaIDs: Set<String> = []
            var messagePrimariesToMarkRead: Set<String> = []
            if effects.readStateRequests.isNotEmpty ||
                effects.affectedGroupChats.isNotEmpty {
                do {
                    let realm = try WRealm.safe()
                    try realm.write {
                        clearedStanzaIDs = self.reconcileReadStates(
                            effects.readStateRequests,
                            in: realm
                        )
                        if effects.affectedGroupChats.isNotEmpty {
                            messagePrimariesToMarkRead = MentionNotificationSync
                                .reconcileMentionNotifications(
                                    for: self.owner,
                                    chats: effects.affectedGroupChats,
                                    in: realm
                                )
                        }
                    }
                } catch {
                    DDLogDebug(
                        "MessageManager optional reconciliation failed: \(error.localizedDescription)"
                    )
                }
            }

            if clearedStanzaIDs.isNotEmpty {
                NotifyManager.shared.clearNotifications(
                    forMessage: Array(clearedStanzaIDs)
                )
            }
            effects.notificationPayloads.forEach {
                NotifyManager.shared.update(
                    withMessage: $0.message,
                    messageId: $0.messageId,
                    username: $0.username,
                    opponent: $0.opponent,
                    owner: $0.owner,
                    date: $0.date,
                    displayName: $0.displayName,
                    imageUrl: $0.imageUrl,
                    conversationType: $0.conversationType,
                    preview: $0.preview
                )
            }
            messagePrimariesToMarkRead.sorted().forEach {
                self.readMessage($0, last: false)
            }

            if effects.needsEphemeralCleanup {
                AccountManager.shared.find(for: self.owner)?
                    .chatMarkers
                    .deleteEphemeralMessages()
            }
            self.reconcileDeliveredScheduleMarkers(
                messagePrimaryKeys: effects.scheduleMarkerMessagePrimaryKeys
            )
            let videoPreviewPrimaryKeys =
                effects.videoPreviewReferencePrimaryKeys.sorted()
            if videoPreviewPrimaryKeys.isNotEmpty {
                self.videoPreviewScheduler(videoPreviewPrimaryKeys)
            }
            let sensitiveMediaPrimaryKeys =
                effects.sensitiveMediaReferencePrimaryKeys.sorted()
            if sensitiveMediaPrimaryKeys.isNotEmpty {
                self.sensitiveMediaAnalysisScheduler(
                    sensitiveMediaPrimaryKeys
                )
            }
        }
    }

    private func reconcileDeliveredScheduleMarkers(
        messagePrimaryKeys: Set<String>
    ) {
        guard messagePrimaryKeys.isNotEmpty,
              let scheduleManager = AccountManager.shared
                .find(for: self.owner)?
                .messageSchedule else {
            return
        }
        do {
            let realm = try WRealm.safe()
            let messages = messagePrimaryKeys.compactMap { primary -> MessageStorageItem? in
                guard let stored = realm.object(
                    ofType: MessageStorageItem.self,
                    forPrimaryKey: primary
                ), stored.outgoing,
                   stored.systemMetadata?[XMPPMessageScheduleManager.metadataKey] != nil else {
                    return nil
                }
                let detached = MessageStorageItem()
                detached.owner = stored.owner
                detached.opponent = stored.opponent
                detached.outgoing = stored.outgoing
                detached.conversationType = stored.conversationType
                detached.systemMetadata = stored.systemMetadata
                return detached
            }
            scheduleManager.reconcileDeliveredScheduleMarkers(from: messages)
        } catch {
            DDLogDebug(
                "MessageManager optional schedule reconciliation failed: \(error.localizedDescription)"
            )
        }
    }

    private func archivePersistenceSummarySnapshot(forQueryId queryId: String) -> ArchivePersistenceSummary {
        self.archivePersistenceSummariesByQueryId[queryId] ?? ArchivePersistenceSummary()
    }

    internal func hasPendingMessages(forQueryId queryId: String) -> Bool {
        self.performMessageQueueSync {
            let hasBufferedRows =
                self.queuedMessages.contains { $0.queryId == queryId } ||
                (self.inFlightMessageCountsByQueryId[queryId] ?? 0) > 0
            self.archivePersistenceSchedulingLock.lock()
            let hasSealedPersistence =
                self.sealedArchivePersistenceRequestsByQueryId[queryId] != nil
            self.archivePersistenceSchedulingLock.unlock()
            return hasBufferedRows || hasSealedPersistence
        }
    }

    internal func shouldPersistArchiveQueryId(_ queryId: String?) -> Bool {
        if let archiveQueryIdPersistenceResolver {
            return archiveQueryIdPersistenceResolver(queryId)
        }

        return AccountManager.shared
            .find(for: owner)?
            .mam
            .shouldPersistArchiveQueryId(queryId) ?? false
    }

    internal func clearArchivePersistenceSummary(forQueryId queryId: String) {
        self.performMessageQueueSync {
            self.archivePersistenceSummariesByQueryId.removeValue(forKey: queryId)
        }
    }

    internal func clearArchivePersistenceSummaryWithoutWaiting(forQueryId queryId: String) {
        self.queue.async { [weak self] in
            self?.archivePersistenceSummariesByQueryId.removeValue(forKey: queryId)
        }
    }

    /// Transport preparation cannot wait for an older Realm chunk. Publish
    /// lock-owned admission metadata before wire send, then enqueue queue-owned
    /// bookkeeping ahead of every result ingress and persistence pump turn.
    internal func prepareArchiveTransportQueryBatch(
        queryId: String,
        priority: ArchivePersistencePriority
    ) {
        guard queryId.isNotEmpty else { return }
        archivePersistenceSchedulingLock.lock()
        let isNewBatch = archivePersistencePriorityByQueryId[queryId] == nil &&
            sealedArchivePersistenceRequestsByQueryId[queryId] == nil
        let currentPriority = archivePersistencePriorityByQueryId[queryId] ?? .background
        archivePersistencePriorityByQueryId[queryId] = max(currentPriority, priority)
        if isNewBatch {
            reconciledArchiveIngressExpectationsByQueryId.removeValue(forKey: queryId)
            completedArchiveQueryBatchSummariesByQueryId.removeValue(forKey: queryId)
            completedArchiveQueryBatchSummaryOrder.removeAll { $0 == queryId }
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.archivePersistenceSchedulingLock.lock()
            defer { self.archivePersistenceSchedulingLock.unlock() }
            // Lifecycle flush may have run on the message queue between the
            // immediate registration and this queued bookkeeping operation.
            guard self.archivePersistencePriorityByQueryId[queryId] != nil,
                  self.completedArchiveQueryBatchSummariesByQueryId[queryId] == nil else { return }
            if self.archiveQueryBatchIds.insert(queryId).inserted {
                self.pendingPostPersistenceEffectsByQueryId.removeValue(forKey: queryId)
            }
            self.postPersistenceEffectsHeldForTransportQueryIds.insert(queryId)
        }
        archivePersistenceSchedulingLock.unlock()
    }

    internal func beginArchiveQueryBatch(
        queryId: String,
        priority: ArchivePersistencePriority = .background
    ) {
        guard queryId.isNotEmpty else {
            return
        }
        self.performMessageQueueSync {
            let inserted = self.archiveQueryBatchIds.insert(queryId).inserted
            self.archivePersistenceSchedulingLock.lock()
            let currentPriority = self.archivePersistencePriorityByQueryId[queryId] ?? .background
            self.archivePersistencePriorityByQueryId[queryId] = max(currentPriority, priority)
            if inserted {
                self.reconciledArchiveIngressExpectationsByQueryId.removeValue(forKey: queryId)
                self.pendingPostPersistenceEffectsByQueryId
                    .removeValue(forKey: queryId)
                self.postPersistenceEffectsHeldForTransportQueryIds
                    .remove(queryId)
                self.completedArchiveQueryBatchSummariesByQueryId.removeValue(forKey: queryId)
                self.completedArchiveQueryBatchSummaryOrder.removeAll { $0 == queryId }
            }
            self.archivePersistenceSchedulingLock.unlock()
            ChatArchiveDebugTrace.log("messageArchiveBatchBegin", [
                ("activeBatchCount", self.archiveQueryBatchIds.count),
                ("priority", priority.rawValue)
            ])
        }
    }

    internal func promoteArchiveQueryBatch(queryId: String) {
        guard queryId.isNotEmpty else {
            return
        }
        self.archivePersistenceSchedulingLock.lock()
        let hasRegisteredBatch =
            self.archivePersistencePriorityByQueryId[queryId] != nil ||
            self.sealedArchivePersistenceRequestsByQueryId[queryId] != nil
        if hasRegisteredBatch {
            self.archivePersistencePriorityByQueryId[queryId] = .interactive
            self.sealedArchivePersistenceRequestsByQueryId[queryId]?.priority = .interactive
        }
        let activeRequestCount = self.sealedArchivePersistenceRequestsByQueryId.count
        self.archivePersistenceSchedulingLock.unlock()
        ChatArchiveDebugTrace.log("messageArchiveBatchPromote", [
            ("priority", ArchivePersistencePriority.interactive.rawValue),
            ("promoted", hasRegisteredBatch),
            ("activeRequestCount", activeRequestCount)
        ])
    }

    internal func isArchiveQueryBatchActive(queryId: String) -> Bool {
        guard queryId.isNotEmpty else {
            return false
        }
        return self.performMessageQueueSync {
            self.archiveQueryBatchIds.contains(queryId)
        }
    }

    /// Persists the matching query in one serialized queue operation. The
    /// underlying Realm writes remain bounded by `messagePersistenceChunkSize`
    /// (capped at 100) and unrelated/live rows remain eligible for normal drain.
    @discardableResult
    internal func finishArchiveQueryBatchSummary(queryId: String) -> ArchivePersistenceSummary {
        guard queryId.isNotEmpty else {
            return ArchivePersistenceSummary()
        }
        return self.performMessageQueueSync {
            self.archivePersistenceSchedulingLock.lock()
            let completedSummary = self.completedArchiveQueryBatchSummariesByQueryId[queryId]
            self.archivePersistenceSchedulingLock.unlock()
            if let completedSummary {
                return completedSummary
            }

            let summary = self.storeMessagesNowSummary(forQueryId: queryId)
            self.archiveQueryBatchIds.remove(queryId)
            let completions = self.completeArchivePersistenceRequest(
                queryId: queryId,
                summary: summary
            )
            ChatArchiveDebugTrace.log("messageArchiveBatchFinish", [
                ("persistedRows", summary.persistedRows),
                ("processedRows", summary.processedRows),
                ("activeBatchCount", self.archiveQueryBatchIds.count)
            ])
            self.scheduleQueuedMessagesDrainOnQueue()
            completions.forEach { $0(summary) }
            self.schedulePostPersistenceEffectsAfterTerminal(queryId: queryId)
            return summary
        }
    }

    internal func finishArchiveQueryBatchAsync(
        queryId: String,
        priority: ArchivePersistencePriority = .background,
        expectedReceivedCount: Int? = nil,
        completion: ((ArchivePersistenceSummary) -> Void)? = nil
    ) {
        self.sealArchiveQueryBatch(
            queryId: queryId,
            priority: priority,
            expectedReceivedCount: expectedReceivedCount,
            completion: completion
        )
    }

    internal func reconcileArchiveQueryBatchIngressExpectation(
        queryId: String, expectedReceivedCount: Int
    ) {
        guard queryId.isNotEmpty else { return }
        var shouldSchedulePump = false
        self.archivePersistenceSchedulingLock.lock()
        guard self.completedArchiveQueryBatchSummariesByQueryId[queryId] == nil else {
            self.archivePersistenceSchedulingLock.unlock()
            return
        }
        let expected = max(0, expectedReceivedCount)
        self.reconciledArchiveIngressExpectationsByQueryId[queryId] = expected
        if let request = self.sealedArchivePersistenceRequestsByQueryId[queryId] {
            request.expectedReceivedCount = expected
            request.isAwaitingIngress = false
            if !self.isArchivePersistencePumpScheduled {
                self.isArchivePersistencePumpScheduled = true
                shouldSchedulePump = true
            }
        }
        self.archivePersistenceSchedulingLock.unlock()
        if shouldSchedulePump {
            self.queue.async { [weak self] in self?.runArchivePersistencePumpTurn() }
        }
    }

    /// Releases the transport-ingress barrier after a real terminal cleanup.
    ///
    /// A raw MAM `<fin>` can reach the coordinator before all result envelopes
    /// enter MessageManager, so the normal persistence path must wait for the
    /// transport-derived expected count. Once the request itself has failed or
    /// is being explicitly finalized, no missing envelope may keep an
    /// interactive batch parked forever. Already delivered rows are still
    /// persisted and its existing completion observers receive one terminal.
    internal func releaseArchiveQueryBatchIngressExpectation(
        queryId: String
    ) {
        guard queryId.isNotEmpty else {
            return
        }
        self.queue.async { [weak self] in
            guard let self else {
                return
            }
            var didReleaseExpectation = false
            var shouldSchedulePump = false
            self.archivePersistenceSchedulingLock.lock()
            self.reconciledArchiveIngressExpectationsByQueryId.removeValue(forKey: queryId)
            if let request =
                    self.sealedArchivePersistenceRequestsByQueryId[queryId] {
                didReleaseExpectation = request.expectedReceivedCount != nil
                request.expectedReceivedCount = nil
                request.isAwaitingIngress = false
                if !self.isArchivePersistencePumpScheduled {
                    self.isArchivePersistencePumpScheduled = true
                    shouldSchedulePump = true
                }
            }
            self.archivePersistenceSchedulingLock.unlock()

            ChatArchiveDebugTrace.log(
                "messageArchiveBatchIngressExpectationReleased",
                [
                    ("released", didReleaseExpectation),
                    ("scheduled", shouldSchedulePump)
                ]
            )
            if shouldSchedulePump {
                self.queue.async { [weak self] in
                    self?.runArchivePersistencePumpTurn()
                }
            }
        }
    }

    internal func sealArchiveQueryBatch(
        queryId: String,
        priority: ArchivePersistencePriority? = nil,
        expectedReceivedCount: Int? = nil,
        completion: ((ArchivePersistenceSummary) -> Void)? = nil
    ) {
        guard queryId.isNotEmpty else {
            completion?(ArchivePersistenceSummary())
            return
        }

        var completedSummary: ArchivePersistenceSummary?
        var shouldSchedulePump = false
        var didJoin = false
        var effectivePriority = priority ?? .background
        var activeRequestCount = 0
        let traceContext = ChatArchivePerformanceTraceRegistry.shared.context(
            owner: self.owner,
            queryID: queryId
        )
        self.archivePersistenceSchedulingLock.lock()
        let exactExpectedCount = self.reconciledArchiveIngressExpectationsByQueryId[queryId]
        let effectiveExpectedCount = exactExpectedCount ?? expectedReceivedCount
        if let summary = self.completedArchiveQueryBatchSummariesByQueryId[queryId] {
            completedSummary = summary
        } else {
            let registeredPriority = self.archivePersistencePriorityByQueryId[queryId] ?? .background
            effectivePriority = max(registeredPriority, priority ?? registeredPriority)
            self.archivePersistencePriorityByQueryId[queryId] = effectivePriority
            if let request = self.sealedArchivePersistenceRequestsByQueryId[queryId] {
                didJoin = true
                request.priority = max(request.priority, effectivePriority)
                if let exactExpectedCount {
                    request.expectedReceivedCount = exactExpectedCount
                } else if let expectedReceivedCount {
                    request.expectedReceivedCount = max(
                        request.expectedReceivedCount ?? 0,
                        max(0, expectedReceivedCount)
                    )
                }
                if let completion {
                    request.completions.append(completion)
                }
                if request.traceContext == nil {
                    request.traceContext = traceContext
                }
            } else {
                self.archivePersistenceRequestSequence &+= 1
                self.sealedArchivePersistenceRequestsByQueryId[queryId] = ArchivePersistenceRequest(
                    queryId: queryId,
                    sequence: self.archivePersistenceRequestSequence,
                    priority: effectivePriority,
                    expectedReceivedCount: effectiveExpectedCount.map { max(0, $0) },
                    traceContext: traceContext,
                    completion: completion
                )
            }
            activeRequestCount = self.sealedArchivePersistenceRequestsByQueryId.count
            if !self.isArchivePersistencePumpScheduled {
                self.isArchivePersistencePumpScheduled = true
                shouldSchedulePump = true
            }
        }
        self.archivePersistenceSchedulingLock.unlock()

        _ = ChatArchivePerformanceTraceRegistry.shared.sealExpectedIngress(
            owner: self.owner,
            queryID: queryId,
            context: traceContext,
            expectedCount: expectedReceivedCount
        )

        ChatArchiveDebugTrace.log("messageArchiveBatchSeal", [
            ("priority", effectivePriority.rawValue),
            ("joined", didJoin),
            ("expectedReceivedCount", expectedReceivedCount),
            ("activeRequestCount", activeRequestCount)
        ])
        if let completedSummary {
            self.queue.async {
                completion?(completedSummary)
            }
            return
        }
        if shouldSchedulePump {
            self.queue.async { [weak self] in
                self?.runArchivePersistencePumpTurn()
            }
        }
    }

    private func completeArchivePersistenceRequest(
        queryId: String,
        summary: ArchivePersistenceSummary
    ) -> [(ArchivePersistenceSummary) -> Void] {
        self.archivePersistenceSchedulingLock.lock()
        defer {
            self.archivePersistenceSchedulingLock.unlock()
        }
        return self.completeArchivePersistenceRequestWhileLocked(
            queryId: queryId,
            summary: summary
        )
    }

    private func completeArchivePersistenceRequestIfExpectedIngressIsAccounted(
        queryId: String,
        summary: ArchivePersistenceSummary
    ) -> (
        expectedReceivedCount: Int?,
        completions: [(ArchivePersistenceSummary) -> Void]?
    ) {
        self.archivePersistenceSchedulingLock.lock()
        defer {
            self.archivePersistenceSchedulingLock.unlock()
        }
        guard let request =
                self.sealedArchivePersistenceRequestsByQueryId[queryId] else {
            return (nil, nil)
        }
        let expectedReceivedCount = request.expectedReceivedCount
        let hasAccountedExpectedIngress =
            expectedReceivedCount.map {
                summary.received >= $0
            } ?? true
        guard hasAccountedExpectedIngress else {
            return (expectedReceivedCount, nil)
        }
        return (
            expectedReceivedCount,
            self.completeArchivePersistenceRequestWhileLocked(
                queryId: queryId,
                summary: summary
            )
        )
    }

    private func completeArchivePersistenceRequestWhileLocked(
        queryId: String,
        summary: ArchivePersistenceSummary
    ) -> [(ArchivePersistenceSummary) -> Void] {
        let request = self.sealedArchivePersistenceRequestsByQueryId.removeValue(forKey: queryId)
        if let traceContext = request?.traceContext {
            _ = ChatArchivePerformanceTraceRegistry.shared.persistenceTerminal(
                owner: self.owner,
                queryID: queryId,
                context: traceContext,
                terminal: summary.failed > 0 ? .failed : .committed,
                persistedCount: summary.persistedRows,
                failedCount: summary.failed
            )
        }
        self.reconciledArchiveIngressExpectationsByQueryId.removeValue(forKey: queryId)
        self.archivePersistencePriorityByQueryId.removeValue(forKey: queryId)
        self.completedArchiveQueryBatchSummariesByQueryId[queryId] = summary
        self.completedArchiveQueryBatchSummaryOrder.removeAll { $0 == queryId }
        self.completedArchiveQueryBatchSummaryOrder.append(queryId)
        while self.completedArchiveQueryBatchSummaryOrder.count > self.completedArchiveQueryBatchSummaryCapacity {
            let evictedQueryId = self.completedArchiveQueryBatchSummaryOrder.removeFirst()
            self.completedArchiveQueryBatchSummariesByQueryId.removeValue(forKey: evictedQueryId)
        }
        let completions = request?.completions ?? []
        return completions
    }

    private func nextArchivePersistenceRequest() -> (
        queryId: String,
        priority: ArchivePersistencePriority,
        expectedReceivedCount: Int?,
        isFirstTurn: Bool
    )? {
        self.archivePersistenceSchedulingLock.lock()
        defer { self.archivePersistenceSchedulingLock.unlock() }
        guard let request = self.sealedArchivePersistenceRequestsByQueryId.values
            .filter({ !$0.isAwaitingIngress })
            .min(by: { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            return lhs.sequence < rhs.sequence
        }) else {
            // Clear the scheduling flag while holding the same lock used by
            // `sealArchiveQueryBatch`. A seal racing this empty turn will then
            // either be observed here or schedule a replacement pump.
            self.isArchivePersistencePumpScheduled = false
            return nil
        }
        let isFirstTurn = !request.didStartPersistence
        request.didStartPersistence = true
        return (
            request.queryId,
            request.priority,
            request.expectedReceivedCount,
            isFirstTurn
        )
    }

    private func scheduleNextArchivePersistencePumpTurn() {
        self.archivePersistenceSchedulingLock.lock()
        let hasRunnableRequests =
            self.sealedArchivePersistenceRequestsByQueryId.values.contains {
                !$0.isAwaitingIngress
            }
        if !hasRunnableRequests {
            self.isArchivePersistencePumpScheduled = false
        }
        self.archivePersistenceSchedulingLock.unlock()
        if hasRunnableRequests {
            self.queue.async { [weak self] in
                self?.runArchivePersistencePumpTurn()
            }
        }
    }

    private func parkArchivePersistenceRequestAwaitingIngress(queryId: String, receivedCount: Int) {
        self.archivePersistenceSchedulingLock.lock()
        if let request = self.sealedArchivePersistenceRequestsByQueryId[queryId] {
            // Authenticated control accounting can lower the budget after
            // this pump's terminal check. Recheck before parking so its wake
            // cannot be overwritten by an older expectation.
            request.isAwaitingIngress = request.expectedReceivedCount.map {
                receivedCount < $0
            } ?? false
        }
        self.archivePersistenceSchedulingLock.unlock()
    }

    private func wakeArchivePersistenceRequestAfterIngress(queryId: String) {
        var shouldSchedulePump = false
        self.archivePersistenceSchedulingLock.lock()
        if let request =
                self.sealedArchivePersistenceRequestsByQueryId[queryId],
           request.isAwaitingIngress {
            let receivedCount =
                self.archivePersistenceSummariesByQueryId[queryId]?.received ?? 0
            let hasReachedExpectedIngress =
                request.expectedReceivedCount.map {
                    receivedCount >= $0
                } ?? true
            guard hasReachedExpectedIngress else {
                self.archivePersistenceSchedulingLock.unlock()
                return
            }
            request.isAwaitingIngress = false
            if !self.isArchivePersistencePumpScheduled {
                self.isArchivePersistencePumpScheduled = true
                shouldSchedulePump = true
            }
        }
        self.archivePersistenceSchedulingLock.unlock()

        guard shouldSchedulePump else {
            return
        }
        self.queue.async { [weak self] in
            self?.runArchivePersistencePumpTurn()
        }
    }

    private func hasInteractiveArchivePersistenceRequest() -> Bool {
        self.archivePersistenceSchedulingLock.lock()
        let result = self.sealedArchivePersistenceRequestsByQueryId.values.contains {
            $0.priority == .interactive && !$0.isAwaitingIngress
        }
        self.archivePersistenceSchedulingLock.unlock()
        return result
    }

    /// Persists only the queued archive row targeted by a retract/rewrite
    /// notification. Work is asynchronous so the XMPP receiver never performs
    /// an unscoped synchronous drain. A sealed interactive page owns the queue
    /// until all of its bounded chunks reach persistence terminal.
    internal func persistQueuedMessageForMutation(
        archivedId: String,
        completion: @escaping () -> Void
    ) {
        guard archivedId.isNotEmpty else {
            completion()
            return
        }
        let request = QueuedMutationPersistenceRequest(
            archivedId: archivedId,
            completion: completion
        )
        self.queue.async { [weak self] in
            guard let self else {
                completion()
                return
            }
            self.runQueuedMutationPersistenceRequest(request)
        }
    }

    private func runQueuedMutationPersistenceRequest(
        _ request: QueuedMutationPersistenceRequest
    ) {
        guard !self.hasInteractiveArchivePersistenceRequest() else {
            self.deferredQueuedMutationPersistenceRequests.append(request)
            ChatArchiveDebugTrace.log("messageMutationPersistenceDeferred", [
                ("interactivePending", true),
                ("deferredCount", self.deferredQueuedMutationPersistenceRequests.count)
            ])
            return
        }

        let drainLimit = min(max(1, self.messagePersistenceChunkSize), 100)
        let matchingMessages = self.queuedMessages
            .filter {
                getStanzaId($0.message, owner: self.owner) == request.archivedId
            }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date < rhs.date
                }
                return (lhs.messageId ?? "") < (rhs.messageId ?? "")
            }
        let results = Set(matchingMessages.prefix(drainLimit))
        if results.isNotEmpty {
            self.adjustQueuedMessageCounts(for: results, delta: -1)
            self.queuedMessages.subtract(results)
            self.publishQueuedMessagesSnapshot()
            self.adjustInFlightMessageCounts(for: results, delta: 1)
            self.processQueue(results, callback: { values in
                if let batch = values {
                    _ = self.save(batch, resetChunkMetrics: false)
                }
            })
            self.adjustInFlightMessageCounts(for: results, delta: -1)
        }

        let hasRemainingTarget = self.queuedMessages.contains {
            getStanzaId($0.message, owner: self.owner) == request.archivedId
        }
        ChatArchiveDebugTrace.log("messageMutationPersistenceTurn", [
            ("drainCount", results.count),
            ("drainLimit", drainLimit),
            ("hasRemainingTarget", hasRemainingTarget)
        ])
        if hasRemainingTarget {
            self.deferredQueuedMutationPersistenceRequests.insert(request, at: 0)
        } else {
            request.completion()
        }

        if !self.scheduleNextQueuedMutationPersistenceIfNeeded() {
            self.scheduleQueuedMessagesDrainOnQueue()
        }
    }

    @discardableResult
    private func scheduleNextQueuedMutationPersistenceIfNeeded() -> Bool {
        guard !self.hasInteractiveArchivePersistenceRequest(),
              self.deferredQueuedMutationPersistenceRequests.isNotEmpty else {
            return false
        }
        let request = self.deferredQueuedMutationPersistenceRequests.removeFirst()
        self.queue.async { [weak self] in
            self?.runQueuedMutationPersistenceRequest(request)
        }
        return true
    }

    private func runArchivePersistencePumpTurn() {
        guard let request = self.nextArchivePersistenceRequest() else {
            return
        }

        if request.isFirstTurn {
            self.messagePersistenceChunkSizes.removeAll(keepingCapacity: true)
        }
        let drainLimit = min(max(1, self.messagePersistenceChunkSize), 100)
        let eligibleMessages = self.queuedMessages
            .filter { $0.queryId == request.queryId }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date < rhs.date
                }
                return (lhs.messageId ?? "") < (rhs.messageId ?? "")
            }
        let results = Set(eligibleMessages.prefix(drainLimit))
        if results.isNotEmpty {
            self.adjustQueuedMessageCounts(for: results, delta: -1)
            self.queuedMessages.subtract(results)
            self.publishQueuedMessagesSnapshot()
            self.adjustInFlightMessageCounts(for: results, delta: 1)
        }

        self.archivePersistenceSchedulingLock.lock()
        let activeRequestCount = self.sealedArchivePersistenceRequestsByQueryId.count
        self.archivePersistenceSchedulingLock.unlock()
        ChatArchiveDebugTrace.log("messageArchivePersistenceTurn", [
            ("priority", request.priority.rawValue),
            ("drainCount", results.count),
            ("drainLimit", drainLimit),
            ("queuedRemaining", self.queuedMessageCountsByQueryId[request.queryId] ?? 0),
            ("expectedReceivedCount", request.expectedReceivedCount),
            ("activeRequestCount", activeRequestCount)
        ])

        if results.isNotEmpty {
            self.processQueue(results, callback: { values in
                if let batch = values {
                    _ = self.save(batch, resetChunkMetrics: false)
                }
            })
            self.adjustInFlightMessageCounts(for: results, delta: -1)
        }

        let actualQueuedCount = self.queuedMessages.lazy.filter {
            $0.queryId == request.queryId
        }.count
        let cachedQueuedCount =
            self.queuedMessageCountsByQueryId[request.queryId] ?? 0
        let cachedInFlightCount =
            self.inFlightMessageCountsByQueryId[request.queryId] ?? 0
        if actualQueuedCount > 0 {
            self.queuedMessageCountsByQueryId[request.queryId] =
                actualQueuedCount
        } else {
            self.queuedMessageCountsByQueryId.removeValue(
                forKey: request.queryId
            )
        }
        // This method, processQueue, and save all execute synchronously on the
        // serialized MessageManager queue. No matching row can remain
        // genuinely in flight after save returns.
        self.inFlightMessageCountsByQueryId.removeValue(
            forKey: request.queryId
        )

        let summary =
            self.archivePersistenceSummarySnapshot(forQueryId: request.queryId)
        let terminalDecision = actualQueuedCount == 0
            ? self.completeArchivePersistenceRequestIfExpectedIngressIsAccounted(
                queryId: request.queryId,
                summary: summary
            )
            : (
                expectedReceivedCount: request.expectedReceivedCount,
                completions: nil
            )
        let hasAccountedExpectedIngress =
            terminalDecision.completions != nil
        ChatArchiveDebugTrace.log("messageArchivePersistencePostSave", [
            ("priority", request.priority.rawValue),
            ("actualQueuedCount", actualQueuedCount),
            ("cachedQueuedCount", cachedQueuedCount),
            ("cachedInFlightCount", cachedInFlightCount),
            ("receivedCount", summary.received),
            (
                "expectedReceivedCount",
                terminalDecision.expectedReceivedCount
            ),
            ("accountedExpectedIngress", hasAccountedExpectedIngress)
        ])

        if let completions = terminalDecision.completions {
            self.archiveQueryBatchIds.remove(request.queryId)
            ChatArchiveDebugTrace.log("messageArchivePersistenceTerminal", [
                ("priority", request.priority.rawValue),
                ("persistedRows", summary.persistedRows),
                ("processedRows", summary.processedRows),
                ("failedRows", summary.failed),
                ("observerCount", completions.count)
            ])
            completions.forEach { $0(summary) }
            self.schedulePostPersistenceEffectsAfterTerminal(
                queryId: request.queryId
            )
        } else if actualQueuedCount == 0 {
            self.parkArchivePersistenceRequestAwaitingIngress(
                queryId: request.queryId,
                receivedCount: summary.received
            )
            ChatArchiveDebugTrace.log(
                "messageArchivePersistenceAwaitingIngress",
                [
                    ("priority", request.priority.rawValue),
                    ("receivedCount", summary.received),
                    (
                        "expectedReceivedCount",
                        terminalDecision.expectedReceivedCount
                    )
                ]
            )
        }

        if self.hasInteractiveArchivePersistenceRequest() {
            self.scheduleNextArchivePersistencePumpTurn()
        } else {
            if !self.scheduleNextQueuedMutationPersistenceIfNeeded() {
                self.scheduleQueuedMessagesDrainOnQueue()
            }
            self.scheduleNextArchivePersistencePumpTurn()
        }
    }

    internal func scheduleQueuedMessagesDrainIfNeeded() {
        self.performMessageQueueSync {
            self.scheduleQueuedMessagesDrainOnQueue()
        }
    }

    internal func scheduleQueuedMessagesDrainWithoutWaiting() {
        self.queue.async { [weak self] in
            self?.scheduleQueuedMessagesDrainOnQueue()
        }
    }

    private func isEligibleForOrdinaryDrain(_ item: MessageQueueItem) -> Bool {
        guard let queryId = item.queryId,
              queryId.isNotEmpty else {
            return true
        }
        return !self.archiveQueryBatchIds.contains(queryId)
    }

    private var hasOrdinaryDrainEligibleMessages: Bool {
        self.queuedMessages.contains(where: self.isEligibleForOrdinaryDrain)
    }

    private func scheduleQueuedMessagesDrainOnQueue() {
        guard self.isReceiverActive,
              !self.isQueuedMessagesDrainScheduled,
              !self.hasInteractiveArchivePersistenceRequest(),
              self.hasOrdinaryDrainEligibleMessages else {
            return
        }
        self.isQueuedMessagesDrainScheduled = true
        self.queue.async { [weak self] in
            self?.drainQueuedMessagesAndPersist()
        }
    }

    internal func drainQueuedMessagesAndPersist() {
        self.performMessageQueueSync {
            self.ordinaryDrainWillExecuteHook?()
            guard self.isReceiverActive else {
                self.isQueuedMessagesDrainScheduled = false
                return
            }
            guard !self.hasInteractiveArchivePersistenceRequest() else {
                self.isQueuedMessagesDrainScheduled = false
                ChatArchiveDebugTrace.log("messageOrdinaryDrainYield", [
                    ("interactivePending", true),
                    ("queuedCount", self.queuedMessages.count)
                ])
                return
            }

            let drainLimit = min(max(1, self.messagePersistenceChunkSize), 100)
            let results = self.drainQueuedMessages(maxCount: drainLimit)
            self.adjustInFlightMessageCounts(for: results, delta: 1)
            self.isQueuedMessagesDrainScheduled = false
            ChatArchiveDebugTrace.log("messageOrdinaryDrainStart", [
                ("drainCount", results.count),
                ("drainLimit", drainLimit),
                ("queuedRemaining", self.queuedMessages.count)
            ])
            self.processQueue(results, callback: { values in
                if let batch = values {
                    _ = self.save(batch)
                }
            })
            self.adjustInFlightMessageCounts(for: results, delta: -1)

            if self.isReceiverActive,
               self.hasOrdinaryDrainEligibleMessages,
               !self.hasInteractiveArchivePersistenceRequest() {
                self.scheduleQueuedMessagesDrainIfNeeded()
            }
        }
    }

    internal func drainQueuedMessages(maxCount: Int) -> Set<MessageQueueItem> {
        self.performMessageQueueSync {
            let boundedCount = min(max(1, maxCount), 100)
            let eligibleMessages = self.queuedMessages
                .filter(self.isEligibleForOrdinaryDrain)
                .sorted { lhs, rhs in
                    if lhs.date != rhs.date {
                        return lhs.date < rhs.date
                    }
                    return (lhs.messageId ?? "") < (rhs.messageId ?? "")
                }
            let snapshot = Set(eligibleMessages.prefix(boundedCount))
            self.adjustQueuedMessageCounts(for: snapshot, delta: -1)
            self.queuedMessages.subtract(snapshot)
            self.publishQueuedMessagesSnapshot()
            return snapshot
        }
    }
    
    class MessageQueueItem: Hashable {
        
        static func == (lhs: MessageQueueItem, rhs: MessageQueueItem) -> Bool {
            return lhs.message.xmlString == rhs.message.xmlString &&
                lhs.date == rhs.date &&
                lhs.queryId == rhs.queryId &&
                lhs.mamResultID == rhs.mamResultID &&
                lhs.isMAMArchiveResult == rhs.isMAMArchiveResult &&
                lhs.verifiedRewriteArchive == rhs.verifiedRewriteArchive &&
                lhs.liveIncomingConnectionGeneration == rhs.liveIncomingConnectionGeneration &&
                lhs.liveIncomingIngressKind == rhs.liveIncomingIngressKind &&
                lhs.scheduledDeliveryID == rhs.scheduledDeliveryID &&
                lhs.encryption == rhs.encryption &&
                lhs.authenticatedSender == rhs.authenticatedSender
        }
        
        var isRead: Bool = true
        var date: Date = Date()
        var message: XMPPMessage
        let encryption: MessageEncryptionProvenance
        let authenticatedSender: OMEMOAuthenticatedSender?
        let scheduledDeliveryID: String?
        var state: MessageStorageItem.MessageSendingState = MessageStorageItem.MessageSendingState.none
        var originalFrom: String = ""
        var archivedFrom: String? = nil
        var originalOutgoing: Bool = false
        var forceUnreadState: Bool? = nil
        var clientSyncMessage: Bool = false
        var queryId: String? = nil
        var mamResultID: String? = nil
        var isMAMArchiveResult: Bool = false
        var verifiedRewriteArchive: String?
        var groupchatUserCard: DDXMLElement? = nil
        var readDate: Date? = nil
        var messageId: String? = nil
        var shouldPersistArchiveQueryId: Bool = false
        var countsAsRuntimeUnread: Bool = false
        let liveIncomingConnectionGeneration: UInt64?
        let liveIncomingIngressKind: String
        
        init(_ message: XMPPMessage, messageId: String?, archivedFrom: String?, isRead: Bool, date: Date, state: MessageStorageItem.MessageSendingState, forceUnreadState: Bool? = nil, clientSyncMessage: Bool = false, queryId: String?, mamResultID: String? = nil, isMAMArchiveResult: Bool = false, shouldPersistArchiveQueryId: Bool = false, countsAsRuntimeUnread: Bool = false, liveIncomingConnectionGeneration: UInt64? = nil, liveIncomingIngressKind: String = "", groupchatUserCard: DDXMLElement? = nil, readDate: Date? = nil, encryption: MessageEncryptionProvenance = .plaintext, authenticatedSender: OMEMOAuthenticatedSender? = nil, scheduledDeliveryID: String? = nil) {
            if SCEReceivePolicy.hasOMEMO2(message), !encryption.isAuthenticated {
                self.message = XMPPMessage(from: SCEReceivePolicy.sanitized(message, content: nil))
                self.encryption = encryption.isEncrypted ? encryption : .unverifiedOMEMO
            } else {
                self.message = message
                self.encryption = encryption
            }
            self.authenticatedSender = self.encryption == .authenticatedSCE(profile: .omemo2) ? authenticatedSender : nil
            self.scheduledDeliveryID = scheduledDeliveryID
            self.archivedFrom = archivedFrom
            self.isRead = isRead
            self.date = date
            self.state = state
            self.forceUnreadState = forceUnreadState
            self.clientSyncMessage = clientSyncMessage
            self.groupchatUserCard = groupchatUserCard
            self.queryId = queryId
            self.mamResultID = mamResultID
            self.isMAMArchiveResult = isMAMArchiveResult
            self.shouldPersistArchiveQueryId = shouldPersistArchiveQueryId
            self.countsAsRuntimeUnread = countsAsRuntimeUnread
            self.liveIncomingConnectionGeneration = liveIncomingConnectionGeneration
            self.liveIncomingIngressKind = liveIncomingIngressKind
            self.readDate = readDate
            self.messageId = messageId
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(message.xmlString)
            hasher.combine(date)
            hasher.combine(queryId)
            hasher.combine(mamResultID)
            hasher.combine(isMAMArchiveResult)
            hasher.combine(verifiedRewriteArchive)
            hasher.combine(liveIncomingConnectionGeneration)
            hasher.combine(liveIncomingIngressKind)
            hasher.combine(scheduledDeliveryID)
            hasher.combine(encryption)
            hasher.combine(authenticatedSender)
        }
    }

    struct ReadStateReconciliationRequest: Hashable {
        let owner: String
        let opponent: String
        let conversationType: ClientSynchronizationManager.ConversationType
        let itemDate: Date
        let readDate: Date?
        let afterburnInterval: Double
    }

    struct PostPersistenceEffects {
        var readStateRequests: [ReadStateReconciliationRequest] = []
        var affectedGroupChats: Set<String> = []
        var notificationPayloads: [
            MessageStorageItem.SaveNotificationPayload
        ] = []
        var scheduleMarkerMessagePrimaryKeys: Set<String> = []
        var videoPreviewReferencePrimaryKeys: Set<String> = []
        var sensitiveMediaReferencePrimaryKeys: Set<String> = []
        var needsEphemeralCleanup = false

        var isEmpty: Bool {
            readStateRequests.isEmpty &&
                affectedGroupChats.isEmpty &&
                notificationPayloads.isEmpty &&
                scheduleMarkerMessagePrimaryKeys.isEmpty &&
                videoPreviewReferencePrimaryKeys.isEmpty &&
                sensitiveMediaReferencePrimaryKeys.isEmpty &&
                !needsEphemeralCleanup
        }

        mutating func merge(_ other: PostPersistenceEffects) {
            readStateRequests.append(contentsOf: other.readStateRequests)
            affectedGroupChats.formUnion(other.affectedGroupChats)
            notificationPayloads.append(contentsOf: other.notificationPayloads)
            scheduleMarkerMessagePrimaryKeys.formUnion(
                other.scheduleMarkerMessagePrimaryKeys
            )
            videoPreviewReferencePrimaryKeys.formUnion(
                other.videoPreviewReferencePrimaryKeys
            )
            sensitiveMediaReferencePrimaryKeys.formUnion(
                other.sensitiveMediaReferencePrimaryKeys
            )
            needsEphemeralCleanup = needsEphemeralCleanup ||
                other.needsEphemeralCleanup
        }
    }

    struct ArchiveLogicalDuplicateWitness {
        let queryID: String
        let owner: String
        let peer: String
        let logicalMessageID: String
        let canonicalPrimary: String
        let canonicalCursor: ArchiveCursor
        let duplicateCursor: ArchiveCursor
        let canonicalWireDate: Date
        let duplicateWireDate: Date
        let transparentSourceFingerprint: Data
    }

    struct ProcessedQueueBatch {
        let messages: [MessageStorageItem]
        let readStateRequests: [ReadStateReconciliationRequest]
        let archiveQueryIdsByPrimary: [String: [String]]
        let requiredMediaAttachmentsByMessagePrimary: [
            String: [MessageMediaAttachmentStorageItem]
        ]
        let logicalDuplicateWitnesses: [ArchiveLogicalDuplicateWitness]

        init(
            messages: [MessageStorageItem],
            readStateRequests: [ReadStateReconciliationRequest],
            archiveQueryIdsByPrimary: [String: [String]] = [:],
            requiredMediaAttachmentsByMessagePrimary: [
                String: [MessageMediaAttachmentStorageItem]
            ]? = nil,
            logicalDuplicateWitnesses: [ArchiveLogicalDuplicateWitness] = []
        ) {
            self.messages = messages
            self.readStateRequests = readStateRequests
            self.archiveQueryIdsByPrimary = archiveQueryIdsByPrimary
            self.logicalDuplicateWitnesses = logicalDuplicateWitnesses
            self.requiredMediaAttachmentsByMessagePrimary =
                requiredMediaAttachmentsByMessagePrimary ??
                messages.reduce(into: [:]) { attachmentsByMessage, message in
                    let attachments = message
                        .pendingMediaAttachmentsIncludingInlineForwards()
                    guard attachments.isNotEmpty else {
                        return
                    }
                    attachmentsByMessage[message.primary] = attachments
                }
        }

        func chunks(maxSize: Int) -> [ProcessedQueueBatch] {
            let chunkSize = max(1, maxSize)
            guard messages.count > chunkSize else {
                return [self]
            }

            let allPrimaries = Set(messages.map(\.primary))
            return stride(from: 0, to: messages.count, by: chunkSize).map { startIndex in
                let endIndex = min(startIndex + chunkSize, messages.count)
                let messageChunk = Array(messages[startIndex..<endIndex])
                let chunkPrimaries = Set(messageChunk.map(\.primary))
                let chunkArchiveQueryIds = archiveQueryIdsByPrimary.filter { primary, _ in
                    chunkPrimaries.contains(primary)
                }
                let chunkMediaAttachments =
                    requiredMediaAttachmentsByMessagePrimary.filter {
                        primary,
                        _ in
                        chunkPrimaries.contains(primary)
                    }
                let readStateChunk: [ReadStateReconciliationRequest]
                if readStateRequests.count == messages.count {
                    readStateChunk = Array(readStateRequests[startIndex..<endIndex])
                } else {
                    readStateChunk = startIndex == 0 ? readStateRequests : []
                }
                return ProcessedQueueBatch(
                    messages: messageChunk,
                    readStateRequests: readStateChunk,
                    archiveQueryIdsByPrimary: chunkArchiveQueryIds,
                    requiredMediaAttachmentsByMessagePrimary:
                        chunkMediaAttachments,
                    logicalDuplicateWitnesses: logicalDuplicateWitnesses.filter {
                        chunkPrimaries.contains($0.canonicalPrimary) ||
                            (startIndex == 0 && !allPrimaries.contains($0.canonicalPrimary))
                    }
                )
            }
        }
    }
    
//    public func resetQueue() {
//        clearQueue()
//        subscribe(true)
//    }
    
    public func receiveClientSyncRaw(_ message: XMPPMessage, groupchatUserCard: DDXMLElement?, isRead: Bool, state: MessageStorageItem.MessageSendingState, date: Date, readDate: Date? = nil, encryption: MessageEncryptionProvenance = .plaintext, authenticatedSender: OMEMOAuthenticatedSender? = nil) -> MessageQueueItem? {
        guard !MUCMessagePolicy.shouldIgnore(message) else { return nil }
        return MessageQueueItem(
            message,
            messageId: getOriginId(message),
            archivedFrom: message.from?.bare,
            isRead: isRead,
            date: date,
            state: state,
            forceUnreadState: isRead,
            clientSyncMessage: true,
            queryId: getMAMQueryId(message),
            mamResultID: getMAMResultID(message),
            isMAMArchiveResult: isArchivedMessage(message),
            groupchatUserCard: groupchatUserCard,
            readDate: readDate,
            encryption: encryption,
            authenticatedSender: authenticatedSender
        )
    }
    
    public func receiveClientSync(_ message: XMPPMessage, isRead: Bool, state: MessageStorageItem.MessageSendingState, date: Date, encryption: MessageEncryptionProvenance = .plaintext, authenticatedSender: OMEMOAuthenticatedSender? = nil) {
        guard !MUCMessagePolicy.shouldIgnore(message) else { return }
        enqueue(MessageQueueItem(message,
                                 messageId: getOriginId(message),
                                 archivedFrom: message.from?.bare,
                                 isRead: isRead,
                                 date: date,
                                 state: state,
                                 forceUnreadState: isRead,
                                 clientSyncMessage: true,
                                 queryId: getMAMQueryId(message),
                                 mamResultID: getMAMResultID(message),
                                 isMAMArchiveResult: isArchivedMessage(message),
                                 encryption: encryption,
                                 authenticatedSender: authenticatedSender))
        
    }
    
    public func receiveTemporary(_ message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext, authenticatedSender: OMEMOAuthenticatedSender? = nil) -> MessageQueueItem? {
        if !MUCMessagePolicy.shouldIgnore(message),
            let date = getDelayedDate(message),
            let messageBare = getArchivedMessageContainer(message),
            !MUCMessagePolicy.shouldIgnore(messageBare) {
             return MessageQueueItem(messageBare,
                                     messageId: getOriginId(messageBare),
                                     archivedFrom: message.from?.bare,
                                     isRead: message.from?.bare == owner ? true : false,
                                     date: getDeliveryTime(messageBare, owner: owner) ?? date,
                                     state: .deliver,
                                     clientSyncMessage: true,
                                     queryId: getMAMQueryId(message),
                                     mamResultID: getMAMResultID(message),
                                     isMAMArchiveResult: isArchivedMessage(message),
                                     encryption: encryption,
                                     authenticatedSender: authenticatedSender)
        }
        return nil
    }
    
    /// Admit only transport metadata for a previously authenticated ordinary
    /// replay. The saved content, attachment references, dates, sender trust and
    /// original replay proof stay in their existing transaction/identity.
    @discardableResult
    internal func receiveAuthenticatedArchivedReplay(_ message: XMPPMessage, localDeviceID: Int) -> Bool {
        guard let queryID = getMAMQueryId(message), queryID.isNotEmpty,
              let cursor = getMAMResultID(message), ArchiveCursor(rawValue: cursor) != nil else { return false }
        return performMessageQueueSync {
            guard let realm = try? WRealm.safe() else { return false }
            realm.refresh()
            guard let existing = OMEMO2ReplayProtection.authenticatedArchiveHistoryMessage(
                for: message, owner: owner, localDeviceID: localDeviceID, in: realm) else { return false }
            let projection = MessageStorageItem()
            projection.primary = existing.primary
            projection.owner = existing.owner
            projection.opponent = existing.opponent
            projection.conversationType = existing.conversationType
            projection.messageId = existing.messageId
            projection.date = existing.date
            projection.sentDate = existing.sentDate
            projection.mamArchiveId = cursor
            projection.shouldReconcileMAMArchiveIdentity = true
            projection.incomingEncryption = .authenticatedSCE(profile: .omemo2)
            projection.queryIds = queryID
            projection.shouldPersistArchiveQueryId = shouldPersistArchiveQueryId(queryID)
            updateArchivePersistenceSummary(for: queryID) { $0.received += 1 }
            defer { wakeArchivePersistenceRequestAfterIngress(queryId: queryID) }
            do {
                var outcome: ArchivePersistenceOutcomeItem?
                try realm.write {
                    guard OMEMO2ReplayProtection.authenticatedArchiveHistoryMessage(
                        for: message, owner: owner, localDeviceID: localDeviceID, in: realm)?.primary == projection.primary
                    else { throw OMEMO2StorageError.invalidState }
                    outcome = persistMessage(projection, requiredMediaAttachments: [], in: realm,
                        silentNotifications: true, runtimeQueryIds: [queryID]).0
                }
                if let outcome { recordArchivePersistenceOutcomes([outcome]) }
            } catch {
                recordArchivePersistenceOutcomes([failedOutcome(for: projection, runtimeQueryIds: [queryID])])
            }
            // Matching ordinary content was routed to persistence even when its
            // write failed. The MAM receipt must report failure, not a control.
            return true
        }
    }

    public func receiveArchived(_ message: XMPPMessage) {
        receiveArchived(message, encryption: .plaintext)
    }

    public func receiveArchived(_ message: XMPPMessage, encryption: MessageEncryptionProvenance,
                                authenticatedSender: OMEMOAuthenticatedSender? = nil,
                                verifiedRewriteArchive: String? = nil) {
        guard isArchivedMessage(message) else {
            return
        }
        let queryId = getMAMQueryId(message)
        let mamResultID = getMAMResultID(message)
        ChatArchiveDebugTrace.log("mamResultMessageReceived", [
            ("owner", self.owner),
            ("queryId", queryId ?? "-"),
            ("wrapperId", mamResultID ?? "-"),
            ("from", message.from?.bare ?? "-"),
            ("hasArchivedContainer", getArchivedMessageContainer(message) != nil)
        ])
        let delayedDate = getDelayedDate(message)
        let archivedMessage = getArchivedMessageContainer(message)
        let isMUC = MUCMessagePolicy.shouldIgnore(message) ||
            archivedMessage.map(MUCMessagePolicy.shouldIgnore) == true
        let isUnverifiedOMEMO = archivedMessage.map {
            SCEReceivePolicy.hasOMEMO2($0) && !encryption.isAuthenticated
        } ?? false
        let canonicalGroupRouting: Account.CanonicalGroupMessageRouting =
            (isUnverifiedOMEMO || isMUC) ? .notGroup : routeCanonicalGroupMessage(message)

        // Received/classified/queued accounting is one serialized ingress
        // operation. Concurrent OMEMO/plaintext callbacks cannot let the
        // persistence pump observe the expected count before the final row has
        // entered the query queue or been explicitly classified as skipped.
        self.performMessageQueueSync {
            defer {
                if let queryId,
                   queryId.isNotEmpty {
                    let receivedCount = self
                        .archivePersistenceSummariesByQueryId[queryId]?
                        .received ?? 0
                    _ = ChatArchivePerformanceTraceRegistry.shared.recordIngress(
                        owner: self.owner,
                        queryID: queryId,
                        receivedCount: receivedCount
                    )
                    self.wakeArchivePersistenceRequestAfterIngress(
                        queryId: queryId
                    )
                }
            }
            self.updateArchivePersistenceSummary(for: queryId) { summary in
                summary.received += 1
            }
            guard let delayedDate,
                  let archivedMessage else {
                self.updateArchivePersistenceSummary(for: queryId) { summary in
                    summary.skipped += 1
                }
                return
            }
            if isMUC {
                self.updateArchivePersistenceSummary(for: queryId) { summary in
                    summary.skipped += 1
                }
                return
            }
            if canonicalGroupRouting == .consumed {
                self.updateArchivePersistenceSummary(for: queryId) { summary in
                    summary.skipped += 1
                }
                return
            }

            let shouldPersistArchiveQueryId =
                self.shouldPersistArchiveQueryId(queryId)
            let item = MessageQueueItem(
                archivedMessage,
                messageId: getOriginId(archivedMessage),
                archivedFrom: message.from?.bare,
                isRead: true,
                date: getDeliveryTime(
                    archivedMessage,
                    owner: owner
                ) ?? delayedDate,
                state: .deliver,
                queryId: queryId,
                mamResultID: mamResultID,
                isMAMArchiveResult: isArchivedMessage(message),
                shouldPersistArchiveQueryId:
                    shouldPersistArchiveQueryId,
                encryption: encryption,
                authenticatedSender: authenticatedSender
            )
            item.verifiedRewriteArchive = verifiedRewriteArchive
            let didQueue = enqueue(item)
            if didQueue {
                self.updateArchivePersistenceSummary(for: queryId) { summary in
                    summary.queued += 1
                }
            }
        }
    }
    
    public func receiveCarbon(
        _ message: XMPPMessage,
        encryption: MessageEncryptionProvenance = .plaintext,
        authenticatedSender: OMEMOAuthenticatedSender? = nil,
        authenticatedScheduleDelivery: Bool = false,
        liveIncomingConnectionGeneration: UInt64? = nil
    ) {
        guard !MUCMessagePolicy.shouldIgnore(message) else { return }
        if let messageBare = getCarbonCopyMessageContainer(message) {
            guard !MUCMessagePolicy.shouldIgnore(messageBare) else { return }
            if (encryption.isAuthenticated || !SCEReceivePolicy.hasOMEMO2(messageBare)),
               routeCanonicalGroupMessage(message) == .consumed { return }
            guard let receivedDate = getReceivedMessageDate(message, owner: owner) else { return }
            let scheduledDeliveryID: String?
            if authenticatedScheduleDelivery, message.from?.full == owner,
               messageBare.from?.full == owner, let peer = messageBare.to?.bare, peer != owner {
                scheduledDeliveryID = XMPPMessageScheduleManager.deliveredMarker(from: messageBare)?.id
            } else {
                scheduledDeliveryID = nil
            }
            enqueue(MessageQueueItem(messageBare,
                                     messageId: getOriginId(messageBare),
                                     archivedFrom: messageBare.from?.bare,
                                     isRead: true,
                                     date: receivedDate,
                                     state: .sended,
                                     queryId: getMAMQueryId(message),
                                     liveIncomingConnectionGeneration: liveIncomingConnectionGeneration,
                                     liveIncomingIngressKind: "sentCarbon",
                                     encryption: encryption,
                                     authenticatedSender: authenticatedSender,
                                     scheduledDeliveryID: scheduledDeliveryID))
//            do {
//                let conversationType = conversationTypeByMessage(message)
//                let realm = try WRealm.safe()
//                try realm.write {
//                    realm
//                        .objects(MessageStorageItem.self)
//                        .filter("owner == %@ AND opponent == %@ AND state_ < %@ AND date <= %@ AND conversationType_ == %@",
//                                owner,
//                                from,
//                                MessageStorageItem.MessageSendingState.read.rawValue,
//                                getDeliveryTime(message, owner: owner) ?? Date(),
//                                conversationType.rawValue)
//                        .forEach {
//                            $0.state = .read
//                            $0.isRead = true
//                            if $0.burnDate <= 1 {
//                                if $0.afterburnInterval > 0 {
//                                    $0.readDate = Date().timeIntervalSince1970
//                                    $0.burnDate = Date().timeIntervalSince1970 + $0.afterburnInterval
//                                }
//                            }
//                        }
//                }
//            } catch {
//                DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
//            }
        }
    }
    
    public func receiveCarbonForwarded(_ message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext, authenticatedSender: OMEMOAuthenticatedSender? = nil, liveIncomingConnectionGeneration: UInt64? = nil) {
        guard !MUCMessagePolicy.shouldIgnore(message) else { return }
        if let messageBare = getCarbonForwardedMessageContainer(message) {
            guard !MUCMessagePolicy.shouldIgnore(messageBare) else { return }
            if (encryption.isAuthenticated || !SCEReceivePolicy.hasOMEMO2(messageBare)),
               routeCanonicalGroupMessage(message) == .consumed { return }
            guard let receivedDate = getReceivedMessageDate(message, owner: owner) else { return }
            enqueue(MessageQueueItem(messageBare,
                                     messageId: getOriginId(messageBare),
                                     archivedFrom: message.from?.bare,
                                     isRead: false,
                                     date: receivedDate,
                                     state: .sended,
                                     queryId: getMAMQueryId(message),
                                     countsAsRuntimeUnread: true,
                                     liveIncomingConnectionGeneration: liveIncomingConnectionGeneration,
                                     liveIncomingIngressKind: "carbon",
                                     encryption: encryption,
                                     authenticatedSender: authenticatedSender))
        }
    }
    
    public func receiveRuntime(_ message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext, authenticatedSender: OMEMOAuthenticatedSender? = nil, liveIncomingConnectionGeneration: UInt64? = nil) {
        guard !MUCMessagePolicy.shouldIgnore(message) else { return }
        if (encryption.isAuthenticated || !SCEReceivePolicy.hasOMEMO2(message)),
           routeCanonicalGroupMessage(message) == .consumed {
            return
        }
        guard let receivedDate = getReceivedMessageDate(message, owner: owner) else { return }
        enqueue(MessageQueueItem(message,
                                 messageId: getOriginId(message),
                                 archivedFrom: message.from?.bare,
                                 isRead: false,
                                 date: receivedDate,
                                 state: .sended,
                                 queryId: getMAMQueryId(message),
                                 countsAsRuntimeUnread: true,
                                 liveIncomingConnectionGeneration: liveIncomingConnectionGeneration,
                                 liveIncomingIngressKind: "direct",
                                 encryption: encryption,
                                 authenticatedSender: authenticatedSender))
    }
    
    
    
    public func updateReadDate(for messageId: String, stanzaId: String, jid: String, date: Date) {
//        RunLoop.current.perform {
        self.prereadedMessages.append(PrereadedMessagesItem(messageId: messageId, stanzaId: stanzaId, date: date, jid: jid))
//        }
        
    }
    
    internal func clearQueue(_ item: MessageQueueItem) {
        self.performMessageQueueSync {
            if self.queuedMessages.remove(item) != nil {
                self.adjustQueuedMessageCounts(for: [item], delta: -1)
            }
            self.publishQueuedMessagesSnapshot()
        }
    }
    
    internal func clearQueue() {
        self.performMessageQueueSync {
            self.adjustQueuedMessageCounts(for: self.queuedMessages, delta: -1)
            self.queuedMessages.removeAll()
            self.publishQueuedMessagesSnapshot()
        }
    }
    
    internal func subscribeReceiver() {
        receiverBag = DisposeBag()
        self.performMessageQueueSync {
            self.isReceiverActive = true
        }
        self.scheduleQueuedMessagesDrainIfNeeded()
    }
    
    internal func unsubscribeReceiver() {
        receiverBag = DisposeBag()
        self.performMessageQueueSync {
            self.isReceiverActive = false
            self.isQueuedMessagesDrainScheduled = false
            self.archivePersistenceSchedulingLock.lock()
            let registeredQueryIds = Set(self.sealedArchivePersistenceRequestsByQueryId.keys)
                .union(self.archivePersistencePriorityByQueryId.keys)
            self.archivePersistenceSchedulingLock.unlock()
            let terminalQueryIds = self.archiveQueryBatchIds
                .union(registeredQueryIds)
                .sorted()
            var persistedRows = 0
            var terminalCallbacks: [(
                queryId: String,
                summary: ArchivePersistenceSummary,
                completions: [(ArchivePersistenceSummary) -> Void]
            )] = []
            terminalQueryIds.forEach { queryId in
                let summary = self.storeMessagesNowSummary(forQueryId: queryId)
                persistedRows += summary.persistedRows
                self.archiveQueryBatchIds.remove(queryId)
                terminalCallbacks.append((
                    queryId,
                    summary,
                    self.completeArchivePersistenceRequest(
                        queryId: queryId,
                        summary: summary
                    )
                ))
            }
            self.archiveQueryBatchIds.removeAll()
            if terminalQueryIds.isNotEmpty {
                ChatArchiveDebugTrace.log("messageArchiveBatchLifecycleFlush", [
                    ("queryCount", terminalQueryIds.count),
                    ("persistedRows", persistedRows)
                ])
            }
            terminalCallbacks.forEach { terminal in
                terminal.completions.forEach { $0(terminal.summary) }
                self.schedulePostPersistenceEffectsAfterTerminal(
                    queryId: terminal.queryId
                )
            }
        }
        clearQueue()
    }
    
    /// One parsing batch only. Final primaries are selected before references,
    /// forwarded messages and staged media acquire their parent identity.
    private final class PlaintextArchivePrimarySelection {
        struct Decision {
            var primary: String? = nil
            var rejectsConflictingSource = false
            var duplicateWitness: ArchiveLogicalDuplicateWitness? = nil
        }

        private struct CursorKey: Hashable {
            let peer: Data
            let cursor: ArchiveCursor
        }

        private struct QueryLogicalKey: Hashable {
            let query: Data
            let peer: Data
            let logicalID: Data
        }
        private struct QueryCursorKey: Hashable {
            let query: Data
            let peer: Data
            let cursor: ArchiveCursor
        }

        private final class Candidate {
            let primary: String
            let messageID: String
            let peer: String
            let cursor: ArchiveCursor
            let isFork: Bool
            let message: XMPPMessage?
            let archiveOwner: String
            let expectedSourceCursor: String?
            let expectedSourceDate: Date?
            let wireQueryID: String?
            let wireDate: Date?

            init(primary: String, messageID: String, peer: String, cursor: ArchiveCursor,
                 message: XMPPMessage?, owner: String, expectedSourceCursor: String?,
                 expectedSourceDate: Date?, wireQueryID: String? = nil, wireDate: Date? = nil) {
                self.primary = primary
                self.messageID = messageID
                self.peer = peer
                self.cursor = cursor
                self.message = message
                self.archiveOwner = owner
                self.expectedSourceCursor = expectedSourceCursor
                self.expectedSourceDate = expectedSourceDate
                self.wireQueryID = wireQueryID
                self.wireDate = wireDate
                self.isFork = primary.hasPrefix("mam-disambiguated:") &&
                    Data(primary.utf8) == Data(MessageStorageItem.disambiguatedArchivePrimary(
                    messageId: messageID, owner: owner, opponent: peer,
                    conversationType: .regular, mamArchiveId: cursor.rawValue).utf8)
            }

            lazy var source: ArchivePlaintextMAMSource? = message.flatMap {
                ArchivePlaintextMAMSource.make(message: $0, archiveOwner: archiveOwner,
                    expectedArchiveID: expectedSourceCursor, expectedDate: expectedSourceDate)
            }
        }

        private let owner: String
        private let realm: Realm?
        private var byPrimary: [Data: Candidate] = [:]
        private var byCursor: [CursorKey: Candidate] = [:]
        private var byQueryLogicalID: [QueryLogicalKey: [Candidate]] = [:]
        private var seenQueryCursors: Set<QueryCursorKey> = []

        init(owner: String, realm: Realm?) {
            self.owner = owner
            self.realm = realm
        }

        func select(message: XMPPMessage, peer: String, cursor: ArchiveCursor, date: Date,
                    queryID: String?, verifiedRewriteArchive: String?) -> Decision {
            let messageID = getUniqueMessageId(message, owner: owner)
            let basePrimary = MessageStorageItem.genPrimary(messageId: messageID, owner: owner)
            let cursorKey = CursorKey(peer: Data(peer.utf8), cursor: cursor)
            let exact = byCursor[cursorKey] ?? durableCandidate(peer: peer, cursor: cursor)
            let base = byPrimary[Data(basePrimary.utf8)] ?? durableCandidate(primary: basePrimary, peer: peer)
            guard exact != nil || base != nil else { return Decision() }
            let incoming = ArchivePlaintextMAMSource.make(message: message, archiveOwner: owner,
                expectedArchiveID: cursor.rawValue, expectedDate: date)
            if let queryID, queryID.isNotEmpty, let incoming {
                let wireKey = QueryCursorKey(query: Data(queryID.utf8), peer: Data(peer.utf8), cursor: cursor)
                let isNewWireCursor = seenQueryCursors.insert(wireKey).inserted
                let key = QueryLogicalKey(query: Data(queryID.utf8), peer: Data(peer.utf8),
                    logicalID: Data(messageID.utf8))
                for previousCandidate in byQueryLogicalID[key] ?? [] {
                    guard let previous = previousCandidate.source else { continue }
                    let probe = incoming.duplicateProbe(comparedTo: previous, sameQuery: true,
                        canonicalFork: previousCandidate.isFork)
                    let canSkip = isNewWireCursor && previousCandidate.cursor != cursor &&
                        previousCandidate.wireQueryID.map { Data($0.utf8) == Data(queryID.utf8) } == true &&
                        previousCandidate.wireDate.map { $0 < date } == true &&
                        incoming.transportTransparentFingerprint != nil &&
                        incoming.transportTransparentFingerprint == previous.transportTransparentFingerprint &&
                        incoming.bareAuthor != nil && incoming.bareAuthor == previous.bareAuthor &&
                        incoming.bareRecipient != nil && incoming.bareRecipient == previous.bareRecipient &&
                        !Self.hasRewrite(message) &&
                        previousCandidate.message.map { !Self.hasRewrite($0) } == true
                    if !incoming.hasDistinctAuthoredContent(from: previous) {
                        ArchiveEngineObservability.event(.logicalDuplicateProbe,
                            value: probe, auxiliary: canSkip ? 1 : 0)
                    }
                    if canSkip, let fingerprint = incoming.transportTransparentFingerprint,
                       let canonicalDate = previousCandidate.wireDate {
                        return Decision(duplicateWitness: ArchiveLogicalDuplicateWitness(
                            queryID: queryID, owner: owner, peer: peer, logicalMessageID: messageID,
                            canonicalPrimary: previousCandidate.primary,
                            canonicalCursor: previousCandidate.cursor, duplicateCursor: cursor,
                            canonicalWireDate: canonicalDate, duplicateWireDate: date,
                            transparentSourceFingerprint: fingerprint))
                    }
                }
            }

            if let exact, Data(exact.messageID.utf8) == Data(messageID.utf8) {
                let previous = exact.source
                if let incoming, let previous,
                   incoming.fingerprint == previous.fingerprint {
                    if exact.isFork || previous.archiveID != cursor {
                        report(sourceCode: 1, selectedFork: exact.isFork)
                    }
                    return Decision(primary: exact.isFork ? exact.primary : nil)
                }
                if verifiedRewriteArchive == owner, exact.wireQueryID == nil,
                   let original = exact.message,
                   RewriteV3.hasSameArchiveTarget(original, message, archive: owner),
                   RewriteV3.replacementStamp(in: original) != nil || RewriteV3.replacementStamp(in: message) != nil {
                    return Decision(primary: exact.primary)
                }
                if exact.isFork {
                    // Reusing a proved fork requires positive source equality.
                    // Missing evidence cannot fall through to the base row and
                    // derive this same fork identity for an unverified payload.
                    report(sourceCode: incoming != nil && previous != nil ? 2 : 0,
                        selectedFork: false)
                    return Decision(rejectsConflictingSource: true)
                }
                // A legacy scalar rebind may point the base row at this UID
                // while its original stanza still belongs to another result.
            }
            guard let base, Data(base.messageID.utf8) == Data(messageID.utf8),
                  let incoming, let previous = base.source else {
                report(sourceCode: 0, selectedFork: false)
                return Decision()
            }
            guard incoming.fingerprint != previous.fingerprint else {
                report(sourceCode: 1, selectedFork: false)
                return Decision()
            }
            let differentRecordSource = incoming.transportTransparentFingerprint != nil &&
                previous.transportTransparentFingerprint != nil &&
                incoming.transportTransparentFingerprint != previous.transportTransparentFingerprint
            // A rewrite child forbids duplicate consumption above, but does
            // not let two positively distinct original MAM records overwrite
            // one scalar cursor. Preserve storage identity without interpreting
            // correction/retraction semantics or discarding either source.
            guard incoming.hasDistinctAuthoredContent(from: previous) || differentRecordSource else {
                report(sourceCode: 2, selectedFork: false)
                return Decision()
            }
            guard incoming.archiveID != previous.archiveID else {
                report(sourceCode: 2, selectedFork: false)
                return Decision(rejectsConflictingSource: true)
            }
            report(sourceCode: 2, selectedFork: true)
            return Decision(primary: MessageStorageItem.disambiguatedArchivePrimary(
                messageId: messageID, owner: owner, opponent: peer,
                conversationType: .regular, mamArchiveId: cursor.rawValue))
        }

        func record(_ message: MessageStorageItem, cursor: ArchiveCursor, date: Date, queryID: String?) {
            guard !message.archivePrimarySelectionConflict else { return }
            let candidate = Candidate(primary: message.primary, messageID: message.messageId,
                peer: message.opponent, cursor: cursor, message: message.originalStanza,
                owner: owner, expectedSourceCursor: cursor.rawValue, expectedSourceDate: date,
                wireQueryID: queryID, wireDate: date)
            let primaryKey = Data(message.primary.utf8)
            if byPrimary[primaryKey] == nil { byPrimary[primaryKey] = candidate }
            let cursorKey = CursorKey(peer: Data(message.opponent.utf8), cursor: cursor)
            if byCursor[cursorKey] == nil { byCursor[cursorKey] = candidate }
            if let queryID, queryID.isNotEmpty {
                let key = QueryLogicalKey(query: Data(queryID.utf8), peer: Data(message.opponent.utf8),
                    logicalID: Data(message.messageId.utf8))
                byQueryLogicalID[key, default: []].append(candidate)
                seenQueryCursors.insert(QueryCursorKey(query: Data(queryID.utf8),
                    peer: Data(message.opponent.utf8), cursor: cursor))
            }
        }

        private func durableCandidate(peer: String, cursor: ArchiveCursor) -> Candidate? {
            guard let realm else { return nil }
            let matches = Array(realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND mamArchiveId == %@",
                owner, peer, ClientSynchronizationManager.ConversationType.regular.rawValue,
                cursor.rawValue).prefix(2))
            guard matches.count == 1 else { return nil }
            guard ArchiveCursor(rawValue: matches[0].mamArchiveId) == cursor else { return nil }
            return candidate(for: matches[0], peer: peer)
        }

        private func durableCandidate(primary: String, peer: String) -> Candidate? {
            guard let stored = realm?.object(ofType: MessageStorageItem.self, forPrimaryKey: primary) else {
                return nil
            }
            return candidate(for: stored, peer: peer)
        }

        private func candidate(for stored: MessageStorageItem, peer: String) -> Candidate? {
            guard stored.owner == owner, stored.opponent == peer,
                  stored.conversationType == .regular,
                  let cursor = ArchiveCursor(rawValue: stored.mamArchiveId) else { return nil }
            let stanza = realm?.object(ofType: MessageStanzaStorageItem.self,
                forPrimaryKey: stored.primary + "_stanza")
            let sourceMessage: XMPPMessage?
            if let stanza, stanza.owner == owner, stanza.messageId == stored.messageId,
               let message = try? ForwardStanzaCompatibility.message(xml: stanza.stanza) {
                sourceMessage = message
            } else {
                sourceMessage = nil
            }
            return Candidate(primary: stored.primary, messageID: stored.messageId,
                peer: peer, cursor: cursor, message: sourceMessage, owner: owner,
                expectedSourceCursor: nil, expectedSourceDate: stanza?.timestamp)
        }

        private static func hasRewrite(_ message: XMPPMessage) -> Bool {
            let namespaces: Set<String> = ["https://xabber.com/protocol/rewrite",
                "urn:xmpp:message-correct:0", "urn:xmpp:message-retract:0", "urn:xmpp:message-retract:1"]
            return (message.children ?? []).contains { node in
                guard let element = node as? DDXMLElement else { return false }
                return namespaces.contains(element.uri ?? "")
            }
        }

        private func report(sourceCode: Int, selectedFork: Bool) {
            ArchiveEngineObservability.event(.persistenceIdentitySelection,
                value: sourceCode, auxiliary: selectedFork ? 1 : 0)
            ChatArchiveDebugTrace.logDiagnostic("archivePersistenceIdentitySelection",
                [("source", sourceCode), ("fork", selectedFork ? 1 : 0)])
        }
    }

    /// Numeric observation of the exact parser input; never supplies routing authority.
    private func observeIncomingWireClassification(_ message: XMPPMessage,
        parsedType: ClientSynchronizationManager.ConversationType, isMAM: Bool) {
        let namespace = message.element(forName: "encrypted")?.xmlns
        let namespaceCode: Int
        switch namespace {
        case nil: namespaceCode = 0
        case "urn:xmpp:omemo:2": namespaceCode = 1
        case "urn:xmpp:omemo:1": namespaceCode = 2
        case "eu.siacs.conversations.axolotl": namespaceCode = 3
        default: namespaceCode = 4
        }
        let typeCode: Int
        switch parsedType {
        case .regular: typeCode = 0
        case .omemo: typeCode = 1
        case .omemo1: typeCode = 2
        case .axolotl: typeCode = 3
        case .group: typeCode = 4
        case .channel: typeCode = 5
        case .notifications: typeCode = 6
        case .saved: typeCode = 7
        }
        let stanzaType = message.attributeStringValue(forName: "type") ?? ""
        let overridesEncrypted = stanzaType == "groupchat" ||
            (parsedType == .group && ["chat", "headline"].contains(stanzaType) &&
                (try? GroupStanzaRouter.route(message)) != nil)
        let usedLockedType = !overridesEncrypted && namespace != nil &&
            namespace.flatMap(ClientSynchronizationManager.ConversationType.init(rawValue:)) == nil &&
            ClientSynchronizationManager.ConversationType(
                rawValue: CommonConfigManager.shared.config.locked_conversation_type) != nil
        let code = typeCode | (namespaceCode << 4) | (usedLockedType ? 128 : 0)
        ArchiveEngineObservability.event(.incomingWireClassification,
            value: code, auxiliary: isMAM ? 1 : 0)
        ChatArchiveDebugTrace.logDiagnostic("archiveIncomingWireClassification",
            [("code", code), ("mam", isMAM ? 1 : 0)])
    }

    func processQueue(_ items: Set<MessageQueueItem>, callback: ((ProcessedQueueBatch?) -> Void)) {
        if items.isEmpty {
            return callback(nil)
        }
        let startedAt = Date()
        let queryIds = Set(items.compactMap { $0.queryId?.isNotEmpty == true ? $0.queryId : nil })
            .sorted()
            .joined(separator: ",")
        ChatArchiveDebugTrace.log("messageProcessQueueStart", [
            ("owner", self.owner),
            ("queryId", queryIds),
            ("count", items.count)
        ])
        var messageQueryIds: Set<String> = Set<String>()
        var out: Set<MessageStorageItem> = Set<MessageStorageItem>()
        var readStateRequests: [ReadStateReconciliationRequest] = []
        var archiveQueryIdsByPrimary: [String: [String]] = [:]
        var logicalDuplicateWitnesses: [ArchiveLogicalDuplicateWitness] = []
        let archivePrimaries = PlaintextArchivePrimarySelection(owner: owner, realm: try? WRealm.safe())
        let sortedItems = Array(items).sorted(by: {
            $0.date.timeIntervalSince1970 < $1.date.timeIntervalSince1970
        })
        
        sortedItems.forEach { (item) in
            if isVoIPMessage(item.message) {
                return
            }
            if routeCanonicalGroupMessage(item.message) == .consumed {
                return
            }
            let systemMessageSource: GroupSystemMessageSource =
                item.queryId?.isNotEmpty == true ? .mam : .live
            let systemMetadata = parseSystemMessageMetadata(
                item.message,
                source: systemMessageSource
            )
            if systemMessageSource == .live {
                let mamOnlySystemType = parseSystemMessageMetadata(
                    item.message,
                    source: .mam
                )?["type"] as? String
                if mamOnlySystemType == GroupSystemEventType.create.rawValue {
                    return
                }
            }
            let instance: MessageStorageItem = MessageStorageItem()
            let from = item.message.from?.bare ?? item.archivedFrom ?? item.originalFrom
            guard let to = item.message.to?.bare else {
                    return
            }
            if let formElement = item.message.element(forName: "x", xmlns: "jabber:x:data"),
                formElement.attributeStringValue(forName: "type") == "submit" {
                return
            }
            let opponent = to != owner ? to : from
            
            let omemoError = !item.encryption.isAuthenticated
            var errorMetadata: [String: Any] = [:]
            let isEncryptedMessage = item.encryption.isEncrypted
            if isEncryptedMessage {
                errorMetadata = SignatureManager.MessageError().errorMetadata
            }
            
            let afterburnInterval = item.message.element(forName: "ephemeral", xmlns: "urn:xmpp:ephemeral:0")?.attributeDoubleValue(forName: "timer") ?? 0
            
            var hasSignElement: Bool = false
            var envelopeContainer: String? = nil
//            print("RECEIVER", #function, item.message.prettyXMLString!)
            if let sign = item.message.element(forName: "time-signature", xmlns: SignatureManager.xmlns){
                hasSignElement = true
                envelopeContainer = sign.xmlString
                do {
                    errorMetadata = try SignatureManager.shared.checkSignature(
                        owner: self.owner,
                        for: from,
                        signature: sign,
                        messageDate: item.date
                    ).errorMetadata
                } catch {
                    errorMetadata = SignatureManager.MessageError().errorMetadata
                }
            }
            
            if let userId = groupchatUserElement(from: item.message)?
                .attributeStringValue(forName: "id") {
                do {
                    let realm = try WRealm.safe()
                    let membership = realm.object(
                        ofType: GroupSelfMembershipStorageItem.self,
                        forPrimaryKey: GroupStorageKey.groupPrimary(
                            owner: owner,
                            groupJID: opponent
                        )
                    )
                    item.originalOutgoing = membership?.memberID == userId
                } catch {
                    DDLogDebug("MessageManager: \(#function). \(error.localizedDescription)")
                }
            } else {
                item.originalOutgoing = from == owner
            }
            
//            if item.originalOutgoing || item.state == .read {
//                item.isRead = true
            let conversationType = conversationTypeByMessage(item.message)
            observeIncomingWireClassification(item.message, parsedType: conversationType,
                isMAM: item.isMAMArchiveResult)
            let readDate = item.isRead ? (item.readDate ?? prereadedMessages.first(where: { item.messageId == $0.messageId })?.date) : nil// ?? prereadedConversation.first(where: { $0.jid == opponent && $0.conversationType == conversationType })?.date) : nil
            if let readDate = readDate,
               item.date < readDate {
                item.isRead = true
            } else {
                item.isRead = item.state == .read
            }
            readStateRequests.append(
                ReadStateReconciliationRequest(
                    owner: self.owner,
                    opponent: opponent,
                    conversationType: conversationType,
                    itemDate: item.date,
                    readDate: readDate,
                    afterburnInterval: afterburnInterval
                )
            )
            let plaintextArchiveCursor: ArchiveCursor?
            if systemMetadata == nil, conversationType == .regular, item.encryption == .plaintext,
               item.isMAMArchiveResult, item.message.from != nil,
               getUniqueMessageId(item.message, owner: owner).isNotEmpty,
               let rawCursor = item.mamResultID, let cursor = ArchiveCursor(rawValue: rawCursor) {
                plaintextArchiveCursor = cursor
                let decision = archivePrimaries.select(message: item.message, peer: opponent,
                    cursor: cursor, date: item.date, queryID: item.queryId,
                    verifiedRewriteArchive: item.verifiedRewriteArchive)
                if let witness = decision.duplicateWitness {
                    logicalDuplicateWitnesses.append(witness)
                    return
                }
                if let primary = decision.primary { instance.primary = primary }
                instance.archivePrimarySelectionConflict = decision.rejectsConflictingSource
            } else {
                plaintextArchiveCursor = nil
            }
            if systemMetadata != nil {
                instance.configureSystemMessage(item.message,
                                                owner: owner,
                                                opponent: opponent,
                                                date: item.date,
                                                source: systemMessageSource)
                instance.state = .none
                instance.isRead = item.forceUnreadState ?? item.isRead
            } else {
                instance.configureIncomingMessage(item.message,
                                          owner: owner,
                                          opponent: opponent,
                                          outgoing: item.originalOutgoing,
                                          isRead: item.forceUnreadState ?? item.isRead,
                                          date: item.date, isEncrypted: isEncryptedMessage)
                instance.forceUnreadState = item.forceUnreadState
//                print(instance)
                instance.state = item.state
                
            }
            instance.incomingEncryption = item.encryption
            instance.applyIncomingSenderTrust(item.authenticatedSender, encryption: item.encryption)
            instance.envelopeContainer = envelopeContainer
            if item.isMAMArchiveResult {
                instance.shouldReconcileMAMArchiveIdentity = true
                instance.verifiedRewriteArchive = item.verifiedRewriteArchive
                instance.incomingAuthenticatedSender = item.authenticatedSender
                if let mamResultID = item.mamResultID,
                   mamResultID.isNotEmpty {
                    instance.mamArchiveId = mamResultID
                }
            }
            instance.updatePrimary()
            if afterburnInterval > 0 {
                instance.applyAutoDeleteTTL(afterburnInterval, startsAt: item.date)
            } else {
                instance.afterburnInterval = afterburnInterval
            }
            
            instance.queryIds = item.shouldPersistArchiveQueryId ? item.queryId : nil
            instance.shouldPersistArchiveQueryId = item.shouldPersistArchiveQueryId
            if let queryId = item.queryId,
               queryId.isNotEmpty {
                archiveQueryIdsByPrimary[instance.primary, default: []].append(queryId)
            }
            instance.isLiveIncomingForTimeline = item.countsAsRuntimeUnread &&
                !item.originalOutgoing && !item.clientSyncMessage && !item.isMAMArchiveResult
            instance.liveIncomingConnectionGeneration = item.liveIncomingConnectionGeneration
            instance.liveIncomingIngressKind = item.liveIncomingIngressKind
            instance.countsAsRuntimeUnread = item.countsAsRuntimeUnread &&
                !item.originalOutgoing &&
                !instance.isRead &&
                item.forceUnreadState == nil &&
                !item.clientSyncMessage
            
            if hasSignElement {
                instance.errorMetadata = errorMetadata
            }
            
            if item.clientSyncMessage {
                instance.trustedSource = false
            } else {
                if let queryId = item.queryId {
                    if messageQueryIds.contains(queryId) {
                        instance.trustedSource = true
                    } else {
                        messageQueryIds.insert(queryId)
                        instance.trustedSource = false
                    }
                } else {
                    instance.trustedSource = false
                }
            }
            
            instance.previousId = getPreviousId(item.message)
            XMPPMessageScheduleManager.applyDeferredMetadata(to: instance, source: item.message)
            instance.authenticatedScheduledDeliveryID = item.scheduledDeliveryID
//            print("PIPELINED", item.message)
            
            
            if isEncryptedMessage {
                if !errorMetadata.isEmpty {
                    if omemoError {
                        instance.messageError = "omemo"
                        //                    instance.state = .error
                    } else {
                        if hasSignElement {
                            instance.messageError = "cert_error"
                            //                        instance.state = .error
                        }
                    }
                }
            }
            
//            let conversationType = instance.conversationType
            
//            let readDate = item.isRead ? item.readDate ?? prereadedMessages.first(where: { item.messageId == $0.messageId })?.date ?? prereadedConversation.first(where: { $0.jid == opponent && $0.conversationType == conversationType })?.date : nil
            
            if afterburnInterval > 0 {
                if isEncryptedMessage {
                    if !errorMetadata.isEmpty {
                        if omemoError {
                            instance.markDeleted()
                        }
                    }
                }
            }
            if let readDate = readDate,
               afterburnInterval > 0 {
                instance.isRead = true
                if !item.originalOutgoing {
                    instance.state = .read
                }
                instance.readDate = readDate.timeIntervalSince1970
                if instance.autoDeleteExpiresAt <= 0 {
                    instance.burnDate = readDate.timeIntervalSince1970 + afterburnInterval
                }
                
                if let index = self.prereadedConversation.firstIndex(where: {$0.jid == opponent && $0.conversationType == conversationType}) {
                    if self.prereadedConversation[index].date < readDate {
                        self.prereadedConversation[index].date = readDate
                    }
                } else {
                    self.prereadedConversation.append(PrereadedConversationItem(conversationType: conversationType, date: readDate, jid: opponent))
                }
                
                if instance.effectiveAutoDeleteExpiresAt > 0,
                   instance.effectiveAutoDeleteExpiresAt <= Date().timeIntervalSince1970 {
                    instance.markAutoDeleted()
//                    instance.errorMetadata_ = ""
//                    instance.messageError = nil
                }
            }
            if instance.autoDeleteExpiresAt > 0,
               instance.autoDeleteExpiresAt <= Date().timeIntervalSince1970 {
                instance.markAutoDeleted()
            }
            
            if let cursor = plaintextArchiveCursor {
                archivePrimaries.record(instance, cursor: cursor, date: item.date, queryID: item.queryId)
            }
            out.insert(instance)
        }
        let batch = ProcessedQueueBatch(
            messages: Array(out).sorted(by: { $0.date < $1.date}),
            readStateRequests: readStateRequests,
            archiveQueryIdsByPrimary: archiveQueryIdsByPrimary,
            logicalDuplicateWitnesses: logicalDuplicateWitnesses
        )
        ChatArchiveDebugTrace.log("messageProcessQueueFinish", [
            ("owner", self.owner),
            ("queryId", queryIds),
            ("inputCount", items.count),
            ("outputCount", batch.messages.count),
            ("readStateRequests", batch.readStateRequests.count),
            ("durationMs", ChatArchiveDebugTrace.milliseconds(since: startedAt))
        ])
        callback(batch)
    }
    
    @discardableResult
    internal func enqueue(_ item: MessageQueueItem) -> Bool {
        self.performMessageQueueSync {
            let inserted = self.queuedMessages.update(with: item) == nil
            if inserted {
                self.adjustQueuedMessageCounts(for: [item], delta: 1)
            }
            self.publishQueuedMessagesSnapshot()
            self.scheduleQueuedMessagesDrainIfNeeded()
            return inserted
        }
    }
    
    internal func enqueue(collection: [MessageQueueItem]) {
        self.performMessageQueueSync {
            collection.forEach {
                if self.queuedMessages.update(with: $0) == nil {
                    self.adjustQueuedMessageCounts(for: [$0], delta: 1)
                }
            }
            self.publishQueuedMessagesSnapshot()
            self.scheduleQueuedMessagesDrainIfNeeded()
        }
    }
    
    func unsafeSave(_ messages: [MessageStorageItem]) {
        autoreleasepool {
            messages.forEach {
                _ = $0.save(commitTransaction: false)
            }
        }
    }
    
    @discardableResult
    func storeMessagesNow(forQueryId queryId: String? = nil) -> Int {
        storeMessagesNowSummary(forQueryId: queryId).persistedRows
    }

    @discardableResult
    func storeMessagesNowSummary(forQueryId queryId: String? = nil) -> ArchivePersistenceSummary {
        let requestedAt = Date()
        ChatArchiveDebugTrace.log("messageStoreNowRequest", [
            ("owner", self.owner),
            ("queryId", queryId ?? "-")
        ])
        return self.performMessageQueueSync {
            let startedAt = Date()
            let waitMs = ChatArchiveDebugTrace.milliseconds(since: requestedAt)
            let results: Set<MessageQueueItem>
            if let queryId, queryId.isNotEmpty {
                results = Set(self.queuedMessages.filter { $0.queryId == queryId })
            } else {
                results = self.queuedMessages
            }
            let queuedBefore = self.queuedMessages.count
            let queryQueuedBefore = queryId.flatMap { self.queuedMessageCountsByQueryId[$0] } ?? 0
            let queryInFlightBefore = queryId.flatMap { self.inFlightMessageCountsByQueryId[$0] } ?? 0
            ChatArchiveDebugTrace.log("messageStoreNowStart", [
                ("owner", self.owner),
                ("queryId", queryId ?? "-"),
                ("waitMs", waitMs),
                ("queuedBefore", queuedBefore),
                ("queryQueuedBefore", queryQueuedBefore),
                ("queryInFlightBefore", queryInFlightBefore),
                ("drainCount", results.count)
            ])

            guard results.isNotEmpty else {
                if self.queuedMessages.isEmpty {
                    self.isQueuedMessagesDrainScheduled = false
                }
                if let queryId, queryId.isNotEmpty {
                    let summary = self.archivePersistenceSummarySnapshot(forQueryId: queryId)
                    ChatArchiveDebugTrace.log("messageStoreNowEmpty", [
                        ("owner", self.owner),
                        ("queryId", queryId),
                        ("waitMs", waitMs),
                        ("durationMs", ChatArchiveDebugTrace.milliseconds(since: startedAt)),
                        ("received", summary.received),
                        ("queued", summary.queued),
                        ("savedNew", summary.savedNew),
                        ("updatedExisting", summary.updatedExisting),
                        ("skipped", summary.skipped),
                        ("failed", summary.failed)
                    ])
                    return summary
                }
                ChatArchiveDebugTrace.log("messageStoreNowEmpty", [
                    ("owner", self.owner),
                    ("queryId", queryId ?? "-"),
                    ("waitMs", waitMs),
                    ("durationMs", ChatArchiveDebugTrace.milliseconds(since: startedAt))
                ])
                return ArchivePersistenceSummary()
            }

            self.adjustQueuedMessageCounts(for: results, delta: -1)
            self.queuedMessages.subtract(results)
            self.publishQueuedMessagesSnapshot()
            self.adjustInFlightMessageCounts(for: results, delta: 1)

            self.processQueue(results, callback: { values in
                if let batch = values {
                    _ = self.save(batch)
                }
            })

            self.adjustInFlightMessageCounts(for: results, delta: -1)

            if self.queuedMessages.isEmpty {
                self.isQueuedMessagesDrainScheduled = false
            } else if self.isReceiverActive, !self.isQueuedMessagesDrainScheduled {
                self.scheduleQueuedMessagesDrainOnQueue()
            }

            let summary: ArchivePersistenceSummary
            if let queryId, queryId.isNotEmpty {
                summary = self.archivePersistenceSummarySnapshot(forQueryId: queryId)
            } else {
                summary = ArchivePersistenceSummary()
            }
            ChatArchiveDebugTrace.log("messageStoreNowFinish", [
                ("owner", self.owner),
                ("queryId", queryId ?? "-"),
                ("waitMs", waitMs),
                ("durationMs", ChatArchiveDebugTrace.milliseconds(since: startedAt)),
                ("queuedAfter", self.queuedMessages.count),
                ("queryQueuedAfter", queryId.flatMap { self.queuedMessageCountsByQueryId[$0] } ?? 0),
                ("queryInFlightAfter", queryId.flatMap { self.inFlightMessageCountsByQueryId[$0] } ?? 0),
                ("received", summary.received),
                ("queued", summary.queued),
                ("savedNew", summary.savedNew),
                ("updatedExisting", summary.updatedExisting),
                ("skipped", summary.skipped),
                ("failed", summary.failed)
            ])
            return summary
        }
    }
    
    private func reconcileReadStates(_ requests: [ReadStateReconciliationRequest], in realm: Realm) -> Set<String> {
        var clearedNotifications: Set<String> = []
        var affectedChats: Set<String> = []

        requests.forEach { request in
            guard let chat = realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: request.opponent,
                    owner: request.owner,
                    conversationType: request.conversationType
                )
            ), chat.lastMessage != nil else {
                return
            }

            guard request.itemDate.timeIntervalSinceReferenceDate > chat.messageDate.timeIntervalSinceReferenceDate else {
                return
            }

            affectedChats.insert(request.opponent)

            realm
                .objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND opponent == %@ AND isRead == %@ AND conversationType_ == %@",
                    request.owner,
                    request.opponent,
                    false,
                    request.conversationType.rawValue
                )
                .forEach {
                    clearedNotifications.insert($0.archivedId)
                    $0.isRead = true
                    if $0.afterburnInterval > 0 && $0.burnDate <= 1 && $0.autoDeleteExpiresAt <= 0,
                       let readDate = request.readDate {
                        $0.readDate = readDate.timeIntervalSince1970
                        $0.burnDate = readDate.timeIntervalSince1970 + request.afterburnInterval
                        if (readDate.timeIntervalSince1970 + request.afterburnInterval) < Date().timeIntervalSince1970 {
                            $0.markAutoDeleted()
                        }
                    }
                }
        }

        if affectedChats.isNotEmpty {
            _ = MentionNotificationSync.reconcileMentionNotifications(
                for: self.owner,
                chats: affectedChats,
                in: realm
            )
        }

        return clearedNotifications
    }

    private func archiveSummary(from outcomes: [ArchivePersistenceOutcomeItem]) -> ArchivePersistenceSummary {
        var summary = ArchivePersistenceSummary()
        outcomes.forEach { item in
            switch item.outcome {
            case .savedNew:
                summary.savedNew += 1
            case .updatedExisting:
                summary.updatedExisting += 1
            case .skipped:
                summary.skipped += 1
                summary.recordSkippedArchiveId(item.archiveCursorID)
            case .logicalDuplicate:
                if let proof = item.logicalDuplicateProof,
                   item.queryIds.contains(where: { Data($0.utf8) == Data(proof.queryID.utf8) }) {
                    summary.skipped += 1
                    summary.recordProvenLogicalDuplicate(proof)
                } else {
                    summary.failed += 1
                }
            case .failed:
                summary.failed += 1
            }

            if (item.outcome == .savedNew || item.outcome == .updatedExisting),
               !item.isDeleted {
                summary.recordVisibleRow(
                    owner: item.owner,
                    jid: item.opponent,
                    conversationType: item.conversationType
                )
            }
            if item.outcome == .savedNew || item.outcome == .updatedExisting {
                summary.recordPersistedArchiveId(
                    item.archiveCursorID,
                    owner: item.owner,
                    jid: item.opponent,
                    conversationType: item.conversationType
                )
            }
        }
        return summary
    }

    private func archiveQueryIds(for message: MessageStorageItem, runtimeQueryIds: [String]?) -> [String] {
        var seen: Set<String> = []
        var ids: [String] = []
        (runtimeQueryIds ?? []).forEach {
            let queryId = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard queryId.isNotEmpty,
                  !seen.contains(queryId) else {
                return
            }
            seen.insert(queryId)
            ids.append(queryId)
        }
        self.queryIds(from: message).forEach {
            guard !seen.contains($0) else {
                return
            }
            seen.insert($0)
            ids.append($0)
        }
        return ids
    }

    private func persistMessage(
        _ message: MessageStorageItem,
        requiredMediaAttachments: [MessageMediaAttachmentStorageItem],
        in realm: Realm,
        silentNotifications: Bool,
        runtimeQueryIds: [String]?,
        historyIndexContext: ChatLocalHistoryLinkedIndex.BatchContext? = nil
    ) -> (ArchivePersistenceOutcomeItem, MessageStorageItem.SaveSideEffects?) {
        message.updatePrimary()
        let queryIds = self.archiveQueryIds(for: message, runtimeQueryIds: runtimeQueryIds)
        let conversation = ArchiveConversationKey(owner: message.owner, jid: message.opponent,
            conversationType: message.conversationType)
        if message.shouldReconcileMAMArchiveIdentity,
           !RewriteArchiveFence.permits(conversation, queryIDs: queryIds.isEmpty ? [""] : queryIds) {
            return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
        }
        let existing = realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: message.primary
        )
        let existedBefore = existing != nil
        let expectedMAMArchiveID = message.shouldReconcileMAMArchiveIdentity
            ? message.mamArchiveId
            : nil

        if let expectedMAMArchiveID {
            guard !message.archivePrimarySelectionConflict else {
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
            guard expectedMAMArchiveID.isNotEmpty else {
                ChatArchiveDebugTrace.log("mamArchiveIdentityRejected", [
                    ("owner", message.owner),
                    ("reason", "missingResultID")
                ])
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
            if let existing,
               (existing.owner != message.owner ||
                existing.opponent != message.opponent ||
                existing.conversationType != message.conversationType) {
                ChatArchiveDebugTrace.log("mamArchiveIdentityRejected", [
                    ("owner", message.owner),
                    ("reason", "primaryScopeMismatch")
                ])
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
            if let existing, existing.conversationType == .omemo,
               message.incomingEncryption != .authenticatedSCE(profile: .omemo2),
               realm.object(ofType: MessageStanzaStorageItem.self,
                   forPrimaryKey: existing.primary + "_stanza")?.omemo2ReplayFingerprint != nil {
                // A failed/unverified ciphertext with a copied logical ID is
                // not evidence that this MAM result contains the saved content.
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
            let conflictingPrimary = realm.objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND mamArchiveId == %@ AND primary != %@",
                    message.owner,
                    message.opponent,
                    message.conversationType.rawValue,
                    expectedMAMArchiveID,
                    message.primary
                )
                .first?
                .primary
            if conflictingPrimary != nil {
                ChatArchiveDebugTrace.log("mamArchiveIdentityRejected", [
                    ("owner", message.owner),
                    ("reason", "duplicateResultID")
                ])
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
        }

        let archive = MessageDeleteManager.archiveJID(for: message)
        let hiddenByLocalClear = expectedMAMArchiveID != nil && archive != nil &&
            message.verifiedRewriteArchive == archive &&
            MessageDeleteManager.isHiddenByLocalClear(conversation, archivedAt: message.date, in: realm)
        let hiddenByServerCorrection = message.originalStanza.flatMap { original in
            archive.map { MessageDeleteManager.isHiddenByCorrection(owner: message.owner,
                conversation: message.opponent, message: original, archive: $0, in: realm) }
        } ?? false
        let existingHidden: MessageStorageItem?
        if let existing, existing.isDeleted, existing.owner == message.owner,
           existing.opponent == message.opponent,
           existing.conversationType == message.conversationType {
            existingHidden = existing
        } else {
            existingHidden = nil
        }
        if hiddenByServerCorrection || hiddenByLocalClear || existingHidden != nil {
            var resolvedPending = false
            if !hiddenByServerCorrection, let existingHidden, let expectedMAMArchiveID,
               let archive, message.verifiedRewriteArchive == archive, let newSource = message.originalStanza,
               MessageDeleteManager.hasPendingLocalDeletion(existingHidden),
               let oldSource = MessageDeleteManager.originalForRewrite(existingHidden, in: realm),
               RewriteV3.target(in: oldSource, by: archive) == nil,
               let oldOrigin = RewriteV3.origin(in: oldSource),
               RewriteV3.origin(in: newSource) == oldOrigin,
               let target = RewriteV3.target(in: newSource, by: archive),
               existingHidden.outgoing == message.outgoing,
               (existingHidden.archivedId.isEmpty || existingHidden.archivedId == target.id),
               (existingHidden.mamArchiveId.isEmpty || existingHidden.mamArchiveId == expectedMAMArchiveID),
               !existingHidden.conversationType.isEncrypted || message.incomingEncryption.isAuthenticated {
                existingHidden.archivedId = target.id
                existingHidden.mamArchiveId = expectedMAMArchiveID
                message.storeStanza(in: realm)
                resolvedPending = true
            }
            return (ArchivePersistenceOutcomeItem(queryIds: queryIds, primaryID: message.primary,
                owner: message.owner, opponent: message.opponent, conversationType: message.conversationType,
                archiveCursorID: message.mamArchiveCursorID, isDeleted: true,
                outcome: .skipped, resolvedPendingLocalDeletion: resolvedPending), nil)
        }

        if let existing, let expectedMAMArchiveID, let archive,
           message.verifiedRewriteArchive == archive,
           existing.owner == message.owner, existing.opponent == message.opponent,
           existing.conversationType == message.conversationType, existing.outgoing == message.outgoing,
           existing.mamArchiveId.isEmpty || ArchiveCursor(rawValue: existing.mamArchiveId) == ArchiveCursor(rawValue: expectedMAMArchiveID) {
            MessageDeleteManager.restoreOutgoingTarget(for: existing, from: message, archive: archive,
                                                       cursor: expectedMAMArchiveID, in: realm)
            if let source = message.originalStanza, let stamp = RewriteV3.replacementStamp(in: source),
               existing.editDate.map({ stamp > $0 }) ?? true,
               let original = MessageDeleteManager.originalForRewrite(existing, in: realm),
               RewriteV3.hasSameArchiveTarget(original, source, archive: archive) {
                _ = MessageDeleteManager.applyReplacement(source, to: existing, source: archive,
                    encryption: message.incomingEncryption, authenticatedSender: message.incomingAuthenticatedSender,
                    in: realm, replayFingerprint: message.incomingReplayFingerprint)
            }
        }

        let sideEffects = message.applyMessagePersistence(in: realm, silentNotifications: silentNotifications,
            historyIndexContext: historyIndexContext)

        if sideEffects?.shouldStoreStanza == true ||
            (message.incomingEncryption == .authenticatedSCE(profile: .omemo2) && existing?.editDate == nil) {
            // Existing rows also acquire proof after their first verified replay.
            message.storeStanza(in: realm)
        }
        MessageStorageItem.persistPendingMediaAttachments(
            requiredMediaAttachments,
            forMessagePrimary: message.primary,
            in: realm
        )

        let outcome: ArchivePersistenceOutcome
        if sideEffects?.shouldStoreStanza == true {
            outcome = existedBefore ? .updatedExisting : .savedNew
        } else {
            outcome = existedBefore ? .updatedExisting : .skipped
        }

        let durable = realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: message.primary
        )
        if outcome == .savedNew || outcome == .updatedExisting {
            guard let durable else {
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
            if let expectedMAMArchiveID,
               durable.mamArchiveId != expectedMAMArchiveID {
                ChatArchiveDebugTrace.log("mamArchiveIdentityRejected", [
                    ("owner", message.owner),
                    ("reason", "durableResultIDMismatch")
                ])
                return (failedOutcome(for: message, runtimeQueryIds: queryIds), nil)
            }
            let scheduledDeliveryID: String?
            if let id = message.authenticatedScheduledDeliveryID, durable.outgoing,
               durable.owner == message.owner, durable.opponent == message.opponent,
               durable.conversationType == message.conversationType,
               !durable.isLocallyHiddenByReport,
               XMPPMessageScheduleManager.deliveredScheduleID(in: durable) == id {
                scheduledDeliveryID = id
            } else {
                scheduledDeliveryID = nil
            }
            return (
                ArchivePersistenceOutcomeItem(
                    queryIds: queryIds,
                    primaryID: durable.primary,
                    owner: durable.owner,
                    opponent: durable.opponent,
                    conversationType: durable.conversationType,
                    archiveCursorID: durable.mamArchiveCursorID,
                    isDeleted: durable.isDeleted,
                    outcome: outcome,
                    scheduledDeliveryID: scheduledDeliveryID,
                    isSentCarbon: durable.outgoing && message.liveIncomingIngressKind == "sentCarbon",
                    isLiveIncomingForTimeline: message.isLiveIncomingForTimeline && !durable.outgoing,
                    liveIncomingConnectionGeneration: message.liveIncomingConnectionGeneration
                ),
                sideEffects
            )
        }

        return (
            ArchivePersistenceOutcomeItem(
                queryIds: queryIds,
                primaryID: message.primary,
                owner: message.owner,
                opponent: message.opponent,
                conversationType: message.conversationType,
                archiveCursorID: message.mamArchiveCursorID,
                isDeleted: message.isDeleted,
                outcome: outcome
            ),
            sideEffects
        )
    }

    private func duplicateOutcome(
        _ witness: ArchiveLogicalDuplicateWitness,
        batch: ProcessedQueueBatch,
        canonicalOutcomes: [ArchivePersistenceOutcomeItem],
        in realm: Realm
    ) -> ArchivePersistenceOutcomeItem {
        func failed(_ reason: Int) -> ArchivePersistenceOutcomeItem {
            ArchiveEngineObservability.event(.logicalDuplicateResult, value: 0, auxiliary: reason)
            return ArchivePersistenceOutcomeItem(queryIds: [witness.queryID],
                primaryID: witness.canonicalPrimary, owner: witness.owner, opponent: witness.peer,
                conversationType: .regular, archiveCursorID: witness.duplicateCursor.rawValue,
                isDeleted: false, outcome: .failed)
        }
        let key = ArchiveConversationKey(owner: witness.owner, jid: witness.peer, conversationType: .regular)
        guard RewriteArchiveFence.permits(key, queryIDs: [witness.queryID]),
              Data(witness.owner.utf8) == Data(owner.utf8), witness.queryID.isNotEmpty,
              witness.canonicalCursor != witness.duplicateCursor,
              witness.canonicalWireDate < witness.duplicateWireDate,
              batch.archiveQueryIdsByPrimary[witness.canonicalPrimary]?.contains(where: {
                  Data($0.utf8) == Data(witness.queryID.utf8)
              }) == true else { return failed(1) }
        guard canonicalOutcomes.contains(where: { outcome in
            (outcome.outcome == .savedNew || outcome.outcome == .updatedExisting) &&
                Data(outcome.primaryID.utf8) == Data(witness.canonicalPrimary.utf8) &&
                Data(outcome.owner.utf8) == Data(witness.owner.utf8) &&
                Data(outcome.opponent.utf8) == Data(witness.peer.utf8) &&
                outcome.conversationType == .regular &&
                ArchiveCursor(rawValue: outcome.archiveCursorID) == witness.canonicalCursor &&
                outcome.queryIds.contains { Data($0.utf8) == Data(witness.queryID.utf8) }
        }) else { return failed(2) }
        guard let stored = realm.object(ofType: MessageStorageItem.self,
                    forPrimaryKey: witness.canonicalPrimary),
              Data(stored.owner.utf8) == Data(witness.owner.utf8),
              Data(stored.opponent.utf8) == Data(witness.peer.utf8),
              stored.conversationType_ == ClientSynchronizationManager.ConversationType.regular.rawValue,
              Data(stored.messageId.utf8) == Data(witness.logicalMessageID.utf8) else { return failed(3) }
        guard ArchiveCursor(rawValue: stored.mamArchiveId) == witness.canonicalCursor else { return failed(4) }
        guard !stored.isDeleted, !stored.isLocallyHiddenByReport else { return failed(5) }
        guard let stanza = realm.object(ofType: MessageStanzaStorageItem.self,
                    forPrimaryKey: stored.primary + "_stanza"),
              Data(stanza.owner.utf8) == Data(witness.owner.utf8),
              Data(stanza.messageId.utf8) == Data(witness.logicalMessageID.utf8),
              let message = try? ForwardStanzaCompatibility.message(xml: stanza.stanza),
              let source = ArchivePlaintextMAMSource.make(message: message,
                    archiveOwner: witness.owner, expectedArchiveID: nil, expectedDate: stanza.timestamp),
              source.transportTransparentFingerprint == witness.transparentSourceFingerprint else { return failed(6) }
        guard realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND mamArchiveId == %@",
            witness.owner, witness.peer, ClientSynchronizationManager.ConversationType.regular.rawValue,
            witness.duplicateCursor.rawValue).first == nil else { return failed(7) }
        let proof = ArchiveLogicalDuplicateProof(queryID: witness.queryID,
            conversation: ArchiveConversationKey(owner: witness.owner, jid: witness.peer,
                conversationType: .regular), canonicalCursor: witness.canonicalCursor,
            duplicateCursor: witness.duplicateCursor, canonicalPrimaryID: witness.canonicalPrimary)
        var outcome = ArchivePersistenceOutcomeItem(queryIds: [witness.queryID],
            primaryID: witness.canonicalPrimary, owner: witness.owner, opponent: witness.peer,
            conversationType: .regular, archiveCursorID: witness.duplicateCursor.rawValue,
            isDeleted: false, outcome: .logicalDuplicate)
        outcome.logicalDuplicateProof = proof
        ArchiveEngineObservability.event(.logicalDuplicateResult, value: 1)
        return outcome
    }

    private func failedOutcome(for message: MessageStorageItem, runtimeQueryIds: [String]?) -> ArchivePersistenceOutcomeItem {
        ArchivePersistenceOutcomeItem(
            queryIds: self.archiveQueryIds(for: message, runtimeQueryIds: runtimeQueryIds),
            primaryID: message.primary,
            owner: message.owner,
            opponent: message.opponent,
            conversationType: message.conversationType,
            archiveCursorID: message.shouldReconcileMAMArchiveIdentity
                ? message.mamArchiveId
                : message.mamArchiveCursorID,
            isDeleted: message.isDeleted,
            outcome: .failed
        )
    }

    private func makePostPersistenceEffects(
        batch: ProcessedQueueBatch,
        persistedMessagePrimaryKeys: Set<String>,
        notificationPayloads: [MessageStorageItem.SaveNotificationPayload]
    ) -> PostPersistenceEffects {
        var effects = PostPersistenceEffects()
        effects.readStateRequests = batch.readStateRequests
        effects.notificationPayloads = notificationPayloads
        effects.scheduleMarkerMessagePrimaryKeys =
            persistedMessagePrimaryKeys
        do {
            let realm = try WRealm.safe()
            persistedMessagePrimaryKeys.forEach { primary in
                guard let message = realm.object(
                    ofType: MessageStorageItem.self,
                    forPrimaryKey: primary
                ) else {
                    return
                }
                if message.conversationType == .group {
                    effects.affectedGroupChats.insert(message.opponent)
                }
                message.referencesIncludingInlineForwards().forEach { entry in
                    let reference = entry.reference
                    guard reference.primary.isNotEmpty else {
                        return
                    }
                    if reference.isVideoPreviewCandidate {
                        effects.videoPreviewReferencePrimaryKeys.insert(
                            reference.primary
                        )
                    }
                    if reference.kind == .media {
                        effects.sensitiveMediaReferencePrimaryKeys.insert(
                            reference.primary
                        )
                    }
                }
            }
        } catch {
            DDLogDebug(
                "MessageManager optional effect staging failed: \(error.localizedDescription)"
            )
        }
        effects.needsEphemeralCleanup =
            persistedMessagePrimaryKeys.isNotEmpty ||
            batch.readStateRequests.isNotEmpty
        return effects
    }

    private func saveIndividuallyAfterBatchFailure(
        _ batch: ProcessedQueueBatch,
        silentNotifications: Bool,
        rollbackFailures: [ArchivePersistenceOutcomeItem]
    ) -> ArchivePersistenceSummary {
        let startedAt = Date()
        let batchQueryIds = Set(batch.archiveQueryIdsByPrimary.values.flatMap { $0 })
            .sorted()
            .joined(separator: ",")
        ChatArchiveDebugTrace.log("messageSaveFallbackStart", [
            ("owner", self.owner),
            ("queryId", batchQueryIds),
            ("count", batch.messages.count)
        ])
        var outcomes: [ArchivePersistenceOutcomeItem] = []
        var persistedMessagePrimaryKeys: Set<String> = []
        var notificationPayloads: [
            MessageStorageItem.SaveNotificationPayload
        ] = []

        batch.messages.enumerated().forEach { index, message in
            // Realm invalidates newly inserted objects when their write rolls back.
            // Their value-only identities were captured before that write began.
            guard !message.isInvalidated else {
                outcomes.append(rollbackFailures[index])
                return
            }
            do {
                let messageStartedAt = Date()
                message.prepareIncomingReplayFingerprint()
                let realm = try WRealm.safe()
                var sideEffects: MessageStorageItem.SaveSideEffects?
                var outcome: ArchivePersistenceOutcomeItem?
                try realm.write {
                    let result = self.persistMessage(
                        message,
                        requiredMediaAttachments:
                            batch.requiredMediaAttachmentsByMessagePrimary[
                                message.primary
                            ] ?? [],
                        in: realm,
                        silentNotifications: silentNotifications,
                        runtimeQueryIds: batch.archiveQueryIdsByPrimary[message.primary]
                    )
                    outcome = result.0
                    sideEffects = result.1
                }
                if let outcome {
                    outcomes.append(outcome)
                    if outcome.outcome == .savedNew ||
                        outcome.outcome == .updatedExisting {
                        persistedMessagePrimaryKeys.insert(outcome.primaryID)
                    }
                }
                if let notification = sideEffects?.notification {
                    notificationPayloads.append(notification)
                }
                ChatArchiveDebugTrace.log("messageSaveFallbackItem", [
                    ("owner", self.owner),
                    ("queryId", batch.archiveQueryIdsByPrimary[message.primary]?.joined(separator: ",") ?? message.queryIds ?? "-"),
                    ("archivedId", message.archivedId),
                    ("opponent", message.opponent),
                    ("conversationType", message.conversationType.rawValue),
                    ("durationMs", ChatArchiveDebugTrace.milliseconds(since: messageStartedAt))
                ])
            } catch {
                let queryIds = batch.archiveQueryIdsByPrimary[message.primary]
                outcomes.append(self.failedOutcome(for: message, runtimeQueryIds: queryIds))
                DDLogDebug(
                    "MessageManager.save fallback failed queryIds=\(queryIds?.joined(separator: ",") ?? message.queryIds ?? "-") archivedId=\(message.archivedId) messageId=\(message.messageId) opponent=\(message.opponent) conversationType=\(message.conversationType.rawValue) error=\(error.localizedDescription)"
                )
            }
        }

        if !batch.logicalDuplicateWitnesses.isEmpty {
            do {
                let realm = try WRealm.safe()
                var duplicateOutcomes: [ArchivePersistenceOutcomeItem] = []
                try realm.write {
                    for witness in batch.logicalDuplicateWitnesses {
                        duplicateOutcomes.append(duplicateOutcome(witness, batch: batch,
                            canonicalOutcomes: outcomes, in: realm))
                    }
                }
                outcomes.append(contentsOf: duplicateOutcomes)
            } catch {
                outcomes.append(contentsOf: batch.logicalDuplicateWitnesses.map {
                    ArchivePersistenceOutcomeItem(queryIds: [$0.queryID], primaryID: $0.canonicalPrimary,
                        owner: $0.owner, opponent: $0.peer, conversationType: .regular,
                        archiveCursorID: $0.duplicateCursor.rawValue, isDeleted: false, outcome: .failed)
                })
            }
        }
        self.recordArchivePersistenceOutcomes(outcomes)
        let summary = self.archiveSummary(from: outcomes)
        self.stagePostPersistenceEffects(
            self.makePostPersistenceEffects(
                batch: batch,
                persistedMessagePrimaryKeys: persistedMessagePrimaryKeys,
                notificationPayloads: notificationPayloads
            ),
            archiveQueryIdsByPrimary: batch.archiveQueryIdsByPrimary
        )
        ChatArchiveDebugTrace.log("messageSaveFallbackFinish", [
            ("owner", self.owner),
            ("queryId", batchQueryIds),
            ("durationMs", ChatArchiveDebugTrace.milliseconds(since: startedAt)),
            ("savedNew", summary.savedNew),
            ("updatedExisting", summary.updatedExisting),
            ("skipped", summary.skipped),
            ("failed", summary.failed)
        ])
        return summary
    }

    @discardableResult
    func save(
        _ batch: ProcessedQueueBatch,
        silentNotifications: Bool = false,
        resetChunkMetrics: Bool = true
    ) -> ArchivePersistenceSummary {
        if resetChunkMetrics {
            self.messagePersistenceChunkSizes.removeAll(keepingCapacity: true)
        }
        guard !batch.messages.isEmpty || !batch.logicalDuplicateWitnesses.isEmpty else {
            return ArchivePersistenceSummary()
        }

        let chunks = batch.chunks(maxSize: min(max(1, self.messagePersistenceChunkSize), 100))
        var summary = ArchivePersistenceSummary()
        chunks.enumerated().forEach { index, chunk in
            self.messagePersistenceChunkSizes.append(chunk.messages.count)
            self.messagePersistenceChunkObserver?(chunk.messages.count, index)
            summary.merge(self.saveSingleBatch(chunk, silentNotifications: silentNotifications))
        }
        return summary
    }

    private func saveSingleBatch(
        _ batch: ProcessedQueueBatch,
        silentNotifications: Bool
    ) -> ArchivePersistenceSummary {
        return ChatPerformanceSignposts.measure(.messagePersistence) {
        let startedAt = Date()
        let batchQueryIds = Set(batch.archiveQueryIdsByPrimary.values.flatMap { $0 })
            .sorted()
            .joined(separator: ",")
        ChatArchiveDebugTrace.log("messageSaveStart", [
            ("owner", self.owner),
            ("queryId", batchQueryIds),
            ("count", batch.messages.count),
            ("readStateRequests", batch.readStateRequests.count)
        ])
        let rollbackFailures = batch.messages.map {
            failedOutcome(for: $0, runtimeQueryIds: batch.archiveQueryIdsByPrimary[$0.primary])
        }
        do {
            let realm = try  WRealm.safe()
            var notificationPayloads: [MessageStorageItem.SaveNotificationPayload] = []
            var outcomes: [ArchivePersistenceOutcomeItem] = []

            // Resolve the actual recipient outside Realm writes to preserve
            // storage-owner-lock -> Realm ordering used by decrypt.
            batch.messages.forEach { $0.prepareIncomingReplayFingerprint() }
            try self.archiveBatchSaveFailureInjector?()
            let realmWriteStartedAt = Date()
            var rangeQueries = 0, indexUpserts = 0
            try realm.write {
                let historyIndexContext = ChatLocalHistoryLinkedIndex.BatchContext(onRangeQueries: {
                    rangeQueries += $0
                    indexUpserts += 1
                })
                batch.messages.forEach {
                    let result = self.persistMessage(
                        $0,
                        requiredMediaAttachments:
                            batch.requiredMediaAttachmentsByMessagePrimary[
                                $0.primary
                            ] ?? [],
                        in: realm,
                        silentNotifications: silentNotifications,
                        runtimeQueryIds: batch.archiveQueryIdsByPrimary[$0.primary],
                        historyIndexContext: historyIndexContext
                    )
                    outcomes.append(result.0)
                    if let notification = result.1?.notification {
                        notificationPayloads.append(notification)
                    }
                }
                try self.archiveBatchAfterCanonicalWritesFailureInjector?()
                for witness in batch.logicalDuplicateWitnesses {
                    outcomes.append(duplicateOutcome(witness, batch: batch,
                        canonicalOutcomes: outcomes, in: realm))
                }
            }
            ArchiveEngineObservability.event(.persistenceIndexQueries,
                value: rangeQueries, auxiliary: indexUpserts)
            let realmWriteMs = ChatArchiveDebugTrace.milliseconds(since: realmWriteStartedAt)
            self.recordArchivePersistenceOutcomes(outcomes)
            let summary = self.archiveSummary(from: outcomes)
            let durablePrimaryKeys = Set(outcomes.compactMap { outcome in
                outcome.outcome == .savedNew ||
                    outcome.outcome == .updatedExisting
                    ? outcome.primaryID
                    : nil
            })
            self.stagePostPersistenceEffects(
                self.makePostPersistenceEffects(
                    batch: batch,
                    persistedMessagePrimaryKeys: durablePrimaryKeys,
                    notificationPayloads: notificationPayloads
                ),
                archiveQueryIdsByPrimary: batch.archiveQueryIdsByPrimary
            )
            ChatArchiveDebugTrace.log("messageSaveFinish", [
                ("owner", self.owner),
                ("queryId", batchQueryIds),
                ("count", batch.messages.count),
                ("realmWriteMs", realmWriteMs),
                ("durationMs", ChatArchiveDebugTrace.milliseconds(since: startedAt)),
                ("savedNew", summary.savedNew),
                ("updatedExisting", summary.updatedExisting),
                ("skipped", summary.skipped),
                ("failed", summary.failed)
            ])
            return summary
        } catch {
            DDLogDebug("MessageManager.save batch failed count=\(batch.messages.count) error=\(error.localizedDescription)")
            return self.saveIndividuallyAfterBatchFailure(batch, silentNotifications: silentNotifications,
                rollbackFailures: rollbackFailures)
        }
        }
    }

    func save(_ messages: [MessageStorageItem], silentNotifications: Bool = false) {
        save(ProcessedQueueBatch(messages: messages, readStateRequests: []), silentNotifications: silentNotifications)
    }
}
