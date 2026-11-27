import Foundation

/// Captures the sync head before a latest query is sent. A nil revision means
/// the query started before the conversation had an observed sync head.
struct ArchiveFirstPageSyncClaim: Hashable, Sendable {
    let revision: UUID?
    var awaitsFirstPage = false
}

struct ArchiveTransportRequest: Hashable, Sendable {
    let queryID: String
    let conversation: ArchiveConversationKey
    let locator: ArchiveWindowLocator
    let connectionGeneration: UInt64
    let pageSize: Int
    let contextBefore: Int
    let contextAfter: Int
    let proofFingerprint: String
    let isUnfiltered: Bool
    let producesContinuousCoverage: Bool
    /// Correlates ordering with the query actually sent; ordinary MAM is chronological.
    var usesFlippedPage: Bool = false
    var firstPageSyncClaim: ArchiveFirstPageSyncClaim? = nil
}

/// A raw protocol reference is a lookup input, never an archive cursor.
struct ArchiveStanzaReferenceResolutionRequest: Hashable, Sendable {
    let queryID: String
    let conversation: ArchiveConversationKey
    let reference: String
    let connectionGeneration: UInt64
}

struct ArchiveTransportReceipt: Hashable, Sendable {
    var queryID: String
    var connectionGeneration: UInt64
    var resultArchiveIDs: [String]
    var messagePrimaryIDs: [String]
    var first: String
    var last: String
    var complete: Bool
    var cheapPageCount: Int
    var deliveredResultCount: Int
    var persistedResultCount: Int
    var intentionallyConsumedResultCount: Int
    var failedPersistenceCount: Int
    var finalReceived: Bool
    var resolvedStanzaReference: ArchiveCursor? = nil
}

struct ArchiveSearchTransportRequest: Hashable, Sendable {
    let queryID: String
    let scope: ArchiveSearchScope
    let query: String
    let connectionGeneration: UInt64
    let pageCursor: String?
    let pageSize: Int

    init(
        queryID: String,
        scope: ArchiveSearchScope,
        query: String,
        connectionGeneration: UInt64,
        pageCursor: String?,
        pageSize: Int
    ) {
        self.queryID = queryID
        self.scope = scope
        self.query = query
        self.connectionGeneration = connectionGeneration
        self.pageCursor = pageCursor
        self.pageSize = pageSize
    }

    init(
        queryID: String,
        conversation: ArchiveConversationKey,
        query: String,
        connectionGeneration: UInt64,
        pageCursor: String?,
        pageSize: Int
    ) {
        self.init(
            queryID: queryID,
            scope: .conversation(conversation),
            query: query,
            connectionGeneration: connectionGeneration,
            pageCursor: pageCursor,
            pageSize: pageSize
        )
    }

    var conversation: ArchiveConversationKey? { scope.conversation }
    var jid: String? { scope.jid }
    var conversationType: ClientSynchronizationManager.ConversationType {
        scope.conversationType
    }
}

struct ArchiveSearchTransportReceipt: Hashable, Sendable {
    let queryID: String
    let connectionGeneration: UInt64
    let messages: [ArchiveSearchMessage]
    let first: String
    let last: String
    let complete: Bool
    let deliveredResultCount: Int
    let persistedResultCount: Int
    let failedPersistenceCount: Int
    let finalReceived: Bool
}

struct ValidatedArchiveSearchPage: Hashable, Sendable {
    let messages: [ArchiveSearchMessage]
    let continuationCursor: String?
    let isComplete: Bool
}

enum ArchiveSearchTransportReceiptValidator {
    static func validate(
        _ receipt: ArchiveSearchTransportReceipt,
        for request: ArchiveSearchTransportRequest
    ) throws -> ValidatedArchiveSearchPage {
        guard receipt.finalReceived else {
            throw ArchiveTransportValidationError.missingFinal
        }
        guard receipt.queryID == request.queryID else {
            throw ArchiveTransportValidationError.staleQuery
        }
        guard receipt.connectionGeneration == request.connectionGeneration else {
            throw ArchiveTransportValidationError.staleConnectionGeneration
        }
        guard receipt.failedPersistenceCount == 0 else {
            throw ArchiveTransportValidationError.persistenceFailure
        }
        guard receipt.deliveredResultCount >= receipt.messages.count,
              receipt.persistedResultCount >= 0,
              receipt.persistedResultCount <= receipt.deliveredResultCount else {
            throw ArchiveTransportValidationError.incompletePersistenceAccounting(
                delivered: receipt.deliveredResultCount,
                persisted: receipt.persistedResultCount,
                consumed: max(0, receipt.deliveredResultCount - receipt.persistedResultCount),
                resultArchiveIDs: receipt.deliveredResultCount,
                messagePrimaryIDs: receipt.messages.count
            )
        }

        let exhausted = receipt.complete || receipt.deliveredResultCount == 0
        let continuation: String?
        if exhausted {
            continuation = nil
        } else {
            let cursor = receipt.first
            guard cursor.isNotEmpty else {
                throw ArchiveTransportValidationError.malformedBoundary
            }
            guard ArchiveCursor(rawValue: cursor) != request.pageCursor.flatMap(ArchiveCursor.init(rawValue:)) else {
                throw ArchiveTransportValidationError.nonAdvancingCursor
            }
            continuation = cursor
        }
        return ValidatedArchiveSearchPage(
            messages: receipt.messages,
            continuationCursor: continuation,
            isComplete: exhausted
        )
    }
}

enum ArchiveTransportValidationError: Error, Equatable, Sendable {
    case missingFinal
    case staleQuery
    case staleConnectionGeneration
    case malformedArchiveID
    case malformedBoundary
    case incompletePersistenceAccounting(
        delivered: Int,
        persisted: Int,
        consumed: Int,
        resultArchiveIDs: Int,
        messagePrimaryIDs: Int
    )
    case persistenceFailure
    case nonAdvancingCursor
    case invalidDirection
}

struct ValidatedArchiveTransportPage: Hashable, Sendable {
    let chronologicalArchiveIDs: [String]
    let messagePrimaryIDs: [String]
    let segment: ArchiveCoverageSegment?
    let adjacency: ArchiveCoverageAdjacency?
    let isAuthoritativeEmpty: Bool
    let cheapPageCount: Int
    let deliveredResultCount: Int
    let intentionallyConsumedResultCount: Int
    let requestComplete: Bool
}

struct ArchiveMaterializedAnchor: Hashable, Sendable {
    let cursor: ArchiveCursor
    let primaryID: String
}

struct ArchiveMaterializedMessageIdentity: Hashable, Sendable {
    let archiveID: String
    let primaryID: String
}

enum ArchiveTransportReceiptValidator {
    static func validate(
        _ receipt: ArchiveTransportReceipt,
        for request: ArchiveTransportRequest
    ) throws -> ValidatedArchiveTransportPage {
        guard receipt.finalReceived else {
            throw ArchiveTransportValidationError.missingFinal
        }
        guard receipt.queryID == request.queryID else {
            throw ArchiveTransportValidationError.staleQuery
        }
        guard receipt.connectionGeneration == request.connectionGeneration else {
            throw ArchiveTransportValidationError.staleConnectionGeneration
        }
        guard receipt.failedPersistenceCount == 0 else {
            throw ArchiveTransportValidationError.persistenceFailure
        }
        let delivered = max(0, receipt.deliveredResultCount)
        let persisted = max(0, receipt.persistedResultCount)
        let consumed = max(0, receipt.intentionallyConsumedResultCount)
        guard delivered == receipt.resultArchiveIDs.count,
              persisted == receipt.messagePrimaryIDs.count,
              delivered == persisted + consumed else {
            throw ArchiveTransportValidationError.incompletePersistenceAccounting(
                delivered: delivered,
                persisted: persisted,
                consumed: consumed,
                resultArchiveIDs: receipt.resultArchiveIDs.count,
                messagePrimaryIDs: receipt.messagePrimaryIDs.count
            )
        }

        let cursors: [ArchiveCursor]
        do {
            cursors = try receipt.resultArchiveIDs.map { rawValue in
                guard let cursor = ArchiveCursor(rawValue: rawValue) else {
                    throw ArchiveTransportValidationError.malformedArchiveID
                }
                return cursor
            }
        } catch {
            throw error
        }

        guard Set(cursors).count == cursors.count else {
            throw ArchiveTransportValidationError.malformedArchiveID
        }
        // MAM UIDs are opaque. Only the request's transmission flag supplies
        // direction; never sort them numerically or lexicographically.
        let chronological = request.usesFlippedPage ? Array(cursors.reversed()) : cursors
        let normalizedArchiveIDs = chronological.map(\.rawValue)
        let isNewestUnfilteredRequest: Bool
        if case .latest = request.locator {
            isNewestUnfilteredRequest = request.isUnfiltered
        } else {
            isNewestUnfilteredRequest = false
        }
        let authoritativeEmpty =
            isNewestUnfilteredRequest &&
            request.producesContinuousCoverage &&
            receipt.complete &&
            receipt.cheapPageCount == 0 &&
            delivered == 0 &&
            persisted == 0 &&
            consumed == 0

        guard let oldest = chronological.first,
              let newest = chronological.last else {
            return ValidatedArchiveTransportPage(
                chronologicalArchiveIDs: [],
                messagePrimaryIDs: receipt.messagePrimaryIDs,
                segment: nil,
                adjacency: nil,
                isAuthoritativeEmpty: authoritativeEmpty,
                cheapPageCount: max(0, receipt.cheapPageCount),
                deliveredResultCount: delivered,
                intentionallyConsumedResultCount: consumed,
                requestComplete: receipt.complete
            )
        }

        guard let first = ArchiveCursor(rawValue: receipt.first),
              let last = ArchiveCursor(rawValue: receipt.last),
              Set([first, last]) == Set([oldest, newest]) else {
            throw ArchiveTransportValidationError.malformedBoundary
        }

        let adjacency: ArchiveCoverageAdjacency?
        var reachesArchiveStart = false
        var reachesLiveEdge = false
        switch request.locator {
        case .latest:
            reachesLiveEdge = true
            reachesArchiveStart = receipt.complete
            adjacency = nil
        case .older(let boundary):
            guard !cursors.contains(boundary) else {
                throw ArchiveTransportValidationError.nonAdvancingCursor
            }
            reachesArchiveStart = receipt.complete
            adjacency = .older(before: boundary)
        case .newer(let boundary), .firstUnread(.some(let boundary)):
            guard !cursors.contains(boundary) else {
                throw ArchiveTransportValidationError.nonAdvancingCursor
            }
            reachesLiveEdge = receipt.complete
            adjacency = .newer(after: boundary)
        case .gap(let olderBoundary, let newerBoundary):
            guard olderBoundary != newerBoundary,
                  !cursors.contains(olderBoundary), !cursors.contains(newerBoundary) else {
                throw ArchiveTransportValidationError.invalidDirection
            }
            adjacency = receipt.complete
                ? .gap(
                    olderBoundary: olderBoundary,
                    newerBoundary: newerBoundary
                )
                : .older(before: newerBoundary)
        case .firstUnread(.none):
            reachesLiveEdge = true
            reachesArchiveStart = receipt.complete
            adjacency = nil
        case .archiveID, .timestamp:
            adjacency = nil
        }

        let canProduceCoverage =
            request.isUnfiltered &&
            request.producesContinuousCoverage &&
            request.locator.isContinuousArchiveWindow
        let segment = canProduceCoverage
            ? ArchiveCoverageSegment(
                orderedArchiveIDs: chronological,
                reachesArchiveStart: reachesArchiveStart,
                reachesLiveEdge: reachesLiveEdge,
                fingerprint: request.proofFingerprint,
                isVerified: true
            )
            : nil
        return ValidatedArchiveTransportPage(
            chronologicalArchiveIDs: normalizedArchiveIDs,
            messagePrimaryIDs: receipt.messagePrimaryIDs,
            segment: segment,
            adjacency: segment == nil ? nil : adjacency,
            isAuthoritativeEmpty: false,
            cheapPageCount: max(0, receipt.cheapPageCount),
            deliveredResultCount: delivered,
            intentionallyConsumedResultCount: consumed,
            requestComplete: receipt.complete
        )
    }
}

extension ArchiveWindowLocator {
    var isContinuousArchiveWindow: Bool {
        switch self {
        case .latest, .firstUnread, .older, .newer, .gap:
            return true
        case .archiveID, .timestamp:
            return false
        }
    }
}

enum ArchiveRepositoryCommit: Hashable, Sendable {
    case verified(ArchiveWindowSnapshot)
    case authoritativeEmpty
    case materializedWithoutCoverage
    /// Successful empty page without an authoritative end marker.
    case noProgress
    case coverageAdvanced(nextGapBoundary: ArchiveCursor)
}

enum ArchiveRepositoryAdmission: Hashable, Sendable {
    case verified(ArchiveWindowSnapshot)
    case authoritativeEmpty
}

protocol ArchiveCoverageRepository: Sendable {
    func synchronizedHeadFreshness(for intent: ArchiveWindowIntent,
        connectionGeneration: UInt64) async throws -> ArchiveFreshnessToken?
    func firstPageSyncClaim(for conversation: ArchiveConversationKey) async throws -> ArchiveFirstPageSyncClaim
    func firstIncomingAnchor(
        conversation: ArchiveConversationKey,
        after boundary: ArchiveCursor,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor?
    func verifiedAdmission(
        for intent: ArchiveWindowIntent,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryAdmission?
    func commit(
        _ page: ValidatedArchiveTransportPage,
        request: ArchiveTransportRequest,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryCommit
    func commitAnchorWindow(
        intent: ArchiveWindowIntent,
        anchor: ArchiveMaterializedAnchor,
        exactPage: ValidatedArchiveTransportPage,
        olderPage: ValidatedArchiveTransportPage,
        newerPage: ValidatedArchiveTransportPage,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot
    func materializedAnchor(
        conversation: ArchiveConversationKey,
        locator: ArchiveWindowLocator,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor?
    func extendLiveEdge(
        for intent: ArchiveWindowIntent,
        primaryID: String,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot?
}

extension ArchiveCoverageRepository {
    func synchronizedHeadFreshness(for intent: ArchiveWindowIntent,
        connectionGeneration: UInt64) async throws -> ArchiveFreshnessToken? {
        nil
    }
    func firstPageSyncClaim(for conversation: ArchiveConversationKey) async throws -> ArchiveFirstPageSyncClaim {
        ArchiveFirstPageSyncClaim(revision: nil)
    }

    func firstIncomingAnchor(
        conversation: ArchiveConversationKey,
        after boundary: ArchiveCursor,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor? {
        nil
    }
}

protocol ArchiveMessageMaterializationResolving: Sendable {
    func materializedMessages(
        conversation: ArchiveConversationKey,
        archiveIDs: [String]
    ) async throws -> [ArchiveMaterializedMessageIdentity]
}

protocol ArchiveTransport: Sendable {
    func resolveStanzaReference(
        _ request: ArchiveStanzaReferenceResolutionRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveCursor?
    func request(
        _ request: ArchiveTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveTransportReceipt
    func promote(
        descriptor: ArchiveIntentDescriptor,
        connectionGeneration: UInt64,
        to priority: ArchiveIntentPriority
    ) async
    func searchPage(
        _ request: ArchiveSearchTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveSearchTransportReceipt
}

extension ArchiveTransport {
    func resolveStanzaReference(
        _ request: ArchiveStanzaReferenceResolutionRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveCursor? {
        throw ArchiveTransportError.protocolViolation
    }
}

enum ArchiveTransportError: Error, Equatable, Sendable {
    case disconnected
    case timeout
    case serverError
    case storage
    case authentication
    case protocolViolation
    case malformedCursor
    case targetNotFound
    case targetSearchLimit

    var isRetryable: Bool {
        switch self {
        case .disconnected, .timeout, .serverError, .storage, .targetSearchLimit:
            return true
        case .authentication, .protocolViolation, .malformedCursor, .targetNotFound:
            return false
        }
    }
}
