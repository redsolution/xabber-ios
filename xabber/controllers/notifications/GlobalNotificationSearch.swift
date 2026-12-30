import Foundation
import RealmSwift

struct NotificationSearchHit: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        case local(NotificationSelectionKey)
        case archived(owner: String, service: String, identity: ArchiveNotificationIdentity)

        var owner: String {
            switch self {
            case .local(let key): return key.owner
            case .archived(let owner, _, _): return owner
            }
        }

        var service: String? {
            switch self {
            case .local(let key): return key.service
            case .archived(_, let service, _): return service
            }
        }

        var stableID: String {
            let parts: [String]
            switch self {
            case .local(let key): parts = ["local", key.primary, key.externalID]
            case .archived(_, _, let identity):
                parts = identity.stanzaID.isEmpty ? ["message", identity.messageID] : ["stanza", identity.stanzaID]
            }
            return "notification:" + ([owner, service ?? ""] + parts)
                .map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
        }
    }

    let target: Target
    let generation: UInt64
    let category: XMPPNotificationsManager.Category
    let title: String
    let body: String
    let date: Date
    var searchQuery = ""

    var projection: LastChatsSearchItem {
        let id = target.stableID
        var item = LastChatsSearchItem(stableID: id, kind: .notification, owner: target.owner,
            jid: target.service ?? "", conversationTypeRawValue: XMPPNotificationsManager.xmlns,
            storagePrimary: id, date: date, revision: 0)
        item.notification = self
        return item
    }
}

enum GlobalNotificationSearch {
    static func local(_ request: LastChatsSearchPageRequest, owners: [String],
                      in realm: Realm) -> LastChatsSearchProviderPage {
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2, request.limit > 0 else {
            return .init(request: request, items: [], nextCursor: nil)
        }
        let enabled = realm.objects(AccountStorageItem.self)
            .filter("enabled == true AND jid IN %@", owners).map(\.jid)
        let rows = NotificationsSupport.notifications(in: realm, owners: Array(enabled))
            .sorted(by: [SortDescriptor(keyPath: "date", ascending: false),
                         SortDescriptor(keyPath: "primary", ascending: false)])
        var offset = max(0, Int(request.cursor?.opaque ?? "") ?? 0)
        var matches: [LastChatsSearchItem] = []
        while offset < rows.count && matches.count < request.limit {
            let batch = Array(rows[offset..<min(offset + 64, rows.count)])
            let roster = NotificationsSupport.rosterMap(in: realm, for: batch)
            let cards = MentionNotificationCard.resolve(batch, in: realm, rosterMap: roster)
            for row in batch {
                offset += 1
                guard let hit = project(row, card: cards[row.primary], roster: roster, query: query,
                                        generation: request.generation, in: realm) else { continue }
                matches.append(hit.projection)
                if matches.count == request.limit { break }
            }
        }
        let next = offset < rows.count ? LastChatsSearchCursor(opaque: String(offset)) : nil
        return .init(request: request, items: matches, nextCursor: next)
    }

    private static func project(_ row: NotificationStorageItem, card: MentionNotificationCard?,
                                roster: [String: RosterStorageItem], query: String, generation: UInt64,
                                in realm: Realm) -> NotificationSearchHit? {
        guard row.shouldShow, row.category != .contact, !row.isMentionNotification || card != nil else { return nil }
        let fields = NotificationsSupport.searchFields(for: row, rosterMap: roster, card: card, in: realm)
        guard NotificationSearchMatch.contains(fields.title, query: query)
                || NotificationSearchMatch.contains(fields.body, query: query) else { return nil }
        return .init(target: .local(NotificationSelectionKey(row, in: realm)), generation: generation,
                     category: row.category, title: fields.title, body: fields.body, date: row.date, searchQuery: query)
    }

    enum Match {
        case found(NotificationStorageItem)
        case absent
        case unavailable
    }

    static func match(_ target: NotificationSearchHit.Target, in realm: Realm) -> Match {
        guard realm.object(ofType: AccountStorageItem.self, forPrimaryKey: target.owner)?.enabled == true,
              NotificationSelectionKey.service(owner: target.owner, in: realm) == target.service else { return .unavailable }
        switch target {
        case .local(let key):
            guard let row = key.visibleRow(in: realm) else { return .unavailable }
            return .found(row)
        case .archived(let owner, let service, let identity):
            guard !service.isEmpty, (identity.expires ?? .infinity) > Date().timeIntervalSince1970,
                  !identity.stanzaID.isEmpty || !identity.messageID.isEmpty else { return .unavailable }
            if !identity.stanzaID.isEmpty, MessageDeleteManager.hasRetraction(conversation: service,
                target: .init(id: identity.stanzaID, by: owner), in: realm) { return .unavailable }
            let rows = realm.objects(NotificationStorageItem.self).filter("owner == %@", owner)
            let matches = !identity.stanzaID.isEmpty
                ? rows.filter("stanzaId == %@", identity.stanzaID)
                : rows.filter("messageId == %@ OR uniqueId == %@", identity.messageID, identity.messageID)
            guard let row = matches.first else { return .absent }
            guard matches.count == 1, row.shouldShow, row.category_ == identity.category,
                  identity.messageID.isEmpty || row.messageId.isEmpty || identity.messageID == row.messageId
            else { return .unavailable }
            return .found(row)
        }
    }

    static func remote(_ hit: ArchiveSearchMessage, request: LastChatsSearchPageRequest,
                       in realm: Realm) -> LastChatsSearchItem? {
        let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2, request.provider == .remoteArchive(owner: hit.owner),
              hit.sourceArchiveJID == hit.owner, !hit.archiveID.isEmpty, !hit.outgoing,
              hit.conversationTypeRaw == XMPPNotificationsManager.xmlns,
              let identity = hit.notification, let category = XMPPNotificationsManager.Category(rawValue: identity.category),
              category != .contact else { return nil }
        let target = NotificationSearchHit.Target.archived(owner: hit.owner, service: hit.conversationJID, identity: identity)
        switch match(target, in: realm) {
        case .unavailable: return nil
        case .found(let row):
            let roster = NotificationsSupport.rosterMap(in: realm, for: [row])
            let card = MentionNotificationCard.resolve([row], in: realm, rosterMap: roster)[row.primary]
            return project(row, card: card, roster: roster, query: query, generation: request.generation,
                           in: realm)?.projection
        case .absent:
            // A server can match a hidden range or a nested forward. Never present
            // that text, even when a valid receipt contains no searchable preview.
            if let text = identity.visibleText, !text.isEmpty,
               !NotificationSearchMatch.contains(NotificationsSupport.maskAddresses(text), query: query) { return nil }
            return NotificationSearchHit(target: target, generation: request.generation, category: category,
                title: L10n.text("notifications__screen__title", fallback: "Notifications"),
                body: L10n.text("notifications__mention__not_loaded", fallback: "Message not loaded yet"),
                date: hit.date).projection
        }
    }
}
