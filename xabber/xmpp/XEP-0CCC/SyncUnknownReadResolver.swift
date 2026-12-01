import Foundation
import RealmSwift

/// Resolves only locally read unknown rows using a correlated, fresh server
/// read frontier and one current verified MAM page. The caller owns the
/// authenticated request/ACK causality and supplies its scoped witness.
enum SyncUnknownReadResolver {
    @discardableResult
    static func resolve(marker: DeferredDisplayedAcknowledgedMarker,
        page: ValidatedArchiveTransportPage, after: ArchiveCursor,
        generation: UInt64, in realm: Realm) -> Int {
        guard realm.isInWriteTransaction, generation > 0,
              marker.conversationType == ClientSynchronizationManager.ConversationType.regular.rawValue,
              !marker.owner.isEmpty, !marker.jid.isEmpty,
              DeferredDisplayedMarkerStore.matchesAcknowledgedMarker(marker, in: realm),
              let target = ArchiveCursor(rawValue: marker.archiveID),
              let segment = page.segment, segment.isVerified, segment.reachesLiveEdge,
              segment.fingerprint == "session:\(generation)",
              page.intentionallyConsumedResultCount == 0,
              page.messagePrimaryIDs.count == segment.orderedArchiveIDs.count,
              page.deliveredResultCount == segment.orderedArchiveIDs.count,
              page.chronologicalArchiveIDs.map({ Data($0.utf8) }) ==
                segment.orderedArchiveIDs.map({ Data($0.rawValue.utf8) }),
              Set(page.messagePrimaryIDs.map({ Data($0.utf8) })).count == page.messagePrimaryIDs.count,
              let targetIndex = segment.index(of: target),
              let afterIndex = segment.index(of: after), targetIndex <= afterIndex else { return 0 }

        let cursorIDs = segment.orderedArchiveIDs.map(\.rawValue)
        let rows = Array(realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND mamArchiveId IN %@",
            marker.owner, marker.jid, marker.conversationType, cursorIDs
        ))
        guard rows.count == cursorIDs.count,
              Set(rows.map({ Data($0.primary.utf8) })) == Set(page.messagePrimaryIDs.map({ Data($0.utf8) })) else { return 0 }
        var byCursor: [ArchiveCursor: MessageStorageItem] = [:]
        for row in rows {
            guard !row.isInvalidated, !row.isDeleted, !row.isLocallyHiddenByReport,
                  let cursor = ArchiveCursor(rawValue: row.mamArchiveId),
                  segment.contains(cursor), byCursor.updateValue(row, forKey: cursor) == nil else { return 0 }
        }
        guard let targetRow = byCursor[target],
              targetRow.primary.utf8.elementsEqual(marker.primary.utf8) else { return 0 }

        var resolved = 0
        for cursor in segment.orderedArchiveIDs.prefix(targetIndex + 1) {
            guard let row = byCursor[cursor], !row.outgoing, row.isRead,
                  row.liveUnreadMembershipUnknown,
                  row.unreadCounterBucket == .none || row.unreadCounterBucket == .unresolvedSnapshotOverlap else { continue }
            row.liveUnreadMembershipUnknown = false
            if row.unreadCounterBucket == .unresolvedSnapshotOverlap { row.unreadCounterBucket = .none }
            resolved += 1
        }
        return resolved
    }
}

/// Runs bounded MAM-then-sync attempts for a scoped durable ACK.
final class SyncUnknownReadResolutionCoordinator {
    static let shared = SyncUnknownReadResolutionCoordinator()
    private let scheduler = SyncUnknownRetryScheduler(maxActive: 32, maxWaiting: 100,
        maxAttempts: 3, timeout: 31, retryDelay: 1) { delay, work in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
        }

    func schedule(_ marker: DeferredDisplayedAcknowledgedMarker, account: Account) {
        let stream = account.xmppStream
        guard AccountManager.shared.find(for: marker.owner) === account,
              account.jid == marker.owner,
              marker.conversationType == ClientSynchronizationManager.ConversationType.regular.rawValue,
              let generation = account.archiveEngineConnectionGeneration(for: stream) else { return }
        let key = SyncUnknownReadRetryKey(owner: marker.owner, jid: marker.jid,
            primary: marker.primary, stanzaID: marker.stanzaID, generation: generation)
        _ = scheduler.submit(key: key) { [weak account, weak stream] complete in
            guard let account, let stream,
                  AccountManager.shared.find(for: marker.owner) === account,
                  account.archiveEngineConnectionGeneration(for: stream) == generation else {
                complete(.resolved); return
            }
            guard let realm = try? WRealm.safe() else { complete(.retry); return }
            let hasUnknown = !realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND isRead == true AND liveUnreadMembershipUnknown == true",
                marker.owner, marker.jid, marker.conversationType).isEmpty
            guard hasUnknown else { complete(.resolved); return }
            let conversation = ArchiveConversationKey(owner: marker.owner, jid: marker.jid, conversationType: .regular)
            Task { [weak account, weak stream] in
                guard let account, let stream,
                      AccountManager.shared.find(for: marker.owner) === account,
                      account.archiveEngineConnectionGeneration(for: stream) == generation else {
                    complete(.resolved); return
                }
                guard let page = try? await account.archiveEngine.reconcileLatestInBackground(
                    for: conversation, expectedGeneration: generation) else { complete(.retry); return }
                account.action { account, currentStream in
                    guard AccountManager.shared.find(for: marker.owner) === account,
                          currentStream === stream,
                          account.archiveEngineConnectionGeneration(for: currentStream) == generation else {
                        complete(.resolved); return
                    }
                    let sent = account.syncManager.requestDeferredReadFrontier(jid: marker.jid,
                        conversationType: .regular, generation: generation,
                        acknowledgedMarker: marker, verifiedPage: page) { outcome in
                            complete(outcome)
                            if case .resolved = outcome {
                                account.action { account, stream in
                                    guard AccountManager.shared.find(for: marker.owner) === account,
                                          account.archiveEngineConnectionGeneration(for: stream) == generation else { return }
                                    account.retryAcknowledgedReadResolutions()
                                }
                            }
                        }
                    if !sent { complete(.retry) }
                }
            }
        }
    }

    func retire(owner: String, generation: UInt64) {
        scheduler.retire(owner: owner, generation: generation)
    }
}
