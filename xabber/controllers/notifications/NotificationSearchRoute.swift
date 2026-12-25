import Foundation
import RealmSwift

/// One selection in the chat search. Only the list can turn a resolved
/// notification key into an index path, after applying its latest snapshot.
struct NotificationSearchRoute {
    enum State: Equatable {
        case ready(NotificationSelectionKey)
        case waiting
        case retry
        case unavailable
    }

    let id = UUID()
    let hit: NotificationSearchHit
    private var pages = 0
    private var seen = Set<NotificationArchiveProgress>()

    init?(_ hit: NotificationSearchHit, activeGeneration: UInt64) {
        guard hit.generation == activeGeneration else { return nil }
        self.hit = hit
    }

    func resolve(in realm: Realm) -> State {
        switch GlobalNotificationSearch.match(hit.target, in: realm) {
        case .unavailable: return .unavailable
        case .absent: return .waiting
        case .found(let row):
            guard row.category == hit.category else { return .unavailable }
            if row.isMentionNotification {
                let roster = NotificationsSupport.rosterMap(in: realm, for: [row])
                guard MentionNotificationCard.resolve([row], in: realm, rosterMap: roster)[row.primary] != nil
                else { return .unavailable }
            }
            return .ready(NotificationSelectionKey(row, in: realm))
        }
    }

    mutating func advance(_ progress: NotificationArchiveProgress, in realm: Realm) -> State {
        let state = resolve(in: realm)
        guard state == .waiting else { return state }
        switch progress {
        case .failed: return .retry
        case .complete: return .unavailable
        case .older(let cursor), .latest(let cursor):
            pages += 1
            guard !cursor.isEmpty, pages < NotificationArchiveProgress.pageLimit,
                  seen.insert(progress).inserted else { return .unavailable }
            return .waiting
        }
    }
}
