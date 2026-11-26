import Foundation

/// An isolated projection over a complete, freshly verified archive segment.
/// This does not fetch records or make a presentation admissible by itself.
enum BotReplyVerifiedLedgerProjection {
    struct Record {
        let owner: String
        let peer: String
        let cursor: ArchiveCursor
        let sourceID: String
        let revision: UInt64
        let state: BotReplyKeyboardResolver.Source.State
    }

    /// A persisted boundary can only participate if its cursor's location is
    /// still proved by the current ledger.
    struct Boundary {
        let cursor: ArchiveCursor
        let sourceID: String
        let revision: UInt64
    }

    static func resolve(
        conversation: ArchiveConversationKey,
        proofConversation: ArchiveConversationKey,
        snapshot: ArchiveWindowSnapshot,
        currentConnectionGeneration: UInt64,
        committedCoverageGeneration: UInt64,
        records: [Record],
        boundary: Boundary?
    ) -> BotReplyKeyboardResolver.Result {
        guard !conversation.owner.isEmpty, !conversation.jid.isEmpty,
              conversation.owner != conversation.jid,
              conversation.conversationTypeRaw == ClientSynchronizationManager.ConversationType.regular.rawValue,
              conversation == proofConversation, snapshot.target == .latest,
              case .sessionMAM(let generation, _) = snapshot.freshnessToken,
              currentConnectionGeneration > 0, generation == currentConnectionGeneration,
              committedCoverageGeneration > 0,
              snapshot.coverageGeneration == committedCoverageGeneration else { return .unknown }
        let segment = snapshot.verifiedSegment
        guard segment.isVerified, segment.reachesLiveEdge,
              segment.fingerprint == snapshot.freshnessToken.fingerprint,
              !segment.orderedArchiveIDs.isEmpty,
              records.count == segment.orderedArchiveIDs.count else { return .unknown }

        var byCursor: [ArchiveCursor: Record] = [:]
        var sourceIDs: Set<String> = []
        for record in records {
            guard record.owner == conversation.owner, record.peer == conversation.jid,
                  !record.sourceID.isEmpty,
                  (record.state == .ordinary || record.revision > 0),
                  segment.contains(record.cursor),
                  byCursor.updateValue(record, forKey: record.cursor) == nil,
                  sourceIDs.insert(record.sourceID).inserted else { return .unknown }
        }

        if let boundary {
            guard !boundary.sourceID.isEmpty, boundary.revision > 0,
                  segment.contains(boundary.cursor),
                  let item = byCursor[boundary.cursor], item.sourceID == boundary.sourceID else { return .unknown }
            if item.revision == boundary.revision && item.state != .removed { return .unknown }
            if item.revision > boundary.revision && item.state == .ordinary { return .unknown }
        }

        for cursor in segment.orderedArchiveIDs.reversed() {
            guard let record = byCursor[cursor] else { return .unknown }
            let state: BotReplyKeyboardResolver.Source.State
            if let boundary, cursor == boundary.cursor, record.revision < boundary.revision {
                state = .removed
            } else {
                state = record.state
            }
            switch state {
            case .ordinary:
                continue
            case .inline, .removed, .reply(dismissed: true):
                return .none
            case .reply(dismissed: false):
                return .active(id: record.sourceID, revision: record.revision)
            }
        }
        return segment.reachesArchiveStart ? .none : .unknown
    }
}
