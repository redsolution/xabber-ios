import Foundation
import RealmSwift

/// Materializes an already committed latest-window proof into a reply decision.
/// The caller must pass the archive actor's actual intent and current generation.
enum BotReplyArchiveAdapter {
    static func resolve(conversation: ArchiveConversationKey, proofIntent: ArchiveWindowIntent,
                        state: ArchiveWindowState, currentGeneration: UInt64,
                        committedCoverageGeneration: UInt64, in realm: Realm) -> BotReplyKeyboardResolver.Result {
        guard proofIntent.conversation == conversation, proofIntent.locator == .latest,
              case .verified(let snapshot) = state,
              snapshot.freshnessToken.connectionGeneration == currentGeneration, currentGeneration > 0,
              snapshot.target == .latest, snapshot.coverageGeneration == committedCoverageGeneration,
              let storedGeneration = Int64(exactly: committedCoverageGeneration), storedGeneration > 0,
              let coverage = realm.object(ofType: ConversationArchiveCoverageStorageItem.self,
                  forPrimaryKey: ConversationArchiveCoverageStorageItem.genPrimary(owner: conversation.owner,
                      jid: conversation.jid, conversationType: .regular)),
              coverage.owner == conversation.owner, coverage.jid == conversation.jid,
              coverage.conversationType_ == ClientSynchronizationManager.ConversationType.regular.rawValue,
              coverage.hasReadableCoverageMetadata, coverage.coverageGeneration == storedGeneration,
              coverage.archiveFreshnessFingerprint == snapshot.freshnessToken.fingerprint,
              coverage.segments.contains(snapshot.verifiedSegment),
              BotCatalogStore(owner: conversation.owner).snapshot(jid: conversation.jid, realm: realm)?.isBot == true
        else { return .unknown }

        if case .synchronizedHead(_, let revision, _) = snapshot.freshnessToken {
            let primary = LastChatsStorageItem.genPrimary(jid: conversation.jid,
                owner: conversation.owner, conversationType: conversation.conversationType)
            guard let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary),
                  chat.isSynced, chat.isInitialArchiveLoaded,
                  let head = chat.archiveSyncHead, !head.awaitsFirstPage,
                  head.revision == revision,
                  RealmArchiveCoverageRepository.hasProvenFirstPage(
                    for: conversation, matching: head, in: realm) else { return .unknown }
        }

        // The persisted boundary currently has no authoritative MAM position.
        // Never infer its ordering from a timestamp or a local primary key.
        let scope = BotReplyKeyboardResolver.Scope(owner: conversation.owner, peer: conversation.jid)
        guard case .absent = BotReplyKeyboardBoundaryStore.read(scope: scope, in: realm) else { return .unknown }

        let rows = realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@",
            conversation.owner, conversation.jid, ClientSynchronizationManager.ConversationType.regular.rawValue)
        // An unanchored incoming message may be newer than the verified edge.
        // It cannot be ordered by local date against an opaque archive cursor.
        guard !rows.contains(where: {
            !$0.outgoing && !$0.isDeleted && !$0.isLocallyHiddenByReport &&
                $0.deleteState == .visible && $0.mamArchiveId.isEmpty
        }) else { return .unknown }

        let requested = snapshot.verifiedSegment.orderedArchiveIDs.map(\.rawValue)
        let matched = rows.filter("mamArchiveId IN %@", requested)
        guard matched.count == requested.count else { return .unknown }
        var records: [BotReplyVerifiedLedgerProjection.Record] = []
        records.reserveCapacity(matched.count)
        for message in matched {
            guard !message.isDeleted, !message.isLocallyHiddenByReport, message.deleteState == .visible,
                  message.effectiveAutoDeleteExpiresAt <= 0 || message.effectiveAutoDeleteExpiresAt > Date().timeIntervalSince1970,
                  let cursor = ArchiveCursor(rawValue: message.mamArchiveId),
                  !message.primary.isEmpty, message.botKeyboardRevision >= 0 else { return .unknown }
            let state: BotReplyKeyboardResolver.Source.State
            if message.outgoing {
                state = .ordinary
            } else {
                let references = message.references.filter { $0.kind == .keyboard }
                let keyboards = references.compactMap { $0.botKeyboard }
                guard keyboards.count == references.count, keyboards.count <= 1 else { return .unknown }
                if let keyboard = keyboards.first {
                    guard message.botKeyboardRevision > 0 else { return .unknown }
                    if keyboard.kind == .inline {
                        state = .inline
                    } else if keyboard.oneTime {
                        let key = BotKeyboardReplyReceipt.key(owner: conversation.owner, peer: conversation.jid,
                                                               source: message.primary, revision: message.botKeyboardRevision)
                        if let receipt = realm.object(ofType: BotKeyboardReplyReceipt.self, forPrimaryKey: key) {
                            guard receipt.owner == conversation.owner, receipt.jid == conversation.jid,
                                  receipt.sourcePrimary == message.primary, receipt.revision == message.botKeyboardRevision,
                                  !receipt.messageID.isEmpty,
                                  let sent = realm.object(ofType: MessageStorageItem.self,
                                      forPrimaryKey: MessageStorageItem.genPrimary(messageId: receipt.messageID, owner: conversation.owner)),
                                  sent.owner == conversation.owner, sent.opponent == conversation.jid,
                                  sent.conversationType == .regular, sent.outgoing else { return .unknown }
                            state = .reply(dismissed: true)
                        } else {
                            state = .reply(dismissed: false)
                        }
                    } else {
                        state = .reply(dismissed: false)
                    }
                } else {
                    state = .ordinary
                }
            }
            records.append(.init(owner: message.owner, peer: message.opponent, cursor: cursor,
                                 sourceID: message.primary, revision: UInt64(message.botKeyboardRevision), state: state))
        }
        return BotReplyVerifiedLedgerProjection.resolve(conversation: conversation,
            proofConversation: proofIntent.conversation, snapshot: snapshot,
            currentConnectionGeneration: currentGeneration, committedCoverageGeneration: committedCoverageGeneration,
            records: records, boundary: nil)
    }
}
