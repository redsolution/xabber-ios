import Foundation
import RealmSwift
import XMPPFramework

/// Transient identity for grouping and access checks. Only the title and
/// original timestamp are allowed in the header or accessibility text.
struct MentionForwardAttribution {
    private let owner: String
    private let group: String?
    private let authorID: String?
    private let suppliedName: String?
    private let suppliedPrivacy: GroupPrivacy?
    let date: Date?
    private(set) var sourceName: String?
    private(set) var privacy: GroupPrivacy?

    init(_ snapshot: ChatMessageForwardSnapshot, member: [String: Any]?) {
        owner = snapshot.owner
        date = snapshot.originalDate
        let card = snapshot.forwardCard
        let source = card?.sourceGroup
        let fromGroup = member != nil || source != nil || card?.kind == .group
        let bare = XMPPJID(string: snapshot.forwardJid)?.bare
        group = fromGroup ? bare : nil
        if fromGroup {
            authorID = (member?["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        } else {
            authorID = bare
        }
        let name = source?.name ?? (card?.kind == .group ? card?.name : nil)
        suppliedName = Self.displayName(name)
        suppliedPrivacy = (source?.privacy ?? card?.privacy).flatMap { GroupPrivacy(rawValue: $0.rawValue) }
    }

    static func displayName(_ name: String?) -> String? {
        guard let value = MentionNotificationPreview.safeFallback(name), !value.contains("@"),
              !value.lowercased().contains("xmpp:"), !value.contains("://") else { return nil }
        return MentionNotificationPreview.bounded(value, bytes: 256)
    }

    func resolved(in realm: Realm) -> Self {
        var result = self
        result.sourceName = nil
        result.privacy = nil
        guard let group else { return result }
        let key = GroupStorageKey.groupPrimary(owner: owner, groupJID: group)
        let snapshot = realm.object(ofType: GroupSnapshotStorageItem.self, forPrimaryKey: key)
        let membership = realm.object(ofType: GroupSelfMembershipStorageItem.self, forPrimaryKey: key)
        guard MentionCardSource.permitsGroup(snapshot, primary: key, in: realm) else { return result }
        if let snapshot {
            guard snapshot.owner == owner, snapshot.groupJID == group else { return result }
        }
        if let membership {
            guard membership.owner == owner, membership.groupJID == group,
                  membership.stateRaw == GroupSelfMembershipState.both.rawValue else { return result }
        }
        // A sender-supplied contact card alone cannot establish local access.
        guard snapshot != nil || membership != nil else { return result }
        result.sourceName = Self.displayName(snapshot?.name) ?? suppliedName
        result.privacy = snapshot?.privacyRaw.flatMap(GroupPrivacy.init(rawValue:)) ?? suppliedPrivacy
        return result
    }

    var sourceTitle: String? {
        if let sourceName { return sourceName }
        switch privacy {
        case .incognito: return L10n.text("chat__contact_attachment__type_incognito_group", fallback: "Incognito group")
        case .publicGroup: return L10n.text("chat__contact_attachment__type_group", fallback: "Group")
        case nil: return nil
        }
    }

    func sharesHeader(with previous: Self, calendar: Calendar) -> Bool {
        guard owner == previous.owner, let authorID, authorID == previous.authorID,
              group == previous.group, group == nil || sourceTitle != nil,
              sourceTitle == previous.sourceTitle, privacy == previous.privacy else { return false }
        if let date, let earlier = previous.date { return calendar.isDate(date, inSameDayAs: earlier) }
        return date == nil && previous.date == nil
    }
}
