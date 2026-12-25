import Foundation
import RealmSwift
import UIKit

/// A notification primary also disambiguates reused wrapper IDs. The row JID
/// can be a group or a sender and must never be treated as the XEN service.
struct NotificationSelectionKey: Hashable {
    let owner: String
    let service: String?
    let externalID: String
    let primary: String

    init(_ item: NotificationStorageItem, in realm: Realm) {
        self.init(item, service: Self.service(owner: item.owner, in: realm))
    }

    init(_ item: NotificationStorageItem, service: String?) {
        owner = item.owner
        self.service = service
        externalID = item.uniqueId.isEmpty ? item.messageId : item.uniqueId
        primary = item.primary
    }

    static func service(owner: String, in realm: Realm) -> String? {
        realm.object(ofType: XMPPNotificationsManagerStorageItem.self,
                     forPrimaryKey: XMPPNotificationsManagerStorageItem.genPrimary(owner: owner))?.node
    }

    func visibleRow(in realm: Realm) -> NotificationStorageItem? {
        guard let item = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: primary),
              item.shouldShow, item.category != .contact, Self(item, in: realm) == self else { return nil }
        return item
    }
}

enum NotificationSelectionActions {
    private static let addressPattern = #"[^\s@]+@[^\s@]+"#
    typealias ReadConfirmation = (NotificationSelectionKey, String?) -> Bool

    /// Regenerate the same masked preview used in the feed at copy time.
    /// No title, link metadata, nested content or cached cell text is exported.
    static func copyText(_ keys: [NotificationSelectionKey], in realm: Realm) -> String {
        let items = keys.compactMap { $0.visibleRow(in: realm) }
        let roster = NotificationsSupport.rosterMap(in: realm, for: items)
        let cards = MentionNotificationCard.resolve(items, in: realm, rosterMap: roster)
        return items.compactMap { item -> String? in
            if !item.isMentionNotification {
                return NotificationsSupport.messageText(for: item)
            }
            guard let card = cards[item.primary] else { return nil }
            let text = card.formattedBody().string
            // A legacy or evicted group can no longer prove that addresses are public.
            if let group = card.group, let snapshot = realm.object(ofType: GroupSnapshotStorageItem.self,
                forPrimaryKey: GroupStorageKey.groupPrimary(owner: item.owner, groupJID: group)),
               snapshot.privacyRaw == GroupPrivacy.publicGroup.rawValue { return text }
            return text.replacingOccurrences(of: addressPattern, with: "…", options: .regularExpression)
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The existing read path confirms a durable local transition for the
    /// linked message. A global XEN displayed marker would read other rows too.
    static func confirmRead(_ key: NotificationSelectionKey, linkedPrimary: String?) -> Bool {
        guard let account = AccountManager.shared.find(for: key.owner),
              account.sendReadiness.snapshot.canFlushApplicationStanzas,
              let service = key.service, service.isNotEmpty, account.notifications.node == service else { return false }
        guard let linkedPrimary else { return true }
        return account.messages.readMessage(linkedPrimary, last: false) == .committed
    }

    /// An already removed notification is a successful, idempotent no-op.
    /// No deletion stanza is sent to either the group or the notification service.
    static func delete(_ keys: [NotificationSelectionKey], in realm: Realm,
                       confirm: ReadConfirmation = confirmRead) -> [NotificationSelectionKey] {
        var failed: [NotificationSelectionKey] = []
        for key in keys {
            guard let item = key.visibleRow(in: realm) else { continue }
            do {
                if item.isMentionNotification {
                    guard try synchronizeMentionNotificationRead(key, in: realm, confirm: confirm) else {
                        failed.append(key)
                        continue
                    }
                }
                try realm.write {
                    guard let current = key.visibleRow(in: realm) else { return }
                    if current.isMentionNotification && !current.mentionConsumed { throw RemovalError.unconfirmed }
                    realm.delete(current)
                }
            } catch {
                failed.append(key)
            }
        }
        return failed
    }

    private enum RemovalError: Error { case unconfirmed }

    private static func synchronizeMentionNotificationRead(
        _ key: NotificationSelectionKey, in realm: Realm, confirm: ReadConfirmation
    ) throws -> Bool {
        guard let row = key.visibleRow(in: realm) else { return true }
        let linked = MentionNotificationSync.matchingMessage(for: row, in: realm)
        let target = linked.flatMap { !$0.isRead && !$0.outgoing ? $0.primary : nil }
        if !row.isRead || target != nil {
            guard confirm(key, target) else { return false }
        }
        // Revalidate after the read. A concurrent sync may have replaced the
        // row, resolved a previously missing source, or changed the service.
        try realm.write {
            guard let current = key.visibleRow(in: realm) else { return }
            current.markExplicitlyRead()
            let result = MentionNotificationSync.reconcile(notification: current, in: realm)
            if let resolved = result.linkedMessagePrimaryToMarkRead, resolved != target {
                throw RemovalError.unconfirmed
            }
            if let group = MentionNotificationSync.groupchatJidForLastChatMentionState(from: current) {
                MentionNotificationSync.refreshLastChatMentionIds(owner: key.owner, groupchatJids: [group], in: realm)
            }
        }
        return true
    }
}
