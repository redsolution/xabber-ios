import Foundation
import UIKit

struct ChatArchiveBoundaryPresentationAnchor {
    let locator: ArchiveWindowLocator
    let direction: ChatHistoryPageDirection
    let anchor: ChatHistoryPageAnchor
}

/// Visibility only: retaining a rendered conversation never grants archive,
/// paging or read-marker authority after its session proof has been revoked.
struct ChatArchiveFailureVisibleSnapshot {
    let conversation: ChatTimelineConversationKey
    let items: [ChatViewController.Datasource]
    let layouts: ChatMessageLayoutSnapshot
    /// Real persisted rows must be read again before restoring their plaintext.
    /// Empty is used only by in-memory presentations with no persisted source.
    let persistedPrimaries: [String]
}

enum ChatArchiveVerifiedMaterializationFailurePresentation: Equatable {
    case preserveContent
    case fullSkeleton
}

enum ChatTimelineBoundaryRequestPhase: Equatable {
    case preparingLocal
    case applyingLocal
    case waitingRemote
}

enum ChatTimelineLocalBoundaryFailure: Equatable {
    case sessionGenerationChanged
    case mappingCancelled
    case atomicApplySuperseded
    case transientAtomicApplyFailure
    case invalidProof
    case connectionOrTargetReplaced
}

enum ChatTimelineLocalBoundaryRecoveryDisposition: Equatable {
    case retryLocal
    case dropSilent
    case failClosed
}

enum ChatTimelineLocalBoundaryRecoveryPolicy {
    /// Local Realm/UIKit churn is intentionally bounded. Once this budget is
    /// exhausted, a still-verified timeline remains visible and the boundary
    /// request terminates silently; an invalid proof fails closed separately.
    static let maximumRetryCount = 3

    static func disposition(
        for failure: ChatTimelineLocalBoundaryFailure,
        isVisible: Bool,
        retainsVerifiedProof: Bool,
        completedRetryCount: Int
    ) -> ChatTimelineLocalBoundaryRecoveryDisposition {
        guard retainsVerifiedProof else { return .failClosed }
        switch failure {
        case .invalidProof, .connectionOrTargetReplaced:
            return .failClosed
        case .sessionGenerationChanged,
             .mappingCancelled,
             .atomicApplySuperseded,
             .transientAtomicApplyFailure:
            guard isVisible else { return .dropSilent }
            guard completedRetryCount < maximumRetryCount else {
                return .dropSilent
            }
            return .retryLocal
        }
    }

    static func retryDelay(forAttempt attempt: Int) -> TimeInterval {
        Double(max(1, min(attempt, 10))) * 0.05
    }
}

enum ChatCommittedTimelineLocalPresentationPurpose: Equatable {
    case boundary
    case localTarget
    case sensitiveReveal
}

struct ChatCommittedTimelineLocalPresentationToken: Equatable {
    let id: UUID
    let purpose: ChatCommittedTimelineLocalPresentationPurpose
    let scope: ChatTimelineVerifiedScope
    let sessionGeneration: UInt64
    let applyGeneration: UInt64
}

enum ChatCommittedTimelineSensitiveRevealRetryPolicy {
    static let maximumRetryCount = 1

    static func shouldRetry(
        remainsInCommittedScope: Bool,
        hasNewRevealRequest: Bool,
        didFail: Bool,
        retryCount: Int
    ) -> Bool {
        guard remainsInCommittedScope else { return false }
        if hasNewRevealRequest {
            return true
        }
        return didFail && retryCount < maximumRetryCount
    }
}

enum ChatAuthoritativeEmptyPendingTargetAction: Equatable {
    case submitArchiveTarget
    case failTargetMissing
}

enum ChatAuthoritativeEmptyPendingTargetPolicy {
    static func action(
        emptyTarget: ArchiveWindowLocator,
        requestedTarget: ArchiveWindowLocator?
    ) -> ChatAuthoritativeEmptyPendingTargetAction {
        guard let requestedTarget,
              requestedTarget != emptyTarget else {
            return .failTargetMissing
        }
        return .submitArchiveTarget
    }
}

struct ChatTimelineBoundaryRequestContext {
    let id: UUID
    let direction: ChatHistoryPageDirection
    let scope: ChatTimelineVerifiedScope
    let locator: ArchiveWindowLocator
    var baseGeneration: UInt64
    let applyGeneration: UInt64
    let anchor: ChatHistoryPageAnchor?
    let owningPresentationIntentID: UUID?
    var isVisible: Bool
    var phase: ChatTimelineBoundaryRequestPhase
    var localRecoveryAttempt: Int = 0
    var allowsArchiveExpansion = true
    var remoteIntentID: UUID? = nil
    var remoteTerminal: ArchiveBoundaryTerminalResult? = nil
    var didWinUIKitApply = false
}

private final class ChatTimelineBoundaryCommitReceipt {
    var snapshot: ChatTimelineSessionSnapshot?
    var didCommitInitialTargetFirstFrame = false
    var initialTargetFirstFrameRequest: ChatOpenMessageRequest?
    var initialTargetFirstFramePrimary: String?
#if DEBUG || CHAT_PERFORMANCE_LAB
    var viewportDiagnostics: ChatViewportTransactionDiagnostics?
#endif
}

private final class ChatTimelineLiveEdgeCommitReceipt {
    var result: ChatTimelineCommittedLiveEdgeAdmission?
    var rollbackSnapshot: ChatTimelineSessionSnapshot?
}

enum ChatArchiveAutomaticRecoveryPolicy {
    static func delay(_ attempt: Int) -> TimeInterval {
        min(60, Double(1 << min(6, max(0, attempt))))
    }

    static func mayAttempt(canRetry: Bool, isReference: Bool,
        failedGeneration: UInt64?, readyGeneration: UInt64?) -> Bool {
        guard let readyGeneration else { return false }
        if canRetry { return true }
        guard isReference, let failedGeneration else { return false }
        return failedGeneration != readyGeneration
    }
}

enum ChatArchiveAutomaticRecoveryTarget: Equatable {
    case reference(ChatOpenMessageRequest)
    case window(ArchiveIntentDescriptor)
}

enum ChatArchiveWindowPresentationPolicy {
    static func shouldPresentOpeningSkeleton(
        state: ArchiveWindowState?,
        hasDirtyLatest: Bool,
        isAlreadyPresenting: Bool,
        isSuppressed: Bool
    ) -> Bool {
        guard !isSuppressed else { return false }
        switch state {
        case .skeleton(reason: .boundaryGap, target: let target)?:
            return boundaryDirection(for: target) == nil
        case .skeleton(reason: .opening, target: .latest)?,
             .skeleton(reason: .unverifiedCoverage, target: .latest)?,
             .skeleton(reason: .staleFingerprint, target: .latest)?:
            // Persistence can discharge the sync revision before the verified
            // state reaches UIKit. Preserve the in-flight visual presentation.
            return hasDirtyLatest || isAlreadyPresenting
        case .skeleton(reason: .offline, target: .latest)?:
            return hasDirtyLatest && isAlreadyPresenting
        case .retryableFailure(let failure, target: .latest)?:
            return hasDirtyLatest && isAlreadyPresenting && failure.canRetry
        case .skeleton(reason: .offline, target: _)?: return false
        case .skeleton(_, _)?, .verified?:
            return isAlreadyPresenting
        default:
            return false
        }
    }

    static func authorizesCommittedTimelineScope(
        state: ArchiveWindowState?,
        committedCoverageGeneration: UInt64?,
        sessionScope: ChatTimelineVerifiedScope?,
        requiredScope: ChatTimelineVerifiedScope?,
        conversationKey: ChatTimelineConversationKey,
        isShowingSkeleton: Bool,
        hasPendingPresentation: Bool
    ) -> Bool {
        guard !isShowingSkeleton,
              !hasPendingPresentation,
              let state,
              let sessionScope,
              sessionScope.coverageGeneration > 0,
              sessionScope.conversationKey == conversationKey,
              requiredScope.map({ $0 == sessionScope }) ?? true,
              committedCoverageGeneration ==
                sessionScope.coverageGeneration else {
            return false
        }

        switch state {
        case .verified(let snapshot):
            let connectionGeneration = snapshot.freshnessToken.connectionGeneration
            return snapshot.verifiedSegment.isVerified &&
                snapshot.verifiedSegment.fingerprint ==
                    snapshot.freshnessToken.fingerprint &&
                snapshot.coverageGeneration <=
                    sessionScope.coverageGeneration &&
                sessionScope.freshnessFingerprint ==
                    snapshot.freshnessToken.fingerprint &&
                sessionScope.connectionGeneration == connectionGeneration
        case .authoritativeEmpty(_, let freshnessToken):
            guard case .sessionMAM(let connectionGeneration, _) =
                    freshnessToken else {
                return false
            }
            return sessionScope.freshnessFingerprint ==
                    freshnessToken.fingerprint &&
                sessionScope.connectionGeneration == connectionGeneration &&
                sessionScope.reachesArchiveStart &&
                sessionScope.reachesLiveEdge
        case .skeleton, .retryableFailure:
            return false
        }
    }

    static func hasCommittedVerifiedScope(
        snapshot: ArchiveWindowSnapshot,
        committedCoverageGeneration: UInt64?,
        scope: ChatTimelineVerifiedScope
    ) -> Bool {
        authorizesCommittedTimelineScope(
            state: .verified(snapshot),
            committedCoverageGeneration: committedCoverageGeneration,
            sessionScope: scope,
            requiredScope: scope,
            conversationKey: scope.conversationKey,
            isShowingSkeleton: false,
            hasPendingPresentation: false
        )
    }

    static func hasCommittedLiveScope(
        afterAuthoritativeEmpty freshnessToken: ArchiveFreshnessToken,
        committedCoverageGeneration: UInt64?,
        scope: ChatTimelineVerifiedScope?
    ) -> Bool {
        guard let scope else { return false }
        return authorizesCommittedTimelineScope(
            state: .authoritativeEmpty(
                target: .latest,
                freshnessToken: freshnessToken
            ),
            committedCoverageGeneration: committedCoverageGeneration,
            sessionScope: scope,
            requiredScope: scope,
            conversationKey: scope.conversationKey,
            isShowingSkeleton: false,
            hasPendingPresentation: false
        )
    }

    static func shouldAccept(
        state: ArchiveWindowState,
        for intent: ArchiveWindowIntent?
    ) -> Bool {
        guard let intent else { return false }
        let stateTarget: ArchiveWindowLocator
        switch state {
        case .skeleton(_, let target),
             .authoritativeEmpty(let target, _),
             .retryableFailure(_, let target):
            stateTarget = target
        case .verified(let snapshot):
            stateTarget = snapshot.target
        }
        return stateTarget == intent.locator
    }

    static func latestTargetIntent(
        conversation: ArchiveConversationKey
    ) -> ArchiveWindowIntent {
        ArchiveWindowIntent(
            conversation: conversation,
            locator: .latest,
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: .target
        )
    }

    static func shouldShowBoundaryLoadingIndicator(
        activity: ArchiveWindowActivity,
        pendingRequestTarget: ArchiveWindowLocator? = nil,
        pendingPresentationTarget: ArchiveWindowLocator? = nil,
        isShowingFullSkeleton: Bool
    ) -> Bool {
        guard !isShowingFullSkeleton else { return false }
        return activity.isLoadingBoundary ||
            pendingRequestTarget.map(isBoundaryExpansion) == true ||
            pendingPresentationTarget.map(isBoundaryExpansion) == true
    }

    static func shouldReplaceCommittedContentWithSkeleton(
        for locator: ArchiveWindowLocator
    ) -> Bool {
        switch locator {
        case .older, .newer, .gap:
            return false
        case .latest, .firstUnread, .archiveID, .timestamp:
            return true
        }
    }

    private static func isBoundaryExpansion(_ locator: ArchiveWindowLocator) -> Bool {
        switch locator {
        case .older, .newer, .gap:
            return true
        case .latest, .firstUnread, .archiveID, .timestamp:
            return false
        }
    }

    static func shouldResetForStart(
        isPresentationActive: Bool,
        currentIntent: ArchiveWindowIntent?,
        incomingIntent: ArchiveWindowIntent
    ) -> Bool {
        _ = currentIntent
        _ = incomingIntent
        return !isPresentationActive
    }

    static func shouldCoalesceVerifiedState(
        currentState: ArchiveWindowState?,
        committedCoverageGeneration: UInt64?,
        pendingSnapshot: ArchiveWindowSnapshot?,
        incoming: ArchiveWindowSnapshot
    ) -> Bool {
        if pendingSnapshot == incoming {
            return true
        }
        guard committedCoverageGeneration == incoming.coverageGeneration,
              case .verified(let current) = currentState else {
            return false
        }
        return current == incoming
    }

    static func canPrefetch(
        snapshot: ArchiveWindowSnapshot,
        committedCoverageGeneration: UInt64?,
        isShowingSkeleton: Bool,
        verifiedScope: ChatTimelineVerifiedScope? = nil
    ) -> Bool {
        guard !isShowingSkeleton else { return false }
        if let verifiedScope {
            return hasCommittedVerifiedScope(
                snapshot: snapshot,
                committedCoverageGeneration: committedCoverageGeneration,
                scope: verifiedScope
            )
        }
        return committedCoverageGeneration.map {
            $0 >= snapshot.coverageGeneration
        } ?? false
    }

    static func shouldDeferOpenMessageRequest(
        isPresentationActive: Bool,
        state: ArchiveWindowState?,
        committedCoverageGeneration: UInt64?,
        pendingSnapshot: ArchiveWindowSnapshot?,
        isShowingSkeleton: Bool,
        verifiedScope: ChatTimelineVerifiedScope? = nil
    ) -> Bool {
        guard isPresentationActive else { return false }
        guard pendingSnapshot == nil,
              !isShowingSkeleton,
              let state else {
            return true
        }
        switch state {
        case .verified(let snapshot):
            if let verifiedScope {
                return !hasCommittedVerifiedScope(
                    snapshot: snapshot,
                    committedCoverageGeneration:
                        committedCoverageGeneration,
                    scope: verifiedScope
                )
            }
            return !(committedCoverageGeneration.map {
                $0 >= snapshot.coverageGeneration
            } ?? false)
        case .authoritativeEmpty(_, let freshnessToken):
            return !hasCommittedLiveScope(
                afterAuthoritativeEmpty: freshnessToken,
                committedCoverageGeneration:
                    committedCoverageGeneration,
                scope: verifiedScope
            )
        case .skeleton, .retryableFailure:
            return true
        }
    }

    static func shouldCapturePagingAnchor(
        for locator: ArchiveWindowLocator
    ) -> Bool {
        switch locator {
        case .older, .newer, .gap:
            return true
        case .latest, .firstUnread, .archiveID, .timestamp:
            return false
        }
    }

    static func boundaryDirection(
        for locator: ArchiveWindowLocator
    ) -> ChatHistoryPageDirection? {
        switch locator {
        case .older, .gap:
            return .older
        case .newer:
            return .newer
        case .latest, .firstUnread, .archiveID, .timestamp:
            return nil
        }
    }

    static func resolveBoundaryAnchor(
        for locator: ArchiveWindowLocator,
        live: ChatHistoryPageAnchor?,
        retained: ChatHistoryPageAnchor?
    ) -> ChatHistoryPageAnchor? {
        guard boundaryDirection(for: locator) != nil else { return nil }
        return live ?? retained
    }

    static func boundaryApplyPlan(
        for locator: ArchiveWindowLocator,
        hasCapturedAnchor: Bool
    ) -> ChatHistoryPageApplyPlan {
        guard let direction = boundaryDirection(for: locator) else {
            return ChatHistoryPageApplyPlan(
                keepOffset: false,
                restorePhase: .none,
                applyCategory: .default
            )
        }
        return ChatHistoryPageApplyPolicy.plan(
            direction: direction,
            hasCapturedAnchor: hasCapturedAnchor
        )
    }

    static func shouldShowBoundaryRecoverySkeleton(
        for locator: ArchiveWindowLocator,
        hasUsableAnchor: Bool,
        hasCommittedContent: Bool
    ) -> Bool {
        boundaryDirection(for: locator) != nil &&
            hasCommittedContent &&
            !hasUsableAnchor
    }

    static func forceBottomAlignmentTarget(
        for locator: ArchiveWindowLocator,
        itemCount: Int
    ) -> ChatBottomAlignmentTarget? {
        guard itemCount > 0,
              case .latest = locator else {
            return nil
        }
        return .newestRealMessage
    }

    static func shouldRetryAtomicApply(
        failure: ChatViewportTransactionFailure,
        completedRetryCount: Int
    ) -> Bool {
        guard completedRetryCount < 2 else { return false }
        switch failure {
        case .targetMissing, .alignmentUnresolved:
            return true
        case .superseded:
            return false
        }
    }

    static func materializationFailurePresentation(
        for locator: ArchiveWindowLocator,
        hasCommittedContent: Bool
    ) -> ChatArchiveVerifiedMaterializationFailurePresentation {
        guard boundaryDirection(for: locator) != nil,
              hasCommittedContent else {
            return .fullSkeleton
        }
        return .preserveContent
    }

    static func shouldShowFullSkeleton(
        for state: ArchiveWindowState,
        committedCoverageGeneration: UInt64?,
        verifiedScope: ChatTimelineVerifiedScope? = nil
    ) -> Bool {
        switch state {
        case .skeleton:
            return true
        case .retryableFailure:
            guard let verifiedScope, let committedCoverageGeneration else { return true }
            return committedCoverageGeneration != verifiedScope.coverageGeneration
        case .verified(let snapshot):
            if let verifiedScope {
                return !hasCommittedVerifiedScope(
                    snapshot: snapshot,
                    committedCoverageGeneration:
                        committedCoverageGeneration,
                    scope: verifiedScope
                )
            }
            return !(committedCoverageGeneration.map {
                $0 >= snapshot.coverageGeneration
            } ?? false)
        case .authoritativeEmpty(_, let freshnessToken):
            if committedCoverageGeneration == 0,
               verifiedScope == nil {
                return false
            }
            return !hasCommittedLiveScope(
                afterAuthoritativeEmpty: freshnessToken,
                committedCoverageGeneration:
                    committedCoverageGeneration,
                scope: verifiedScope
            )
        }
    }

    static func shouldPreserveCommittedContent(
        currentState: ArchiveWindowState?,
        committedCoverageGeneration: UInt64?,
        incoming: ArchiveWindowSnapshot,
        currentVerifiedScope: ChatTimelineVerifiedScope? = nil
    ) -> Bool {
        guard case .verified(let current) = currentState else {
            return false
        }
        let hasCommittedContent: Bool
        if let currentVerifiedScope {
            hasCommittedContent = hasCommittedVerifiedScope(
                snapshot: current,
                committedCoverageGeneration: committedCoverageGeneration,
                scope: currentVerifiedScope
            )
        } else {
            hasCommittedContent = committedCoverageGeneration.map {
                $0 >= current.coverageGeneration
            } ?? false
        }
        guard hasCommittedContent else { return false }
        switch incoming.target {
        case .older, .newer, .gap:
            return current.freshnessToken.fingerprint == incoming.freshnessToken.fingerprint
        case .latest:
            return current.target == incoming.target &&
                current.freshnessToken.fingerprint == incoming.freshnessToken.fingerprint &&
                incoming.verifiedSegment.containsSegment(current.verifiedSegment)
        case .firstUnread, .archiveID, .timestamp:
            return false
        }
    }
}

enum ChatArchiveLiveEdgePresentationPolicy {
    static func shouldAccept(
        _ admission: ArchiveLiveEdgeAdmission,
        currentIntent: ArchiveWindowIntent?,
        currentScope: ChatTimelineVerifiedScope?,
        currentState: ArchiveWindowState?
    ) -> Bool {
        guard let currentIntent else { return false }
        let continuesThroughDirectionalPaging: Bool
        switch currentIntent.locator {
        case .older, .newer, .gap:
            continuesThroughDirectionalPaging =
                admission.presentationIntent.conversation ==
                    currentIntent.conversation
        case .latest, .firstUnread, .archiveID, .timestamp:
            continuesThroughDirectionalPaging = false
        }
        guard (admission.presentationIntent == currentIntent.semanticDescriptor ||
                continuesThroughDirectionalPaging),
              admission.conversation == currentIntent.conversation,
              admission.latestWindow.target == .latest,
              admission.latestWindow.messagePrimaryIDs.contains(
                admission.primaryID
              ) else {
            return false
        }
        guard let currentScope else {
            guard case .authoritativeEmpty(_, let freshnessToken) = currentState
            else {
                return false
            }
            return admission.latestWindow.coverageGeneration > 0 &&
                admission.latestWindow.verifiedSegment.reachesArchiveStart &&
                admission.latestWindow.verifiedSegment.reachesLiveEdge &&
                admission.latestWindow.freshnessToken.fingerprint ==
                    freshnessToken.fingerprint
        }
        guard
              let incomingScope = ChatTimelineVerifiedScope(
                conversationKey: currentScope.conversationKey,
                segment: admission.latestWindow.verifiedSegment,
                coverageGeneration:
                    admission.latestWindow.coverageGeneration,
                freshnessToken: admission.latestWindow.freshnessToken
              ),
              currentScope.reachesLiveEdge,
              incomingScope.reachesLiveEdge,
              incomingScope.connectionGeneration ==
                currentScope.connectionGeneration,
              incomingScope.freshnessFingerprint ==
                currentScope.freshnessFingerprint,
              incomingScope.coverageGeneration >=
                currentScope.coverageGeneration,
              incomingScope.canExtend(currentScope, direction: .newer),
              incomingScope.coverageGeneration >
                currentScope.coverageGeneration || incomingScope == currentScope else {
            return false
        }
        return true
    }
}

enum ChatArchiveLiveEdgeRepreparePolicy {
    static let maximumRetryCount = 1

    static func shouldReprepare(
        remainsCurrent: Bool,
        completedRetryCount: Int
    ) -> Bool {
        remainsCurrent && completedRetryCount < maximumRetryCount
    }
}

enum ChatArchiveVerifiedTimelineStateFactory {
    static func make(
        items: [MessageStorageItem],
        expectedPrimaryIDs: [String],
        segment: ArchiveCoverageSegment,
        conversationKey: ChatTimelineConversationKey
    ) -> ChatTimelineSnapshot? {
        guard segment.isVerified,
              Set(items.map(\.primary)) == Set(expectedPrimaryIDs),
              items.count == Set(expectedPrimaryIDs).count else {
            return nil
        }
        let ordered: [MessageStorageItem] = items.compactMap { item in
            guard item.owner == conversationKey.owner,
                  item.opponent == conversationKey.jid,
                  item.conversationType == conversationKey.conversationType,
                  item.mamArchiveId.isNotEmpty,
                  let cursor = ArchiveCursor(rawValue: item.mamArchiveId),
                  segment.contains(cursor) else {
                return nil
            }
            return item
        }.sorted {
            guard let lhs = ArchiveCursor(rawValue: $0.mamArchiveId),
                  let rhs = ArchiveCursor(rawValue: $1.mamArchiveId) else {
                return $0.date < $1.date
            }
            return segment.isBefore(lhs, rhs)
        }
        guard ordered.count == items.count else { return nil }

        let oldest = ordered.first.map(ChatTimelineBoundary.init(message:))
        let newest = ordered.last.map(ChatTimelineBoundary.init(message:))
        var segments: [ChatVirtualSegment] = []
        if !segment.reachesArchiveStart {
            segments.append(.unknownOlder)
        }
        segments.append(
            .loadedRange(
                oldestArchiveId: oldest?.archivedId ?? segment.oldest.rawValue,
                newestArchiveId: newest?.archivedId ?? segment.newest.rawValue
            )
        )
        if segment.reachesLiveEdge {
            segments.append(.liveTail)
        } else {
            segments.append(.unknownNewer)
        }
        let state = ChatVirtualTimelineState(
            conversationKey: conversationKey,
            segments: segments,
            oldest: oldest,
            newest: newest,
            residentPrimaryKeys: ordered.map(\.primary),
            residentArchivedIds: ordered.compactMap {
                RegularChatArchiveSyncStateStorageItem.normalizedArchiveId($0.mamArchiveId)
            },
            isResidentAtLiveTail: segment.reachesLiveEdge
        )
        return ChatTimelineSnapshot(
            items: ordered,
            state: state,
            anchorRestore: nil
        )
    }
}

extension ChatViewController {
    internal var hasDirtyArchiveSyncHead: Bool {
        guard !owner.isEmpty, !jid.isEmpty, let realm = try? WRealm.safe() else { return false }
        let primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: conversationType)
        return realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary)?
            .archiveSyncHead?.awaitsFirstPage == true
    }

    internal var shouldPresentArchiveOpeningSkeleton: Bool {
        let isSuppressed = archiveOpeningSkeletonSuppressedForConversation == chatTimelineConversationKey ||
            datasource.contains { !$0.isFakeMessage }
        guard !isSuppressed else { return false }
        // A missing target or a gap is reported by the engine after the local
        // check. A changed sync head can also signal a missing latest page.
        let hasDirtyLatest: Bool
        switch archiveWindowState {
        case .skeleton(_, .latest)?, .retryableFailure(_, .latest)?:
            hasDirtyLatest = hasDirtyArchiveSyncHead
        default:
            hasDirtyLatest = false
        }
        return ChatArchiveWindowPresentationPolicy.shouldPresentOpeningSkeleton(
            state: archiveWindowState,
            hasDirtyLatest: hasDirtyLatest,
            isAlreadyPresenting: showSkeletonObserver.value && archiveSkeletonBeganAt != nil,
            isSuppressed: isSuppressed
        )
    }

    internal func preserveArchivePresentationDuringInteraction() {
        guard !showSkeletonObserver.value else { return }
        archiveOpeningSkeletonSuppressedForConversation = chatTimelineConversationKey
        if let resolutionID = archiveReferenceResolutionID,
           archiveAutomaticallyRetriedReferenceID == resolutionID || archiveReferenceFailureRetryRequest() != nil {
            archiveReferenceRecoveryInteractionID = resolutionID
        }
    }

    /// Offline is a normal unavailable archive state, not an instruction to
    /// erase accepted local content or acknowledge it without current proof.
    internal var isArchiveHistoryUnavailable: Bool {
        guard let state = archiveWindowState else { return false }
        switch state {
        case .retryableFailure, .skeleton: return true
        default: return false
        }
    }

    /// A required message target owns its loading presentation. Retained rows
    /// from a different window are usable after offline/terminal failure, but
    /// cannot stand in for that target while its archive request is active.
    internal var requiresArchiveTargetLoadingSkeleton: Bool {
        guard let request = pendingOpenMessageRequest,
              ChatInitialTargetFirstFramePolicy.owns(request: request,
                owner: owner, jid: jid, conversationType: conversationType),
              case .skeleton(let reason, _) = archiveWindowState else { return false }
        return reason != .offline
    }

    /// Receiving a verified result starts materialization; only its winning
    /// UIKit commit replaces visibility fallback and restores authority.
    internal var hasVisibleArchiveFallbackAwaitingCommit: Bool {
        guard archiveHistoryFailureFallbackIsVisible, !showSkeletonObserver.value,
              archiveHistoryFailureVisibleSnapshot?.conversation == chatTimelineConversationKey else { return false }
        switch archiveWindowState {
        case .verified?, .authoritativeEmpty?: return true
        default: return false
        }
    }

    private func ownsArchiveReferenceResolution(
        request: ChatOpenMessageRequest, resolutionID: UUID, expectedIntentID: UUID
    ) -> Bool {
        archiveReferenceResolutionID == resolutionID &&
            pendingOpenMessageRequest == request &&
            request.owner == owner && request.chatJid == jid &&
            request.conversationType == conversationType &&
            archiveWindowIntent?.id == expectedIntentID &&
            archiveWindowIntent?.conversation == archiveEngineConversationKey
    }

    internal func completeArchiveReferenceResolution(
        _ cursor: ArchiveCursor?, request: ChatOpenMessageRequest,
        resolutionID: UUID, expectedIntentID: UUID
    ) -> ArchiveWindowIntent? {
        guard ownsArchiveReferenceResolution(request: request, resolutionID: resolutionID,
            expectedIntentID: expectedIntentID) else { return nil }
        let canPositionReference = !hasInterruptedAutomaticArchiveReference(resolutionID)
        archiveReferenceResolutionID = nil
        archiveReferenceResolutionTask = nil
        archiveReferenceFailureGeneration = nil
        archiveAutomaticallyRetriedReferenceID = nil
        archiveReferenceRecoveryInteractionID = nil
        let locator: ArchiveWindowLocator
        if let cursor, canPositionReference {
            switch request.targetResolution {
            case .firstIncomingAfterBoundary:
                // The lookup resolves the boundary, not the first unread row.
                locator = .firstUnread(after: cursor)
            case .anchor:
                locator = .archiveID(cursor)
            }
        } else {
            preserveUnavailableArchiveTargetPreparation(request)
            clearSuppressedOpenMessageRequestState()
            locator = .latest
        }
        let intent = ArchiveWindowIntent(conversation: archiveEngineConversationKey, locator: locator,
            contextBefore: locator == .latest ? ArchivePageSizing.initial : ArchivePageSizing.anchorBefore,
            contextAfter: locator == .latest ? 0 : ArchivePageSizing.anchorAfter, priority: .target)
        // Resolution already has an owned target. A transient UIKit failure
        // to commit placeholders must not discard it: the normal actor can
        // load its page, whose verified materialization retries independently.
        _ = prepareArchiveEngineTargetIntent(intent)
        return intent
    }

    internal func recoverInitialUnreadFromInvalidArchiveReference(
        _ error: ArchiveTransportError, request: ChatOpenMessageRequest,
        resolutionID: UUID, expectedIntentID: UUID
    ) -> ArchiveWindowIntent? {
        guard error == .protocolViolation || error == .malformedCursor,
              request.source == .initialUnreadBoundary,
              case .firstIncomingAfterBoundary = request.targetResolution,
              !isStackedNavigationPresentationPreparationCancelled,
              let context = initialTargetFirstFrameContext, context.request == request,
              (isPreparingStackedNavigationPresentation && context.isAwaitingPreparationCompletion) ||
                hasPreparedOpeningSkeleton else { return nil }
        return completeArchiveReferenceResolution(nil, request: request,
            resolutionID: resolutionID, expectedIntentID: expectedIntentID)
    }

    @discardableResult
    internal func failArchiveReferenceResolution(
        _ error: ArchiveTransportError, request: ChatOpenMessageRequest,
        resolutionID: UUID, expectedIntentID: UUID, failedGeneration: UInt64? = nil
    ) -> Bool {
        guard ownsArchiveReferenceResolution(request: request, resolutionID: resolutionID,
            expectedIntentID: expectedIntentID) else { return false }
        archiveReferenceFailureGeneration = failedGeneration
        invalidateArchiveEngineVerifiedScope()
        archiveWindowCommittedCoverageGeneration = nil
        archiveWindowPendingSnapshot = nil
        archiveWindowPendingLiveEdgeAdmission = nil
        let target = archiveWindowIntent?.locator ?? .latest
        archiveWindowState = .retryableFailure(ArchiveRetryableFailure(
            message: String(describing: error), retryCount: 1,
            canRetry: error.isRetryable,
            recoveryAction: error == .authentication ? .recoverAccount : .retry), target: target)
        setSkeletonVisible(true)
        setDatasourceLoadingEnabled(false)
        _ = commitArchiveEngineOpeningSkeletonSynchronously()
        endArchiveInteractiveCriticalSection()
        showNeutralArchivePendingStateIfNeeded()
        refreshArchiveHistoryRecoveryPresentation()
        scheduleArchiveAutomaticRecoveryIfNeeded()
        return true
    }

    private func preserveUnavailableArchiveTargetPreparation(_ request: ChatOpenMessageRequest) {
        guard let context = initialTargetFirstFrameContext, context.request == request else { return }
        archiveUnavailableTargetFirstFrameContext?.releasePreparationCompletion()
        archiveUnavailableTargetFirstFrameContext = context
        initialTargetFirstFrameContext = nil
    }

    internal func finishUnavailableArchiveTargetPreparationIfNeeded() {
        guard let context = archiveUnavailableTargetFirstFrameContext,
              pendingOpenMessageRequest == nil,
              context.request.owner == owner, context.request.chatJid == jid,
              context.request.conversationType == conversationType,
              !showSkeletonObserver.value, let state = archiveWindowState,
              !ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(for: state,
                  committedCoverageGeneration: archiveWindowCommittedCoverageGeneration,
                  verifiedScope: timelineSession?.verifiedScope) else { return }
        switch state {
        case .verified:
            guard datasource.contains(where: { !$0.isFakeMessage }) else { return }
            archiveUnavailableTargetFirstFrameContext = nil
            isPreparingStackedNavigationPresentation = false
            _ = context.finishPreparationIfNeeded()
        case .authoritativeEmpty:
            archiveUnavailableTargetFirstFrameContext = nil
            isPreparingStackedNavigationPresentation = false
            _ = context.finishPreparationIfNeeded()
        case .skeleton, .retryableFailure:
            break
        }
    }

    private func finishArchiveFailureVisiblePreparationIfNeeded() {
        guard archiveHistoryFailureFallbackIsVisible, !showSkeletonObserver.value,
              messagesCollectionView.numberOfSections == datasource.count,
              datasource.contains(where: { !$0.isFakeMessage }) else { return }
        finishOrdinaryStackedPreparationIfReady()
        let context: ChatInitialTargetFirstFrameContext
        let isUnavailableTarget: Bool
        if let initial = initialTargetFirstFrameContext,
           pendingOpenMessageRequest == initial.request {
            context = initial
            isUnavailableTarget = false
        } else if let unavailable = archiveUnavailableTargetFirstFrameContext,
                  pendingOpenMessageRequest == nil,
                  archiveWindowIntent?.locator == .latest {
            context = unavailable
            isUnavailableTarget = true
        } else { return }
        guard !isStackedNavigationPresentationPreparationCancelled,
              context.request.owner == owner, context.request.chatJid == jid,
              context.request.conversationType == conversationType else { return }
        if isUnavailableTarget { archiveUnavailableTargetFirstFrameContext = nil }
        else { initialTargetFirstFrameContext = nil }
        isPreparingStackedNavigationPresentation = false
        _ = context.finishPreparationIfNeeded()
    }

    private func unresolvedArchiveReferenceRequest() -> ChatOpenMessageRequest? {
        guard let request = pendingOpenMessageRequest,
              request.owner == owner, request.chatJid == jid,
              request.conversationType == conversationType,
              !isPrimaryOnlyCurrentAuthenticatedLiveTail(request) else { return nil }
        let anchor = resolvedArchiveAnchor(for: request)
        guard resolvedArchiveLocator(for: request) == nil,
              anchor.archivedId?.isNotEmpty == true else { return nil }
        return request
    }

    private func cancelArchiveReferenceResolution() {
        archiveReferenceResolutionID = nil
        archiveReferenceResolutionTask?.cancel()
        archiveReferenceResolutionTask = nil
        archiveReferenceFailureGeneration = nil
        archiveAutomaticallyRetriedReferenceID = nil
        archiveReferenceRecoveryInteractionID = nil
    }

    private func hasInterruptedAutomaticArchiveReference(_ resolutionID: UUID) -> Bool {
        archiveAutomaticallyRetriedReferenceID == resolutionID &&
            archiveReferenceRecoveryInteractionID == resolutionID
    }

    @MainActor
    private func resolveArchiveReference(
        _ request: ChatOpenMessageRequest, resolutionID: UUID, expectedIntentID: UUID,
        engine: AccountArchiveEngine
    ) async {
        guard ownsArchiveReferenceResolution(request: request, resolutionID: resolutionID,
            expectedIntentID: expectedIntentID) else { return }
        let anchor = resolvedArchiveAnchor(for: request)
        // Owned MAM persistence may win before this task starts. Reuse that
        // cursor through the same request-owned completion, never a raw ID.
        if let cursor = anchor.archiveCursor {
            if let intent = completeArchiveReferenceResolution(cursor, request: request,
                resolutionID: resolutionID, expectedIntentID: expectedIntentID) {
                await engine.submit(intent)
            }
            return
        }
        guard let reference = anchor.archivedId else { return }
        let generation = await engine.readyConnectionGeneration()
        guard !Task.isCancelled, ownsArchiveReferenceResolution(request: request,
            resolutionID: resolutionID, expectedIntentID: expectedIntentID) else { return }
        do {
            let cursor = try await engine.resolveStanzaReference(reference,
                conversation: archiveEngineConversationKey, priority: .target)
            guard !Task.isCancelled else { return }
            if let intent = completeArchiveReferenceResolution(cursor, request: request,
                resolutionID: resolutionID, expectedIntentID: expectedIntentID) {
                await engine.submit(intent)
            }
        } catch {
            guard !Task.isCancelled else { return }
            let referenceWasRejected = error is ArchiveTransportValidationError ||
                ArchiveAdmissionRetryPolicy.retryDecision(for: error) == false
            let failure = (error as? ArchiveTransportError) ??
                (referenceWasRejected ? .protocolViolation : .serverError)
            if failure == .targetNotFound || hasInterruptedAutomaticArchiveReference(resolutionID) {
                if let intent = completeArchiveReferenceResolution(nil, request: request,
                    resolutionID: resolutionID, expectedIntentID: expectedIntentID) {
                    await engine.submit(intent)
                }
                return
            }
            if let intent = recoverInitialUnreadFromInvalidArchiveReference(failure, request: request,
                resolutionID: resolutionID, expectedIntentID: expectedIntentID) {
                await engine.submit(intent)
                return
            }
            guard failArchiveReferenceResolution(failure, request: request,
                resolutionID: resolutionID, expectedIntentID: expectedIntentID,
                failedGeneration: generation) else { return }
            if failure == .authentication {
                CredentialsExpiredPresenter(jid: owner).present(animated: true)
            }

        }
    }

    @discardableResult
    internal func showLatestAfterUnavailableUnreadTarget() -> Bool {
        guard let request = pendingOpenMessageRequest,
              archiveWindowTargetOpenRequest == request,
              request.owner == owner, request.chatJid == jid,
              request.conversationType == conversationType,
              case .firstIncomingAfterBoundary = request.targetResolution,
              let locator = archiveWindowIntent?.locator,
              case .firstUnread = locator else { return false }
        preserveUnavailableArchiveTargetPreparation(request)
        clearSuppressedOpenMessageRequestState()
        return submitArchiveEngineLatestTarget()
    }

    /// A raw synchronization boundary is only a reference. The cursor comes
    /// exclusively from the matching conversation's persisted MAM result.
    internal func localUnreadBoundaryArchiveCursor(boundaryId: String) -> ArchiveCursor? {
        let isMatchingRow: (MessageStorageItem) -> Bool = { item in
            !item.isInvalidated && !item.isDeleted && !item.isLocallyHiddenByReport &&
                item.owner == self.owner && item.opponent == self.jid &&
                item.conversationType == self.conversationType
        }
        if let item = timelineSession?.resolvedMessage(primary: nil, archivedId: boundaryId, messageId: nil),
           isMatchingRow(item) {
            return ArchiveCursor(rawValue: item.mamArchiveId)
        }
        let store = RealmChatTimelineSessionStore(owner: owner, jid: jid, conversationType: conversationType)
        guard let item = store.message(primary: nil, archivedId: boundaryId, messageId: nil), isMatchingRow(item) else {
            return nil
        }
        return ArchiveCursor(rawValue: item.mamArchiveId)
    }

    /// An unread cursor identifies the last read boundary. Its archive window
    /// must scan to the first incoming row after it, including outgoing-only
    /// pages; exact-message routes keep their ordinary anchor locator.
    internal func resolvedArchiveLocator(for request: ChatOpenMessageRequest) -> ArchiveWindowLocator? {
        let anchor = resolvedArchiveAnchor(for: request)
        switch request.targetResolution {
        case .anchor:
            return ChatAnchorArchiveLocatorPolicy.locator(for: anchor)
        case .firstIncomingAfterBoundary:
            return anchor.archiveCursor.map { .firstUnread(after: $0) }
        }
    }

    /// The engine may center a first-unread window beyond a long outgoing
    /// prefix, leaving the original boundary outside the bounded datasource.
    /// Its owned verified locator and ledger still prove which incoming row
    /// must be positioned; the boundary row need not be rendered.
    internal func resolvedArchiveInitialTargetPrimary(
        for request: ChatOpenMessageRequest,
        snapshot: ArchiveWindowSnapshot,
        candidateItems: [MessageStorageItem],
        datasource: [Datasource]
    ) -> String? {
        guard case .firstIncomingAfterBoundary = request.targetResolution else {
            return ChatLoadedMessageNavigationPolicy.index(in: datasource, for: request)
                .flatMap { datasource.indices.contains($0) ? datasource[$0].primary : nil }
        }
        guard pendingOpenMessageRequest == request,
              archiveWindowTargetOpenRequest == request,
              request.owner == owner, request.chatJid == jid,
              request.conversationType == conversationType,
              archiveWindowIntent?.conversation == archiveEngineConversationKey,
              archiveWindowIntent?.locator == snapshot.target,
              case .firstUnread(.some(let boundary)) = snapshot.target,
              let scope = ChatTimelineVerifiedScope(
                conversationKey: chatTimelineConversationKey,
                segment: snapshot.verifiedSegment,
                coverageGeneration: snapshot.coverageGeneration,
                freshnessToken: snapshot.freshnessToken
              ),
              let boundaryIndex = scope.index(of: boundary) else { return nil }
        let expectedPrimaries = Set(snapshot.messagePrimaryIDs)
        let now = Date().timeIntervalSince1970
        var firstIncoming: (primary: String, cursor: ArchiveCursor, index: Int)?
        for item in candidateItems {
            guard expectedPrimaries.contains(item.primary), !item.outgoing,
                  item.deleteState == .visible, scope.contains(item),
                  item.effectiveAutoDeleteExpiresAt <= 0 || item.effectiveAutoDeleteExpiresAt > now,
                  let cursor = scope.archiveCursor(for: item),
                  let index = scope.index(of: cursor), index > boundaryIndex else { continue }
            if let firstIncoming, firstIncoming.index == index,
               firstIncoming.primary != item.primary { return nil }
            if index < (firstIncoming?.index ?? Int.max) {
                firstIncoming = (item.primary, cursor, index)
            }
        }
        guard let target = firstIncoming else { return nil }
        let mapped = datasource.filter {
            !$0.isFakeMessage && !$0.isOutgoing && $0.primary == target.primary &&
                $0.owner == owner && $0.jid == jid &&
                $0.mamArchiveId.flatMap(ArchiveCursor.init(rawValue:)) == target.cursor
        }
        return mapped.count == 1 ? target.primary : nil
    }

    internal func resolvedArchiveAnchor(for request: ChatOpenMessageRequest) -> ChatMessageAnchorRef {
        guard request.owner == owner, request.chatJid == jid,
              request.conversationType == conversationType else {
            return request.anchor
        }
        if case .anchor = request.targetResolution,
           let anchor = persistedSavedVisiblePositionArchiveAnchor(for: request) {
            return anchor
        }
        if case .anchor = request.targetResolution,
           let cursor = persistedPrimaryOnlyArchiveCursor(for: request) {
            return ChatMessageAnchorRef(
                messagePrimary: request.anchor.messagePrimary,
                archivedId: request.anchor.archivedId,
                archiveCursor: cursor,
                messageId: request.anchor.messageId,
                authorId: request.anchor.authorId,
                bodyFingerprint: request.anchor.bodyFingerprint,
                sourceDate: request.anchor.sourceDate
            )
        }
        if case .anchor = request.targetResolution,
           let reference = persistedPrimaryOnlyStanzaReference(for: request) {
            return ChatMessageAnchorRef(
                messagePrimary: request.anchor.messagePrimary,
                archivedId: reference,
                archiveCursor: nil,
                messageId: request.anchor.messageId,
                authorId: request.anchor.authorId,
                bodyFingerprint: request.anchor.bodyFingerprint,
                sourceDate: nil
            )
        }
        guard case .firstIncomingAfterBoundary(let boundary) = request.targetResolution else {
            return request.anchor
        }
        return ChatMessageAnchorRef(
            messagePrimary: request.anchor.messagePrimary,
            archivedId: request.anchor.archivedId,
            archiveCursor: request.anchor.archiveCursor ?? localUnreadBoundaryArchiveCursor(boundaryId: boundary),
            messageId: request.anchor.messageId,
            authorId: request.anchor.authorId,
            bodyFingerprint: request.anchor.bodyFingerprint,
            sourceDate: nil
        )
    }

    /// Saved positions historically store the outer MAM ID in `archivedId`.
    /// Recover its typed cursor from the exact visible persisted row instead
    /// of treating that legacy field as a protocol reference or guessing from
    /// the saved timestamp. This resolves identity only, never archive proof.
    private func persistedSavedVisiblePositionArchiveAnchor(
        for request: ChatOpenMessageRequest
    ) -> ChatMessageAnchorRef? {
        guard request.source == .savedVisiblePosition,
              request.anchor.archiveCursor == nil,
              let primary = request.anchor.messagePrimary, primary.isNotEmpty,
              let realm = try? WRealm.safe() else { return nil }
        realm.refresh()
        guard let message = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
              !message.isInvalidated, message.primary == primary,
              message.owner == owner, message.opponent == jid,
              message.conversationType == conversationType,
              request.anchor.messageId == nil || request.anchor.messageId == message.messageId,
              !message.isDeleted, !message.isLocallyHiddenByReport, message.deleteState == .visible,
              message.effectiveAutoDeleteExpiresAt <= 0 ||
                message.effectiveAutoDeleteExpiresAt > Date().timeIntervalSince1970,
              let cursor = ArchiveCursor(rawValue: message.mamArchiveId) else { return nil }
        return ChatMessageAnchorRef(
            messagePrimary: primary,
            archivedId: message.archivedId.isNotEmpty ? message.archivedId : nil,
            archiveCursor: cursor,
            messageId: request.anchor.messageId,
            authorId: request.anchor.authorId,
            bodyFingerprint: request.anchor.bodyFingerprint,
            sourceDate: request.anchor.sourceDate
        )
    }

    /// MAM persistence can finish before the matching row reaches the displayed
    /// window. Its exact owned result ID remains a cursor, not coverage or a
    /// successful UI positioning receipt. Raw stanza IDs never supply it.
    private func persistedPrimaryOnlyArchiveCursor(for request: ChatOpenMessageRequest) -> ArchiveCursor? {
        guard request.source == .directOpenAtMessage,
              request.anchor.archiveCursor == nil, request.anchor.archivedId == nil,
              request.anchor.sourceDate == nil,
              let primary = request.anchor.messagePrimary, primary.isNotEmpty,
              let messageID = request.anchor.messageId, messageID.isNotEmpty,
              let realm = try? WRealm.safe() else { return nil }
        realm.refresh()
        guard let message = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
              !message.isInvalidated, message.owner == owner, message.opponent == jid,
              message.conversationType == conversationType,
              message.primary == primary, message.messageId == messageID,
              primary == MessageStorageItem.genPrimary(messageId: messageID, owner: owner),
              !message.isDeleted, !message.isLocallyHiddenByReport, message.deleteState == .visible,
              message.effectiveAutoDeleteExpiresAt <= 0 ||
                message.effectiveAutoDeleteExpiresAt > Date().timeIntervalSince1970 else { return nil }
        return ArchiveCursor(rawValue: message.mamArchiveId)
    }

    /// An authenticated live row can precede the current chat tail and still
    /// lack MAM materialization. Its opaque stanza reference permits only the
    /// ordinary owned reference lookup; it is never an archive cursor or time.
    private func persistedPrimaryOnlyStanzaReference(for request: ChatOpenMessageRequest) -> String? {
        guard request.source == .directOpenAtMessage,
              conversationType == .omemo,
              request.anchor.archiveCursor == nil, request.anchor.archivedId == nil,
              request.anchor.sourceDate == nil,
              let primary = request.anchor.messagePrimary, primary.isNotEmpty,
              let messageID = request.anchor.messageId, messageID.isNotEmpty,
              let realm = try? WRealm.safe() else { return nil }
        realm.refresh()
        guard let message = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
              !message.isInvalidated, message.owner == owner, message.opponent == jid,
              message.conversationType == conversationType,
              message.primary == primary, message.messageId == messageID,
              primary == MessageStorageItem.genPrimary(messageId: messageID, owner: owner),
              !message.isDeleted, !message.isLocallyHiddenByReport, message.deleteState == .visible,
              message.state != .error, message.mamArchiveId.isEmpty,
              message.effectiveAutoDeleteExpiresAt <= 0 ||
                message.effectiveAutoDeleteExpiresAt > Date().timeIntervalSince1970,
              let auth = message.systemMetadata?["omemo_authenticated_sender_v1"] as? [String: Any],
              auth["owner"] as? String == owner,
              auth["jid"] as? String == (message.outgoing ? owner : jid),
              let deviceID = auth["deviceID"] as? Int, deviceID > 0,
              auth["trusted"] is Bool,
              let fingerprint = auth["fingerprint"] as? String,
              fingerprint.range(of: #"\A(?:[0-9a-fA-F]{64}|[0-9a-fA-F]{8}(?: [0-9a-fA-F]{8}){7})\z"#, options: .regularExpression) != nil else {
            return nil
        }
        let reference = message.archivedId
        return reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : reference
    }

    internal func retainArchiveHistoryVisibleMessages() {
        guard let state = archiveWindowState else { return }
        switch state {
        case .verified, .authoritativeEmpty:
            guard !showSkeletonObserver.value,
                  !ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
                    for: state,
                    committedCoverageGeneration: archiveWindowCommittedCoverageGeneration,
                    verifiedScope: timelineSession?.verifiedScope
                  ) else { return }
            let visibleMessagePrimaries = datasource.compactMap { item -> String? in
                guard !item.isFakeMessage else { return nil }
                switch item.kind {
                case .date(_), .unread(_), .initial(_): return nil
                default: return item.primary
                }
            }
            guard !visibleMessagePrimaries.isEmpty else {
                archiveHistoryFailureVisibleSnapshot = nil
                return
            }
            guard datasource.allSatisfy({ $0.owner == owner && $0.jid == jid }) else { return }
            let hasPersistedSource = timelineSession?.snapshot.items.contains {
                !$0.isInvalidated && $0.realm != nil
            } ?? false
            archiveHistoryFailureVisibleSnapshot = ChatArchiveFailureVisibleSnapshot(
                conversation: chatTimelineConversationKey,
                items: datasource,
                layouts: (messagesCollectionView.collectionViewLayout as? MessagesCollectionViewFlowLayout)?.cache.reuseSnapshot() ?? .empty,
                // Local outgoing presentation can precede its admission into
                // the resident archive snapshot. Revalidate every rendered row.
                persistedPrimaries: hasPersistedSource ? Array(Set(visibleMessagePrimaries)) : []
            )
        case .skeleton, .retryableFailure:
            break
        }
    }

    /// Paint just the local viewport before starting navigation when its
    /// tail agrees with the stored chat state. Archive verification, paging
    /// and read markers still belong to the archive engine.
    internal func commitCachedLatestOpeningFrameIfAvailable() {
        guard pendingOpenMessageRequest == nil,
              archiveWindowIntent?.locator == .latest,
              datasource.isEmpty, !showSkeletonObserver.value,
              messagesCollectionView.bounds.width > 0,
              messagesCollectionView.bounds.height > 0,
              let realm = try? WRealm.safe() else { return }
        let key = chatTimelineConversationKey
        let primary = LastChatsStorageItem.genPrimary(jid: key.jid, owner: key.owner, conversationType: conversationType)
        guard let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary) else { return }
        let head = chat.archiveSyncHead
        guard head?.awaitsFirstPage != true,
              head != nil || chat.isInitialArchiveLoaded else { return }
        // Do not let the fast first-frame path bridge disjoint archives.
        // Leave large ledgers to the asynchronous repository.
        let storageKey = ConversationArchiveCoverageStorageItem.genPrimary(
            owner: owner, jid: jid, conversationType: conversationType)
        guard let storage = realm.object(ofType: ConversationArchiveCoverageStorageItem.self, forPrimaryKey: storageKey),
              storage.segmentsJSON.utf8.count <= 256 * 1024, let fingerprint = storage.archiveFreshnessFingerprint,
              let segment = storage.segments.first(where: {
                  $0.isVerified && $0.reachesLiveEdge && $0.fingerprint == fingerprint
              }) else { return }
        // Keep work on the navigation path proportional to the viewport.
        let limit = min(40, max(24, Int(ceil(messagesCollectionView.bounds.height / 32))))
        let now = Date().timeIntervalSince1970
        let rows = ChatLocalHistoryPageProvider(
            realm: realm, owner: key.owner, jid: key.jid, conversationType: conversationType
        ).initialLatestWindow(limit: limit).filter {
            !$0.isLocallyHiddenByReport && $0.deleteState == .visible &&
                ($0.effectiveAutoDeleteExpiresAt <= 0 || $0.effectiveAutoDeleteExpiresAt > now)
        }
        // A live or pending local message can extend the synchronized head.
        // For history already loaded before a typed head existed, use the
        // chat's persisted last message as the reference.
        guard let referenceIndex = rows.lastIndex(where: { row in
            head?.matches(row) == true || (head == nil && chat.lastMessage?.primary == row.primary)
        }) else { return }
        let suffix = rows.suffix(from: rows.index(after: referenceIndex))
        guard suffix.isEmpty ||
              rows.last?.primary == chat.lastMessage?.primary ||
              suffix.allSatisfy({ $0.outgoing && $0.mamArchiveId.isEmpty }) else { return }
        let mapped = mapDataset(dataset: rows, context: captureDatasourceMappingContext())
        guard mapped.datasource.contains(where: { !$0.isFakeMessage }) else { return }
        var previous: Int?
        for row in rows {
            if row.outgoing && row.mamArchiveId.isEmpty { continue }
            guard let cursor = ArchiveCursor(rawValue: row.mamArchiveId),
                  let index = segment.index(of: cursor),
                  previous.map({ $0 + 1 == index }) ?? true else { return }
            previous = index
        }
        guard previous != nil, missingOpeningContext(mapped, primary: nil, alignment: .bottom,
            reachesStart: segment.reachesArchiveStart, reachesEnd: true) == nil else { return }

        commitCachedArchiveOpeningRows(
            rows, mapped: mapped, conversation: key, alignsToBottom: true,
            commitMode: .atomicInitialFrame
        )
    }

    private func commitCachedArchiveOpeningRows(
        _ rows: [MessageStorageItem],
        mapped: ChatDatasourceMappingResult,
        conversation: ChatTimelineConversationKey,
        alignsToBottom: Bool,
        commitMode: ChatDatasourcePresentationCommitMode = .standard
    ) {
        var didCommit = false
        performCachedChatOpenPresentationTransaction {
            applyChatDatasource(
                mapped.datasource,
                mode: .fullReload(keepOffset: false),
                animated: false,
                preparedLayouts: mapped.layoutSnapshot,
                suppressDefaultBottomScroll: true,
                forceBottomAlignmentTarget: alignsToBottom ? .newestRealMessage : nil,
                presentationOwner: .archiveEngine,
                presentationCommitMode: commitMode,
                completion: { didCommit = true }
            )
        }
        guard didCommit else { return }
        archiveHistoryFailureFallbackRequestID = nil
        archiveHistoryFailureVisibleSnapshot = ChatArchiveFailureVisibleSnapshot(
            conversation: conversation, items: mapped.datasource, layouts: mapped.layoutSnapshot,
            persistedPrimaries: rows.map(\.primary)
        )
        archiveHistoryFailureFallbackIsVisible = true
        dismissOpeningSkeleton()
        refreshArchiveHistoryRecoveryPresentation()
        finishArchiveFailureVisiblePreparationIfNeeded()
    }

    /// Restore only presentation. In particular, do not commit/install a
    /// timeline window, manufacture coverage, or decrypt a cached stanza here.
    @discardableResult
    internal func restoreArchiveHistoryFailurePresentationIfNeeded() -> Bool {
        guard !shouldPresentArchiveOpeningSkeleton else { return false }
        guard !requiresArchiveTargetLoadingSkeleton else {
            archiveHistoryFailureFallbackIsVisible = false
            // An already queued cache read no longer owns presentation.
            archiveHistoryFailureFallbackRequestID = nil
            return false
        }
        let isRetrying: Bool
        if case .skeleton? = archiveWindowState { isRetrying = archiveHistoryFailureFallbackIsVisible }
        else { isRetrying = false }
        guard isArchiveHistoryUnavailable || isRetrying else { return false }
        let key = chatTimelineConversationKey
        if archiveHistoryFailureVisibleSnapshot?.conversation != key {
            archiveHistoryFailureFallbackIsVisible = false
        }
        if case .skeleton(let reason, _)? = archiveWindowState, reason != .offline,
           datasource.contains(where: { !$0.isFakeMessage }) {
            // The pending repair must keep the current viewport. Looking up
            // a latest cache here can replace a historical window before the
            // verified result has a chance to preserve its visible anchor.
            return archiveHistoryFailureFallbackIsVisible
        }
        if let retained = archiveHistoryFailureVisibleSnapshot,
           retained.conversation == key, retained.persistedPrimaries.isEmpty {
            let reusesVisibleContent = !showSkeletonObserver.value &&
                datasource.map(\.primary) == retained.items.map(\.primary)
            archiveHistoryFailureFallbackIsVisible = true
            dismissOpeningSkeleton()
            if !reusesVisibleContent {
                applyChatDatasource(
                    retained.items,
                    mode: .fullReload(keepOffset: true),
                    animated: false,
                    preparedLayouts: retained.layouts,
                    suppressDefaultBottomScroll: true,
                    presentationOwner: .archiveEngine,
                    completion: { [weak self] in self?.finishArchiveFailureVisiblePreparationIfNeeded() }
                )
            } else {
                finishArchiveFailureVisiblePreparationIfNeeded()
            }
            refreshArchiveHistoryRecoveryPresentation()
            return true
        }
        // Already displayed rows need no restoration while their current
        // persisted versions are read. Hidden retained rows still await validation.
        if let retained = archiveHistoryFailureVisibleSnapshot, retained.conversation == key,
           !showSkeletonObserver.value, datasource.map(\.primary) == retained.items.map(\.primary) {
            archiveHistoryFailureFallbackIsVisible = true
        }
        guard archiveHistoryFailureFallbackRequestID == nil else {
            return archiveHistoryFailureFallbackIsVisible &&
                archiveHistoryFailureVisibleSnapshot?.conversation == key
        }
        guard !owner.isEmpty, !jid.isEmpty else { return false }
        let requestID = UUID()
        archiveHistoryFailureFallbackRequestID = requestID
        let mappingJob = beginDatasetMappingJob()
        let context = captureDatasourceMappingContext()
        let generation = archiveWindowApplyGeneration
        let type = conversationType
        let retainedPrimaries = archiveHistoryFailureVisibleSnapshot.flatMap {
            $0.conversation == key ? $0.persistedPrimaries : nil
        }
        let isColdPresentation = archiveHistoryFailureVisibleSnapshot?.conversation != key &&
            !datasource.contains(where: { !$0.isFakeMessage })
        datasetMappingQueue.async { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            let rows: [MessageStorageItem]
            let didReadRows: Bool
            if let retainedPrimaries, !retainedPrimaries.isEmpty {
                do {
                    let realm = try WRealm.safe()
                    rows = Array(realm.objects(MessageStorageItem.self).filter(
                        "primary IN %@ AND owner == %@ AND opponent == %@ AND conversationType_ == %@ AND isDeleted == false AND isLocallyHiddenByReport == false",
                        retainedPrimaries, key.owner, key.jid, type.rawValue
                    )).filter {
                        $0.deleteState == .visible &&
                            ($0.effectiveAutoDeleteExpiresAt <= 0 || $0.effectiveAutoDeleteExpiresAt > now)
                    }.sorted { MessageHistoryOrderKey(message: $0) < MessageHistoryOrderKey(message: $1) }
                        .map { $0.freeze() }
                    didReadRows = true
                } catch {
                    rows = []
                    didReadRows = false
                }
            } else {
                didReadRows = true
                rows = RealmChatTimelineSessionStore(
                    owner: key.owner, jid: key.jid, conversationType: type
                ).latest(limit: ArchivePageSizing.initial).filter {
                    !$0.isDeleted && !$0.isLocallyHiddenByReport && $0.deleteState == .visible &&
                        ($0.effectiveAutoDeleteExpiresAt <= 0 || $0.effectiveAutoDeleteExpiresAt > now)
                }
            }
            let mapped = self.mapDataset(
                dataset: rows,
                context: context,
                cancellationToken: mappingJob.token
            )
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.archiveHistoryFailureFallbackRequestID == requestID else { return }
                self.archiveHistoryFailureFallbackRequestID = nil
                guard self.chatTimelineConversationKey == key,
                      self.archiveWindowApplyGeneration == generation,
                      self.datasetMappingGeneration == mappingJob.generation,
                      !mappingJob.token.isCancelled, !mapped.wasCancelled,
                      !self.shouldPresentArchiveOpeningSkeleton,
                      !self.requiresArchiveTargetLoadingSkeleton else { return }
                let isRetrying: Bool
                if case .skeleton? = self.archiveWindowState {
                    isRetrying = self.archiveHistoryFailureFallbackIsVisible
                } else { isRetrying = false }
                guard self.isArchiveHistoryUnavailable || isRetrying else { return }
                // An unavailable store is not evidence that messages vanished.
                guard didReadRows else { return }
                guard !rows.isEmpty, !mapped.datasource.isEmpty else {
                    self.showNeutralArchivePendingStateIfNeeded()
                    if retainedPrimaries?.isEmpty == false {
                        self.archiveHistoryFailureVisibleSnapshot = nil
                        self.archiveHistoryFailureFallbackIsVisible = false
                        self.refreshArchiveHistoryRecoveryPresentation()
                        self.applyChatDatasource([], mode: .fullReload(keepOffset: false), animated: false,
                            suppressDefaultBottomScroll: true, presentationOwner: .archiveEngine)
                    }
                    self.finishOrdinaryStackedPreparationIfReady(allowsUnavailableFrame: true)
                    return
                }
                let alignsColdLatestToBottom: Bool
                switch self.archiveWindowState {
                case .skeleton(_, .latest)?, .retryableFailure(_, .latest)?:
                    alignsColdLatestToBottom = isColdPresentation &&
                        self.pendingOpenMessageRequest == nil &&
                        !self.datasource.contains(where: { !$0.isFakeMessage })
                default:
                    alignsColdLatestToBottom = false
                }
                self.commitCachedArchiveOpeningRows(
                    rows, mapped: mapped, conversation: key, alignsToBottom: alignsColdLatestToBottom
                )
            }
        }
        return archiveHistoryFailureFallbackIsVisible &&
            archiveHistoryFailureVisibleSnapshot?.conversation == key
    }

    var archiveEngineConversationKey: ArchiveConversationKey {
        ArchiveConversationKey(
            owner: owner,
            jid: jid,
            conversationType: conversationType
        )
    }

    internal func committedTimelineScope(
        matching requiredScope: ChatTimelineVerifiedScope? = nil,
        allowingLocalPresentationID: UUID? = nil,
        allowsPendingLiveEdgeAdmission: Bool = false
    ) -> ChatTimelineVerifiedScope? {
        guard !archiveHistoryFailureFallbackIsVisible else { return nil }
        guard let session = timelineSession,
              let scope = session.verifiedScope else {
            return nil
        }
        if let token = committedTimelineLocalPresentationToken,
           token.id == allowingLocalPresentationID,
           (token.scope != scope ||
                token.applyGeneration != archiveWindowApplyGeneration) {
            return nil
        }
        let hasForeignLocalPresentation =
            committedTimelineLocalPresentationToken.map {
                $0.id != allowingLocalPresentationID
            } ?? false
        let hasPendingPresentation =
            archiveWindowPendingSnapshot != nil ||
            archiveWindowAuthoritativeEmptyApplyGeneration != nil ||
            (!allowsPendingLiveEdgeAdmission &&
                archiveWindowPendingLiveEdgeAdmission != nil) ||
            archiveWindowLiveEdgeApplyGeneration != nil ||
            archiveWindowAtomicApplyRetryWorkItem != nil ||
            hasForeignLocalPresentation
        guard ChatArchiveWindowPresentationPolicy
                .authorizesCommittedTimelineScope(
                    state: archiveWindowState,
                    committedCoverageGeneration:
                        archiveWindowCommittedCoverageGeneration,
                    sessionScope: scope,
                    requiredScope: requiredScope,
                    conversationKey: chatTimelineConversationKey,
                    isShowingSkeleton: showSkeletonObserver.value,
                    hasPendingPresentation: hasPendingPresentation
                ) else {
            return nil
        }
        return scope
    }

    @discardableResult
    internal func beginCommittedTimelineLocalPresentation(
        _ token: ChatCommittedTimelineLocalPresentationToken
    ) -> Bool {
        assert(Thread.isMainThread)
        guard committedTimelineLocalPresentationToken == nil,
              archiveWindowApplyGeneration == token.applyGeneration,
              let session = timelineSession,
              session.snapshot.generation == token.sessionGeneration,
              session.verifiedScope == token.scope else {
            return false
        }
        committedTimelineLocalPresentationToken = token
        return true
    }

    internal func finishCommittedTimelineLocalPresentation(id: UUID) {
        assert(Thread.isMainThread)
        guard committedTimelineLocalPresentationToken?.id == id else {
            return
        }
        committedTimelineLocalPresentationToken = nil
    }

    internal func drainTimelinePresentationLanesAfterAnchorTerminal() {
        assert(Thread.isMainThread)
        guard !anchorTransactionGate.snapshot.positioningStarted else {
            return
        }
        if drainDeferredArchiveEnginePresentationAfterAnchorPositioning() {
            return
        }
        #if DEBUG || CHAT_PERFORMANCE_LAB
        timelinePresentationLaneDrainObserverForTests?(.store)
        #endif
        drainPendingTimelineStoreSnapshot()
        #if DEBUG || CHAT_PERFORMANCE_LAB
        timelinePresentationLaneDrainObserverForTests?(.sensitiveReveal)
        #endif
        drainPendingCommittedTimelineSensitiveRevealRemap()
        #if DEBUG || CHAT_PERFORMANCE_LAB
        timelinePresentationLaneDrainObserverForTests?(.liveEdge)
        #endif
        drainPendingArchiveLiveEdgeAdmission()
        drainPendingLiveIncomingAdmissions()
    }

    internal func invalidateCommittedTimelineLocalPresentation() {
        assert(Thread.isMainThread)
        committedTimelineLocalPresentationToken = nil
        committedTimelineSensitiveRevealRemapPending = false
        committedTimelineSensitiveRevealRemapRetryCount = 0
    }

    internal func beginArchiveInteractiveCriticalSection() {
        assert(Thread.isMainThread)
        if let gate = archiveInteractiveGate,
           let token = archiveInteractiveGateToken {
            _ = gate.release(token)
        }
        archiveInteractiveGateToken = nil
        guard let account = AccountManager.shared.find(for: owner) else {
            archiveInteractiveGate = nil
            return
        }
        let gate = account.interactiveChatOpenGate
        archiveInteractiveGate = gate
        archiveInteractiveGateToken = gate.acquire()
    }

    internal func endArchiveInteractiveCriticalSection() {
        assert(Thread.isMainThread)
        if let gate = archiveInteractiveGate,
           let token = archiveInteractiveGateToken {
            _ = gate.release(token)
        }
        archiveInteractiveGateToken = nil
        if archiveSearchInteractiveGateToken == nil {
            archiveInteractiveGate = nil
        }
    }

    internal func beginArchiveSearchInteractiveCriticalSection(queryID: String) {
        assert(Thread.isMainThread)
        if let gate = archiveInteractiveGate,
           let token = archiveSearchInteractiveGateToken {
            _ = gate.release(token)
        }
        archiveSearchInteractiveGateToken = nil
        archiveSearchInteractiveGateQueryID = nil
        guard let account = AccountManager.shared.find(for: owner) else {
            if archiveInteractiveGateToken == nil {
                archiveInteractiveGate = nil
            }
            return
        }
        let gate = account.interactiveChatOpenGate
        archiveInteractiveGate = gate
        archiveSearchInteractiveGateToken = gate.acquire()
        archiveSearchInteractiveGateQueryID = queryID
    }

    internal func endArchiveSearchInteractiveCriticalSection(
        queryID: String? = nil
    ) {
        assert(Thread.isMainThread)
        if let queryID,
           archiveSearchInteractiveGateQueryID != queryID {
            return
        }
        if let gate = archiveInteractiveGate,
           let token = archiveSearchInteractiveGateToken {
            _ = gate.release(token)
        }
        archiveSearchInteractiveGateToken = nil
        archiveSearchInteractiveGateQueryID = nil
        if archiveInteractiveGateToken == nil {
            archiveInteractiveGate = nil
        }
    }

    private func invalidateArchiveEngineVerifiedScope() {
        invalidateProofScopedLocalTargetPreparation()
        invalidateCommittedTimelineLocalPresentation()
        timelineSession?.invalidateVerifiedScope()
    }

    internal func invalidateArchiveWindowAuthoritativeEmptyApply() {
        archiveWindowAuthoritativeEmptyApplyGeneration = nil
        archiveWindowAuthoritativeEmptyMappingGeneration = nil
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount = 0
    }

    /// A cold route already owns its exact/unread/saved request at this point.
    /// Dispatch the immutable request off main before UIKit constructs/layouts
    /// the view. Actor states still enter UIKit through the normal subscription.
    internal func prepareArchiveEngineRequestBeforeLoadingViewIfNeeded() {
        assert(Thread.isMainThread)
        guard !isViewLoaded,
              archivePreparedOpenIntent == nil,
              archiveEnginePresentationDemandID == nil,
              !owner.isEmpty, !jid.isEmpty,
              let account = AccountManager.shared.find(for: owner),
              unresolvedArchiveReferenceRequest() == nil else { return }
        let intent = makeInitialArchiveWindowIntent()
        archivePreparedOpenIntent = intent
        archivePreparedOpenRequest = pendingOpenMessageRequest
        beginArchiveInteractiveCriticalSection()
        attachArchiveEnginePresentationDemand(intent: intent, account: account,
            referenceRequest: nil, referenceResolutionID: nil)
    }

    internal func startArchiveEnginePresentationIfNeeded() {
        assert(Thread.isMainThread)
        retainArchiveHistoryVisibleMessages()
        let selectedIntent = makeInitialArchiveWindowIntent()
        let preparedIntent = archivePreparedOpenIntent.flatMap { prepared in
            prepared.semanticDescriptor == selectedIntent.semanticDescriptor &&
                archivePreparedOpenRequest == pendingOpenMessageRequest ? prepared : nil
        }
        if archivePreparedOpenIntent != nil, preparedIntent == nil {
            detachArchiveEnginePresentationDemand()
        }
        let intent = preparedIntent ?? selectedIntent
        let shouldResetPresentation =
            ChatArchiveWindowPresentationPolicy.shouldResetForStart(
                isPresentationActive:
                    archiveWindowStateTask != nil || archiveWindowActivityTask != nil,
                currentIntent: archiveWindowIntent,
                incomingIntent: intent
        )
        guard shouldResetPresentation else { return }
        archivePreparedOpenIntent = nil
        archivePreparedOpenRequest = nil
        cancelArchiveReferenceResolution()
        let referenceRequest = unresolvedArchiveReferenceRequest()
        invalidateArchiveEngineVerifiedScope()
        invalidateArchiveWindowAuthoritativeEmptyApply()
        cancelDatasetMappingJobs()
        scrollWorkScheduler.cancel()
        timelineBoundaryRequest = nil
        archiveWindowIntent = intent
        archiveExplicitLatestIntentID = nil
        archiveWindowTargetOpenRequest = pendingOpenMessageRequest
        archiveWindowBoundaryPresentationAnchor = nil
        archiveWindowCommittedCoverageGeneration = nil
        archiveWindowPendingSnapshot = nil
        archiveWindowPendingLiveEdgeAdmission = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        archiveWindowLiveEdgeReprepareCount = 0
        archiveWindowBoundaryLoadingTarget = nil
        let account = AccountManager.shared.find(for: owner)
        if account != nil {
            beginArchiveInteractiveCriticalSection()
        } else {
            endArchiveInteractiveCriticalSection()
        }
        archiveWindowState = .skeleton(reason: referenceRequest == nil ? .opening : .boundaryGap, target: intent.locator)
        archiveWindowActivity = .idle
        setArchiveLoading(false)
        setSkeletonVisible(true)
        setDatasourceLoadingEnabled(false)
        guard commitArchiveEngineOpeningSkeletonSynchronously() else {
            if preparedIntent != nil { detachArchiveEnginePresentationDemand() }
            endArchiveInteractiveCriticalSection()
            return
        }

        guard let account else {
            endArchiveInteractiveCriticalSection()
            archiveWindowCommittedCoverageGeneration = nil
            archiveWindowState = .skeleton(reason: .offline, target: .latest)
            setSkeletonVisible(true)
            setDatasourceLoadingEnabled(false)
            return
        }
        let referenceResolutionID = referenceRequest.map { _ in UUID() }
        archiveReferenceResolutionID = referenceResolutionID
        if archiveWindowStateTask == nil {
            let conversation = archiveEngineConversationKey
            archiveWindowStateTask = Task { @MainActor [weak self, weak account] in
                guard let account else { return }
                let states = await account.archiveEngine.states(for: conversation)
                for await state in states {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    self.receiveArchiveWindowState(state)
                }
            }
        }
        if archiveLiveEdgeAdmissionTask == nil {
            let conversation = archiveEngineConversationKey
            archiveLiveEdgeAdmissionTask = Task { @MainActor [weak self, weak account] in
                guard let account else { return }
                let admissions = await account.archiveEngine.liveEdgeAdmissions(
                    for: conversation
                )
                for await admission in admissions {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    self.receiveArchiveLiveEdgeAdmission(admission)
                }
            }
        }
        if archiveLocalOutgoingAdmissionTask == nil {
            let conversation = archiveEngineConversationKey
            archiveLocalOutgoingAdmissionTask = Task {
                @MainActor [weak self, weak account] in
                guard let account else { return }
                let admissions = await account.archiveEngine
                    .localOutgoingAdmissions(for: conversation)
                for await admission in admissions {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    self.receiveLocalOutgoingAdmission(admission)
                }
            }
        }
        if archiveLiveIncomingAdmissionTask == nil {
            let conversation = archiveEngineConversationKey
            archiveLiveIncomingAdmissionTask = Task { @MainActor [weak self, weak account] in
                guard let account else { return }
                let admissions = await account.archiveEngine.liveIncomingAdmissions(for: conversation)
                for await admission in admissions {
                    guard !Task.isCancelled, let self else { return }
                    self.receiveLiveIncomingAdmission(admission)
                }
            }
        }
        if archiveWindowActivityTask == nil {
            let conversation = archiveEngineConversationKey
            archiveWindowActivityTask = Task { @MainActor [weak self, weak account] in
                guard let account else { return }
                let activities = await account.archiveEngine.activities(for: conversation)
                for await activity in activities {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    self.receiveArchiveWindowActivity(activity)
                }
            }
        }
        if archiveBoundaryTerminalTask == nil {
            let conversation = archiveEngineConversationKey
            archiveBoundaryTerminalTask = Task { @MainActor [weak self, weak account] in
                guard let account else { return }
                let terminals = await account.archiveEngine.boundaryTerminals(
                    for: conversation
                )
                for await outcome in terminals {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    self.receiveArchiveBoundaryTerminal(outcome)
                }
            }
        }
        if archiveSearchStateTask == nil {
            let conversation = archiveEngineConversationKey
            archiveSearchStateTask = Task { @MainActor [weak self, weak account] in
                guard let account else { return }
                let states = await account.archiveEngine.searchStates(
                    for: conversation
                )
                for await state in states {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    self.receiveArchiveEngineSearchState(state)
                }
            }
        }

        if let request = pendingOpenMessageRequest {
            _ = loadSavedPositionCachePresentationIfEligible(request: request,
                expectedIntentID: intent.id,
                expectedApplyGeneration: archiveWindowApplyGeneration)
        }

        // The early request and loaded presentation share one intent/demand.
        guard preparedIntent == nil else { return }
        attachArchiveEnginePresentationDemand(intent: intent, account: account,
            referenceRequest: referenceRequest, referenceResolutionID: referenceResolutionID)
    }

    private func attachArchiveEnginePresentationDemand(
        intent: ArchiveWindowIntent, account: Account,
        referenceRequest: ChatOpenMessageRequest?, referenceResolutionID: UUID?
    ) {
        let demandID = UUID()
        let demandConversation = intent.conversation
        let demandEngine = account.archiveEngine
        archiveEnginePresentationDemandID = demandID
        archiveEnginePresentationDemandConversation = demandConversation
        archiveEnginePresentationDemandEngine = demandEngine
        if let request = referenceRequest, let resolutionID = referenceResolutionID {
            archiveEnginePresentationDemandTask = Task { @MainActor [weak self] in
                await demandEngine.attachPresentationDemand(for: demandConversation, demandID: demandID)
                guard !Task.isCancelled, let self,
                      self.archiveEnginePresentationDemandID == demandID,
                      self.archiveEngineConversationKey == demandConversation,
                      self.archiveWindowIntent?.id == intent.id else { return }
                await self.resolveArchiveReference(request, resolutionID: resolutionID,
                    expectedIntentID: intent.id, engine: demandEngine)
            }
            return
        }
        // Capture only Sendable engine/request values. A Task inheriting the
        // main actor would wait for the same view/layout work it must overlap.
        archiveEnginePresentationDemandTask = Task.detached(priority: .userInitiated) {
            await demandEngine.attachPresentationDemand(
                for: demandConversation,
                demandID: demandID
            )
            guard !Task.isCancelled else { return }
            await demandEngine.submit(intent)
        }
    }

    internal func detachArchiveEnginePresentationDemand() {
        archivePreparedOpenIntent = nil
        archivePreparedOpenRequest = nil
        let demandID = archiveEnginePresentationDemandID
        let demandTask = archiveEnginePresentationDemandTask
        let demandConversation = archiveEnginePresentationDemandConversation
        let demandEngine = archiveEnginePresentationDemandEngine
        archiveEnginePresentationDemandID = nil
        archiveEnginePresentationDemandTask = nil
        archiveEnginePresentationDemandConversation = nil
        archiveEnginePresentationDemandEngine = nil
        demandTask?.cancel()
        if let demandID, let demandConversation, let demandEngine {
            Task {
                await demandTask?.value
                await demandEngine.detachPresentationDemand(
                    for: demandConversation,
                    demandID: demandID
                )
            }
        }
    }

    internal func stopArchiveEnginePresentationSubscription() {
        pauseArchiveAutomaticRecovery()
        archiveAutomaticRecoveryTarget = nil
        archiveAutomaticRecoveryAttempt = 0
        cancelArchiveOpeningWait()
        cancelArchiveReferenceResolution()
        archiveWindowTargetOpenRequest = nil
        savedPositionCachePresentationContext = nil
        archiveTerminalBoundaryFailure = nil
        archiveUnavailableTargetFirstFrameContext?.releasePreparationCompletion()
        archiveUnavailableTargetFirstFrameContext = nil
        detachArchiveEnginePresentationDemand()
        invalidateArchiveEngineVerifiedScope()
        invalidateArchiveWindowAuthoritativeEmptyApply()
        archiveWindowStateTask?.cancel()
        archiveWindowStateTask = nil
        archiveLiveEdgeAdmissionTask?.cancel()
        archiveLiveEdgeAdmissionTask = nil
        archiveLocalOutgoingAdmissionTask?.cancel()
        archiveLocalOutgoingAdmissionTask = nil
        archiveLocalOutgoingAdmissionInFlightPrimaryIDs.removeAll()
        archiveLiveIncomingAdmissionTask?.cancel()
        archiveLiveIncomingAdmissionTask = nil
        archivePendingLiveIncomingPrimaryIDs.removeAll()
        archivePendingLiveIncomingConnectionGeneration = nil
        archiveLiveIncomingAdmissionInFlightID = nil
        archiveWindowActivityTask?.cancel()
        archiveWindowActivityTask = nil
        archiveBoundaryTerminalTask?.cancel()
        archiveBoundaryTerminalTask = nil
        archiveSearchStateTask?.cancel()
        archiveSearchStateTask = nil
        archiveWindowActivity = .idle
        archiveWindowBoundaryLoadingTarget = nil
        timelineBoundaryRequest = nil
        setArchiveLoading(false)
        archiveWindowPendingSnapshot = nil
        archiveWindowPendingLiveEdgeAdmission = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        archiveWindowBoundaryPresentationAnchor = nil
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount = 0
        archiveWindowApplyGeneration &+= 1
        archiveHistoryFailureFallbackRequestID = nil
        endArchiveInteractiveCriticalSection()
        endArchiveSearchInteractiveCriticalSection()
        cancelDatasetMappingJobs()
    }

    @discardableResult
    internal func submitArchiveEngineLatestTarget() -> Bool {
        retainArchiveHistoryVisibleMessages()
        archiveOpeningSkeletonSuppressedForConversation = chatTimelineConversationKey
        cancelArchiveReferenceResolution()
        archiveWindowTargetOpenRequest = nil
        savedPositionCachePresentationContext = nil
        let intent = ChatArchiveWindowPresentationPolicy.latestTargetIntent(
            conversation: archiveEngineConversationKey
        )
        invalidateArchiveEngineVerifiedScope()
        invalidateArchiveWindowAuthoritativeEmptyApply()
        timelineBoundaryRequest = nil
        archiveWindowApplyGeneration &+= 1
        cancelDatasetMappingJobs()
        archiveWindowIntent = intent
        archiveExplicitLatestIntentID = intent.id
        archiveWindowBoundaryPresentationAnchor = nil
        archiveWindowCommittedCoverageGeneration = nil
        archiveWindowPendingSnapshot = nil
        archiveWindowPendingLiveEdgeAdmission = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        archiveWindowBoundaryLoadingTarget = nil
        let account = AccountManager.shared.find(for: owner)
        if account != nil {
            beginArchiveInteractiveCriticalSection()
        } else {
            endArchiveInteractiveCriticalSection()
        }
        archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
        archiveWindowActivity = .idle
        setArchiveLoading(false)
        setSkeletonVisible(true)
        setDatasourceLoadingEnabled(false)
        guard commitArchiveEngineOpeningSkeletonSynchronously() else {
            endArchiveInteractiveCriticalSection()
            return false
        }
        guard let account else {
            archiveWindowState = .skeleton(reason: .offline, target: .latest)
            endArchiveInteractiveCriticalSection()
            return false
        }
        Task { await account.archiveEngine.submit(intent) }
        return true
    }

    @discardableResult
    internal func submitProtectedInitialTargetFirstFrameToArchive(
        _ request: ChatOpenMessageRequest
    ) -> Bool {
        return submitArchiveEngineTarget(request)
    }

    @discardableResult
    internal func submitArchiveEngineTarget(_ request: ChatOpenMessageRequest, retryingReference: Bool = false) -> Bool {
        guard request.owner == owner,
              request.chatJid == jid,
              request.conversationType == conversationType,
              let account = AccountManager.shared.find(for: owner) else {
            return false
        }
        cancelArchiveReferenceResolution()
        let locator = retryingReference ? nil : resolvedArchiveLocator(for: request)
        if locator == nil {
            if isPrimaryOnlyCurrentAuthenticatedLiveTail(request) {
                // Expanded navigation reuses a stable controller, so it has no
                // initial-load latest request to revalidate the outgrown cache.
                // This local identity selects latest only; MAM still owns proof.
                let intent = ArchiveWindowIntent(conversation: archiveEngineConversationKey, locator: .latest,
                    contextBefore: ArchivePageSizing.initial, contextAfter: 0, priority: .target)
                guard prepareArchiveEngineTargetIntent(intent) else { return false }
                if initialTargetFirstFrameContext?.request != request {
                    let context = ChatInitialTargetFirstFrameContext(request: request, completion: {})
                    context.releasePreparationCompletion()
                    initialTargetFirstFrameContext = context
                }
                Task { await account.archiveEngine.submit(intent) }
                return true
            }
            guard pendingOpenMessageRequest == request,
                  resolvedArchiveAnchor(for: request).archivedId?.isNotEmpty == true else {
                return false
            }
            let intent = ArchiveWindowIntent(conversation: archiveEngineConversationKey, locator: .latest,
                contextBefore: ArchivePageSizing.anchorBefore, contextAfter: ArchivePageSizing.anchorAfter,
                priority: .target)
            guard prepareArchiveEngineTargetIntent(intent) else { return false }
            if request.anchor.archivedId == nil,
               initialTargetFirstFrameContext?.request != request {
                let context = ChatInitialTargetFirstFrameContext(request: request, completion: {})
                context.releasePreparationCompletion()
                initialTargetFirstFrameContext = context
            }
            let resolutionID = UUID()
            archiveReferenceResolutionID = resolutionID
            archiveAutomaticallyRetriedReferenceID = retryingReference ? resolutionID : nil
            archiveReferenceResolutionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.resolveArchiveReference(request, resolutionID: resolutionID,
                    expectedIntentID: intent.id, engine: account.archiveEngine)
            }
            return true
        }
        guard let locator else { return false }
        let intent = ArchiveWindowIntent(
            conversation: archiveEngineConversationKey,
            locator: locator,
            contextBefore: ArchivePageSizing.anchorBefore,
            contextAfter: ArchivePageSizing.anchorAfter,
            priority: .target
        )
        guard prepareArchiveEngineTargetIntent(intent) else { return false }
        _ = loadSavedPositionCachePresentationIfEligible(request: request,
            expectedIntentID: intent.id, expectedApplyGeneration: archiveWindowApplyGeneration)
        Task { await account.archiveEngine.submit(intent) }
        return true
    }

    private func isPrimaryOnlyCurrentAuthenticatedLiveTail(_ request: ChatOpenMessageRequest) -> Bool {
        guard pendingOpenMessageRequest == request,
              request.source == .directOpenAtMessage,
              case .anchor = request.targetResolution,
              conversationType == .omemo,
              request.anchor.archivedId == nil, request.anchor.archiveCursor == nil,
              request.anchor.sourceDate == nil,
              let primary = request.anchor.messagePrimary, primary.isNotEmpty,
              let messageID = request.anchor.messageId, messageID.isNotEmpty,
              let realm = try? WRealm.safe() else { return false }
        // Account live persistence may have committed on another queue before
        // this main-thread navigation turn receives Realm's automatic refresh.
        realm.refresh()
        guard let chat = realm.object(ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: conversationType)),
              chat.owner == owner, chat.jid == jid, chat.conversationType == conversationType,
              chat.lastMessageId == messageID,
              let message = chat.lastMessage,
              message.primary == primary, message.messageId == messageID,
              message.primary == MessageStorageItem.genPrimary(messageId: messageID, owner: owner),
              message.owner == owner, message.opponent == jid, message.conversationType == conversationType,
              !message.isDeleted, !message.isLocallyHiddenByReport, message.deleteState == .visible,
              message.state != .error,
              message.effectiveAutoDeleteExpiresAt <= 0 ||
                message.effectiveAutoDeleteExpiresAt > Date().timeIntervalSince1970,
              message.archivedId.isNotEmpty, message.mamArchiveId.isEmpty,
              let auth = message.systemMetadata?["omemo_authenticated_sender_v1"] as? [String: Any],
              auth["owner"] as? String == owner,
              auth["jid"] as? String == (message.outgoing ? owner : jid),
              let deviceID = auth["deviceID"] as? Int, deviceID > 0,
              auth["trusted"] is Bool,
              let fingerprint = auth["fingerprint"] as? String,
              fingerprint.range(of: #"\A(?:[0-9a-fA-F]{64}|[0-9a-fA-F]{8}(?: [0-9a-fA-F]{8}){7})\z"#, options: .regularExpression) != nil else {
            return false
        }
        return true
    }

    @discardableResult
    private func prepareArchiveEngineTargetIntent(_ intent: ArchiveWindowIntent) -> Bool {
        retainArchiveHistoryVisibleMessages()
        if !datasource.isEmpty { archiveOpeningSkeletonSuppressedForConversation = chatTimelineConversationKey }
        savedPositionCachePresentationContext = nil
        invalidateArchiveEngineVerifiedScope()
        invalidateArchiveWindowAuthoritativeEmptyApply()
        timelineBoundaryRequest = nil
        archiveWindowApplyGeneration &+= 1
        cancelDatasetMappingJobs()
        archiveWindowIntent = intent
        archiveWindowTargetOpenRequest = pendingOpenMessageRequest
        archiveWindowBoundaryPresentationAnchor = nil
        archiveWindowCommittedCoverageGeneration = nil
        archiveWindowPendingSnapshot = nil
        archiveWindowPendingLiveEdgeAdmission = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        archiveWindowBoundaryLoadingTarget = nil
        archiveWindowState = .skeleton(reason: .loadingTarget, target: intent.locator)
        beginArchiveInteractiveCriticalSection()
        setSkeletonVisible(true)
        setDatasourceLoadingEnabled(false)
        guard commitArchiveEngineOpeningSkeletonSynchronously() else {
            endArchiveInteractiveCriticalSection()
            return false
        }
        return true
    }

    internal func canRequestTimelineBoundary(
        direction: ChatHistoryPageDirection
    ) -> Bool {
        guard !anchorTransactionGate.snapshot.positioningStarted else {
            return false
        }
        let activeRequestID = timelineBoundaryRequest?.id
        guard let session = timelineSession,
              let scope = committedTimelineScope(
                allowingLocalPresentationID: activeRequestID,
                allowsPendingLiveEdgeAdmission: activeRequestID != nil
              ) else {
            return false
        }

        let state = session.snapshot.state
        switch direction {
        case .older:
            guard let residentCursor = state.oldest?.archiveCursor else {
                return false
            }
            return scope.isBefore(scope.oldest, residentCursor) || !scope.reachesArchiveStart
        case .newer:
            guard let residentCursor = state.newest?.archiveCursor else {
                return false
            }
            return scope.isBefore(residentCursor, scope.newest) || !scope.reachesLiveEdge
        }
    }

    /// A short viewport is not archive-end proof. It only suppresses incidental
    /// prefetch/bounce; a deliberate directional pull can still explore its unknown edge.
    internal func shouldSuppressPassiveRemoteTimelineBoundary(direction: ChatHistoryPageDirection) -> Bool {
        let collection = messagesCollectionView
        let availableHeight = collection.bounds.height - collection.adjustedContentInset.top - collection.adjustedContentInset.bottom
        guard availableHeight > 0, collection.contentSize.height <= availableHeight + 1,
              let session = timelineSession,
              let scope = committedTimelineScope(
                allowingLocalPresentationID: timelineBoundaryRequest?.id,
                allowsPendingLiveEdgeAdmission: timelineBoundaryRequest != nil
              ) else { return false }
        switch direction {
        case .older:
            return session.snapshot.state.oldest?.archiveCursor == scope.oldest
        case .newer:
            return session.snapshot.state.newest?.archiveCursor == scope.newest
        }
    }

    /// The sole controller paging gateway. It always exhausts the immutable
    /// verified Realm scope before it is allowed to hand a boundary request
    /// to the archive actor.
    @discardableResult
    internal func requestTimelineBoundary(
        direction: ChatHistoryPageDirection,
        visible: Bool,
        localRecoveryAttempt: Int = 0
    ) -> Bool {
        assert(Thread.isMainThread)
        guard !anchorTransactionGate.snapshot.positioningStarted else {
            return false
        }
        if var active = timelineBoundaryRequest {
            guard active.direction == direction,
                  committedTimelineScope(
                    matching: active.scope,
                    allowingLocalPresentationID: active.id,
                    allowsPendingLiveEdgeAdmission: true
                  ) == active.scope else {
                return false
            }
            guard visible, !active.isVisible else { return true }
            active.isVisible = true
            timelineBoundaryRequest = active
            beginArchiveBoundaryLoadingIndicator(for: active.locator)
            beginArchiveInteractiveCriticalSection()
            if active.phase == .waitingRemote {
                promoteTimelineBoundaryRemoteRequestIfNeeded(active)
            }
            return true
        }

        guard let session = timelineSession,
              let scope = committedTimelineScope() else {
            return false
        }
        guard canRequestTimelineBoundary(direction: direction) else {
            return false
        }
        let base = session.snapshot
        let locator = timelineBoundaryLocator(direction: direction, scope: scope)
        archiveWindowApplyGeneration &+= 1
        let request = ChatTimelineBoundaryRequestContext(
            id: UUID(),
            direction: direction,
            scope: scope,
            locator: locator,
            baseGeneration: base.generation,
            applyGeneration: archiveWindowApplyGeneration,
            anchor: captureArchiveEngineBoundaryAnchor(direction: direction),
            owningPresentationIntentID: archiveWindowIntent?.id,
            isVisible: visible,
            phase: .preparingLocal,
            localRecoveryAttempt: max(0, localRecoveryAttempt)
        )
        guard beginCommittedTimelineLocalPresentation(
            ChatCommittedTimelineLocalPresentationToken(
                id: request.id,
                purpose: .boundary,
                scope: scope,
                sessionGeneration: base.generation,
                applyGeneration: request.applyGeneration
            )
        ) else {
            return false
        }
        timelineBoundaryRequest = request
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount = 0
        if visible {
            beginArchiveBoundaryLoadingIndicator(for: locator)
            beginArchiveInteractiveCriticalSection()
        }

        let disposition = session.prepareVerifiedLocalBoundary(
            direction,
            expectedGeneration: base.generation
        ) { [weak self, weak session] result in
            guard let self, let session else { return }
            self.receiveTimelineBoundaryPreparation(
                result,
                requestID: request.id,
                base: base,
                session: session
            )
        }
        if disposition == .rejectedStale {
            handleTimelineBoundaryLocalFailure(
                requestID: request.id,
                session: session,
                failure: .sessionGenerationChanged
            )
        }
        return true
    }

    internal func prefetchTimelineBoundaryIfNeeded(indexPaths: [IndexPath]) {
        guard committedTimelineScope(
                allowingLocalPresentationID: timelineBoundaryRequest?.id,
                allowsPendingLiveEdgeAdmission:
                    timelineBoundaryRequest != nil
              ) != nil,
              indexPaths.isNotEmpty,
              datasource.isNotEmpty else {
            return
        }
        let visibleCount = max(1, messagesCollectionView.indexPathsForVisibleItems.count)
        let threshold = max(8, visibleCount * 2)
        let sections = indexPaths.map(\.section)
        if let minimum = sections.min(),
           canRequestTimelineBoundary(direction: .older),
           !shouldSuppressPassiveRemoteTimelineBoundary(direction: .older),
           minimum < threshold {
            requestTimelineBoundary(direction: .older, visible: false)
            return
        }
        if let maximum = sections.max(),
           canRequestTimelineBoundary(direction: .newer),
           !shouldSuppressPassiveRemoteTimelineBoundary(direction: .newer),
           maximum >= max(0, datasource.count - threshold) {
            requestTimelineBoundary(direction: .newer, visible: false)
        }
    }

    private func timelineBoundaryLocator(
        direction: ChatHistoryPageDirection,
        scope: ChatTimelineVerifiedScope
    ) -> ArchiveWindowLocator {
        switch direction {
        case .older:
            return .older(before: scope.oldest)
        case .newer:
            return .newer(after: scope.newest)
        }
    }

    internal func captureArchivePageContext() -> ChatDatasourceMappingContext {
        var context = captureDatasourceMappingContext()
        context.archiveBase = (datasourceSnapshot, scrollResidentMetadataGeneration, timelineSession?.snapshot)
        return context
    }

    private func receiveTimelineBoundaryPreparation(
        _ result: ChatTimelineVerifiedBoundaryPreparationResult,
        requestID: UUID,
        base: ChatTimelineSessionSnapshot,
        session: ChatTimelineSession
    ) {
        assert(Thread.isMainThread)
        guard let request = timelineBoundaryRequest,
              request.id == requestID,
              timelineSession === session,
              archiveWindowApplyGeneration == request.applyGeneration else {
            return
        }

        switch result {
        case .stale:
            handleTimelineBoundaryLocalFailure(
                requestID: requestID,
                session: session,
                failure: .sessionGenerationChanged
            )
        case .prepared(let prepared):
            let mappingJob = beginDatasetMappingJob()
            let mappingContext = captureArchivePageContext()
            let originalResidentWindow = residentDatasetWindow
            datasetMappingQueue.async { [weak self, weak session] in
                guard let self, let session else { return }
                guard !mappingJob.token.isCancelled else {
                    DispatchQueue.main.async { [weak self, weak session] in
                        guard let self, let session else { return }
                        self.handleTimelineBoundaryLocalFailure(
                            requestID: requestID,
                            session: session,
                            failure: .mappingCancelled
                        )
                    }
                    return
                }
                let outcome = session.inspectPreparedVerifiedLocalBoundary(prepared)
                switch outcome {
                case .local(let candidate):
                    let mappingResult = self.mapDataset(
                        dataset: candidate.items,
                        context: mappingContext,
                        cancellationToken: mappingJob.token
                    )
                    DispatchQueue.main.async { [weak self, weak session] in
                        guard let self, let session else { return }
                        self.applyPreparedTimelineBoundary(
                            candidate,
                            prepared: prepared,
                            mappingResult: mappingResult,
                            mappingJob: mappingJob,
                            requestID: requestID,
                            base: base,
                            originalResidentWindow: originalResidentWindow,
                            session: session
                        )
                    }
                case .needsArchiveExpansion(let direction):
                    DispatchQueue.main.async { [weak self, weak session] in
                        guard let self, let session else { return }
                        guard let current = self.timelineBoundaryRequest,
                              current.id == requestID,
                              current.direction == direction,
                              self.timelineSession === session else {
                            return
                        }
                        guard current.allowsArchiveExpansion else {
                            self.dropSilentTimelineBoundaryRequest(
                                current,
                                session: session
                            )
                            return
                        }
                        self.submitArchiveEngineBoundaryExpansion(
                            direction: direction,
                            scope: current.scope,
                            requestID: requestID
                        )
                    }
                case .endReached:
                    DispatchQueue.main.async { [weak self, weak session] in
                        guard let self, let session,
                              self.timelineSession === session else {
                            return
                        }
                        self.finishTimelineBoundaryRequest(requestID: requestID)
                    }
                case .invalidProof:
                    DispatchQueue.main.async { [weak self, weak session] in
                        guard let self, let session else { return }
                        self.handleTimelineBoundaryLocalFailure(
                            requestID: requestID,
                            session: session,
                            failure: self.classifyTimelineBoundaryInvalidProof(
                                requestID: requestID,
                                session: session
                            )
                        )
                    }
                }
            }
        }
    }

    private func applyPreparedTimelineBoundary(
        _ candidate: ChatTimelineSnapshot,
        prepared: ChatTimelinePreparedVerifiedBoundaryPage,
        mappingResult: ChatDatasourceMappingResult,
        mappingJob: (
            generation: Int,
            token: ChatDatasetMappingCancellationToken
        ),
        requestID: UUID,
        base: ChatTimelineSessionSnapshot,
        originalResidentWindow: ChatDatasetWindow,
        session: ChatTimelineSession
    ) {
        assert(Thread.isMainThread)
        guard var request = timelineBoundaryRequest,
              request.id == requestID,
              timelineSession === session else {
            return
        }
        let committedScope = committedTimelineScope(
            matching: request.scope,
            allowingLocalPresentationID: request.id,
            allowsPendingLiveEdgeAdmission: true
        )
        let validationFailure: ChatTimelineLocalBoundaryFailure?
        if datasetMappingGeneration != mappingJob.generation ||
            mappingJob.token.isCancelled || mappingResult.wasCancelled {
            validationFailure = .mappingCancelled
        } else if archiveWindowApplyGeneration != request.applyGeneration ||
                    archiveWindowIntent?.id !=
                        request.owningPresentationIntentID {
            validationFailure = .connectionOrTargetReplaced
        } else if session.verifiedScope == request.scope,
                  session.snapshot.generation != base.generation {
            validationFailure = .sessionGenerationChanged
        } else if session.verifiedScope != request.scope ||
                    committedScope != request.scope {
            validationFailure = .invalidProof
        } else {
            validationFailure = nil
        }
        if let validationFailure {
            handleTimelineBoundaryLocalFailure(
                requestID: requestID,
                session: session,
                failure: validationFailure
            )
            return
        }
        request.phase = .applyingLocal
        timelineBoundaryRequest = request
        let mappedPrimaryIDs = Set(mappingResult.datasource.map(\.primary))
        let liveAnchor = captureArchiveEngineBoundaryAnchor(
            direction: request.direction
        ).flatMap {
            mappedPrimaryIDs.contains($0.primary) ? $0 : nil
        }
        let retainedAnchor = request.anchor.flatMap {
            mappedPrimaryIDs.contains($0.primary) ? $0 : nil
        }
        let restoreAnchor = liveAnchor ?? retainedAnchor
        let applyPlan = ChatHistoryPageApplyPolicy.plan(
            direction: request.direction,
            hasCapturedAnchor: restoreAnchor != nil
        )
        let usesRecoverySkeleton =
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryRecoverySkeleton(
                for: request.locator,
                hasUsableAnchor: restoreAnchor != nil,
                hasCommittedContent: datasource.contains { !$0.isFakeMessage }
            )
        if usesRecoverySkeleton {
            setArchiveLoading(false)
            setSkeletonVisible(true)
            setDatasourceLoadingEnabled(false)
        }
        syncCurrentPage(with: ChatDatasetWindow(
            minIndex: 0,
            maxIndex: candidate.items.count
        ))

        let commitReceipt = ChatTimelineBoundaryCommitReceipt()

        applyChatDatasource(
            mappingResult.datasource,
            mode: .fullReload(keepOffset: applyPlan.keepOffset),
            animated: false,
            invalidateLayout: false,
            preparedLayouts: mappingResult.layoutSnapshot,
            suppressDefaultBottomScroll: true,
            applyCategory: applyPlan.applyCategory,
            anchorRestorePhase: applyPlan.restorePhase,
            anchorPrimary: restoreAnchor?.primary,
            restoreAnchor: restoreAnchor,
            presentationOwner: .archiveEngine,
            presentationCommitMode: .atomicInitialFrame,
            archiveUpdate: mappingResult.archiveUpdate,
            transactionCommitAuthorization: { [weak self, weak session] in
                guard let self, let session,
                      let current = self.timelineBoundaryRequest else {
                    return false
                }
                guard current.id == requestID &&
                    current.scope == request.scope &&
                    self.timelineSession === session &&
                    self.archiveWindowApplyGeneration == request.applyGeneration &&
                    self.datasetMappingGeneration == mappingJob.generation &&
                    !mappingJob.token.isCancelled &&
                    session.verifiedScope == request.scope &&
                    self.committedTimelineScope(
                        matching: request.scope,
                        allowingLocalPresentationID: request.id,
                        allowsPendingLiveEdgeAdmission: true
                    ) == request.scope else {
                    return false
                }
                if let committed = commitReceipt.snapshot {
                    return session.snapshot.generation == committed.generation
                }
                guard session.snapshot.generation == base.generation else {
                    return false
                }
                guard case .local(let committed) =
                        session.commitPreparedVerifiedLocalBoundary(prepared),
                      committed.items.map(\.primary) == candidate.items.map(\.primary),
                      committed.state == candidate.state else {
                    return false
                }
                commitReceipt.snapshot = committed
                return true
            },
            transactionCompletion: { [weak self, weak session] result in
                guard let self, let session else { return }
                self.handlePreparedTimelineBoundaryApplyResult(
                    result,
                    candidate: candidate,
                    prepared: prepared,
                    commitReceipt: commitReceipt,
                    mappingResult: mappingResult,
                    mappingJob: mappingJob,
                    requestID: requestID,
                    base: base,
                    originalResidentWindow: originalResidentWindow,
                    session: session
                )
            },
            completion: { [weak self, weak session] in
                guard let self, let session else { return }
                guard let current = self.timelineBoundaryRequest,
                      current.id == requestID,
                      self.timelineSession === session,
                      let committed = commitReceipt.snapshot,
                      session.snapshot.generation == committed.generation,
                      session.verifiedScope == current.scope,
                      self.committedTimelineScope(
                        matching: current.scope,
                        allowingLocalPresentationID: current.id,
                        allowsPendingLiveEdgeAdmission: true
                      ) == current.scope else {
                    if let committed = commitReceipt.snapshot,
                       session.snapshot.generation == committed.generation {
                        _ = session.commitPresentationSnapshot(base)
                        self.syncCurrentPage(with: originalResidentWindow)
                    }
                    let failure: ChatTimelineLocalBoundaryFailure
                    if self.archiveWindowApplyGeneration !=
                        request.applyGeneration ||
                        self.archiveWindowIntent?.id !=
                            request.owningPresentationIntentID {
                        failure = .connectionOrTargetReplaced
                    } else if session.verifiedScope == request.scope {
                        failure = .sessionGenerationChanged
                    } else {
                        failure = .invalidProof
                    }
                    self.handleTimelineBoundaryLocalFailure(
                        requestID: requestID,
                        session: session,
                        failure: failure
                    )
                    return
                }
                self.archiveWindowAtomicApplyRetryWorkItem?.cancel()
                self.archiveWindowAtomicApplyRetryWorkItem = nil
                self.archiveWindowAtomicApplyRetryCount = 0
                self.timelineBoundaryRequest = nil
                self.finishCommittedTimelineLocalPresentation(
                    id: current.id
                )
                ArchiveEngineObservability.event(
                    .uikitApply,
                    value: committed.items.count
                )
                self.setSkeletonVisible(false)
                if current.isVisible {
                    self.completeArchiveBoundaryLoadingIndicator(
                        for: current.locator
                    )
                    self.endArchiveInteractiveCriticalSection()
                }
                self.setDatasourceLoadingEnabled(true)
                if self.pendingOpenMessageRequest != nil {
                    self.performPendingOpenMessageRequestIfNeeded()
                }
                if committed.state.isResidentAtLiveTail {
                    self.drainPendingLocalOutgoingAdmissions()
                }
                self.drainTimelinePresentationLanesAfterAnchorTerminal()
            }
        )
    }

    private func handlePreparedTimelineBoundaryApplyResult(
        _ result: ChatViewportTransactionResult,
        candidate: ChatTimelineSnapshot,
        prepared: ChatTimelinePreparedVerifiedBoundaryPage,
        commitReceipt: ChatTimelineBoundaryCommitReceipt,
        mappingResult: ChatDatasourceMappingResult,
        mappingJob: (
            generation: Int,
            token: ChatDatasetMappingCancellationToken
        ),
        requestID: UUID,
        base: ChatTimelineSessionSnapshot,
        originalResidentWindow: ChatDatasetWindow,
        session: ChatTimelineSession
    ) {
        guard case .failed(let failure, _) = result else { return }

        if let committed = commitReceipt.snapshot,
           session.snapshot.generation == committed.generation {
            _ = session.commitPresentationSnapshot(base)
            syncCurrentPage(with: originalResidentWindow)
        }

        guard let request = timelineBoundaryRequest,
              request.id == requestID,
              timelineSession === session else { return }
        if commitReceipt.snapshot == nil,
           ChatArchiveWindowPresentationPolicy.shouldRetryAtomicApply(
            failure: failure,
            completedRetryCount: archiveWindowAtomicApplyRetryCount
        ) {
            archiveWindowAtomicApplyRetryCount += 1
            schedulePreparedTimelineBoundaryApplyRetry(
                candidate: candidate,
                prepared: prepared,
                mappingResult: mappingResult,
                mappingJob: mappingJob,
                requestID: requestID,
                base: base,
                originalResidentWindow: originalResidentWindow,
                session: session,
                remainingMotionChecks: 20
            )
            return
        }
        syncCurrentPage(with: originalResidentWindow)
        let localFailure: ChatTimelineLocalBoundaryFailure
        if datasetMappingGeneration != mappingJob.generation ||
            mappingJob.token.isCancelled || mappingResult.wasCancelled {
            localFailure = .mappingCancelled
        } else if archiveWindowApplyGeneration != request.applyGeneration ||
                    archiveWindowIntent?.id !=
                        request.owningPresentationIntentID {
            localFailure = .connectionOrTargetReplaced
        } else if session.verifiedScope == request.scope,
                  session.snapshot.generation != base.generation {
            localFailure = .sessionGenerationChanged
        } else if session.verifiedScope != request.scope {
            localFailure = .invalidProof
        } else {
            switch failure {
            case .superseded:
                localFailure = .atomicApplySuperseded
            case .targetMissing, .alignmentUnresolved:
                localFailure = .transientAtomicApplyFailure
            }
        }
        handleTimelineBoundaryLocalFailure(
            requestID: requestID,
            session: session,
            failure: localFailure
        )
    }

    private func schedulePreparedTimelineBoundaryApplyRetry(
        candidate: ChatTimelineSnapshot,
        prepared: ChatTimelinePreparedVerifiedBoundaryPage,
        mappingResult: ChatDatasourceMappingResult,
        mappingJob: (
            generation: Int,
            token: ChatDatasetMappingCancellationToken
        ),
        requestID: UUID,
        base: ChatTimelineSessionSnapshot,
        originalResidentWindow: ChatDatasetWindow,
        session: ChatTimelineSession,
        remainingMotionChecks: Int
    ) {
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session,
                  self.timelineSession === session,
                  self.timelineBoundaryRequest?.id == requestID else {
                return
            }
            if self.currentScrollMotionState() != .resting,
               remainingMotionChecks > 0 {
                self.schedulePreparedTimelineBoundaryApplyRetry(
                    candidate: candidate,
                    prepared: prepared,
                    mappingResult: mappingResult,
                    mappingJob: mappingJob,
                    requestID: requestID,
                    base: base,
                    originalResidentWindow: originalResidentWindow,
                    session: session,
                    remainingMotionChecks: remainingMotionChecks - 1
                )
                return
            }
            self.archiveWindowAtomicApplyRetryWorkItem = nil
            self.applyPreparedTimelineBoundary(
                candidate,
                prepared: prepared,
                mappingResult: mappingResult,
                mappingJob: mappingJob,
                requestID: requestID,
                base: base,
                originalResidentWindow: originalResidentWindow,
                session: session
            )
        }
        archiveWindowAtomicApplyRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    private func submitArchiveEngineBoundaryExpansion(
        direction: ChatHistoryPageDirection,
        scope: ChatTimelineVerifiedScope,
        requestID: UUID
    ) {
        assert(Thread.isMainThread)
        guard var request = timelineBoundaryRequest,
              request.id == requestID,
              request.direction == direction,
              request.scope == scope,
              let session = timelineSession else {
            return
        }
        guard session.verifiedScope == scope else {
            handleTimelineBoundaryLocalFailure(
                requestID: requestID,
                session: session,
                failure: .invalidProof
            )
            return
        }
        guard let account = AccountManager.shared.find(for: owner) else {
            handleTimelineBoundaryLocalFailure(
                requestID: requestID,
                session: session,
                failure: .connectionOrTargetReplaced
            )
            return
        }

        let locator: ArchiveWindowLocator
        let contextBefore: Int
        let contextAfter: Int
        let residentCount = session.snapshot.items.count
        switch direction {
        case .older:
            locator = .older(before: scope.oldest)
            contextBefore = ArchivePageSizing.history
            contextAfter = min(residentCount, ArchivePageSizing.initial)
        case .newer:
            locator = .newer(after: scope.newest)
            contextBefore = min(residentCount, ArchivePageSizing.initial)
            contextAfter = ArchivePageSizing.history
        }
        guard locator == request.locator else {
            handleTimelineBoundaryLocalFailure(
                requestID: requestID,
                session: session,
                failure: .invalidProof
            )
            return
        }
        request.phase = .waitingRemote
        timelineBoundaryRequest = request
        if let anchor = request.anchor {
            archiveWindowBoundaryPresentationAnchor = ChatArchiveBoundaryPresentationAnchor(
                locator: locator,
                direction: direction,
                anchor: anchor
            )
        }
        let intent = ArchiveWindowIntent(
            id: request.id,
            conversation: archiveEngineConversationKey,
            locator: locator,
            contextBefore: contextBefore,
            contextAfter: contextAfter,
            priority: request.isVisible ? .visibleIntegrity : .nearEdgePrefetch
        )
        request.remoteIntentID = intent.id
        request.remoteTerminal = nil
        request.didWinUIKitApply = false
        timelineBoundaryRequest = request
        archiveWindowIntent = intent
        finishCommittedTimelineLocalPresentation(id: request.id)
        Task { await account.archiveEngine.submit(intent) }
    }

    private func promoteTimelineBoundaryRemoteRequestIfNeeded(
        _ request: ChatTimelineBoundaryRequestContext
    ) {
        guard request.phase == .waitingRemote,
              let account = AccountManager.shared.find(for: owner),
              let currentIntent = archiveWindowIntent,
              currentIntent.locator == request.locator,
              currentIntent.priority < .visibleIntegrity else {
            return
        }
        let promoted = ArchiveWindowIntent(
            id: currentIntent.id,
            conversation: currentIntent.conversation,
            locator: currentIntent.locator,
            contextBefore: currentIntent.contextBefore,
            contextAfter: currentIntent.contextAfter,
            priority: .visibleIntegrity
        )
        archiveWindowIntent = promoted
        Task { await account.archiveEngine.submit(promoted) }
    }

    private func finishTimelineBoundaryRequest(requestID: UUID) {
        guard let request = timelineBoundaryRequest,
              request.id == requestID else {
            return
        }
        timelineBoundaryRequest = nil
        finishCommittedTimelineLocalPresentation(id: request.id)
        if request.isVisible {
            completeArchiveBoundaryLoadingIndicator(for: request.locator)
            endArchiveInteractiveCriticalSection()
        }
        if pendingOpenMessageRequest != nil {
            performPendingOpenMessageRequestIfNeeded()
        }
        drainTimelinePresentationLanesAfterAnchorTerminal()
    }

    private func classifyTimelineBoundaryInvalidProof(
        requestID: UUID,
        session: ChatTimelineSession
    ) -> ChatTimelineLocalBoundaryFailure {
        guard let request = timelineBoundaryRequest,
              request.id == requestID,
              timelineSession === session,
              archiveWindowApplyGeneration == request.applyGeneration,
              archiveWindowIntent?.id == request.owningPresentationIntentID else {
            return .connectionOrTargetReplaced
        }
        // A prepared page is session-generation scoped. Read-boundary and
        // resident observation updates may consume that preparation without
        // revoking the immutable archive proof, so they are locally retryable.
        return session.verifiedScope == request.scope
            ? .sessionGenerationChanged
            : .invalidProof
    }

    private func retainsCurrentTimelineBoundaryProof(
        _ request: ChatTimelineBoundaryRequestContext,
        session: ChatTimelineSession
    ) -> Bool {
        guard timelineSession === session,
              timelineBoundaryRequest?.id == request.id,
              archiveWindowApplyGeneration == request.applyGeneration,
              archiveWindowIntent?.id == request.owningPresentationIntentID,
              session.verifiedScope == request.scope else {
            return false
        }
        // Local recovery must assess the proof, not temporary UIKit overlay
        // state. A recovery skeleton or local-presentation token must not turn
        // an otherwise verified scope into a remote `.latest` reset.
        return ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
            state: archiveWindowState,
            committedCoverageGeneration:
                archiveWindowCommittedCoverageGeneration,
            sessionScope: request.scope,
            requiredScope: request.scope,
            conversationKey: chatTimelineConversationKey,
            isShowingSkeleton: false,
            hasPendingPresentation: false
        )
    }

    private func handleTimelineBoundaryLocalFailure(
        requestID: UUID,
        session: ChatTimelineSession,
        failure: ChatTimelineLocalBoundaryFailure
    ) {
        guard let request = timelineBoundaryRequest,
              request.id == requestID,
              timelineSession === session else {
            return
        }
        let disposition = ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
            for: failure,
            isVisible: request.isVisible,
            retainsVerifiedProof: retainsCurrentTimelineBoundaryProof(
                request,
                session: session
            ),
            completedRetryCount: request.localRecoveryAttempt
        )
        switch disposition {
        case .retryLocal:
            retryTimelineBoundaryLocally(request, session: session)
        case .dropSilent:
            dropSilentTimelineBoundaryRequest(request, session: session)
        case .failClosed:
            failTimelineBoundaryClosed(
                requestID: requestID,
                session: session
            )
        }
    }

    private func clearTimelineBoundaryLocalWork(
        _ request: ChatTimelineBoundaryRequestContext
    ) {
        guard timelineBoundaryRequest?.id == request.id else { return }
        timelineBoundaryRequest = nil
        finishCommittedTimelineLocalPresentation(id: request.id)
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount = 0
        cancelDatasetMappingJobs()
    }

    private func retryTimelineBoundaryLocally(
        _ request: ChatTimelineBoundaryRequestContext,
        session: ChatTimelineSession
    ) {
        guard timelineSession === session,
              timelineBoundaryRequest?.id == request.id else {
            return
        }
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount = 0
        cancelDatasetMappingJobs()
        finishCommittedTimelineLocalPresentation(id: request.id)

        let base = session.snapshot
        var restarted = request
        restarted.baseGeneration = base.generation
        restarted.phase = .preparingLocal
        restarted.localRecoveryAttempt = request.localRecoveryAttempt < Int.max
            ? max(0, request.localRecoveryAttempt) + 1
            : Int.max
        restarted.allowsArchiveExpansion = false
        restarted.remoteIntentID = nil
        restarted.remoteTerminal = nil
        restarted.didWinUIKitApply = false
        let retryDelay = ChatTimelineLocalBoundaryRecoveryPolicy.retryDelay(
            forAttempt: restarted.localRecoveryAttempt
        )
        guard beginCommittedTimelineLocalPresentation(
            ChatCommittedTimelineLocalPresentationToken(
                id: restarted.id,
                purpose: .boundary,
                scope: restarted.scope,
                sessionGeneration: base.generation,
                applyGeneration: restarted.applyGeneration
            )
        ) else {
            dropSilentTimelineBoundaryRequest(request, session: session)
            return
        }
        timelineBoundaryRequest = restarted
        setSkeletonVisible(false)
        setDatasourceLoadingEnabled(true)
        let workItem = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session,
                  self.timelineSession === session,
                  let current = self.timelineBoundaryRequest,
                  current.id == restarted.id,
                  current.scope == restarted.scope,
                  current.phase == .preparingLocal,
                  current.baseGeneration == base.generation,
                  current.localRecoveryAttempt ==
                    restarted.localRecoveryAttempt,
                  current.allowsArchiveExpansion == false,
                  self.archiveWindowApplyGeneration ==
                    restarted.applyGeneration else {
                return
            }
            self.archiveWindowAtomicApplyRetryWorkItem = nil
            let disposition = session.prepareVerifiedLocalBoundary(
                restarted.direction,
                expectedGeneration: base.generation
            ) { [weak self, weak session] result in
                guard let self, let session else { return }
                self.receiveTimelineBoundaryPreparation(
                    result,
                    requestID: restarted.id,
                    base: base,
                    session: session
                )
            }
            if disposition == .rejectedStale {
                self.handleTimelineBoundaryLocalFailure(
                    requestID: restarted.id,
                    session: session,
                    failure: .sessionGenerationChanged
                )
            }
        }
        archiveWindowAtomicApplyRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + retryDelay,
            execute: workItem
        )
    }

    private func dropSilentTimelineBoundaryRequest(
        _ request: ChatTimelineBoundaryRequestContext,
        session: ChatTimelineSession
    ) {
        guard timelineSession === session,
              timelineBoundaryRequest?.id == request.id else {
            return
        }
        clearTimelineBoundaryLocalWork(request)
        setArchiveLoading(false)
        setSkeletonVisible(false)
        setDatasourceLoadingEnabled(true)
        if request.isVisible {
            completeArchiveBoundaryLoadingIndicator(for: request.locator)
            endArchiveInteractiveCriticalSection()
        }
        if pendingOpenMessageRequest != nil {
            performPendingOpenMessageRequestIfNeeded()
        }
        drainTimelinePresentationLanesAfterAnchorTerminal()
    }

    private func hasNewerTimelineBoundaryPresentationOwner(
        _ request: ChatTimelineBoundaryRequestContext
    ) -> Bool {
        archiveWindowApplyGeneration != request.applyGeneration ||
            archiveWindowIntent?.id != request.owningPresentationIntentID
    }

    private func failTimelineBoundaryClosed(
        requestID: UUID,
        session: ChatTimelineSession
    ) {
        guard let request = timelineBoundaryRequest,
              request.id == requestID,
              timelineSession === session else {
            return
        }
        // A target or reconnect intent that already advanced the presentation
        // generation owns its skeleton and retry semantics. The stale local
        // boundary must not replace it with an unrelated `.latest` request.
        if hasNewerTimelineBoundaryPresentationOwner(request) {
            timelineBoundaryRequest = nil
            finishCommittedTimelineLocalPresentation(id: request.id)
            return
        }
        clearTimelineBoundaryLocalWork(request)
        if request.isVisible {
            completeArchiveBoundaryLoadingIndicator(for: request.locator)
            endArchiveInteractiveCriticalSection()
        }
        archiveWindowApplyGeneration &+= 1
        invalidateArchiveEngineVerifiedScope()
        archiveWindowCommittedCoverageGeneration = nil
        archiveWindowPendingSnapshot = nil
        archiveWindowPendingLiveEdgeAdmission = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        archiveWindowBoundaryPresentationAnchor = nil
        archiveWindowState = .skeleton(
            reason: .staleFingerprint,
            target: archiveWindowIntent?.locator ?? request.locator
        )
        setArchiveLoading(false)
        setSkeletonVisible(true)
        setDatasourceLoadingEnabled(false)
        _ = commitArchiveEngineOpeningSkeletonSynchronously()
    }

    private func makeInitialArchiveWindowIntent() -> ArchiveWindowIntent {
        let conversation = archiveEngineConversationKey
        if let request = pendingOpenMessageRequest,
           request.owner == owner,
           request.chatJid == jid,
           request.conversationType == conversationType {
            if let locator = resolvedArchiveLocator(for: request) {
                return ArchiveWindowIntent(
                    conversation: conversation,
                    locator: locator,
                    contextBefore: ArchivePageSizing.anchorBefore,
                    contextAfter: ArchivePageSizing.anchorAfter,
                    priority: .target
                )
            }
        }

        return ArchiveWindowIntent(
            conversation: conversation,
            locator: .latest,
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: .visibleIntegrity
        )
    }

    private func receiveArchiveLiveEdgeAdmission(
        _ admission: ArchiveLiveEdgeAdmission
    ) {
        assert(Thread.isMainThread)
        guard archiveLiveEdgeAdmissionTask != nil,
              ChatArchiveLiveEdgePresentationPolicy.shouldAccept(
                admission,
                currentIntent: archiveWindowIntent,
                currentScope: timelineSession?.verifiedScope,
                currentState: archiveWindowState
              ) else {
            return
        }
        if let pending = archiveWindowPendingLiveEdgeAdmission {
            guard pending.latestWindow.freshnessToken.fingerprint ==
                    admission.latestWindow.freshnessToken.fingerprint,
                  admission.latestWindow.coverageGeneration >
                    pending.latestWindow.coverageGeneration else {
                return
            }
        }
        archiveWindowPendingLiveEdgeAdmission = admission
        archiveWindowLiveEdgeReprepareCount = 0
        drainPendingArchiveLiveEdgeAdmission()
    }

    private func receiveLiveIncomingAdmission(_ admission: ChatTimelineLiveIncomingAdmission) {
        guard archiveLiveIncomingAdmissionTask != nil,
              admission.conversation == archiveEngineConversationKey,
              let generation = admission.connectionGeneration else { return }
        if archivePendingLiveIncomingConnectionGeneration != generation {
            archivePendingLiveIncomingPrimaryIDs.removeAll()
            archivePendingLiveIncomingConnectionGeneration = generation
        }
        let known = Set(archivePendingLiveIncomingPrimaryIDs)
        archivePendingLiveIncomingPrimaryIDs = Array((archivePendingLiveIncomingPrimaryIDs +
            admission.primaryIDs.filter { !known.contains($0) }).suffix(600))
        drainPendingLiveIncomingAdmissions()
    }

    internal func drainPendingLiveIncomingAdmissions() {
        guard archiveLiveIncomingAdmissionTask != nil,
              !archivePendingLiveIncomingPrimaryIDs.isEmpty,
              archiveLiveIncomingAdmissionInFlightID == nil,
              let session = timelineSession,
              archiveWindowCommittedCoverageGeneration != nil,
              archiveWindowPendingSnapshot == nil,
              archiveWindowPendingLiveEdgeAdmission == nil,
              archiveWindowLiveEdgeApplyGeneration == nil,
              archiveWindowAuthoritativeEmptyApplyGeneration == nil,
              archiveWindowAtomicApplyRetryWorkItem == nil,
              timelineBoundaryRequest == nil,
              committedTimelineLocalPresentationToken == nil,
              proofScopedLocalTargetRequest == nil,
              !anchorTransactionGate.snapshot.positioningStarted,
              !showSkeletonObserver.value else { return }
        let base = session.snapshot
        let sessionGeneration = session.verifiedScope?.connectionGeneration ??
            base.authoritativeEmptyLiveTailAuthority?.connectionGeneration
        guard let generation = archivePendingLiveIncomingConnectionGeneration,
              sessionGeneration == generation else { return }
        let canAppendWithoutTrimming = base.items.count + archivePendingLiveIncomingPrimaryIDs.count <=
            base.residentHardLimit
        guard base.state.isResidentAtLiveTail,
              canAppendWithoutTrimming || (isViewLoaded && isNearBottom()) else {
            if !shouldShowScrollDownButton.value { shouldShowScrollDownButton.accept(true) }
            return
        }
        let admission = ChatTimelineLiveIncomingAdmission(
            conversation: archiveEngineConversationKey,
            primaryIDs: archivePendingLiveIncomingPrimaryIDs,
            connectionGeneration: generation
        )
        let admissionID = UUID()
        archiveLiveIncomingAdmissionInFlightID = admissionID
        archiveLocalOutgoingAdmissionQueue.async { [weak self, weak session] in
            let admittedSnapshot = session?.admitLiveIncoming(admission)
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, self.archiveLiveIncomingAdmissionInFlightID == admissionID else { return }
                self.archiveLiveIncomingAdmissionInFlightID = nil
                guard let session, self.timelineSession === session,
                      self.archivePendingLiveIncomingConnectionGeneration == generation,
                      let admittedSnapshot else { return }
                let materialized = Set(admittedSnapshot.items.map(\.primary))
                let oldCount = self.archivePendingLiveIncomingPrimaryIDs.count
                self.archivePendingLiveIncomingPrimaryIDs.removeAll { materialized.contains($0) }
                // Retry after progress; missing rows remain queued for the next
                // store change or live-tail scroll, without a zero-progress loop.
                if self.archivePendingLiveIncomingPrimaryIDs.count < oldCount {
                    self.drainPendingLiveIncomingAdmissions()
                }
            }
        }
    }

    internal func receiveLocalOutgoingAdmission(
        _ admission: ChatTimelineLocalOutgoingAdmission
    ) {
        assert(Thread.isMainThread)
        guard archiveLocalOutgoingAdmissionTask != nil,
              admission.conversation == archiveEngineConversationKey else {
            return
        }
        archivePendingLocalOutgoingAdmissions[admission.primaryID] = admission
        drainPendingLocalOutgoingAdmissions()
    }

    internal func drainPendingLocalOutgoingAdmissions() {
        assert(Thread.isMainThread)
        guard archiveLocalOutgoingAdmissionTask != nil,
              let session = timelineSession,
              session.verifiedScope?.reachesLiveEdge == true ||
                session.snapshot.authoritativeEmptyLiveTailAuthority != nil else {
            return
        }
        let isAtLiveTail = session.snapshot.state.isResidentAtLiveTail
        let pending = archivePendingLocalOutgoingAdmissions.values.filter { admission in
            guard !archiveLocalOutgoingAdmissionInFlightPrimaryIDs.contains(admission.primaryID) else {
                return false
            }
            if admission.source != .localSend {
                return isAtLiveTail
            }
            return true
        }
        for admission in pending {
            archiveLocalOutgoingAdmissionInFlightPrimaryIDs.insert(
                admission.primaryID
            )
            archiveLocalOutgoingAdmissionQueue.async {
                [weak self, weak session] in
                guard let self, let session else { return }
                let attemptedGeneration = session.snapshot.generation
                let admitted = session.admitLocalOutgoing(admission)
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session else { return }
                    self.archiveLocalOutgoingAdmissionInFlightPrimaryIDs.remove(
                        admission.primaryID
                    )
                    guard self.timelineSession === session,
                          self.archiveLocalOutgoingAdmissionTask != nil else {
                        return
                    }
                    if admitted != nil {
                        self.archivePendingLocalOutgoingAdmissions.removeValue(
                            forKey: admission.primaryID
                        )
                    } else if admission.source != .localSend,
                              session.snapshot.generation != attemptedGeneration,
                              session.snapshot.state.isResidentAtLiveTail {
                        self.drainPendingLocalOutgoingAdmissions()
                    }
                }
            }
        }
    }

    private func drainPendingArchiveLiveEdgeAdmission() {
        assert(Thread.isMainThread)
        guard !anchorTransactionGate.snapshot.positioningStarted,
              archiveWindowLiveEdgeApplyGeneration == nil,
              committedTimelineLocalPresentationToken == nil,
              proofScopedLocalTargetRequest == nil,
              let admission = archiveWindowPendingLiveEdgeAdmission,
              let session = timelineSession else {
            return
        }
        guard ChatArchiveLiveEdgePresentationPolicy.shouldAccept(
            admission,
            currentIntent: archiveWindowIntent,
            currentScope: session.verifiedScope,
            currentState: archiveWindowState
        ) else {
            archiveWindowPendingLiveEdgeAdmission = nil
            return
        }
        guard
              archiveWindowPendingSnapshot == nil,
              archiveWindowAtomicApplyRetryWorkItem == nil,
              timelineBoundaryRequest == nil,
              !showSkeletonObserver.value else {
            return
        }

        let applyGeneration = archiveWindowApplyGeneration
        if deferArchiveEnginePresentationIfTimelineStoreApplyActive(
            applyGeneration: applyGeneration,
            work: { [weak self] in
                self?.drainPendingArchiveLiveEdgeAdmission()
            }
        ) {
            return
        }
        archiveWindowLiveEdgeApplyGeneration = applyGeneration
        let base = session.snapshot
        let previousScope = session.verifiedScope
        let mappingJob = beginDatasetMappingJob()
        let mappingContext = captureArchivePageContext()

        datasetMappingQueue.async { [weak self, weak session] in
            guard let self, let session,
                  !mappingJob.token.isCancelled,
                  let prepared = session.prepareArchiveLiveEdgeAdmission(
                    admission
                  ),
                  let candidate = session.inspectPreparedArchiveLiveEdgeAdmission(
                    prepared
                  ) else {
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session else { return }
                    self.finishRejectedArchiveLiveEdgeAdmission(
                        admission,
                        applyGeneration: applyGeneration,
                        session: session
                    )
                }
                return
            }

            switch candidate.mode {
            case .proofOnly:
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session else { return }
                    self.commitProofOnlyArchiveLiveEdgeAdmission(
                        admission,
                        prepared: prepared,
                        applyGeneration: applyGeneration,
                        mappingJob: mappingJob,
                        session: session
                    )
                }
            case .residentNewer:
                let mappingResult = self.mapDataset(
                    dataset: candidate.snapshot.items,
                    context: mappingContext,
                    cancellationToken: mappingJob.token
                )
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session else { return }
                    self.applyResidentArchiveLiveEdgeAdmission(
                        admission,
                        candidate: candidate.snapshot,
                        prepared: prepared,
                        mappingResult: mappingResult,
                        mappingJob: mappingJob,
                        applyGeneration: applyGeneration,
                        base: base,
                        previousScope: previousScope,
                        session: session
                    )
                }
            }
        }
    }

    private func isCurrentArchiveLiveEdgeAdmission(
        _ admission: ArchiveLiveEdgeAdmission,
        applyGeneration: UInt64,
        mappingJob: (
            generation: Int,
            token: ChatDatasetMappingCancellationToken
        ),
        session: ChatTimelineSession
    ) -> Bool {
        timelineSession === session &&
            archiveLiveEdgeAdmissionTask != nil &&
            archiveWindowLiveEdgeApplyGeneration == applyGeneration &&
            archiveWindowPendingLiveEdgeAdmission == admission &&
            archiveWindowApplyGeneration == applyGeneration &&
            archiveWindowPendingSnapshot == nil &&
            timelineBoundaryRequest == nil &&
            datasetMappingGeneration == mappingJob.generation &&
            !mappingJob.token.isCancelled &&
            ChatArchiveLiveEdgePresentationPolicy.shouldAccept(
                admission,
                currentIntent: archiveWindowIntent,
                currentScope: session.verifiedScope,
                currentState: archiveWindowState
            )
    }

    private func commitProofOnlyArchiveLiveEdgeAdmission(
        _ admission: ArchiveLiveEdgeAdmission,
        prepared: ChatTimelinePreparedLiveEdgeAdmission,
        applyGeneration: UInt64,
        mappingJob: (
            generation: Int,
            token: ChatDatasetMappingCancellationToken
        ),
        session: ChatTimelineSession
    ) {
        assert(Thread.isMainThread)
        guard isCurrentArchiveLiveEdgeAdmission(
            admission,
            applyGeneration: applyGeneration,
            mappingJob: mappingJob,
            session: session
        ), let committed = session.commitPreparedArchiveLiveEdgeAdmission(
            prepared
        ), committed.mode == .proofOnly else {
            finishRejectedArchiveLiveEdgeAdmission(
                admission,
                applyGeneration: applyGeneration,
                session: session
            )
            return
        }
        finishCommittedArchiveLiveEdgeAdmission(
            admission,
            committed: committed,
            session: session
        )
    }

    private func applyResidentArchiveLiveEdgeAdmission(
        _ admission: ArchiveLiveEdgeAdmission,
        candidate: ChatTimelineSnapshot,
        prepared: ChatTimelinePreparedLiveEdgeAdmission,
        mappingResult: ChatDatasourceMappingResult,
        mappingJob: (
            generation: Int,
            token: ChatDatasetMappingCancellationToken
        ),
        applyGeneration: UInt64,
        base: ChatTimelineSessionSnapshot,
        previousScope: ChatTimelineVerifiedScope?,
        session: ChatTimelineSession
    ) {
        assert(Thread.isMainThread)
        guard !mappingResult.wasCancelled,
              isCurrentArchiveLiveEdgeAdmission(
                admission,
                applyGeneration: applyGeneration,
                mappingJob: mappingJob,
                session: session
              ),
              session.inspectPreparedArchiveLiveEdgeAdmission(prepared) != nil,
              session.verifiedScope == previousScope else {
            finishRejectedArchiveLiveEdgeAdmission(
                admission,
                applyGeneration: applyGeneration,
                session: session
            )
            return
        }

        let commitReceipt = ChatTimelineLiveEdgeCommitReceipt()
        applyChatDatasource(
            mappingResult.datasource,
            mode: .targetedDiff,
            animated: false,
            invalidateLayout: false,
            preparedLayouts: mappingResult.layoutSnapshot,
            suppressDefaultBottomScroll: true,
            presentationOwner: .archiveEngine,
            presentationCommitMode: .atomicInitialFrame,
            archiveUpdate: mappingResult.archiveUpdate,
            transactionCommitAuthorization: { [weak self, weak session] in
                guard let self, let session,
                      self.isCurrentArchiveLiveEdgeAdmission(
                        admission,
                        applyGeneration: applyGeneration,
                        mappingJob: mappingJob,
                        session: session
                      ) else {
                    return false
                }
                if let committed = commitReceipt.result {
                    return session.snapshot.generation ==
                        committed.snapshot.generation
                }
                guard session.verifiedScope == previousScope else {
                    return false
                }
                let rollbackSnapshot = session.snapshot
                guard let committed =
                    session.commitPreparedArchiveLiveEdgeAdmission(prepared),
                      committed.mode == .residentNewer,
                      committed.snapshot.items.map(\.primary) ==
                        candidate.items.map(\.primary),
                      committed.snapshot.state == candidate.state else {
                    return false
                }
                commitReceipt.rollbackSnapshot = rollbackSnapshot
                commitReceipt.result = committed
                return true
            },
            transactionCompletion: { [weak self, weak session] result in
                guard case .failed = result,
                      let self,
                      let session else {
                    return
                }
                if let committed = commitReceipt.result,
                   session.snapshot.generation == committed.snapshot.generation {
                    _ = session.restorePresentationSnapshot(
                        commitReceipt.rollbackSnapshot ?? base,
                        verifiedScope: previousScope
                    )
                }
                self.finishRejectedArchiveLiveEdgeAdmission(
                    admission,
                    applyGeneration: applyGeneration,
                    session: session
                )
            },
            completion: { [weak self, weak session] in
                guard let self, let session else { return }
                guard let committed = commitReceipt.result,
                      session.snapshot.generation ==
                        committed.snapshot.generation,
                      self.isCurrentArchiveLiveEdgeAdmission(
                        admission,
                        applyGeneration: applyGeneration,
                        mappingJob: mappingJob,
                        session: session
                      ) else {
                    self.finishRejectedArchiveLiveEdgeAdmission(
                        admission,
                        applyGeneration: applyGeneration,
                        session: session
                    )
                    return
                }
                self.finishCommittedArchiveLiveEdgeAdmission(
                    admission,
                    committed: committed,
                    session: session
                )
            }
        )
    }

    internal func finishCommittedArchiveLiveEdgeAdmission(
        _ admission: ArchiveLiveEdgeAdmission,
        committed: ChatTimelineCommittedLiveEdgeAdmission,
        session: ChatTimelineSession
    ) {
        assert(Thread.isMainThread)
        let committedSnapshot = committed.snapshot
        guard timelineSession === session,
              session.snapshot.generation == committedSnapshot.generation,
              session.verifiedScope?.coverageGeneration ==
                admission.latestWindow.coverageGeneration,
              archiveWindowPendingLiveEdgeAdmission == admission,
              let intent = archiveWindowIntent,
              ChatArchiveLiveEdgePresentationPolicy.shouldAccept(
                admission,
                currentIntent: intent,
                currentScope: session.verifiedScope,
                currentState: archiveWindowState
              ) else {
            return
        }
        archiveWindowCommittedCoverageGeneration =
            admission.latestWindow.coverageGeneration
        archiveWindowPendingLiveEdgeAdmission = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        archiveWindowLiveEdgeReprepareCount = 0
        if committed.shouldExposeNewMessageBadge,
           !shouldShowScrollDownButton.value {
            shouldShowScrollDownButton.accept(true)
        }
        syncCurrentPage(with: ChatDatasetWindow(
            minIndex: 0,
            maxIndex: committedSnapshot.items.count
        ))
        retainArchiveHistoryVisibleMessages()
        if let state = archiveWindowState,
           case .authoritativeEmpty = state {
            setSkeletonVisible(false)
        }
        if pendingOpenMessageRequest != nil {
            performPendingOpenMessageRequestIfNeeded()
        }
        drainTimelinePresentationLanesAfterAnchorTerminal()
    }

    private func finishRejectedArchiveLiveEdgeAdmission(
        _ admission: ArchiveLiveEdgeAdmission,
        applyGeneration: UInt64,
        session: ChatTimelineSession
    ) {
        assert(Thread.isMainThread)
        guard timelineSession === session else { return }
        guard archiveWindowLiveEdgeApplyGeneration == applyGeneration else {
            return
        }
        archiveWindowLiveEdgeApplyGeneration = nil
        let remainsCurrent = archiveWindowApplyGeneration == applyGeneration &&
            archiveWindowPendingLiveEdgeAdmission == admission &&
            archiveLiveEdgeAdmissionTask != nil &&
            ChatArchiveLiveEdgePresentationPolicy.shouldAccept(
                admission,
                currentIntent: archiveWindowIntent,
                currentScope: session.verifiedScope,
                currentState: archiveWindowState
            )
        if ChatArchiveLiveEdgeRepreparePolicy.shouldReprepare(
            remainsCurrent: remainsCurrent,
            completedRetryCount: archiveWindowLiveEdgeReprepareCount
        ) {
            archiveWindowLiveEdgeReprepareCount += 1
            DispatchQueue.main.async { [weak self] in
                self?.drainPendingArchiveLiveEdgeAdmission()
            }
            return
        }
        if archiveWindowApplyGeneration == applyGeneration,
           archiveWindowPendingLiveEdgeAdmission == admission {
            archiveWindowPendingLiveEdgeAdmission = nil
        }
        archiveWindowLiveEdgeReprepareCount = 0
        if pendingOpenMessageRequest != nil {
            performPendingOpenMessageRequestIfNeeded()
        }
        drainTimelinePresentationLanesAfterAnchorTerminal()
    }

    internal func isSynchronizedArchiveSnapshotCurrent(_ snapshot: ArchiveWindowSnapshot) -> Bool {
        guard case .synchronizedHead(_, let revision, _) = snapshot.freshnessToken else { return true }
        guard let realm = try? WRealm.safe(),
              let chat = realm.object(ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid, owner: owner, conversationType: conversationType)),
              chat.owner == owner, chat.jid == jid, chat.conversationType == conversationType,
              chat.isSynced, chat.isInitialArchiveLoaded,
              let head = chat.archiveSyncHead, !head.awaitsFirstPage else { return false }
        return head.revision == revision
    }

    private func refreshStaleSynchronizedArchiveSnapshot(_ snapshot: ArchiveWindowSnapshot) {
        if case .verified(let current) = archiveWindowState,
           current != snapshot, isSynchronizedArchiveSnapshotCurrent(current) {
            return
        }
        if case .verified(let current) = archiveWindowState,
           case .synchronizedHead = current.freshnessToken,
           !isSynchronizedArchiveSnapshotCurrent(current) {
            // Retain the already presented rows, but revoke the stale proof
            // synchronously before any read or further UIKit commit can use it.
            retainArchiveHistoryVisibleMessages()
            archiveWindowApplyGeneration &+= 1
            cancelDatasetMappingJobs()
            invalidateArchiveEngineVerifiedScope()
            archiveWindowPendingSnapshot = nil
            archiveWindowCommittedCoverageGeneration = nil
            archiveWindowState = .skeleton(reason: .staleFingerprint, target: current.target)
        }
        guard let account = AccountManager.shared.find(for: owner) else { return }
        let conversation = archiveEngineConversationKey
        Task { await account.archiveEngine.syncHeadDidChange(for: conversation) }
    }

    internal func receiveArchiveWindowState(_ state: ArchiveWindowState) {
        assert(Thread.isMainThread)
        guard archiveWindowStateTask != nil,
              archiveReferenceResolutionID == nil,
              ChatArchiveWindowPresentationPolicy.shouldAccept(
                state: state,
                for: archiveWindowIntent
              ) else {
            return
        }
        if case .verified(let snapshot) = state,
           !isSynchronizedArchiveSnapshotCurrent(snapshot) {
            refreshStaleSynchronizedArchiveSnapshot(snapshot)
            return
        }
        if case .verified(let incoming) = state,
           let scope = timelineSession?.verifiedScope,
           incoming.freshnessToken.fingerprint ==
                scope.freshnessFingerprint,
           incoming.coverageGeneration < scope.coverageGeneration {
            return
        }
        if case .verified(let incoming) = state,
           ChatArchiveWindowPresentationPolicy.shouldCoalesceVerifiedState(
                currentState: archiveWindowState,
                committedCoverageGeneration: archiveWindowCommittedCoverageGeneration,
                pendingSnapshot: archiveWindowPendingSnapshot,
                incoming: incoming
        ) {
            return
        }
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount = 0
        let retainedRemoteBoundaryRequest: ChatTimelineBoundaryRequestContext?
        if case .verified(let snapshot) = state,
           let request = timelineBoundaryRequest,
           request.phase == .waitingRemote,
           request.locator == snapshot.target,
           request.remoteIntentID == archiveWindowIntent?.id {
            retainedRemoteBoundaryRequest = request
        } else {
            retainedRemoteBoundaryRequest = nil
            timelineBoundaryRequest = nil
        }
        let wasVisibleTimelineBoundaryRequest =
            retainedRemoteBoundaryRequest?.isVisible == true
        let preservesCommittedContent: Bool
        if case .verified(let incoming) = state {
            preservesCommittedContent =
                ChatArchiveWindowPresentationPolicy.shouldPreserveCommittedContent(
                    currentState: archiveWindowState,
                    committedCoverageGeneration: archiveWindowCommittedCoverageGeneration,
                    incoming: incoming,
                    currentVerifiedScope: timelineSession?.verifiedScope
                )
        } else {
            preservesCommittedContent = false
        }
        switch state {
        case .retryableFailure, .skeleton(reason: .offline, target: _):
            // Capture the actual winning viewport before this account-driven
            // state revokes its scope; the older snapshot may be only one page.
            retainArchiveHistoryVisibleMessages()
        default:
            break
        }
        invalidateProofScopedLocalTargetPreparation()
        invalidateCommittedTimelineLocalPresentation()
        archiveWindowAuthoritativeEmptyApplyGeneration = nil
        archiveWindowAuthoritativeEmptyMappingGeneration = nil
        archiveWindowState = state
        if case .retryableFailure = state {
            // Keep the request-specific boundary failure available to the
            // recovery task until a new operation or verified result replaces it.
        } else {
            archiveTerminalBoundaryFailure = nil
        }
        refreshArchiveHistoryRecoveryPresentation()
        archiveWindowApplyGeneration &+= 1
        // This accepted actor generation revokes the old mapping. Let its
        // skeleton queue a replacement immediately; the stale callback cannot
        // clear the replacement's request ID when it eventually returns.
        archiveHistoryFailureFallbackRequestID = nil
        archiveWindowLiveEdgeApplyGeneration = nil
        let applyGeneration = archiveWindowApplyGeneration
        switch state {
        case .skeleton(let reason, _):
            invalidateArchiveEngineVerifiedScope()
            archiveWindowCommittedCoverageGeneration = nil
            archiveWindowPendingSnapshot = nil
            archiveWindowPendingLiveEdgeAdmission = nil
            archiveWindowBoundaryLoadingTarget = nil
            cancelDatasetMappingJobs()
            setSkeletonVisible(true)
            setDatasourceLoadingEnabled(false)
            let didCommitSkeleton =
                commitArchiveEngineOpeningSkeletonSynchronously()
            refreshArchiveBoundaryLoadingIndicator()
            if didCommitSkeleton, let request = pendingOpenMessageRequest,
               let intent = archiveWindowIntent {
                // The actor's accepted loading state revoked older mapping.
                // Re-read the same exact saved target for this new generation.
                _ = loadSavedPositionCachePresentationIfEligible(request: request,
                    expectedIntentID: intent.id,
                    expectedApplyGeneration: applyGeneration)
            }
            if !didCommitSkeleton || reason == .offline {
                endArchiveInteractiveCriticalSection()
                if reason == .offline { showNeutralArchivePendingStateIfNeeded() }
            }
            finishOrdinaryStackedPreparationIfReady()
        case .retryableFailure(let failure, _):
            invalidateArchiveEngineVerifiedScope()
            archiveWindowCommittedCoverageGeneration = nil
            archiveWindowPendingSnapshot = nil
            archiveWindowPendingLiveEdgeAdmission = nil
            archiveWindowBoundaryLoadingTarget = nil
            cancelDatasetMappingJobs()
            setSkeletonVisible(true)
            setDatasourceLoadingEnabled(false)
            let didCommitFailureSkeleton =
                commitArchiveEngineOpeningSkeletonSynchronously()
            refreshArchiveBoundaryLoadingIndicator()
            if !didCommitFailureSkeleton {
                setArchiveLoading(false)
            }
            endArchiveInteractiveCriticalSection()
            showNeutralArchivePendingStateIfNeeded()
            refreshArchiveHistoryRecoveryPresentation()
            switch failure.recoveryAction {
            case .showLatest:
                _ = showLatestAfterUnavailableUnreadTarget()
            case .retry:
                scheduleArchiveAutomaticRecoveryIfNeeded()
            case .recoverAccount:
                CredentialsExpiredPresenter(jid: owner).present(animated: true)
            }
        case .verified(let snapshot):
            pauseArchiveAutomaticRecovery()
            archiveAutomaticRecoveryTarget = nil
            archiveAutomaticRecoveryAttempt = 0
            let isVisibleBoundaryIntent = archiveWindowIntent.map {
                $0.locator == snapshot.target && $0.priority >= .target
            } ?? false
            if (wasVisibleTimelineBoundaryRequest || isVisibleBoundaryIntent),
               ChatArchiveWindowPresentationPolicy.boundaryDirection(
                    for: snapshot.target
               ) != nil {
                archiveWindowBoundaryLoadingTarget = snapshot.target
            }
            archiveWindowPendingSnapshot = snapshot
            if !preservesCommittedContent {
                archiveWindowCommittedCoverageGeneration = nil
                setSkeletonVisible(true)
                setDatasourceLoadingEnabled(false)
            }
            refreshArchiveBoundaryLoadingIndicator()
            applyArchiveEngineVerifiedSnapshot(
                snapshot,
                applyGeneration: applyGeneration
            )
        case .authoritativeEmpty:
            pauseArchiveAutomaticRecovery()
            archiveAutomaticRecoveryTarget = nil
            archiveAutomaticRecoveryAttempt = 0
            invalidateArchiveEngineVerifiedScope()
            archiveWindowCommittedCoverageGeneration = nil
            archiveWindowPendingSnapshot = nil
            archiveWindowBoundaryLoadingTarget = nil
            setSkeletonVisible(true)
            setDatasourceLoadingEnabled(false)
            refreshArchiveBoundaryLoadingIndicator()
            archiveWindowAuthoritativeEmptyApplyGeneration =
                applyGeneration
            archiveWindowAuthoritativeEmptyMappingGeneration = nil
            applyArchiveEngineAuthoritativeEmpty(
                state: state,
                applyGeneration: applyGeneration
            )
        }
    }

    internal func receiveArchiveBoundaryTerminal(
        _ outcome: ArchiveBoundaryTerminalOutcome
    ) {
        assert(Thread.isMainThread)
        guard var request = timelineBoundaryRequest,
              request.phase == .waitingRemote,
              request.remoteIntentID == outcome.requestID,
              request.locator == outcome.descriptor.locator,
              archiveEngineConversationKey == outcome.descriptor.conversation else {
            return
        }
        request.remoteTerminal = outcome.result
        timelineBoundaryRequest = request

        switch outcome.result {
        case .succeeded:
            completeSucceededRemoteTimelineBoundaryIfReady()
        case .failed(let failure):
            switch failure.recoveryAction {
            case .showLatest:
                _ = showLatestAfterUnavailableUnreadTarget()
            case .retry:
                endArchiveInteractiveCriticalSection()
                timelineBoundaryRequest = nil
                archiveWindowBoundaryPresentationAnchor = nil
                completeArchiveBoundaryLoadingIndicator(for: request.locator)
                archiveTerminalBoundaryFailure = request.isVisible ? outcome : nil
                refreshArchiveHistoryRecoveryPresentation()
                scheduleArchiveAutomaticRecoveryIfNeeded()
            case .recoverAccount:
                timelineBoundaryRequest = nil
                archiveWindowBoundaryPresentationAnchor = nil
                if request.isVisible {
                    completeArchiveBoundaryLoadingIndicator(
                        for: request.locator
                    )
                    endArchiveInteractiveCriticalSection()
                }
                CredentialsExpiredPresenter(jid: owner).present(animated: true)
                if pendingOpenMessageRequest != nil {
                    performPendingOpenMessageRequestIfNeeded()
                }
                drainTimelinePresentationLanesAfterAnchorTerminal()
            }
        case .cancelled:
            timelineBoundaryRequest = nil
            archiveWindowBoundaryPresentationAnchor = nil
            if request.isVisible {
                completeArchiveBoundaryLoadingIndicator(for: request.locator)
                endArchiveInteractiveCriticalSection()
            }
            if pendingOpenMessageRequest != nil {
                performPendingOpenMessageRequestIfNeeded()
            }
            drainTimelinePresentationLanesAfterAnchorTerminal()
        }
    }

    private func completeSucceededRemoteTimelineBoundaryIfReady() {
        assert(Thread.isMainThread)
        guard let request = timelineBoundaryRequest,
              request.phase == .waitingRemote,
              request.didWinUIKitApply,
              case .succeeded = request.remoteTerminal else {
            return
        }
        timelineBoundaryRequest = nil
        archiveWindowBoundaryPresentationAnchor = nil
        if request.isVisible {
            completeArchiveBoundaryLoadingIndicator(for: request.locator)
            endArchiveInteractiveCriticalSection()
        }
        if pendingOpenMessageRequest != nil {
            performPendingOpenMessageRequestIfNeeded()
        }
        drainTimelinePresentationLanesAfterAnchorTerminal()
    }

    private func receiveArchiveWindowActivity(_ activity: ArchiveWindowActivity) {
        assert(Thread.isMainThread)
        guard archiveWindowActivityTask != nil else { return }
        // Activity is visual telemetry only. In particular, an idle tick (or
        // an unrelated vCard IQ error elsewhere on the stream) cannot become
        // an archive terminal; only the request-keyed terminal stream may do so.
        archiveWindowActivity = activity
        refreshArchiveBoundaryLoadingIndicator()
    }

    internal func beginArchiveBoundaryLoadingIndicator(
        for target: ArchiveWindowLocator
    ) {
        guard ChatArchiveWindowPresentationPolicy.boundaryDirection(for: target) != nil else {
            return
        }
        archiveWindowBoundaryLoadingTarget = target
        refreshArchiveBoundaryLoadingIndicator()
    }

    internal func completeArchiveBoundaryLoadingIndicator(
        for target: ArchiveWindowLocator
    ) {
        if archiveWindowBoundaryLoadingTarget == target {
            archiveWindowBoundaryLoadingTarget = nil
        }
        refreshArchiveBoundaryLoadingIndicator()
    }

    internal func refreshArchiveHistoryRecoveryPresentation() {
        guard isViewLoaded else { return }
        let hasContent = datasource.contains { !$0.isFakeMessage }
        updateArchiveOpeningWait(hasContent: hasContent)
        let isTerminal: Bool
        switch archiveWindowState {
        case .retryableFailure?, .skeleton(reason: .offline, target: _)?: isTerminal = true
        default: isTerminal = false
        }
        archiveHistoryPendingLabel.isHidden = hasContent ||
            !(isTerminal || archiveOpeningWaitExpired) || showSkeletonObserver.value
    }

    internal func archiveReferenceFailureRetryRequest() -> ChatOpenMessageRequest? {
        guard let request = pendingOpenMessageRequest,
              let resolutionID = archiveReferenceResolutionID,
              let intent = archiveWindowIntent,
              case .retryableFailure(let failure, let target)? = archiveWindowState,
              failure.recoveryAction == .retry,
              target == intent.locator,
              ownsArchiveReferenceResolution(request: request, resolutionID: resolutionID,
                  expectedIntentID: intent.id) else { return nil }
        return request
    }

    private func currentArchiveTerminalRecovery() -> (
        failure: ArchiveRetryableFailure,
        intent: ArchiveWindowIntent,
        boundary: ArchiveBoundaryTerminalOutcome?
    )? {
        guard let intent = archiveWindowIntent else { return nil }
        if let outcome = archiveTerminalBoundaryFailure,
           outcome.requestID == intent.id,
           outcome.descriptor == intent.semanticDescriptor,
           case .failed(let failure) = outcome.result {
            return (failure, intent, outcome)
        }
        if case .retryableFailure(let failure, let target)? = archiveWindowState,
           target == intent.locator {
            return (failure, intent, nil)
        }
        return nil
    }

    internal func pauseArchiveAutomaticRecovery() {
        archiveAutomaticRecoveryTask?.task.cancel()
        archiveAutomaticRecoveryTask = nil
    }

    private var canRunArchiveAutomaticRecovery: Bool {
        guard UIApplication.shared.applicationState == .active,
              !isStackedNavigationPresentationPreparationCancelled,
              archiveWindowStateTask != nil else { return false }
        return isPreparingStackedNavigationPresentation ||
            (viewIfLoaded?.window != nil &&
             (navigationController == nil || navigationController?.topViewController === self))
    }

    internal func scheduleArchiveAutomaticRecoveryIfNeeded() {
        guard canRunArchiveAutomaticRecovery,
              let recovery = currentArchiveTerminalRecovery(),
              recovery.failure.recoveryAction == .retry,
              let demandID = archiveEnginePresentationDemandID else { return }
        let reference = archiveReferenceFailureRetryRequest()
        guard recovery.failure.canRetry || (reference != nil && archiveReferenceFailureGeneration != nil) else { return }
        let resolutionID = reference == nil ? nil : archiveReferenceResolutionID
        let intent = recovery.intent
        let target = reference.map(ChatArchiveAutomaticRecoveryTarget.reference) ?? .window(intent.semanticDescriptor)
        if archiveAutomaticRecoveryTask?.intentID == intent.id { return }
        pauseArchiveAutomaticRecovery()
        if archiveAutomaticRecoveryTarget?.demandID != demandID || archiveAutomaticRecoveryTarget?.target != target {
            archiveAutomaticRecoveryTarget = (demandID, target)
            archiveAutomaticRecoveryAttempt = 0
        }
        let id = UUID()
        let firstAttempt = archiveAutomaticRecoveryAttempt
        let task = Task { @MainActor [weak self] in
            defer {
                if self?.archiveAutomaticRecoveryTask?.id == id {
                    self?.archiveAutomaticRecoveryTask = nil
                }
            }
            var attempt = firstAttempt
            while !Task.isCancelled {
                let delay = ChatArchiveAutomaticRecoveryPolicy.delay(attempt)
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { return }
                attempt = min(attempt + 1, 6)
                guard let self, self.canRunArchiveAutomaticRecovery,
                      self.archiveEnginePresentationDemandID == demandID,
                      self.currentArchiveTerminalRecovery()?.intent.id == intent.id else { return }
                if let resolutionID, self.archiveReferenceRecoveryInteractionID == resolutionID {
                    return
                }
                guard let account = AccountManager.shared.find(for: intent.conversation.owner),
                      account.sendReadiness.snapshot.canFlushApplicationStanzas else { continue }
                let generation = await account.archiveEngine.readyConnectionGeneration()
                guard !Task.isCancelled, self.canRunArchiveAutomaticRecovery,
                      self.archiveEnginePresentationDemandID == demandID,
                      AccountManager.shared.find(for: intent.conversation.owner) === account,
                      let current = self.currentArchiveTerminalRecovery(),
                      current.intent.id == intent.id else { return }
                if let resolutionID, self.archiveReferenceRecoveryInteractionID == resolutionID {
                    return
                }
                guard let generation, ChatArchiveAutomaticRecoveryPolicy.mayAttempt(
                    canRetry: current.failure.canRetry, isReference: reference != nil,
                    failedGeneration: self.archiveReferenceFailureGeneration, readyGeneration: generation
                ) else { continue }
                self.archiveAutomaticRecoveryAttempt = attempt
                if let reference, self.archiveReferenceFailureRetryRequest() == reference {
                    _ = self.submitArchiveEngineTarget(reference, retryingReference: true)
                } else if reference == nil {
                    await self.retryArchiveTerminalWindow(current, account: account,
                        generation: generation, demandID: demandID)
                }
                if self.archiveAutomaticRecoveryTask?.id == id {
                    self.archiveAutomaticRecoveryTask = nil
                    self.scheduleArchiveAutomaticRecoveryIfNeeded()
                }
                return
            }
        }
        archiveAutomaticRecoveryTask = (id, intent.id, task)
    }

    private func retryArchiveTerminalWindow(
        _ recovery: (failure: ArchiveRetryableFailure, intent: ArchiveWindowIntent, boundary: ArchiveBoundaryTerminalOutcome?),
        account: Account, generation: UInt64, demandID: UUID
    ) async {
        if recovery.boundary != nil {
            guard let session = timelineSession,
                  let scope = committedTimelineScope(),
                  let direction = ChatArchiveWindowPresentationPolicy.boundaryDirection(for: recovery.intent.locator) else { return }
            archiveWindowApplyGeneration &+= 1
            let anchor = captureArchiveEngineBoundaryAnchor(direction: direction)
            timelineBoundaryRequest = ChatTimelineBoundaryRequestContext(
                id: recovery.intent.id, direction: direction, scope: scope,
                locator: recovery.intent.locator, baseGeneration: session.snapshot.generation,
                applyGeneration: archiveWindowApplyGeneration, anchor: anchor,
                owningPresentationIntentID: recovery.intent.id, isVisible: true,
                phase: .waitingRemote, remoteIntentID: recovery.intent.id)
            archiveWindowBoundaryPresentationAnchor = anchor.map {
                ChatArchiveBoundaryPresentationAnchor(locator: recovery.intent.locator,
                    direction: direction, anchor: $0)
            }
            archiveTerminalBoundaryFailure = nil
            beginArchiveBoundaryLoadingIndicator(for: recovery.intent.locator)
            beginArchiveInteractiveCriticalSection()
            refreshArchiveHistoryRecoveryPresentation()
        }
        let accepted = await account.archiveEngine.retryAfterTerminalFailure(recovery.intent,
            expectedGeneration: generation, demandID: demandID)
        guard !accepted, archiveEnginePresentationDemandID == demandID,
              archiveWindowIntent?.id == recovery.intent.id else { return }
        if let boundary = recovery.boundary,
           timelineBoundaryRequest?.remoteIntentID == recovery.intent.id {
            timelineBoundaryRequest = nil
            archiveWindowBoundaryPresentationAnchor = nil
            archiveTerminalBoundaryFailure = boundary
            completeArchiveBoundaryLoadingIndicator(for: recovery.intent.locator)
            endArchiveInteractiveCriticalSection()
        }
        refreshArchiveHistoryRecoveryPresentation()
    }

    private func updateArchiveOpeningWait(hasContent: Bool) {
        guard !hasContent, case .skeleton? = archiveWindowState,
              !shouldPresentArchiveOpeningSkeleton,
              let descriptor = archiveWindowIntent?.semanticDescriptor else {
            cancelArchiveOpeningWait()
            return
        }
        if archiveOpeningWaitDescriptor != descriptor { cancelArchiveOpeningWait() }
        guard !archiveOpeningWaitExpired, archiveOpeningWaitWorkItem == nil else { return }
        let token = UUID()
        archiveOpeningWaitDescriptor = descriptor
        archiveOpeningWaitToken = token
        let work = DispatchWorkItem { [weak self] in self?.finishArchiveOpeningWait(token: token) }
        archiveOpeningWaitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func finishArchiveOpeningWait(token: UUID) {
        guard archiveOpeningWaitToken == token,
              archiveOpeningWaitDescriptor == archiveWindowIntent?.semanticDescriptor,
              case .skeleton? = archiveWindowState,
              !datasource.contains(where: { !$0.isFakeMessage }) else { return }
        archiveOpeningWaitWorkItem?.cancel()
        archiveOpeningWaitWorkItem = nil
        archiveOpeningWaitExpired = true
        showNeutralArchivePendingStateIfNeeded(allowPendingRequest: true)
    }

    internal func expireArchiveOpeningWaitForTesting() {
        guard let token = archiveOpeningWaitToken else { return }
        finishArchiveOpeningWait(token: token)
    }

    private func cancelArchiveOpeningWait() {
        archiveOpeningWaitWorkItem?.cancel()
        archiveOpeningWaitWorkItem = nil
        archiveOpeningWaitToken = nil
        archiveOpeningWaitDescriptor = nil
        archiveOpeningWaitExpired = false
    }

    /// Unknown/unavailable is distinct from a verified empty archive. A terminal
    /// request cannot leave fake loading rows on screen forever.
    internal func showNeutralArchivePendingStateIfNeeded(allowPendingRequest: Bool = false) {
        guard isViewLoaded, !shouldPresentArchiveOpeningSkeleton, !requiresArchiveTargetLoadingSkeleton,
              !datasource.contains(where: { !$0.isFakeMessage }) else { return }
        switch archiveWindowState {
        case .retryableFailure?: break
        case .skeleton(let reason, _)? where allowPendingRequest || reason == .offline: break
        default: return
        }
        dismissOpeningSkeleton()
        setShouldShowInitialMessage(false)
        if !datasource.isEmpty {
            applyChatDatasource([], mode: .fullReload(keepOffset: false), animated: false,
                suppressDefaultBottomScroll: true, presentationOwner: .archiveEngine)
        }
        if archiveHistoryPendingLabel.superview == nil {
            view.addSubview(archiveHistoryPendingLabel)
            NSLayoutConstraint.activate([
                archiveHistoryPendingLabel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
                archiveHistoryPendingLabel.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
                archiveHistoryPendingLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
                archiveHistoryPendingLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24)
            ])
        }
        archiveHistoryPendingLabel.isHidden = false
        refreshArchiveHistoryRecoveryPresentation()
    }

    internal func refreshArchiveBoundaryLoadingIndicator() {
        guard archiveWindowBoundaryLoadingTarget != nil else {
            setArchiveLoading(false)
            return
        }
        setArchiveLoading(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryLoadingIndicator(
                activity: archiveWindowActivity,
                pendingRequestTarget: archiveWindowBoundaryLoadingTarget,
                pendingPresentationTarget: archiveWindowPendingSnapshot?.target,
                isShowingFullSkeleton: showSkeletonObserver.value
            )
        )
    }

    internal func revealSensitiveMediaAndRemapCommittedTimeline(
        referencePrimary: String
    ) {
        assert(Thread.isMainThread)
        guard referencePrimary.isNotEmpty else { return }
        revealedSensitiveMediaPrimaries.insert(referencePrimary)
        committedTimelineSensitiveRevealRemapRetryCount = 0
        committedTimelineSensitiveRevealRemapPending = true
        drainPendingCommittedTimelineSensitiveRevealRemap()
    }

    internal func requestBotInlineKeyboardRemap() {
        assert(Thread.isMainThread)
        committedTimelineBotInlineRemapPending = true
        committedTimelineSensitiveRevealRemapRetryCount = 0
        drainPendingCommittedTimelineSensitiveRevealRemap()
    }

    internal func drainPendingCommittedTimelineSensitiveRevealRemap() {
        assert(Thread.isMainThread)
        guard !anchorTransactionGate.snapshot.positioningStarted,
              committedTimelineSensitiveRevealRemapPending || committedTimelineBotInlineRemapPending,
              committedTimelineLocalPresentationToken == nil,
              timelineBoundaryRequest == nil,
              proofScopedLocalTargetRequest == nil,
              let session = timelineSession,
              let scope = committedTimelineScope() else {
            return
        }

        archiveWindowApplyGeneration &+= 1
        let applyGeneration = archiveWindowApplyGeneration
        if deferArchiveEnginePresentationIfTimelineStoreApplyActive(
            applyGeneration: applyGeneration,
            work: { [weak self] in
                self?.drainPendingCommittedTimelineSensitiveRevealRemap()
            }
        ) {
            return
        }

        let base = session.snapshot
        let token = ChatCommittedTimelineLocalPresentationToken(
            id: UUID(),
            purpose: .sensitiveReveal,
            scope: scope,
            sessionGeneration: base.generation,
            applyGeneration: applyGeneration
        )
        guard beginCommittedTimelineLocalPresentation(token) else {
            return
        }
        committedTimelineSensitiveRevealRemapPending = false

        let mappingJob = beginDatasetMappingJob()
        // The reveal set is part of the immutable mapping epoch. Capture it
        // only after the user's reference has been admitted above.
        let mappingContext = captureArchivePageContext()
        let presentationEpoch = committedTimelineSensitiveRevealEpoch(
            mappingContext: mappingContext
        )
        let retainedAnchor = captureCommittedTimelineSensitiveRevealAnchor()

        datasetMappingQueue.async { [weak self, weak session] in
            guard let self, let session else { return }
            let mappingResult = self.mapDataset(
                dataset: base.items,
                context: mappingContext,
                cancellationToken: mappingJob.token
            )
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session else { return }
                let remainsCurrent =
                    self.committedTimelineLocalPresentationToken == token &&
                    self.timelineSession === session &&
                    self.archiveWindowApplyGeneration == applyGeneration &&
                    self.datasetMappingGeneration == mappingJob.generation &&
                    !mappingJob.token.isCancelled &&
                    !mappingResult.wasCancelled &&
                    session.snapshot.generation == base.generation &&
                    session.verifiedScope == scope &&
                    self.committedTimelineScope(
                        matching: scope,
                        allowingLocalPresentationID: token.id,
                        allowsPendingLiveEdgeAdmission: true
                    ) == scope &&
                    ChatTimelineStorePresentationEpochPolicy.isCurrent(
                        presentationEpoch,
                        current: self.committedTimelineSensitiveRevealEpoch(
                            mappingContext:
                                self.captureDatasourceMappingContext()
                        )
                    )
                let expectedPrimaryIDs = Set(base.items.map(\.primary))
                let mappedMessages = mappingResult.datasource.filter { !$0.isFakeMessage }
                let mappedPrimaryIDs = Set(mappedMessages.map(\.primary))
                guard remainsCurrent,
                      expectedPrimaryIDs == mappedPrimaryIDs,
                      base.items.count == mappedMessages.count else {
                    if self.committedTimelineLocalPresentationToken == token {
                        let hasNewRevealRequest =
                            self.timelineSession === session &&
                            (mappingContext.revealedSensitiveMediaPrimaries !=
                                self.revealedSensitiveMediaPrimaries ||
                             mappingContext.botInlineAllowed !=
                                self.captureDatasourceMappingContext().botInlineAllowed)
                        let remainsInCommittedScope =
                            self.timelineSession === session &&
                            self.archiveWindowApplyGeneration ==
                                applyGeneration &&
                            session.snapshot.generation == base.generation &&
                            session.verifiedScope == scope &&
                            self.committedTimelineScope(
                                matching: scope,
                                allowingLocalPresentationID: token.id,
                                allowsPendingLiveEdgeAdmission: true
                            ) == scope
                        let shouldRetry =
                            ChatCommittedTimelineSensitiveRevealRetryPolicy
                                .shouldRetry(
                                    remainsInCommittedScope:
                                        remainsInCommittedScope,
                                    hasNewRevealRequest:
                                        hasNewRevealRequest,
                                    didFail: true,
                                    retryCount: self
                                        .committedTimelineSensitiveRevealRemapRetryCount
                                )
                        if shouldRetry {
                            if hasNewRevealRequest {
                                self.committedTimelineSensitiveRevealRemapRetryCount = 0
                            } else {
                                self.committedTimelineSensitiveRevealRemapRetryCount += 1
                            }
                        }
                        self.committedTimelineSensitiveRevealRemapPending =
                            shouldRetry
                        if !shouldRetry && remainsInCommittedScope {
                            self.committedTimelineBotInlineRemapPending = false
                        }
                        self.finishCommittedTimelineLocalPresentation(
                            id: token.id
                        )
                        if self.pendingOpenMessageRequest != nil {
                            self.performPendingOpenMessageRequestIfNeeded()
                        }
                        self.drainTimelinePresentationLanesAfterAnchorTerminal()
                    }
                    return
                }

                let restoreAnchor = retainedAnchor.flatMap {
                    mappedPrimaryIDs.contains($0.primary) ? $0 : nil
                }
                self.applyChatDatasource(
                    mappingResult.datasource,
                    mode: .targetedDiff,
                    animated: false,
                    invalidateLayout: false,
                    preparedLayouts: mappingResult.layoutSnapshot,
                    suppressDefaultBottomScroll: true,
                    anchorRestorePhase:
                        restoreAnchor == nil ? .none : .applyTransaction,
                    anchorPrimary: restoreAnchor?.primary,
                    restoreAnchor: restoreAnchor,
                    presentationOwner: .archiveEngine,
                    presentationCommitMode: .atomicInitialFrame,
                    archiveUpdate: mappingResult.archiveUpdate,
                    transactionCommitAuthorization: { [weak self, weak session] in
                        guard let self, let session else { return false }
                        return self.committedTimelineLocalPresentationToken == token &&
                            self.timelineSession === session &&
                            self.archiveWindowApplyGeneration == applyGeneration &&
                            self.datasetMappingGeneration == mappingJob.generation &&
                            !mappingJob.token.isCancelled &&
                            session.snapshot.generation == base.generation &&
                            session.verifiedScope == scope &&
                            self.committedTimelineScope(
                                matching: scope,
                                allowingLocalPresentationID: token.id,
                                allowsPendingLiveEdgeAdmission: true
                            ) == scope &&
                            ChatTimelineStorePresentationEpochPolicy.isCurrent(
                                presentationEpoch,
                                current: self
                                    .committedTimelineSensitiveRevealEpoch(
                                        mappingContext: self
                                            .captureDatasourceMappingContext()
                                    )
                            )
                    },
                    transactionCompletion: { [weak self, weak session] result in
                        guard case .failed = result else { return }
                        guard let self else { return }
                        guard self.committedTimelineLocalPresentationToken == token
                        else {
                            return
                        }
                        let hasNewRevealRequest =
                            mappingContext.revealedSensitiveMediaPrimaries !=
                                self.revealedSensitiveMediaPrimaries ||
                            mappingContext.botInlineAllowed !=
                                self.captureDatasourceMappingContext().botInlineAllowed
                        let remainsInCommittedScope =
                            session.map { currentSession in
                                self.timelineSession === currentSession &&
                                    self.archiveWindowApplyGeneration ==
                                        applyGeneration &&
                                    currentSession.snapshot.generation ==
                                        base.generation &&
                                    currentSession.verifiedScope == scope &&
                                    self.committedTimelineScope(
                                        matching: scope,
                                        allowingLocalPresentationID: token.id,
                                        allowsPendingLiveEdgeAdmission: true
                                    ) == scope
                            } ?? false
                        let shouldRequeue =
                            ChatCommittedTimelineSensitiveRevealRetryPolicy
                                .shouldRetry(
                                    remainsInCommittedScope:
                                        remainsInCommittedScope,
                                    hasNewRevealRequest:
                                        hasNewRevealRequest,
                                    didFail: true,
                                    retryCount: self
                                        .committedTimelineSensitiveRevealRemapRetryCount
                                )
                        if shouldRequeue {
                            if hasNewRevealRequest {
                                self.committedTimelineSensitiveRevealRemapRetryCount = 0
                            } else {
                                self.committedTimelineSensitiveRevealRemapRetryCount += 1
                            }
                        }
                        self.committedTimelineSensitiveRevealRemapPending =
                            shouldRequeue
                        if !shouldRequeue && remainsInCommittedScope {
                            self.committedTimelineBotInlineRemapPending = false
                        }
                        self.finishCommittedTimelineLocalPresentation(
                            id: token.id
                        )
                        if self.pendingOpenMessageRequest != nil {
                            self.performPendingOpenMessageRequestIfNeeded()
                        }
                        self.drainTimelinePresentationLanesAfterAnchorTerminal()
                    },
                    completion: { [weak self, weak session] in
                        guard let self, let session,
                              self.committedTimelineLocalPresentationToken == token,
                              self.timelineSession === session,
                              self.archiveWindowApplyGeneration == applyGeneration,
                              session.snapshot.generation == base.generation,
                              session.verifiedScope == scope,
                              self.committedTimelineScope(
                                matching: scope,
                                allowingLocalPresentationID: token.id,
                                allowsPendingLiveEdgeAdmission: true
                              ) == scope else {
                            return
                        }
                        self.committedTimelineSensitiveRevealRemapPending = false
                        self.committedTimelineBotInlineRemapPending =
                            mappingContext.botInlineAllowed !=
                                self.captureDatasourceMappingContext().botInlineAllowed
                        self.committedTimelineSensitiveRevealRemapRetryCount = 0
                        self.finishCommittedTimelineLocalPresentation(
                            id: token.id
                        )
                        if self.pendingOpenMessageRequest != nil {
                            self.performPendingOpenMessageRequestIfNeeded()
                        }
                        self.drainTimelinePresentationLanesAfterAnchorTerminal()
                    }
                )
            }
        }
    }

    private func committedTimelineSensitiveRevealEpoch(
        mappingContext: ChatDatasourceMappingContext
    ) -> ChatTimelineStorePresentationEpoch {
        ChatTimelineStorePresentationEpoch(
            datasourceGeneration: scrollResidentMetadataGeneration,
            layoutGeneration: layoutPreparationGeneration,
            layoutContext: mappingContext.layoutContext,
            displayContext: mappingContext.displayCacheContext,
            inSearchMode: mappingContext.inSearchMode,
            revealedSensitiveMediaPrimaries:
                mappingContext.revealedSensitiveMediaPrimaries,
            canPinMessages: mappingContext.canPinMessages,
            botInlineAllowed: mappingContext.botInlineAllowed
        )
    }

    private func captureCommittedTimelineSensitiveRevealAnchor()
        -> ChatHistoryPageAnchor? {
        for indexPath in messagesCollectionView.indexPathsForVisibleItems
            .sorted(by: { $0.section < $1.section }) {
            guard datasource.indices.contains(indexPath.section) else {
                continue
            }
            let item = datasource[indexPath.section]
            guard !item.isFakeMessage else { continue }
            let frame = messagesCollectionView.layoutAttributesForItem(
                at: indexPath
            )?.frame ?? messagesCollectionView.cellForItem(
                at: indexPath
            )?.frame
            guard let frame else { continue }
            return ChatHistoryPageAnchor(
                primary: item.primary,
                viewportRelativeMinY:
                    frame.minY - messagesCollectionView.contentOffset.y
            )
        }
        return nil
    }

    /// The end of a bounded page is not the end of the conversation. Measure
    /// only the mapped rows, including separators and section spacing.
    func missingOpeningContext(_ mapped: ChatDatasourceMappingResult, primary: String?,
                               alignment: ChatOpeningAlignmentPolicy,
                               reachesStart: Bool, reachesEnd: Bool) -> ChatHistoryPageDirection? {
        let height = messagesCollectionView.bounds.height - skeletonViewportInsets.vertical
        guard height > 0 else { return nil }
        let section = (messagesCollectionView.collectionViewLayout as? UICollectionViewFlowLayout)?.sectionInset ?? .zero
        var total: CGFloat = 0
        var anchor: CGFloat?
        for row in mapped.datasource {
            guard let layout = mapped.layoutSnapshot.layout(forPrimary: row.primary) else { continue }
            if row.primary == primary {
                anchor = total + section.top + (alignment == .center ? layout.cellSize.height / 2 : 0)
            }
            total += section.vertical + layout.cellSize.height
        }
        guard alignment == .bottom || anchor != nil else { return nil }
        let before = anchor ?? total
        return ChatOpeningWindowPolicy.missingSide(before: before, after: total - before,
            height: height, reachesStart: reachesStart, reachesEnd: reachesEnd, alignment: alignment)
    }

    private func expandOpeningIfNeeded(_ mapped: ChatDatasourceMappingResult,
        snapshot: ArchiveWindowSnapshot, primary: String?, request: ChatOpenMessageRequest?) -> Bool {
        guard datasource.isEmpty, let intent = archiveWindowIntent,
              intent.locator == snapshot.target, archiveWindowCommittedCoverageGeneration == nil,
              snapshot.target == .latest || primary != nil,
              let account = AccountManager.shared.find(for: owner),
              let direction = missingOpeningContext(mapped, primary: primary,
                  alignment: ChatOpeningAlignmentPolicy(request),
                  reachesStart: snapshot.verifiedSegment.reachesArchiveStart,
                  reachesEnd: snapshot.verifiedSegment.reachesLiveEdge) else { return false }

        let segment = snapshot.verifiedSegment
        let older = direction == .older
        let edge: ArchiveWindowLocator = older ? .older(before: segment.oldest) : .newer(after: segment.newest)
        let locator: ArchiveWindowLocator
        if let primary, let target = mapped.datasource.first(where: { $0.primary == primary }),
           let cursor = target.mamArchiveId.flatMap(ArchiveCursor.init(rawValue:)) {
            locator = .archiveID(cursor)
        } else {
            locator = intent.locator
        }
        // Do not repeatedly fetch an unproductive boundary or loop over hidden pages.
        guard openingRepairAttempts.count < 8, openingRepairAttempts.insert(edge).inserted else {
            receiveArchiveWindowState(.retryableFailure(.init(message: "Opening context unavailable",
                retryCount: 1, canRetry: false, recoveryAction: .retry), target: intent.locator))
            return true
        }
        let window = ArchiveWindowIntent(id: intent.id, conversation: intent.conversation, locator: locator,
            contextBefore: ArchivePageSizing.history, contextAfter: ArchivePageSizing.history, priority: intent.priority)
        let expansion = ArchiveOpeningExpansion(snapshot: snapshot, window: window, older: older)
        Task { await account.archiveEngine.expandOpening(expansion) }
        return true
    }

    private func applyArchiveEngineVerifiedSnapshot(
        _ snapshot: ArchiveWindowSnapshot,
        applyGeneration: UInt64
    ) {
        if deferArchiveEnginePresentationIfAnchorPositioningActive(
            applyGeneration: applyGeneration,
            work: { [weak self] in
                self?.applyArchiveEngineVerifiedSnapshot(
                    snapshot,
                    applyGeneration: applyGeneration
                )
            }
        ) {
            return
        }
        if deferArchiveEnginePresentationIfTimelineStoreApplyActive(
            applyGeneration: applyGeneration,
            work: { [weak self] in
                self?.applyArchiveEngineVerifiedSnapshot(
                    snapshot,
                    applyGeneration: applyGeneration
                )
            }
        ) {
            return
        }
        guard let session = timelineSession else {
            finishArchiveEngineVerifiedMaterializationFailure(
                snapshot: snapshot,
                applyGeneration: applyGeneration,
                session: nil
            )
            return
        }
        let mappingJob = beginDatasetMappingJob()
        let mappingContext = captureArchivePageContext()
        let openingTrace = datasource.isEmpty ? chatOpenPerformanceTraceContext : nil

        datasetMappingQueue.async { [weak self, weak session] in
            guard let self, let session else { return }
            let base = session.snapshot
            let previousScope = session.verifiedScope
#if DEBUG || CHAT_PERFORMANCE_LAB
            let mappingOnMain = Thread.isMainThread
#endif
            var query = openingTrace.map { ChatPerformanceSignposts.begin(.localHistoryQuery, context: $0) }
            guard !mappingJob.token.isCancelled,
                  let prepared = session.prepareArchiveEngineVerifiedWindow(snapshot),
                  let candidate = session.inspectPreparedArchiveEngineVerifiedWindow(
                    prepared
                  ) else {
                query?.end(terminal: mappingJob.token.isCancelled ? .cancelled : .failed)
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session else { return }
                    self.finishArchiveEngineVerifiedMaterializationFailure(
                        snapshot: snapshot,
                        applyGeneration: applyGeneration,
                        session: session
                    )
                }
                return
            }
            query?.end()
            let mappingResult = self.mapDataset(
                dataset: candidate.items,
                context: mappingContext,
                cancellationToken: mappingJob.token,
                performanceTraceContext: openingTrace
            )
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session else { return }
                guard self.timelineSession === session,
                      self.archiveWindowStateTask != nil,
                      self.archiveWindowApplyGeneration == applyGeneration,
                      self.datasetMappingGeneration == mappingJob.generation,
                      !mappingJob.token.isCancelled,
                      !mappingResult.wasCancelled,
                      case .verified(let current) = self.archiveWindowState,
                      current == snapshot else {
                    self.finishArchiveEngineVerifiedMaterializationFailure(
                        snapshot: snapshot,
                        applyGeneration: applyGeneration,
                        session: session
                    )
                    return
                }
                let preservesLatestViewport = snapshot.target == .latest &&
                    self.archiveExplicitLatestIntentID != self.archiveWindowIntent?.id &&
                    self.pendingOpenMessageRequest == nil && self.archiveWindowTargetOpenRequest == nil &&
                    !self.showSkeletonObserver.value &&
                    self.datasource.contains { !$0.isFakeMessage } && !self.isNearBottom()
                let forceBottom = preservesLatestViewport ? nil :
                    ChatArchiveWindowPresentationPolicy.forceBottomAlignmentTarget(
                        for: snapshot.target,
                        itemCount: candidate.items.count
                    )
                let boundaryDirection =
                    ChatArchiveWindowPresentationPolicy.boundaryDirection(
                        for: snapshot.target
                    )
                let mappedPrimaryIDs = Set(mappingResult.datasource.map(\.primary))
                let latestRefreshAnchor = preservesLatestViewport
                    ? self.capturePagingAnchorIfNeeded(direction: .older, eligiblePrimaries: mappedPrimaryIDs)
                    : nil
                if preservesLatestViewport, latestRefreshAnchor == nil {
                    // This replacement has no visible row to anchor. Keep the
                    // user's location until returning to the live tail or a
                    // new explicit navigation intent takes ownership.
                    self.archiveDeferredLatestViewportApplyGeneration = applyGeneration
                    return
                }
                let liveAnchorCandidate = boundaryDirection.flatMap {
                    self.captureArchiveEngineBoundaryAnchor(direction: $0)
                }
                let liveAnchor = liveAnchorCandidate.flatMap {
                    mappedPrimaryIDs.contains($0.primary) ? $0 : nil
                }
                let retainedAnchorCandidate = self.archiveWindowBoundaryPresentationAnchor
                    .flatMap { retained in
                        retained.locator == snapshot.target &&
                            retained.direction == boundaryDirection
                            ? retained.anchor
                            : nil
                    }
                let retainedAnchor = retainedAnchorCandidate.flatMap {
                    mappedPrimaryIDs.contains($0.primary) ? $0 : nil
                }
                let refreshesSavedCache = self.isRefreshingSavedPositionCache(snapshot)
                let savedCacheAnchor = refreshesSavedCache
                    ? self.savedPositionCacheRefreshAnchor(mappedPrimaries: mappedPrimaryIDs)
                    : nil
                // Fresh proof may replace cached rendering only while retaining
                // a currently visible common row. No common row is not license
                // to reset the reader to an unrelated position or grant proof.
                if refreshesSavedCache, savedCacheAnchor == nil { return }
                let restoreAnchor =
                    ChatArchiveWindowPresentationPolicy.resolveBoundaryAnchor(
                        for: snapshot.target,
                        live: liveAnchor,
                        retained: retainedAnchor
                    ) ?? savedCacheAnchor ?? latestRefreshAnchor
                let currentOwnedPendingRequest =
                    self.pendingOpenMessageRequest.flatMap { request in
                        ChatInitialTargetFirstFramePolicy.owns(
                            request: request,
                            owner: self.owner,
                            jid: self.jid,
                            conversationType: self.conversationType
                        ) ? request : nil
                    }
                if let request = currentOwnedPendingRequest {
                    // Runtime unread jumps use the same atomic positioning
                    // receipt as initial opens, even without navigation work.
                    if self.initialTargetFirstFrameContext == nil,
                       case .firstIncomingAfterBoundary = request.targetResolution,
                       case .firstUnread = snapshot.target {
                        let context = ChatInitialTargetFirstFrameContext(request: request, completion: {})
                        context.releasePreparationCompletion()
                        self.initialTargetFirstFrameContext = context
                    }
                    self.initialTargetFirstFrameContext?.retarget(to: request)
                }
                let initialTargetFirstFrameRequest =
                    self.initialTargetFirstFrameContext.flatMap { context in
                        currentOwnedPendingRequest == context.request
                            ? context.request
                            : nil
                    }
                let resolvedInitialTargetPrimary =
                    initialTargetFirstFrameRequest.flatMap { request in
                        self.resolvedArchiveInitialTargetPrimary(
                            for: request,
                            snapshot: snapshot,
                            candidateItems: candidate.items,
                            datasource: mappingResult.datasource
                        )
                    }
                let resolvedInitialTargetHeight =
                    resolvedInitialTargetPrimary.flatMap { primary in
                        mappingResult.layoutSnapshot
                            .layout(forPrimary: primary)?.cellSize.height
                    }
                let targetFirstFramePlan =
                    ChatInitialTargetFirstFramePolicy.plan(
                        request: initialTargetFirstFrameRequest,
                        owner: self.owner,
                        jid: self.jid,
                        conversationType: self.conversationType,
                        resolvedTargetPrimary: resolvedInitialTargetPrimary,
                        viewportHeight:
                            self.messagesCollectionView.bounds.height,
                        targetHeight: resolvedInitialTargetHeight,
                        insets: self.skeletonViewportInsets
                    )
                guard targetFirstFramePlan.canPublishDatasource else {
                    self.setSkeletonVisible(true)
                    self.setDatasourceLoadingEnabled(false)
                    _ = self.commitArchiveEngineOpeningSkeletonSynchronously()
                    self.finishArchiveEngineVerifiedMaterializationFailure(
                        snapshot: snapshot,
                        applyGeneration: applyGeneration,
                        session: session
                    )
                    return
                }
                if self.expandOpeningIfNeeded(mappingResult, snapshot: snapshot,
                    primary: resolvedInitialTargetPrimary, request: initialTargetFirstFrameRequest) { return }
                let effectiveRestoreAnchor =
                    restoreAnchor ?? targetFirstFramePlan.restoreAnchor
                let applyPlan =
                    ChatArchiveWindowPresentationPolicy.boundaryApplyPlan(
                        for: snapshot.target,
                        hasCapturedAnchor: restoreAnchor != nil
                    )
                let usesBoundaryRecoverySkeleton =
                    ChatArchiveWindowPresentationPolicy.shouldShowBoundaryRecoverySkeleton(
                        for: snapshot.target,
                        hasUsableAnchor: restoreAnchor != nil,
                        hasCommittedContent: self.datasource.contains { !$0.isFakeMessage }
                    )
                let effectiveForceBottom = forceBottom ?? (
                    usesBoundaryRecoverySkeleton ? .newestRealMessage : nil
                )
                if usesBoundaryRecoverySkeleton {
                    self.setArchiveLoading(false)
                    self.setSkeletonVisible(true)
                    self.setDatasourceLoadingEnabled(false)
                }
                if boundaryDirection != nil {
                    ChatArchiveDebugTrace.log("archiveEngineBoundaryApplyPlan", [
                        ("hasLiveAnchorCandidate", liveAnchorCandidate != nil),
                        ("hasRetainedAnchorCandidate", retainedAnchorCandidate != nil),
                        ("hasLiveAnchor", liveAnchor != nil),
                        ("hasRetainedAnchor", retainedAnchor != nil),
                        ("hasResolvedAnchor", restoreAnchor != nil),
                        ("keepOffset", applyPlan.keepOffset),
                        ("recoverySkeleton", usesBoundaryRecoverySkeleton),
                        ("itemCount", mappingResult.datasource.count)
                    ])
                }
                let commitReceipt = ChatTimelineBoundaryCommitReceipt()
                if targetFirstFramePlan.canCompletePreparation {
                    commitReceipt.initialTargetFirstFrameRequest =
                        initialTargetFirstFrameRequest
                    commitReceipt.initialTargetFirstFramePrimary =
                        resolvedInitialTargetPrimary
                }
                let presentationReceipt: ChatOpenPerformancePresentationReceipt =
                    candidate.items.isEmpty ? .empty : .content
                self.performArchiveEngineInitialPresentationTransactionIfNeeded(
                    for: snapshot.target,
                    receipt: presentationReceipt,
                    onCommitted: { [weak self] in
                        guard commitReceipt
                                .didCommitInitialTargetFirstFrame,
                              let request = commitReceipt
                                .initialTargetFirstFrameRequest else {
                            return
                        }
                        self?.completeInitialTargetFirstFrameIfNeeded(
                            request: request,
                            applyGeneration: applyGeneration
                        )
                    }
                ) {
                    self.applyChatDatasource(
                        mappingResult.datasource,
                        mode: .fullReload(keepOffset: applyPlan.keepOffset),
                        animated: false,
                        invalidateLayout: false,
                        preparedLayouts: mappingResult.layoutSnapshot,
                        suppressDefaultBottomScroll: effectiveForceBottom == nil,
                        forceBottomAlignmentTarget: effectiveForceBottom,
                        applyCategory: applyPlan.applyCategory,
                        anchorRestorePhase: effectiveRestoreAnchor == nil
                            ? applyPlan.restorePhase
                            : .applyTransaction,
                        anchorPrimary: effectiveRestoreAnchor?.primary,
                        restoreAnchor: effectiveRestoreAnchor,
                        presentationOwner: .archiveEngine,
                        presentationCommitMode: .atomicInitialFrame,
                        archiveUpdate: mappingResult.archiveUpdate,
                        transactionCommitAuthorization: { [weak self, weak session] in
                            guard let self, let session,
                                  self.timelineSession === session,
                                  self.archiveWindowStateTask != nil,
                                  self.archiveWindowApplyGeneration == applyGeneration,
                                  self.datasetMappingGeneration == mappingJob.generation,
                                  !mappingJob.token.isCancelled,
                                  self.archiveWindowPendingSnapshot == snapshot,
                                  case .verified(let current) = self.archiveWindowState,
                                  current == snapshot else {
                                return false
                            }
                            guard self.isSynchronizedArchiveSnapshotCurrent(snapshot) else {
                                self.refreshStaleSynchronizedArchiveSnapshot(snapshot)
                                return false
                            }
                            if let committed = commitReceipt.snapshot {
                                return session.snapshot.generation == committed.generation
                            }
                            guard session.snapshot.generation == base.generation,
                                  session.verifiedScope == previousScope,
                                  let committed =
                                    session.commitPreparedArchiveEngineVerifiedWindow(
                                        prepared
                                    ),
                                  committed.items.map(\.primary) ==
                                    candidate.items.map(\.primary),
                                  committed.state == candidate.state else {
                                return false
                            }
                            commitReceipt.snapshot = committed
                            return true
                        },
                        transactionCompletion: { [weak self, weak session] result in
                            guard let self, let session else { return }
#if DEBUG || CHAT_PERFORMANCE_LAB
                            if case .committed(let diagnostics) = result {
                                commitReceipt.viewportDiagnostics = diagnostics
                            }
#endif
                            self.handleArchiveEngineAtomicApplyResult(
                                result,
                                snapshot: snapshot,
                                applyGeneration: applyGeneration,
                                base: base,
                                previousScope: previousScope,
                                commitReceipt: commitReceipt,
                                session: session
                            )
                        },
                        completion: { [weak self, weak session] in
                            guard let self, let session else { return }
                            guard self.timelineSession === session,
                                  self.archiveWindowStateTask != nil,
                                  self.archiveWindowApplyGeneration == applyGeneration,
                                  self.archiveWindowPendingSnapshot == snapshot,
                                  let committed = commitReceipt.snapshot,
                                  session.snapshot.generation == committed.generation,
                                  case .verified(let current) = self.archiveWindowState,
                                  current == snapshot else {
                                self.finishArchiveEngineVerifiedMaterializationFailure(
                                    snapshot: snapshot,
                                    applyGeneration: applyGeneration,
                                    session: session
                                )
                                return
                            }
                            guard self.isSynchronizedArchiveSnapshotCurrent(snapshot) else {
                                self.refreshStaleSynchronizedArchiveSnapshot(snapshot)
                                return
                            }
                            self.archiveWindowCommittedCoverageGeneration =
                                snapshot.coverageGeneration
                            if snapshot.target == .latest || targetFirstFramePlan.canCompletePreparation {
                                self.animateCommittedScrollDown(request: commitReceipt.initialTargetFirstFrameRequest)
                            }
                            self.archiveExplicitLatestIntentID = nil
                            self.savedPositionCachePresentationContext = nil
                            self.syncCurrentPage(
                                with: ChatDatasetWindow(
                                    minIndex: 0,
                                    maxIndex: committed.items.count
                                )
                            )
                            self.archiveWindowPendingSnapshot = nil
                            if self.archiveWindowBoundaryPresentationAnchor?.locator == snapshot.target {
                                self.archiveWindowBoundaryPresentationAnchor = nil
                            }
                            self.archiveWindowAtomicApplyRetryWorkItem?.cancel()
                            self.archiveWindowAtomicApplyRetryWorkItem = nil
                            self.archiveWindowAtomicApplyRetryCount = 0
                            self.recordArchiveSkeletonTerminalIfNeeded()
                            ArchiveEngineObservability.event(
                                .uikitApply,
                                value: snapshot.messagePrimaryIDs.count
                            )
                            if let request = commitReceipt
                                    .initialTargetFirstFrameRequest,
                               let positionedPrimary = commitReceipt
                                    .initialTargetFirstFramePrimary {
                                self.initialTargetFirstFrameContext?
                                    .markAlignedFrameCommitted(
                                        request: request,
                                        positionedPrimary: positionedPrimary,
                                        applyGeneration: applyGeneration,
                                        datasourceGeneration:
                                            self.scrollResidentMetadataGeneration
                                    )
                            }
                            commitReceipt.didCommitInitialTargetFirstFrame =
                                targetFirstFramePlan.canCompletePreparation
                            // Revealing content drains observer/navigation work.
                            // Publish aligned ownership before those callbacks
                            // can attempt a second loaded-message scroll.
                            self.setSkeletonVisible(false)
                            self.setDatasourceLoadingEnabled(true)
                            var boundaryCompletionOwnedByTypedTerminal = false
                            if var request = self.timelineBoundaryRequest,
                               request.phase == .waitingRemote,
                               request.locator == snapshot.target,
                               request.remoteIntentID == self.archiveWindowIntent?.id {
                                request.didWinUIKitApply = true
                                self.timelineBoundaryRequest = request
                                boundaryCompletionOwnedByTypedTerminal = true
                                self.completeSucceededRemoteTimelineBoundaryIfReady()
                            }
                            if !boundaryCompletionOwnedByTypedTerminal {
                                self.completeArchiveBoundaryLoadingIndicator(
                                    for: snapshot.target
                                )
                                self.endArchiveInteractiveCriticalSection()
                                if self.pendingOpenMessageRequest != nil {
                                    self.performPendingOpenMessageRequestIfNeeded()
                                }
                            }
#if DEBUG || CHAT_PERFORMANCE_LAB
                            if let viewportDiagnostics =
                                    commitReceipt.viewportDiagnostics {
                                self.performanceFixtureWinningArchiveUIKitApplyHandler?(
                                    ChatPerformanceWinningArchiveUIKitApplyReceipt(
                                        mappingOnMain: mappingOnMain,
                                        conversationKey:
                                            self.chatTimelineConversationKey,
                                        applyGeneration: applyGeneration,
                                        sessionGeneration: committed.generation,
                                        viewportDiagnostics: viewportDiagnostics
                                    )
                                )
                            }
#endif
                            session.activateStoreObservation()
                            self.drainPendingLocalOutgoingAdmissions()
                            if !boundaryCompletionOwnedByTypedTerminal {
                                self.drainTimelinePresentationLanesAfterAnchorTerminal()
                            }
                            if commitReceipt.didCommitInitialTargetFirstFrame,
                               let request = commitReceipt.initialTargetFirstFrameRequest {
                                self.scheduleCommittedInitialTargetFirstFrameReceipt(
                                    request: request, applyGeneration: applyGeneration)
                            }
                        }
                    )
                }
                self.finishOrdinaryStackedPreparationIfReady()
            }
        }
    }

    internal func resumeDeferredLatestViewportApplyIfNeeded() {
        guard archiveDeferredLatestViewportApplyGeneration == archiveWindowApplyGeneration,
              let snapshot = archiveWindowPendingSnapshot, snapshot.target == .latest,
              isNearBottom() else { return }
        archiveDeferredLatestViewportApplyGeneration = nil
        applyArchiveEngineVerifiedSnapshot(snapshot, applyGeneration: archiveWindowApplyGeneration)
    }

    private func captureArchiveEngineBoundaryAnchor(
        direction: ChatHistoryPageDirection
    ) -> ChatHistoryPageAnchor? {
        if let visibleAnchor = capturePagingAnchorIfNeeded(direction: direction) {
            return visibleAnchor
        }

        let realSections = datasource.indices.filter { !datasource[$0].isFakeMessage }
        let boundarySection: Int?
        switch direction {
        case .older:
            boundarySection = realSections.first
        case .newer:
            boundarySection = realSections.last
        }
        guard let boundarySection else { return nil }

        messagesCollectionView.layoutIfNeeded()
        let indexPath = IndexPath(item: 0, section: boundarySection)
        let attributes = messagesCollectionView.layoutAttributesForItem(at: indexPath)
        let frame = attributes?.frame ?? messagesCollectionView.cellForItem(at: indexPath)?.frame
        guard let frame else { return nil }

        return ChatHistoryPageAnchor(
            primary: datasource[boundarySection].primary,
            viewportRelativeMinY: frame.minY - messagesCollectionView.contentOffset.y
        )
    }

    private func handleArchiveEngineAtomicApplyResult(
        _ result: ChatViewportTransactionResult,
        snapshot: ArchiveWindowSnapshot,
        applyGeneration: UInt64,
        base: ChatTimelineSessionSnapshot,
        previousScope: ChatTimelineVerifiedScope?,
        commitReceipt: ChatTimelineBoundaryCommitReceipt,
        session: ChatTimelineSession
    ) {
        guard case .failed(let failure, _) = result else { return }

        let isCurrentPresentation =
            timelineSession === session &&
            archiveWindowStateTask != nil &&
            archiveWindowApplyGeneration == applyGeneration &&
            archiveWindowPendingSnapshot == snapshot &&
            {
                guard case .verified(let current) = archiveWindowState else {
                    return false
                }
                return current == snapshot
            }()

        if let committed = commitReceipt.snapshot,
           session.snapshot.generation == committed.generation {
            _ = session.restorePresentationSnapshot(
                base,
                verifiedScope: previousScope
            )
        }

        guard isCurrentPresentation else { return }
        if commitReceipt.snapshot == nil,
           ChatArchiveWindowPresentationPolicy.shouldRetryAtomicApply(
                failure: failure,
                completedRetryCount: archiveWindowAtomicApplyRetryCount
           ) {
            archiveWindowAtomicApplyRetryCount += 1
            scheduleArchiveEngineAtomicApplyRetry(
                snapshot: snapshot,
                applyGeneration: applyGeneration,
                remainingMotionChecks: 20
            )
            return
        }

        finishArchiveEngineVerifiedMaterializationFailure(
            snapshot: snapshot,
            applyGeneration: applyGeneration,
            session: session
        )
    }

    private func finishArchiveEngineVerifiedMaterializationFailure(
        snapshot: ArchiveWindowSnapshot,
        applyGeneration: UInt64,
        session: ChatTimelineSession?
    ) {
        assert(Thread.isMainThread)
        guard archiveWindowStateTask != nil,
              archiveWindowApplyGeneration == applyGeneration,
              archiveWindowPendingSnapshot == snapshot,
              case .verified(let current) = archiveWindowState,
              current == snapshot else {
            return
        }
        if let session {
            guard timelineSession === session else { return }
        } else {
            guard timelineSession == nil else { return }
        }

        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryWorkItem = nil
        archiveWindowAtomicApplyRetryCount =
            min(max(0, archiveWindowAtomicApplyRetryCount), 9) + 1
        archiveWindowPendingSnapshot = nil
        let retryDelay = min(
            2.0,
            Double(archiveWindowAtomicApplyRetryCount) * 0.25
        )

        let expectedSession = session
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.archiveWindowStateTask != nil,
                  self.archiveWindowApplyGeneration == applyGeneration,
                  self.archiveWindowPendingSnapshot == nil,
                  case .verified(let current) = self.archiveWindowState,
                  current == snapshot else {
                return
            }
            if let expectedSession {
                guard self.timelineSession === expectedSession else { return }
            } else {
                guard self.timelineSession == nil else { return }
            }
            self.archiveWindowAtomicApplyRetryWorkItem = nil
            self.retryArchiveEngineVerifiedMaterialization(snapshot)
        }
        archiveWindowAtomicApplyRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + retryDelay,
            execute: workItem
        )

        let presentation =
            ChatArchiveWindowPresentationPolicy.materializationFailurePresentation(
                for: snapshot.target,
                hasCommittedContent: datasource.contains { !$0.isFakeMessage }
            )
        switch presentation {
        case .preserveContent:
            setSkeletonVisible(false)
            setDatasourceLoadingEnabled(true)
            if pendingOpenMessageRequest != nil {
                performPendingOpenMessageRequestIfNeeded()
            }
            drainTimelinePresentationLanesAfterAnchorTerminal()
        case .fullSkeleton:
            archiveWindowCommittedCoverageGeneration = nil
            archiveWindowBoundaryPresentationAnchor = nil
            setSkeletonVisible(true)
            setDatasourceLoadingEnabled(false)
        }
    }

    private func retryArchiveEngineVerifiedMaterialization(
        _ snapshot: ArchiveWindowSnapshot
    ) {
        assert(Thread.isMainThread)
        guard archiveWindowStateTask != nil,
              archiveWindowPendingSnapshot == nil,
              case .verified(let current) = archiveWindowState,
              current == snapshot else {
            return
        }
        archiveWindowApplyGeneration &+= 1
        archiveWindowPendingSnapshot = snapshot
        beginArchiveBoundaryLoadingIndicator(for: snapshot.target)
        beginArchiveInteractiveCriticalSection()
        applyArchiveEngineVerifiedSnapshot(
            snapshot,
            applyGeneration: archiveWindowApplyGeneration
        )
    }

    private func scheduleArchiveEngineAtomicApplyRetry(
        snapshot: ArchiveWindowSnapshot,
        applyGeneration: UInt64,
        remainingMotionChecks: Int
    ) {
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.archiveWindowStateTask != nil,
                  self.archiveWindowApplyGeneration == applyGeneration,
                  self.archiveWindowPendingSnapshot == snapshot,
                  case .verified(let current) = self.archiveWindowState,
                  current == snapshot else {
                return
            }
            if self.currentScrollMotionState() != .resting,
               remainingMotionChecks > 0 {
                self.scheduleArchiveEngineAtomicApplyRetry(
                    snapshot: snapshot,
                    applyGeneration: applyGeneration,
                    remainingMotionChecks: remainingMotionChecks - 1
                )
                return
            }
            self.archiveWindowAtomicApplyRetryWorkItem = nil
            self.applyArchiveEngineVerifiedSnapshot(
                snapshot,
                applyGeneration: applyGeneration
            )
        }
        archiveWindowAtomicApplyRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.15,
            execute: workItem
        )
    }

    /// A verified authoritative-empty receipt has already completed remotely;
    /// retry only its local Realm/session-to-UIKit materialization. Re-entering
    /// the archive gateway here would duplicate the semantic MAM request.
    private func scheduleArchiveEngineAuthoritativeEmptyMaterializationRetry(
        state: ArchiveWindowState,
        applyGeneration: UInt64
    ) {
        archiveWindowAtomicApplyRetryWorkItem?.cancel()
        archiveWindowAtomicApplyRetryCount =
            min(max(0, archiveWindowAtomicApplyRetryCount), 9) + 1
        let retryDelay = min(
            2.0,
            Double(archiveWindowAtomicApplyRetryCount) * 0.25
        )
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.archiveWindowStateTask != nil,
                  self.archiveWindowApplyGeneration == applyGeneration,
                  self.archiveWindowAuthoritativeEmptyApplyGeneration == nil,
                  self.archiveWindowAuthoritativeEmptyMappingGeneration == nil,
                  self.archiveWindowState == state,
                  self.timelineSession != nil else {
                return
            }
            self.archiveWindowAtomicApplyRetryWorkItem = nil
            self.archiveWindowAuthoritativeEmptyApplyGeneration =
                applyGeneration
            self.applyArchiveEngineAuthoritativeEmpty(
                state: state,
                applyGeneration: applyGeneration
            )
        }
        archiveWindowAtomicApplyRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + retryDelay,
            execute: workItem
        )
    }

    private func applyArchiveEngineAuthoritativeEmpty(
        state: ArchiveWindowState,
        applyGeneration: UInt64
    ) {
        if deferArchiveEnginePresentationIfAnchorPositioningActive(
            applyGeneration: applyGeneration,
            work: { [weak self] in
                self?.applyArchiveEngineAuthoritativeEmpty(
                    state: state,
                    applyGeneration: applyGeneration
                )
            }
        ) {
            return
        }
        if deferArchiveEnginePresentationIfTimelineStoreApplyActive(
            applyGeneration: applyGeneration,
            work: { [weak self] in
                self?.applyArchiveEngineAuthoritativeEmpty(
                    state: state,
                    applyGeneration: applyGeneration
                )
            }
        ) {
            return
        }
        guard archiveWindowStateTask != nil,
              archiveWindowApplyGeneration == applyGeneration,
              archiveWindowAuthoritativeEmptyApplyGeneration ==
                applyGeneration,
              archiveWindowState == state,
              let session = timelineSession,
              case .authoritativeEmpty(
                let target,
                let freshnessToken
              ) = state else {
            return
        }
        let base = session.snapshot
        let previousScope = session.verifiedScope
        let mappingJob = beginDatasetMappingJob()
        archiveWindowAuthoritativeEmptyApplyGeneration = applyGeneration
        archiveWindowAuthoritativeEmptyMappingGeneration =
            mappingJob.generation
        let mappingContext = captureDatasourceMappingContext()
        datasetMappingQueue.async { [weak self, weak session] in
            guard let self, let session else { return }
            guard !mappingJob.token.isCancelled else {
                DispatchQueue.main.async { [weak self] in
                    self?.finishCancelledArchiveEngineAuthoritativeEmptyApply(
                        applyGeneration: applyGeneration,
                        mappingGeneration: mappingJob.generation
                    )
                }
                return
            }
            let mappingResult = self.mapDataset(
                dataset: [],
                context: mappingContext,
                cancellationToken: mappingJob.token
            )
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session,
                      self.timelineSession === session,
                      self.archiveWindowStateTask != nil,
                      self.archiveWindowApplyGeneration == applyGeneration,
                      self.archiveWindowAuthoritativeEmptyApplyGeneration ==
                        applyGeneration,
                      self.archiveWindowAuthoritativeEmptyMappingGeneration ==
                        mappingJob.generation,
                      self.datasetMappingGeneration == mappingJob.generation,
                      !mappingJob.token.isCancelled,
                      !mappingResult.wasCancelled,
                      self.archiveWindowState == state else {
                    self?.finishCancelledArchiveEngineAuthoritativeEmptyApply(
                        applyGeneration: applyGeneration,
                        mappingGeneration: mappingJob.generation
                    )
                    return
                }
                if self.anchorTransactionGate.snapshot.positioningStarted,
                   self.deferArchiveEnginePresentationIfAnchorPositioningActive(
                        applyGeneration: applyGeneration,
                        work: { [weak self] in
                            self?.applyArchiveEngineAuthoritativeEmpty(
                                state: state,
                                applyGeneration: applyGeneration
                            )
                        }
                   ) {
                    return
                }
                let commitReceipt = ChatTimelineBoundaryCommitReceipt()
                self.performArchiveEngineInitialPresentationTransactionIfNeeded(
                    for: target,
                    receipt: .empty
                ) {
                    self.applyChatDatasource(
                        [],
                        mode: .fullReload(keepOffset: false),
                        animated: false,
                        preparedLayouts: mappingResult.layoutSnapshot,
                        suppressDefaultBottomScroll: true,
                        presentationOwner: .archiveEngine,
                        presentationCommitMode: .atomicInitialFrame,
                        transactionCommitAuthorization: { [weak self, weak session] in
                            guard let self, let session,
                                  self.timelineSession === session,
                                  self.archiveWindowStateTask != nil,
                                  self.archiveWindowApplyGeneration == applyGeneration,
                                  self.archiveWindowAuthoritativeEmptyApplyGeneration ==
                                    applyGeneration,
                                  self.archiveWindowAuthoritativeEmptyMappingGeneration ==
                                    mappingJob.generation,
                                  self.datasetMappingGeneration == mappingJob.generation,
                                  !mappingJob.token.isCancelled,
                                  !self.anchorTransactionGate.snapshot.positioningStarted,
                                  self.archiveWindowState == state else {
                                return false
                            }
                            if let committed = commitReceipt.snapshot {
                                return session.snapshot.generation == committed.generation
                            }
                            guard session.snapshot.generation == base.generation else {
                                return false
                            }
                            let committed = session
                                .installArchiveEngineAuthoritativeEmpty(
                                    freshnessToken: freshnessToken
                                )
                            guard committed.items.isEmpty else { return false }
                            commitReceipt.snapshot = committed
                            return true
                        },
                        transactionCompletion: { [weak self, weak session] result in
#if DEBUG || CHAT_PERFORMANCE_LAB
                            if case .committed(let diagnostics) = result {
                                commitReceipt.viewportDiagnostics = diagnostics
                            }
#endif
                            guard case .failed(let failure, _) = result,
                                  let self,
                                  let session else {
                                return
                            }
                            if let committed = commitReceipt.snapshot,
                               session.snapshot.generation == committed.generation {
                                _ = session.restorePresentationSnapshot(
                                    base,
                                    verifiedScope: previousScope
                                )
                            }
                            guard self.timelineSession === session,
                                  self.archiveWindowApplyGeneration == applyGeneration,
                                  self.archiveWindowAuthoritativeEmptyApplyGeneration ==
                                    applyGeneration,
                                  self.archiveWindowAuthoritativeEmptyMappingGeneration ==
                                    mappingJob.generation,
                                  self.archiveWindowState == state else {
                                return
                            }
                            if failure == .superseded,
                               self.anchorTransactionGate.snapshot.positioningStarted,
                               self.deferArchiveEnginePresentationIfAnchorPositioningActive(
                                    applyGeneration: applyGeneration,
                                    work: { [weak self] in
                                        self?.applyArchiveEngineAuthoritativeEmpty(
                                            state: state,
                                            applyGeneration: applyGeneration
                                        )
                                    }
                               ) {
                                return
                            }
                            self.archiveWindowAuthoritativeEmptyApplyGeneration = nil
                            self.archiveWindowAuthoritativeEmptyMappingGeneration = nil
                            self.setSkeletonVisible(true)
                            self.setDatasourceLoadingEnabled(false)
                            self.scheduleArchiveEngineAuthoritativeEmptyMaterializationRetry(
                                state: state,
                                applyGeneration: applyGeneration
                            )
                        },
                        completion: { [weak self] in
                            guard let self,
                                  self.archiveWindowApplyGeneration == applyGeneration,
                                  self.archiveWindowAuthoritativeEmptyApplyGeneration ==
                                    applyGeneration,
                                  self.archiveWindowAuthoritativeEmptyMappingGeneration ==
                                    mappingJob.generation,
                                  self.archiveWindowState == state,
                                  !self.anchorTransactionGate.snapshot.positioningStarted,
                                  let committed = commitReceipt.snapshot,
                                  session.snapshot.generation == committed.generation else {
                                return
                            }
                            self.archiveWindowAuthoritativeEmptyApplyGeneration = nil
                            self.archiveWindowAuthoritativeEmptyMappingGeneration = nil
                            self.archiveWindowAtomicApplyRetryWorkItem?.cancel()
                            self.archiveWindowAtomicApplyRetryWorkItem = nil
                            self.archiveWindowAtomicApplyRetryCount = 0
                            self.syncCurrentPage(with: .empty)
                            self.archiveWindowCommittedCoverageGeneration = 0
                            self.archiveOpeningSkeletonSuppressedForConversation = self.chatTimelineConversationKey
                            self.archiveWindowPendingSnapshot = nil
                            self.recordArchiveSkeletonTerminalIfNeeded()
                            ArchiveEngineObservability.event(.uikitApply)
                            self.setSkeletonVisible(false)
                            self.refreshArchiveBoundaryLoadingIndicator()
                            self.endArchiveInteractiveCriticalSection()
                            self.setDatasourceLoadingEnabled(true)
#if DEBUG || CHAT_PERFORMANCE_LAB
                            if let viewportDiagnostics =
                                    commitReceipt.viewportDiagnostics {
                                self.performanceFixtureWinningArchiveUIKitApplyHandler?(
                                    ChatPerformanceWinningArchiveUIKitApplyReceipt(
                                        conversationKey:
                                            self.chatTimelineConversationKey,
                                        applyGeneration: applyGeneration,
                                        sessionGeneration: committed.generation,
                                        viewportDiagnostics: viewportDiagnostics
                                    )
                                )
                            }
#endif
                            let didSubmitReplacementTarget = self
                                .resolvePendingOpenMessageRequestAfterAuthoritativeEmpty(
                                    target: target
                                )
                            if !didSubmitReplacementTarget {
                                session.activateStoreObservation(
                                    authoritativeEmptyBaseline: true
                                )
                                self.drainPendingLocalOutgoingAdmissions()
                            }
                            self.drainTimelinePresentationLanesAfterAnchorTerminal()
                        }
                    )
                }
                self.finishOrdinaryStackedPreparationIfReady()
            }
        }
    }

    internal func finishCancelledArchiveEngineAuthoritativeEmptyApply(
        applyGeneration: UInt64,
        mappingGeneration: Int
    ) {
        assert(Thread.isMainThread)
        guard archiveWindowStateTask != nil,
              archiveWindowApplyGeneration == applyGeneration,
              archiveWindowAuthoritativeEmptyApplyGeneration ==
                applyGeneration,
              archiveWindowAuthoritativeEmptyMappingGeneration ==
                mappingGeneration,
              let state = archiveWindowState,
              case .authoritativeEmpty = state else {
            return
        }
        archiveWindowAuthoritativeEmptyApplyGeneration = nil
        archiveWindowAuthoritativeEmptyMappingGeneration = nil
        if anchorTransactionGate.snapshot.positioningStarted {
            archiveWindowAuthoritativeEmptyApplyGeneration = applyGeneration
            if deferArchiveEnginePresentationIfAnchorPositioningActive(
                applyGeneration: applyGeneration,
                work: { [weak self] in
                    self?.applyArchiveEngineAuthoritativeEmpty(
                        state: state,
                        applyGeneration: applyGeneration
                    )
                }
            ) {
                return
            }
            archiveWindowAuthoritativeEmptyApplyGeneration = nil
        }
        setSkeletonVisible(true)
        setDatasourceLoadingEnabled(false)
        scheduleArchiveEngineAuthoritativeEmptyMaterializationRetry(
            state: state,
            applyGeneration: applyGeneration
        )
    }

    internal func scheduleCommittedInitialTargetFirstFrameReceipt(
        request: ChatOpenMessageRequest,
        applyGeneration: UInt64,
        schedule: (@escaping () -> Void) -> Void = { completion in
            CATransaction.begin()
            CATransaction.setCompletionBlock(completion)
            CATransaction.commit()
        }
    ) {
        schedule { [weak self] in
            self?.completeInitialTargetFirstFrameIfNeeded(
                request: request, applyGeneration: applyGeneration)
        }
    }

    internal func performArchiveEngineInitialPresentationTransactionIfNeeded(
        for target: ArchiveWindowLocator,
        receipt: ChatOpenPerformancePresentationReceipt,
        onCommitted: (() -> Void)? = nil,
        updates: () -> Void
    ) {
        guard ChatArchiveWindowPresentationPolicy.boundaryDirection(
            for: target
        ) == nil else {
            updates()
            return
        }
        let performanceTraceContext = chatOpenPerformanceTraceContext
        if let performanceTraceContext {
            _ = chatOpenPerformanceTraceLifecycle.beginPresenting(
                context: performanceTraceContext
            )
        }
        performChatOpenPerformancePresentationTransaction(
            receipt: receipt,
            context: performanceTraceContext,
            schedulesStableFrame: true,
            completion: onCommitted,
            updates: updates
        )
    }

    internal func recordArchiveSkeletonTerminalIfNeeded() {
        guard let beganAt = archiveSkeletonBeganAt else { return }
        archiveSkeletonBeganAt = nil
        ArchiveEngineObservability.event(
            .skeletonDuration,
            value: max(0, Int(Date().timeIntervalSince(beganAt) * 1_000))
        )
    }
}
