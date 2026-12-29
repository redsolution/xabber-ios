//
//  NotificationsListViewController.swift
//  xabber
//
//  Created by Игорь Болдин on 18.03.2024.
//  Copyright © 2024 Igor Boldin. All rights reserved.
//

import Foundation
import UIKit
import MaterialComponents.MDCPalettes
import CocoaLumberjack
import RealmSwift
import RxSwift
import RxCocoa
import RxRealm
import XMPPFramework.XMPPJID

struct NotificationsListCoordinator {
    struct CategoryItem {
        let title: String
        let icon: String
        let key: String
        let subtitle: String
        let color: UIColor
        let isHeader: Bool
        let isSelectable: Bool
    }

    struct DerivedState {
        let listDatasource: [NotificationsListViewController.Datasource]
        let categoriesDatasource: [[CategoryItem]]
        let counters: NotificationsSupport.Counters
    }

    static func deriveState(
        realm: Realm,
        owners: [String],
        filter: NotificationsListViewController.Filter,
        filterAccount: String?,
        unreadOnly: Bool = false,
        searchQuery: String? = nil,
        incoming: NotificationsSupport.IncomingCounts? = nil,
        headerBuilder: (NotificationsListViewController.Filter) -> NotificationsListViewController.Datasource?,
        listMapper: ([NotificationStorageItem], [String: RosterStorageItem]) -> [NotificationsListViewController.Datasource]
    ) -> DerivedState {
        // An explicitly requested archive can be restored before its account
        // is available. An explicitly disabled account must stay out of view.
        let selectedOwners = filterAccount.map { owner in
            realm.object(ofType: AccountStorageItem.self, forPrimaryKey: owner)?.enabled == false ? [] : [owner]
        } ?? owners
        let allNotifications = NotificationsSupport.notifications(
            in: realm,
            owners: selectedOwners,
            filter: filter,
            unreadOnly: unreadOnly
        ).toArray()
        let rosterMap = NotificationsSupport.rosterMap(in: realm, for: allNotifications)
        let hasSearchQuery = NotificationsSupport.hasSearchQuery(searchQuery)
        var sections: [NotificationsListViewController.Datasource] = []
        if !hasSearchQuery, let header = headerBuilder(filter) {
            sections.append(header)
        }
        sections.append(contentsOf: listMapper(allNotifications, rosterMap))

        let counters = NotificationsSupport.unreadCounters(in: realm, owners: owners)
        let visibleCounters = NotificationsSupport.visibleCounters(in: realm, owners: owners)
        let mentionCount = incoming?.mentionCount(for: filterAccount)
            ?? NotificationsSupport.incomingUnreadMentionCount(in: realm, owners: owners, filterAccount: filterAccount)
        let categoriesDatasource = [
            [CategoryItem(title: L10n.text("notifications__screen__title", fallback: "Notifications"), icon: "bell.fill", key: "all", subtitle: L10n.text("notifications__overview__description", fallback: "Manage security alerts, information updates, mentions, and other notifications."), color: .tintColor, isHeader: true, isSelectable: false)],
            [CategoryItem(title: L10n.text("notifications__screen__title", fallback: "Notifications"), icon: "bell", key: "all", subtitle: "\(visibleCounters.total)", color: .tintColor, isHeader: false, isSelectable: true)],
            [
                CategoryItem(title: L10n.text("notifications__category__security", fallback: "Security"), icon: "checkerboard.shield", key: "security", subtitle: "\(visibleCounters.security)", color: .tintColor, isHeader: false, isSelectable: true),
                CategoryItem(title: L10n.text("notifications__category__information", fallback: "Information"), icon: "info.circle", key: "info", subtitle: "\(visibleCounters.info)", color: .tintColor, isHeader: false, isSelectable: true),
                CategoryItem(title: L10n.text("notifications__category__mentions", fallback: "Mentions"), icon: "at", key: "mentions", subtitle: "\(mentionCount)", color: .tintColor, isHeader: false, isSelectable: true),
            ]
        ]

        return DerivedState(listDatasource: sections.filter { !$0.childs.isEmpty }, categoriesDatasource: categoriesDatasource, counters: counters)
    }
}

extension NotificationsListViewController: LeftMenuRootNavigationChromeRefreshable {
    func refreshLeftMenuRootNavigationChromeAfterModalDismiss() {
        UIView.performWithoutAnimation {
            configureBars(animated: false)
        }
    }
}

enum NotificationsBackAction: Equatable {
    case dismissModal
    case popNavigationStack
    case revealSplitList
    case selectChatsRoot
    case none
}

enum NotificationsBackPolicy {
    static func action(
        exitAction: NavigationExitAction,
        hasChatsRootFallback: Bool
    ) -> NotificationsBackAction {
        switch exitAction {
        case .dismissModal:
            return .dismissModal
        case .popNavigationStack:
            return .popNavigationStack
        case .revealSplitList:
            return .revealSplitList
        case .none:
            return hasChatsRootFallback ? .selectChatsRoot : .none
        }
    }
}

enum NotificationsDetailPresentation: Equatable {
    case modalContainedContactInfo
    case modalContainedDevices
    case mentionChat
    case none
}

enum NotificationsDetailPresentationPolicy {
    static func presentation(
        sectionKey: String,
        category: XMPPNotificationsManager.Category
    ) -> NotificationsDetailPresentation {
        switch sectionKey {
        case "subscribtion_requests":
            return .modalContainedContactInfo
        case "notifications":
            switch category {
            case .contact:
                return .modalContainedContactInfo
            case .device:
                return .modalContainedDevices
            case .mention:
                return .mentionChat
            case .info:
                return .none
            }
        default:
            return .none
        }
    }
}

enum NotificationsMentionRouteAction: Equatable {
    case openChat
    case ignore
}

enum NotificationsMentionRoutePolicy {
    static func action(isBlockedByUnrelatedPresentedModal: Bool) -> NotificationsMentionRouteAction {
        isBlockedByUnrelatedPresentedModal ? .ignore : .openChat
    }
}

enum NotificationsMentionOpenUnavailableReason: Equatable {
    case notificationUnavailable
    case sourceChatUnavailable
    case targetUnavailable
    case deletedTargetHasNoFollowingMention
}

enum NotificationsMentionOpenResolution: Equatable {
    case exact(ChatOpenMessageRequest, invalidatedNotificationPrimary: String?)
    case unavailable(NotificationsMentionOpenUnavailableReason)
}

struct NotificationsMentionOpenSelection: Equatable {
    let resolution: NotificationsMentionOpenResolution
    let selectedNotificationPrimary: String?
}

#if DEBUG || CHAT_PERFORMANCE_LAB
struct NotificationsMentionOpenAttemptDiagnostics: Equatable {
    let tappedNotificationPrimary: String
    let resolution: NotificationsMentionOpenResolution
    let selectedNotificationPrimary: String?
    let didNavigate: Bool
}

enum NotificationsMentionOpenRealmEntryPhase: Equatable {
    case authoritativeCategory
    case mentionResolution
}

struct NotificationsMentionOpenRealmEntryDiagnostics: Equatable {
    let notificationPrimary: String
    let phase: NotificationsMentionOpenRealmEntryPhase
    let claimWasHeld: Bool
}
#endif

enum NotificationsMentionOpenRouter {
    struct BadgeContext {
        let owner: String
        let groupchatJid: String
        let pageIndexByNotification: [String: Int]
    }

    static func resolve(
        notificationPrimary: String,
        in realm: Realm
    ) -> NotificationsMentionOpenResolution {
        resolveSelection(
            notificationPrimary: notificationPrimary,
            in: realm
        ).resolution
    }

    static func resolveSelection(
        notificationPrimary: String,
        badge: BadgeContext? = nil,
        in realm: Realm
    ) -> NotificationsMentionOpenSelection {
        guard let notification = realm.object(
            ofType: NotificationStorageItem.self,
            forPrimaryKey: notificationPrimary
        ), notification.isMentionNotification else {
            return NotificationsMentionOpenSelection(
                resolution: .unavailable(.notificationUnavailable),
                selectedNotificationPrimary: nil
            )
        }

        guard let sourceChatJid = notification.sourceChatJid ?? notification.associatedJid,
              sourceChatJid.isNotEmpty,
              (notification.sourceConversationType ?? .group) == .group,
              badge == nil || (badge?.owner == notification.owner && badge?.groupchatJid == sourceChatJid) else {
            return NotificationsMentionOpenSelection(
                resolution: .unavailable(.sourceChatUnavailable),
                selectedNotificationPrimary: nil
            )
        }

        func orderKey(_ row: NotificationStorageItem) -> MentionNavigationOrder {
            MentionNavigationOrder(
                date: row.date,
                pageIndex: badge?.pageIndexByNotification[row.primary],
                notificationPrimary: row.primary
            )
        }

        let tappedOrder = orderKey(notification)
        reconcileLocallyMaterializedTargetIfNeeded(notification, in: realm)
        let tappedWasInvalidated = isInvalidated(notification)

        // An explicitly opened notification can already be read. A badge can
        // lag a read from another device and must skip that row instead.
        if !tappedWasInvalidated && (badge == nil || !notification.isRead) {
            guard let request = NotificationsListViewController.mentionOpenRequest(for: notification) else {
                return NotificationsMentionOpenSelection(
                    resolution: .unavailable(.targetUnavailable),
                    selectedNotificationPrimary: nil
                )
            }
            return NotificationsMentionOpenSelection(
                resolution: .exact(
                    request,
                    invalidatedNotificationPrimary: nil
                ),
                selectedNotificationPrimary: notification.primary
            )
        }

        let candidates = realm.objects(NotificationStorageItem.self)
            .filter(
                "owner == %@ AND category_ == %@ AND isRead == false AND (associatedJid == %@ OR associatedJid == nil) AND shouldShow == true AND date >= %@",
                notification.owner,
                XMPPNotificationsManager.Category.mention.rawValue,
                sourceChatJid,
                tappedOrder.date
            )
            .sorted(by: [
                SortDescriptor(keyPath: "date", ascending: true),
                SortDescriptor(keyPath: "primary", ascending: true)
            ])

        let memberId = MentionNotificationSync.currentGroupMemberId(
            owner: notification.owner, groupchatJid: sourceChatJid, in: realm
        )
        func requestIfAvailable(_ candidate: NotificationStorageItem) -> ChatOpenMessageRequest? {
            guard orderKey(candidate) > tappedOrder,
                  ChatUnreadMentionMatcher.isEligible(
                    candidate, currentMemberId: memberId, groupchatJid: sourceChatJid
                  ) else { return nil }
            reconcileLocallyMaterializedTargetIfNeeded(candidate, in: realm)
            guard !candidate.isRead, !isInvalidated(candidate) else { return nil }
            return NotificationsListViewController.mentionOpenRequest(for: candidate)
        }

        // Only the bounded verified page can outrank the stable Realm order
        // at equal dates. Rank it before doing any message lookups.
        let positions = badge?.pageIndexByNotification ?? [:]
        var verifiedByDate: [Date: [NotificationStorageItem]] = [:]
        if !positions.isEmpty {
            let verified = candidates.filter("primary IN %@", Array(positions.keys))
                .sorted { orderKey($0) < orderKey($1) }
            verifiedByDate = Dictionary(grouping: verified, by: \.date)
        }
        var next: (primary: String, request: ChatOpenMessageRequest)?
        for candidate in candidates {
            if let page = verifiedByDate.removeValue(forKey: candidate.date) {
                for row in page {
                    if let request = requestIfAvailable(row) {
                        next = (row.primary, request)
                        break
                    }
                }
                if next != nil { break }
            }
            if positions[candidate.primary] == nil, let request = requestIfAvailable(candidate) {
                next = (candidate.primary, request)
                break
            }
        }

        MentionNotificationSync.refreshLastChatMentionId(
            owner: notification.owner,
            groupchatJid: sourceChatJid,
            in: realm
        )
        if let next {
            return NotificationsMentionOpenSelection(
                resolution: .exact(
                    next.request,
                    invalidatedNotificationPrimary: tappedWasInvalidated ? notification.primary : nil
                ),
                selectedNotificationPrimary: next.primary
            )
        }
        return NotificationsMentionOpenSelection(
            resolution: .unavailable(
                notification.mentionLinkStatus == .missing
                    ? .deletedTargetHasNoFollowingMention
                    : .targetUnavailable
            ),
            selectedNotificationPrimary: nil
        )
    }

    private static func isInvalidated(_ notification: NotificationStorageItem) -> Bool {
        notification.mentionLinkStatus == .missing
            || notification.mentionLinkStatus == .invalidated
            || !notification.shouldShow
    }

    private static func reconcileLocallyMaterializedTargetIfNeeded(
        _ notification: NotificationStorageItem,
        in realm: Realm
    ) {
        guard notification.mentionLinkStatus != .missing,
              notification.mentionLinkStatus != .invalidated,
              hasLocallyMaterializedStableTarget(notification, in: realm) else {
            return
        }
        _ = MentionNotificationSync.reconcile(notification: notification, in: realm)
    }

    private static func hasLocallyMaterializedStableTarget(
        _ notification: NotificationStorageItem,
        in realm: Realm
    ) -> Bool {
        guard let sourceChatJid = notification.sourceChatJid ?? notification.associatedJid,
              sourceChatJid.isNotEmpty else {
            return false
        }
        let conversationType = notification.sourceConversationType ?? .group

        if let archivedId = notification.sourceArchivedId,
           archivedId.isNotEmpty,
           realm.objects(MessageStorageItem.self)
            .filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND archivedId == %@",
                notification.owner,
                sourceChatJid,
                conversationType.rawValue,
                archivedId
            )
            .first != nil {
            return true
        }

        if let messageId = notification.sourceMessageId,
           messageId.isNotEmpty,
           realm.objects(MessageStorageItem.self)
            .filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND messageId == %@",
                notification.owner,
                sourceChatJid,
                conversationType.rawValue,
                messageId
            )
            .first != nil {
            return true
        }

        return false
    }
}

enum NotificationSearchMatch {
    // Start only at a token boundary. Retrying at every character of a long
    // unbroken message makes masking and highlighting quadratic.
    fileprivate static let address = try? NSRegularExpression(pattern: #"(?<![^\s@])[^\s@]+@[^\s@]+"#)

    static func ranges(in text: String, query: String, maskAddresses: Bool = false,
                       firstOnly: Bool = false) -> [NSRange] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !text.isEmpty else { return [] }
        let source = text as NSString
        var remaining = NSRange(location: 0, length: source.length)
        let hidden = maskAddresses ? address?.matches(in: text, range: remaining).map(\.range) ?? [] : []
        var result: [NSRange] = []
        while remaining.length > 0 {
            let raw = source.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                                   range: remaining, locale: .current)
            guard raw.location != NSNotFound, raw.length > 0 else { break }
            let match = source.rangeOfComposedCharacterSequences(for: raw)
            if !hidden.contains(where: { NSIntersectionRange($0, match).length > 0 }) {
                result.append(match)
                if firstOnly { break }
            }
            remaining = NSRange(location: NSMaxRange(match), length: source.length - NSMaxRange(match))
        }
        return result
    }

    static func contains(_ text: String, query: String) -> Bool {
        !ranges(in: text, query: query, firstOnly: true).isEmpty
    }

    static func highlighted(_ text: NSAttributedString, query: String, maskAddresses: Bool = false) -> NSAttributedString {
        let ranges = ranges(in: text.string, query: query, maskAddresses: maskAddresses)
        guard !ranges.isEmpty else { return text }
        let result = NSMutableAttributedString(attributedString: text)
        let color = UIColor { traits in
            UIColor.systemYellow.withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.28 : 0.42)
        }
        for range in ranges {
            // Concealment placeholders are not part of the sender's visible text.
            let match = (text.string as NSString).substring(with: range)
            guard !match.contains("█"), !(maskAddresses && match.contains("…")) else { continue }
            text.enumerateAttribute(.backgroundColor, in: range) { background, part, _ in
                if background != nil {
                    // Keep the participant's contrast-tested foreground and fill,
                    // and preserve the original background of code blocks.
                    result.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: part)
                } else {
                    result.addAttribute(.backgroundColor, value: color, range: part)
                }
            }
        }
        return result
    }

    /// Called only on freshly bound, visible labels. Accessibility and copy use
    /// the original text, and the query never feeds back into row selection.
    @MainActor
    static func apply(to label: UILabel, query: String, maskAddresses: Bool = false) {
        guard !query.isEmpty, let text = label.attributedText, text.length > 0 else { return }
        let value = highlighted(text, query: query, maskAddresses: maskAddresses)
        if value !== text { label.attributedText = value }
    }
}

enum NotificationsSupport {
    private static func makeSectionTitleFormatter() -> DateFormatter {
        let formatter = L10n.formatters.dateFormatter(
            dateStyle: .medium,
            timeStyle: .none
        )
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }

    struct Counters {
        let total: Int
        let security: Int
        let mentions: Int
        let info: Int
    }

    static func rosterKey(owner: String, jid: String) -> String {
        [owner, jid].prp()
    }

    static func categoryStrings(for filter: NotificationsListViewController.Filter) -> [String] {
        switch filter {
        case .all:
            return [
                XMPPNotificationsManager.Category.device.rawValue,
                XMPPNotificationsManager.Category.mention.rawValue,
                XMPPNotificationsManager.Category.info.rawValue,
            ]
        case .security:
            return [XMPPNotificationsManager.Category.device.rawValue]
        case .mentions:
            return [XMPPNotificationsManager.Category.mention.rawValue]
        case .info:
            return [XMPPNotificationsManager.Category.info.rawValue]
        }
    }

    static func notifications(
        in realm: Realm,
        owners: [String],
        filter: NotificationsListViewController.Filter = .all,
        unreadOnly: Bool = false,
        visibleOnly: Bool = true
    ) -> Results<NotificationStorageItem> {
        var results = realm.objects(NotificationStorageItem.self)
            .filter("owner IN %@ AND category_ IN %@", owners, categoryStrings(for: filter))

        if visibleOnly {
            results = results.filter("shouldShow == true")
        }

        if unreadOnly {
            results = results.filter("isRead == false")
        }

        return results.sorted(byKeyPath: "date", ascending: false)
    }

    static func counters(in realm: Realm, owners: [String], unreadOnly: Bool) -> Counters {
        let notifications = notifications(in: realm, owners: owners, unreadOnly: unreadOnly)
        return Counters(
            total: notifications.count,
            security: notifications.filter("category_ == %@", XMPPNotificationsManager.Category.device.rawValue).count,
            mentions: notifications.filter("category_ == %@", XMPPNotificationsManager.Category.mention.rawValue).count,
            info: notifications.filter("category_ == %@", XMPPNotificationsManager.Category.info.rawValue).count
        )
    }

    struct IncomingCounts {
        var total: [String: Int]
        var mentions: [String: Int] = [:]

        func mentionCount(for account: String?) -> Int {
            if let account { return mentions[account] ?? 0 }
            return mentions.values.reduce(0, +)
        }
    }

    /// Counts are computed from the current local snapshot, never by adding
    /// pages. The service stanza ID is scoped to the enabled owner.
    static func accountUnreadCounts(in realm: Realm, owners: [String],
                                    filter: NotificationsListViewController.Filter = .all) -> IncomingCounts {
        let enabled = Set(owners)
        var counts = IncomingCounts(total: Dictionary(uniqueKeysWithValues: enabled.map { ($0, 0) }))
        let services = Dictionary(uniqueKeysWithValues: enabled.compactMap { owner in
            NotificationSelectionKey.service(owner: owner, in: realm).map { (owner, $0) }
        })
        var seen = [String: Set<String>]()
        for row in notifications(in: realm, owners: owners, filter: filter, unreadOnly: true) {
            let owner = row.owner
            let metadata = row.metadata
            if let source = metadata?["xenService"] as? String, source != services[owner] { continue }
            // M22 and legacy records only carry sender addresses. A new
            // security event can describe the owner while arriving from XEN.
            let incoming = row.isMentionNotification ? nil : metadata?["xenIncoming"] as? Bool
            guard incoming ?? (row.jid != owner && row.originalSenderJid != owner) else { continue }
            if !row.stanzaId.isEmpty, !seen[owner, default: []].insert(row.stanzaId).inserted { continue }
            counts.total[owner, default: 0] += 1
            if row.isMentionNotification { counts.mentions[owner, default: 0] += 1 }
        }
        return counts
    }

    static func incomingUnreadMentionCount(in realm: Realm, owners: [String], filterAccount: String?) -> Int {
        let scope = owners.filter { filterAccount == nil || $0 == filterAccount }
        return accountUnreadCounts(in: realm, owners: scope, filter: .mentions).mentionCount(for: filterAccount)
    }

    static func visibleCounters(in realm: Realm, owners: [String]) -> Counters {
        counters(in: realm, owners: owners, unreadOnly: false)
    }

    static func unreadCounters(in realm: Realm, owners: [String]) -> Counters {
        counters(in: realm, owners: owners, unreadOnly: true)
    }

    static func unreadVisibleCount(in realm: Realm, owners: [String]) -> Int {
        unreadCounters(in: realm, owners: owners).total
    }

    static func unreadVisibleCount(
        in realm: Realm,
        owners: [String],
        filter: NotificationsListViewController.Filter,
        filterAccount: String?
    ) -> Int {
        let selectedOwners = filterAccount.map { [$0] } ?? owners
        return notifications(in: realm, owners: selectedOwners, filter: filter, unreadOnly: true).count
    }

    static func hasSearchQuery(_ query: String?) -> Bool {
        normalizedSearchQuery(query).isNotEmpty
    }

    static func maskAddresses(_ text: String) -> String {
        guard text.contains("@") else { return text }
        return NotificationSearchMatch.address?.stringByReplacingMatches(in: text,
            range: NSRange(location: 0, length: text.utf16.count), withTemplate: "…") ?? "…"
    }

    static func searchFields(for row: NotificationStorageItem, rosterMap: [String: RosterStorageItem],
                             card: MentionNotificationCard?, in realm: Realm) -> (title: String, body: String) {
        guard let card else {
            return (titleText(for: row, rosterMap: rosterMap), messageText(for: row) ?? "")
        }
        let isPublic = card.group.flatMap {
            realm.object(ofType: GroupSnapshotStorageItem.self,
                forPrimaryKey: GroupStorageKey.groupPrimary(owner: row.owner, groupJID: $0))?.privacyRaw
        } == GroupPrivacy.publicGroup.rawValue
        return isPublic ? (card.title, card.body) : (maskAddresses(card.title), maskAddresses(card.body))
    }

    static func notification(
        _ item: NotificationStorageItem,
        rosterMap: [String: RosterStorageItem],
        matchesSearchQuery query: String?,
        mentionCard: MentionNotificationCard? = nil,
        in realm: Realm
    ) -> Bool {
        let normalizedQuery = normalizedSearchQuery(query)
        guard normalizedQuery.isNotEmpty else {
            return true
        }

        let categoryText: String
        switch item.category {
        case .device:
            categoryText = "security device"
        case .mention:
            categoryText = "mentions mention"
        case .info:
            categoryText = "information info"
        case .contact:
            categoryText = "contact subscription"
        }

        let fields = searchFields(for: item, rosterMap: rosterMap, card: mentionCard, in: realm)
        let values: [String?] = [
            fields.title, fields.body,
            item.jid,
            displayJid(for: item),
            item.owner,
            item.category.rawValue,
            categoryText
        ]

        return values.contains {
            NotificationSearchMatch.contains($0 ?? "", query: normalizedQuery)
        }
    }

    private static func normalizedSearchQuery(_ query: String?) -> String {
        (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func rosterMap(in realm: Realm, for items: [NotificationStorageItem]) -> [String: RosterStorageItem] {
        let owners = Array(Set(items.map(\.owner)))
        let jids = Array(Set(items.map { $0.sourceChatJid ?? $0.originalSenderJid ?? $0.associatedJid ?? $0.jid }))

        guard owners.isNotEmpty, jids.isNotEmpty else {
            return [:]
        }

        return realm.objects(RosterStorageItem.self)
            .filter("owner IN %@ AND jid IN %@", owners, jids)
            .reduce(into: [String: RosterStorageItem]()) { partialResult, item in
                partialResult[rosterKey(owner: item.owner, jid: item.jid)] = item
            }
    }

    static func displayJid(for item: NotificationStorageItem) -> String {
        item.originalSenderJid ?? item.associatedJid ?? item.jid
    }

    static func displayName(for item: NotificationStorageItem, rosterMap: [String: RosterStorageItem]) -> String {
        let jid = displayJid(for: item)
        if let rosterItem = rosterMap[rosterKey(owner: item.owner, jid: jid)] {
            return rosterItem.displayName
        }
        if let nick = item.displayedNick?.trimmingCharacters(in: .whitespacesAndNewlines), nick.isNotEmpty {
            return nick
        }
        return JidManager.shared.prepareJid(jid: jid)
    }

    static func avatarUrl(for item: NotificationStorageItem, rosterMap: [String: RosterStorageItem]) -> String? {
        let jid = displayJid(for: item)
        return rosterMap[rosterKey(owner: item.owner, jid: jid)]?.avatarUrl
    }

    static func badgeIcon(for category: XMPPNotificationsManager.Category) -> String {
        switch category {
        case .device:
            return "badge-circle-big-security"
        case .mention:
            return "at"
        case .info:
            return "badge-circle-big-info"
        case .contact:
            return "badge-circle-big-bell"
        }
    }

    static func titleText(for item: NotificationStorageItem, rosterMap: [String: RosterStorageItem]) -> String {
        let name = displayName(for: item, rosterMap: rosterMap)
        switch item.category {
        case .device:
            return L10n.format("notifications__item__new_login_format", fallback: "New login to server %@", arguments: [String(describing: name)])
        case .mention:
            return L10n.format("notifications__item__mentioned_you_format", fallback: "%@ mentioned you", arguments: [String(describing: name)])
        case .info:
            return L10n.format("notifications__item__information_from_format", fallback: "Information from %@", arguments: [String(describing: name)])
        case .contact:
            return name
        }
    }

    static func messageText(for item: NotificationStorageItem) -> String? {
        switch item.category {
        case .device:
            if let device = item.metadata?["device"] as? String,
               let client = item.metadata?["client"] as? String,
               device.isNotEmpty || client.isNotEmpty {
                return [client, device].filter(\.isNotEmpty).joined(separator: " • ")
            }
            return item.text ?? item.fallbackText
        case .mention:
            return item.text ?? item.fallbackText
        case .info:
            return (item.metadata?["text"] as? String) ?? item.text ?? item.fallbackText
        case .contact:
            return item.text ?? item.fallbackText
        }
    }

    static func sectionTitle(for date: Date) -> String {
        makeSectionTitleFormatter().string(from: date)
    }

}

extension MentionNotificationCard {
    struct Scope: Hashable {
        let owner: String
        let group: String
    }

    /// Fetch originals and group members in batches on the datasource queue.
    /// A stanza ID never falls through to a weaker, potentially reused origin ID.
    static func resolve(_ items: [NotificationStorageItem], in realm: Realm,
                        rosterMap: [String: RosterStorageItem]) -> [String: Self] {
        let scoped = Dictionary(grouping: items.filter(\.isMentionNotification)) {
            Scope(owner: $0.owner, group: $0.sourceChatJid ?? "")
        }
        var cards: [String: Self] = [:]
        for (scope, rows) in scoped {
            let owner = scope.owner
            let group = scope.group
            let stanzaIDs = rows.compactMap(\.sourceArchivedId).filter(\.isNotEmpty)
            let originIDs = rows.compactMap(\.sourceMessageId).filter(\.isNotEmpty)
            let messages = realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND (archivedId IN %@ OR messageId IN %@)",
                owner, group, ClientSynchronizationManager.ConversationType.group.rawValue, stanzaIDs, originIDs
            )
            let byStanza = Dictionary(grouping: messages, by: \.archivedId)
            let byOrigin = Dictionary(grouping: messages, by: \.messageId)
            let memberIDs = rows.compactMap(\.sourceSenderId) + messages.compactMap(\.groupchatAuthorId)
            let members = Dictionary(grouping: realm.objects(GroupMemberStorageItem.self).filter(
                "owner == %@ AND groupJID == %@ AND memberID IN %@", owner, group, memberIDs
            ), by: \.memberID)
            let snapshot = realm.object(ofType: GroupSnapshotStorageItem.self,
                forPrimaryKey: GroupStorageKey.groupPrimary(owner: owner, groupJID: group))
            guard MentionCardSource.permitsGroup(snapshot,
                primary: GroupStorageKey.groupPrimary(owner: owner, groupJID: group), in: realm) else { continue }
            let roster = rosterMap[NotificationsSupport.rosterKey(owner: owner, jid: group)]
            let groupName = MentionNotificationPreview.safeFallback(snapshot?.name)
                ?? MentionNotificationPreview.safeFallback(roster?.displayName)
                ?? (group.isEmpty ? L10n.text("notifications__mention__unknown_group", fallback: "Unknown group") : group)

            for item in rows {
                let metadata = item.metadata
                guard (item.sourceConversationType ?? .group) == .group,
                      group.isEmpty || item.associatedJid == nil || item.associatedJid == group,
                      item.mentionLinkStatus != .missing, item.mentionLinkStatus != .invalidated,
                      (metadata?["mentionExpiresAt"] as? Double ?? .infinity) > Date().timeIntervalSince1970 else { continue }
                let source = MentionCardSource(item, in: realm)
                let service = metadata?["xenService"] as? String
                if let service, service != NotificationSelectionKey.service(owner: owner, in: realm) { continue }
                let matches: [MessageStorageItem]
                if let id = item.sourceArchivedId, !id.isEmpty {
                    matches = byStanza[id] ?? []
                } else if let id = item.sourceMessageId, !id.isEmpty {
                    matches = byOrigin[id] ?? []
                } else {
                    matches = []
                }
                let preview: MentionNotificationPreview?
                if let message = matches.first {
                    guard matches.count == 1, source?.permits(message) == true else { continue }
                    preview = .local(message)
                } else if metadata?["mentionLocalSource"] == nil {
                    preview = .stored(in: item)
                } else {
                    preview = nil
                }
                let memberID = preview?.authorID ?? item.sourceSenderId
                let member = memberID.flatMap { members[$0]?.first }
                let author = MentionNotificationPreview.safeFallback(preview?.author)
                    ?? MentionNotificationPreview.safeFallback(member?.nickname)
                    ?? L10n.text("notifications__mention__unknown_author", fallback: "Unknown author")
                let legacy = group.isEmpty && item.originalSenderJid?.isNotEmpty == true
                let title = legacy
                    ? NotificationsSupport.titleText(for: item, rosterMap: rosterMap)
                    : L10n.format("notifications__mention__title_format", fallback: "%1$@ mentioned you in %2$@",
                                  arguments: [author, groupName])
                var parts: [String] = []
                if let preview {
                    if let attachments = LastChatAttachmentPreviewFormatter.text(for: preview.attachments) {
                        parts.append(attachments)
                    }
                    if preview.hasForward { parts.append(L10n.text("chat_message_forwarded_message", fallback: "Forwarded message")) }
                    if preview.hasContact { parts.append(L10n.text("chat_attachment_source_contact", fallback: "Contact")) }
                    if preview.hasLocation { parts.append(MessageStorageItem.locationDisplayText) }
                    if preview.hasSticker { parts.append(L10n.text("chat_message_sticker", fallback: "Sticker")) }
                } else if metadata?["mentionPreview"] == nil, metadata?["mentionLocalSource"] == nil,
                          let fallback = MentionNotificationPreview.safeFallback(item.text ?? item.fallbackText) {
                    parts.append(fallback)
                }
                let supplement = parts.joined(separator: "\n")
                if let preview, !preview.body.isEmpty { parts.insert(preview.body, at: 0) }
                let hasCopyableBody = !parts.isEmpty
                if parts.isEmpty {
                    parts.append(L10n.text("notifications__mention__not_loaded", fallback: "Message not loaded yet"))
                }
                cards[item.primary] = Self(
                    group: group.isEmpty ? nil : group, participantID: memberID,
                    avatar: preview?.avatar ?? MentionNotificationPreview.safeAvatar(member?.avatarURL),
                    title: title, body: parts.joined(separator: "\n"), runs: preview?.runs ?? [], source: source,
                    isTruncated: preview?.isTruncated ?? ((item.text ?? item.fallbackText)?.utf8.count ?? 0 > 4096),
                    supplement: preview == nil ? "" : supplement,
                    original: matches.first.map(MentionOriginalRevision.init), hasCopyableBody: hasCopyableBody,
                    maskSearchAddresses: snapshot?.privacyRaw != GroupPrivacy.publicGroup.rawValue,
                    canLoadOriginal: matches.isEmpty && source?.permitsLookup == true,
                    caption: preview?.body, hasContact: preview?.hasContact == true,
                    hasForward: preview?.hasForward == true
                )
            }
        }
        return cards
    }
}

class NotificationsListViewController: SimpleBaseViewController {

    internal static func mentionOpenRequest(for notification: NotificationStorageItem) -> ChatOpenMessageRequest? {
        guard notification.isMentionNotification, (notification.sourceConversationType ?? .group) == .group,
              let chatJid = notification.sourceChatJid, chatJid.isNotEmpty,
              notification.sourceArchivedId?.isNotEmpty == true || notification.sourceMessageId?.isNotEmpty == true else {
            return nil
        }

        return ChatOpenMessageRequest(
            chatJid: chatJid,
            owner: notification.owner,
            conversationType: notification.sourceConversationType ?? .group,
            anchor: ChatMessageAnchorRef(
                messagePrimary: nil,
                archivedId: notification.sourceArchivedId,
                messageId: notification.sourceMessageId,
                authorId: notification.sourceSenderId,
                bodyFingerprint: notification.sourceBodyFingerprint,
                sourceDate: notification.sourceMessageDate
            ),
            highlight: true,
            markReadOnVisible: true,
            source: .mentionNotification
        )
    }
    
    let emptyView: EmptyStateView = {
        let view = EmptyStateView()
        
        return view
    }()

    private let chatBackgroundBackdropView = ChatBackgroundBackdropView()
    private let navigationTitleView = ListNavigationTitleView(accessibilityIdentifier: "notifications.navigation.title")
    
    internal let tableView: UITableView = {
        let view = UITableView(frame: .zero, style: .insetGrouped)
        view.separatorStyle = .singleLine
        view.rowHeight = UITableView.automaticDimension
        view.estimatedRowHeight = 88
        view.cellLayoutMarginsFollowReadableWidth = true
        
        view.register(NotificationItemCell.self, forCellReuseIdentifier: NotificationItemCell.cellName)
        view.register(NotificationsSubscribtionsListViewController.ContactItemCell.self, forCellReuseIdentifier: NotificationsSubscribtionsListViewController.ContactItemCell.cellName)
        view.register(MenuItemHeaderTableCell.self, forCellReuseIdentifier: MenuItemHeaderTableCell.cellName)
        
        view.allowsSelection = true
        
        return view
    }()
        
    class Datasource {
        let title: String
        let key: String
        var childs: [DatasourceChild]
        
        init(title: String, key: String, childs: [DatasourceChild]) {
            self.title = title
            self.key = key
            self.childs = childs
        }
    }
    
    class DatasourceChild {
        var primary: String
        var category: XMPPNotificationsManager.Category
        var owner: String
        var jid: String
        var title: NSAttributedString
        var message: NSAttributedString?
        var key: String?
        var date: Date
        var avatarUrl: String?
        var badgeIcon: String
        var isRead: Bool
        var isHeader: Bool
        var mentionCard: MentionNotificationCard?
        var searchQuery = ""
        var notificationKey: NotificationSelectionKey?
        var contextTarget: NotificationContextTarget?
        var copyTarget: NotificationCopyTarget? { contextTarget?.copyTarget }
        
        init(primary: String, category: XMPPNotificationsManager.Category, owner: String, jid: String, title: NSAttributedString, message: NSAttributedString? = nil, key: String? = nil, date: Date, avatarUrl: String? = nil, badgeIcon: String, isRead: Bool, isHeader: Bool) {
            self.primary = primary
            self.category = category
            self.owner = owner
            self.jid = jid
            self.title = title
            self.message = message
            self.key = key
            self.date = date
            self.avatarUrl = avatarUrl
            self.badgeIcon = badgeIcon
            self.isRead = isRead
            self.isHeader = isHeader
        }
    }
    
    var datasource: [Datasource] = [] {
        didSet {
            if let target = activeContextTarget, !displaysContextTarget(target) { dismissNotificationMenu() }
            if let target = deletionWatch?.target, !displaysContextTarget(target) { dismissDeletionChoices() }
            if let target = textSelection?.snapshot?.target, !displaysCopyTarget(target) {
                finishTextSelection(success: false)
            }
            notificationCalendar?.updateNotificationDates(notificationDates)
            if isSelectingNotifications {
                selectedNotificationKeys.formIntersection(datasource.flatMap { $0.childs.compactMap(\.notificationKey) })
                updateSelectionControls()
            }
        }
    }
    private(set) var selectedNotificationKeys = Set<NotificationSelectionKey>()
    private(set) var isSelectingNotifications = false
    private var deletingNotifications = false
    private(set) var notificationCalendar: ChatSearchCalendarViewController?
    lazy var notificationPasteboard = UIPasteboard.general
    private var contextWatch: NotificationContextWatch?
    private var contextID: UUID?
    private weak var contextPreview: UIViewController?
    var activeContextTarget: NotificationContextTarget? { contextWatch?.target }
    var contextCopyTarget: NotificationCopyTarget? { activeContextTarget?.copyTarget }
    private var preparingDeletion = false
    private var deletionWatch: NotificationContextWatch?
    private weak var deletionAlert: UIAlertController?
    private var deletionInProgress: Bool {
        preparingDeletion || deletingNotifications || deletionAlert?.presentingViewController != nil
    }
    private weak var textSelection: NotificationTextSelectionViewController?
    private var expandedMentionPrimaries = Set<String>()
    private var searchRoute: NotificationSearchRoute?
    private var destinationKey: NotificationSelectionKey?
    private var awaitingRouteSnapshot = false
    private weak var searchBackfill: XMPPNotificationsManager?
    private var searchRouteTimeout: DispatchWorkItem?
    private var searchHighlightTimeout: DispatchWorkItem?
    private var listDidAppear = false
    private(set) var highlightedNotificationKey: NotificationSelectionKey?
    
    override func setupSubviews() {
        super.setupSubviews()
        self.view.addSubview(self.tableView)
        self.tableView.fillSuperviewWithOffset(top: 0, bottom: 0, left: 0, right: 0)
        self.emptyView.isHidden = !self.emptyScreenShowObserver.value
        self.view.addSubview(self.emptyView)
        self.emptyView.fillSuperview()
        self.view.bringSubviewToFront(self.emptyView)
    }
    
    override func configure() {
        super.configure()
        applyNotificationsNavigationAppearance()
        NavigationLargeTitlePolicy.apply(to: self)
        refreshContinuousSplitBackgroundAppearance()
        self.tableView.dataSource = self
        self.tableView.delegate = self
    }

    private func applyNotificationsNavigationAppearance() {
        NativeSectionNavigationBarPolicy.apply(to: self)
    }

    internal func refreshContinuousSplitBackgroundAppearance() {
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(self)
        chatBackgroundBackdropView.applyListBackground(to: tableView, emptyView: emptyView, in: self)
    }
    
    override func loadDatasource() {
        super.loadDatasource()
        self.scheduleDatasourceReload()
    }
    
    var emptyScreenShowObserver: BehaviorRelay<Bool> = BehaviorRelay(value: false)
    
    enum Filter: String {
        case all = "all"
        case security = "security"
        case mentions = "mentions"
        case info = "info"
    }

    internal static func hasNotificationRows(_ datasource: [Datasource]) -> Bool {
        datasource.contains { section in
            section.childs.contains { !$0.isHeader }
        }
    }

    internal static func emptyStateDescriptor(
        filter: Filter,
        hasResolvedSnapshot: Bool,
        isLoading: Bool,
        hasNotificationRows: Bool
    ) -> CoreListEmptyStateDescriptor? {
        guard hasResolvedSnapshot, !isLoading, !hasNotificationRows else {
            return nil
        }

        switch filter {
        case .all:
            return CoreListEmptyStateDescriptor(
                iconSystemName: "bell.circle",
                title: "No notifications yet".localizeString(id: "notifications_empty_title", arguments: []),
                subtitle: "Security alerts, mentions, and updates will appear here.".localizeString(id: "notifications_empty_subtitle", arguments: []),
                buttonTitle: nil,
                buttonAccessibilityIdentifier: nil,
                action: nil
            )
        case .security:
            return CoreListEmptyStateDescriptor(
                iconSystemName: "shield",
                title: "No security notifications yet".localizeString(id: "notifications_empty_security_title", arguments: []),
                subtitle: "Security alerts for your account will appear here.".localizeString(id: "notifications_empty_security_subtitle", arguments: []),
                buttonTitle: nil,
                buttonAccessibilityIdentifier: nil,
                action: nil
            )
        case .mentions:
            return CoreListEmptyStateDescriptor(
                iconSystemName: "at.circle",
                title: "No mentions yet".localizeString(id: "notifications_empty_mentions_title", arguments: []),
                subtitle: "When someone mentions you in a chat, it will appear here.".localizeString(id: "notifications_empty_mentions_subtitle", arguments: []),
                buttonTitle: nil,
                buttonAccessibilityIdentifier: nil,
                action: nil
            )
        case .info:
            return CoreListEmptyStateDescriptor(
                iconSystemName: "info.circle",
                title: "No information notifications yet".localizeString(id: "notifications_empty_info_title", arguments: []),
                subtitle: "Updates and system messages will appear here.".localizeString(id: "notifications_empty_info_subtitle", arguments: []),
                buttonTitle: nil,
                buttonAccessibilityIdentifier: nil,
                action: nil
            )
        }
    }
    
    var filter: BehaviorRelay<Filter> = BehaviorRelay(value: .all)
    var filterAccount: BehaviorRelay<String?> = BehaviorRelay(value: nil)
    var unreadOnly: BehaviorRelay<Bool> = BehaviorRelay(value: false)
    var filterMenu: UIMenu = UIMenu()
    internal let bottomSearchHostView = BottomSearchHostView(frame: .zero)
    internal let bottomOverlayInsetCoordinator = BottomOverlayInsetCoordinator()
    internal let notificationsCompactBottomBarView = FloatingBottomBarView(frame: .zero)
    private let datasourceQueue = DispatchQueue(label: "com.xabber.notifications.datasource", qos: .userInitiated)
    private var datasourceGeneration: Int = 0
    private(set) var notificationSearchQuery: String = ""
    private var unreadByAccount: [String: Int] = [:]
    private var lastConfiguredBarsState: (filter: Filter, account: String?, unreadOnly: Bool)?
    private var claimedMentionOpenNotificationPrimaries: Set<String> = []

#if DEBUG || CHAT_PERFORMANCE_LAB
    internal var mentionOpenAttemptObserverForTests:
        ((NotificationsMentionOpenAttemptDiagnostics) -> Void)?
    internal var mentionOpenDuplicateDropObserverForTests:
        ((String) -> Void)?
    internal var mentionOpenRealmEntryObserverForTests:
        ((NotificationsMentionOpenRealmEntryDiagnostics) -> Void)?

    internal var claimedMentionOpenNotificationPrimariesForTests: Set<String> {
        claimedMentionOpenNotificationPrimaries
    }

    /// Applies a production-derived datasource in focused entrypoint tests.
    /// Canonical P13 evidence must still use the real async datasource path.
    internal func applyMentionOpenDatasourceForTests(
        _ datasource: [Datasource]
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        let anchor = visibleNotificationAnchor()
        self.datasource = datasource
        reloadNotifications(preserving: anchor)
        reconcileMentionOpenClaimsAfterApplying(datasource)
    }
#endif

    internal final var isNotificationsCompactBottomBarHidden: Bool {
        notificationsCompactBottomBarView.superview == nil || notificationsCompactBottomBarView.isHidden
    }

    internal final var notificationsCompactBottomBarCenterTitle: String? {
        notificationsCompactBottomBarView.centerButton.title(for: .normal)
    }

    internal final var notificationsCompactBottomBarFilterButton: UIButton {
        notificationsCompactBottomBarView.leftButton
    }

    internal final var notificationsCompactBottomBarPrimaryButton: UIButton {
        notificationsCompactBottomBarView.centerButton
    }

    internal final var isNotificationsCompactUnreadFilterActive: Bool {
        unreadOnly.value
    }

    internal final var isNotificationsCompactReadAllButtonEnabled: Bool {
        notificationsCompactBottomBarView.centerButton.isEnabled
    }

    private var shouldUseNotificationsCompactBottomBar: Bool {
        effectiveHorizontalSizeClass == .compact
    }

    private var effectiveHorizontalSizeClass: UIUserInterfaceSizeClass {
        if let navigationSizeClass = navigationController?.traitCollection.horizontalSizeClass,
           navigationSizeClass != .unspecified {
            return navigationSizeClass
        }
        return traitCollection.horizontalSizeClass
    }

    struct DatasourceSnapshot {
        let datasource: [Datasource]
        let hasResolvedSnapshot: Bool
        var unreadByAccount: [String: Int] = [:]
    }

    internal static func enabledOwnerJids(in realm: Realm) -> [String] {
        realm.objects(AccountStorageItem.self)
            .filter("enabled == true")
            .toArray()
            .compactMap { $0.jid }
    }

    private func matchingEnabledOwners(in realm: Realm) -> [String] {
        let owners = Self.enabledOwnerJids(in: realm)
        if let filterAccount = filterAccount.value {
            return owners.contains(filterAccount) ? [filterAccount] : []
        }
        return owners
    }

    func matchingUnreadNotificationCount() -> Int {
        do {
            let realm = try WRealm.safe()
            return NotificationsSupport.unreadVisibleCount(
                in: realm,
                owners: matchingEnabledOwners(in: realm),
                filter: filter.value,
                filterAccount: nil
            )
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
            return 0
        }
    }

    private enum SearchPlacement { case compact, regular, selecting }
    private var searchPlacement: SearchPlacement?
    private var movingSearch = false
    private var compactSearchExpanded = false
    private var searchSelection: NSRange?
    private var searchPlacementRevision = 0

    // A standalone field stays in the list navigation bar. No search
    // presentation needs to finish before a split column can change width again.
    private lazy var regularSearchBar: UISearchBar = {
        let bar = UISearchBar(frame: CGRect(x: 0, y: 0, width: 200, height: 44))
        bar.searchBarStyle = .minimal
        bar.placeholder = L10n.text("search", fallback: "Search")
        bar.searchTextField.accessibilityIdentifier = "notifications.search.regular"
        bar.searchTextField.clearButtonMode = .always
        bar.searchTextField.returnKeyType = .done
        bar.delegate = self
        return bar
    }()
    private lazy var regularSearchWidth: NSLayoutConstraint = {
        let width = regularSearchBar.widthAnchor.constraint(equalToConstant: 200)
        width.priority = .defaultHigh
        width.isActive = true
        return width
    }()
    private lazy var regularSearchItem: UIBarButtonItem = {
        let item = UIBarButtonItem(customView: regularSearchBar)
        if #available(iOS 26.0, *) { item.hidesSharedBackground = true }
        return item
    }()

    private func updateRegularSearchWidth() {
        guard searchPlacement == .regular else { return }
        let width = max(112, min(300, floor(view.bounds.width * 0.32)))
        if regularSearchWidth.constant != width { regularSearchWidth.constant = width }
    }

    private func setNotificationQuery(_ text: String?) {
        guard !movingSearch else { return }
        let query = text ?? ""
        guard query != notificationSearchQuery else { return }
        cancelSearchRoute()
        searchSelection = nil
        notificationSearchQuery = query
        scheduleDatasourceReload()
    }

    private func transferFocus(_ focused: Bool, to field: UITextField, anchor: (String, CGFloat)?) {
        let revision = searchPlacementRevision
        let query = notificationSearchQuery
        let selection = searchSelection
        let restore = { [weak self, weak field] in
            guard let self, let field, revision == self.searchPlacementRevision,
                  self.notificationSearchQuery == query else { return }
            if focused && !field.isFirstResponder {
                field.becomeFirstResponder()
            }
            if let selection, let begin = field.position(from: field.beginningOfDocument, offset: selection.location),
               let end = field.position(from: begin, offset: selection.length) {
                field.selectedTextRange = field.textRange(from: begin, to: end)
            }
        }
        restore()
        // UIKit can attach the navigation search bar one layout pass later.
        DispatchQueue.main.async { [weak self] in
            guard let self, revision == self.searchPlacementRevision,
                  self.notificationSearchQuery == query else { return }
            if focused && !field.isFirstResponder { restore() }
            guard !self.tableView.isDragging, !self.tableView.isDecelerating else { return }
            self.restoreNotificationAnchor(anchor)
        }
    }

    internal final func configureNotificationsBottomSearchIfNeeded() {
        guard isViewLoaded, !movingSearch else { return }
        let next: SearchPlacement = isSelectingNotifications ? .selecting :
            (shouldUseNotificationsCompactBottomBar ? .compact : .regular)
        guard next != searchPlacement else { return }
        movingSearch = true
        defer { movingSearch = false }
        let anchor = visibleNotificationAnchor()
        let oldField: UITextField?
        switch searchPlacement {
        case .compact:
            compactSearchExpanded = bottomSearchHostView.isExpanded
            oldField = bottomSearchHostView.searchTextField
        case .regular:
            oldField = regularSearchBar.searchTextField
        default:
            oldField = nil
        }
        let focused = oldField?.isFirstResponder == true
        if let field = oldField, let range = field.selectedTextRange {
            searchSelection = NSRange(location: field.offset(from: field.beginningOfDocument, to: range.start),
                                      length: field.offset(from: range.start, to: range.end))
        }
        searchPlacement = next
        searchPlacementRevision += 1
        if next != .regular, let leading = navigationItem.leftBarButtonItems,
           leading.contains(where: { $0 === regularSearchItem }) {
            regularSearchBar.resignFirstResponder()
            navigationItem.setLeftBarButtonItems(leading.filter { $0 !== regularSearchItem }, animated: false)
        }
        if next != .compact {
            bottomSearchHostView.setExpanded(false, animated: false)
            bottomSearchHostView.isHidden = true
            notificationsCompactBottomBarView.isHidden = true
        }
        switch next {
        case .selecting:
            break
        case .regular:
            regularSearchBar.text = notificationSearchQuery
            updateRegularSearchWidth()
            var leading = navigationItem.leftBarButtonItems ?? []
            if !leading.contains(where: { $0 === regularSearchItem }) {
                leading.append(regularSearchItem)
                navigationItem.setLeftBarButtonItems(leading, animated: false)
            }
            navigationController?.navigationBar.layoutIfNeeded()
            transferFocus(focused, to: regularSearchBar.searchTextField, anchor: anchor)
        case .compact:
            BottomInPlaceSearchHostHelper.install(searchView: bottomSearchHostView, in: view)
            bottomSearchHostView.isHidden = false
            let field = bottomSearchHostView.searchTextField
            field.placeholder = L10n.text("search", fallback: "Search")
            bottomSearchHostView.onTransitionPhaseChanged = { [weak self] _ in
                self?.notificationBottomSearchPresentationStateDidChange()
            }
            bottomSearchHostView.onQueryChanged = { [weak self] query in self?.setNotificationQuery(query) }
            bottomSearchHostView.onCancel = { [weak self] in self?.setNotificationQuery(nil) }
            bottomSearchHostView.setQuery(notificationSearchQuery, notify: false)
            let expand = focused || compactSearchExpanded || !notificationSearchQuery.isEmpty
            bottomSearchHostView.setExpanded(expand, animated: false)
            if !focused { field.resignFirstResponder() }
            transferFocus(focused, to: field, anchor: anchor)
        }
        updateNotificationsTableInsetsForBottomSearch()
    }

    private func notificationBottomSearchPresentationStateDidChange() {
        updateNotificationsCompactBottomBarState()
        if isViewLoaded {
            view.bringSubviewToFront(bottomSearchHostView)
        }
    }

    internal final func installNotificationsCompactBottomBarIfNeeded() {
        guard isViewLoaded, shouldUseNotificationsCompactBottomBar else { return }
        guard bottomSearchHostView.superview != nil else { return }

        guard notificationsCompactBottomBarView.superview == nil else {
            view.bringSubviewToFront(notificationsCompactBottomBarView)
            view.bringSubviewToFront(bottomSearchHostView)
            return
        }

        view.addSubview(notificationsCompactBottomBarView)
        notificationsCompactBottomBarView.leftButton.addTarget(
            self,
            action: #selector(onNotificationsCompactUnreadFilterButtonTouchUpInside),
            for: .touchUpInside
        )
        notificationsCompactBottomBarView.centerButton.addTarget(
            self,
            action: #selector(onNotificationsCompactReadAllButtonTouchUpInside),
            for: .touchUpInside
        )

        NSLayoutConstraint.activate([
            notificationsCompactBottomBarView.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -FloatingBottomBarView.Metrics.bottomOffset
            ),
            notificationsCompactBottomBarView.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: FloatingBottomBarView.Metrics.horizontalInset
            ),
            notificationsCompactBottomBarView.trailingAnchor.constraint(
                equalTo: bottomSearchHostView.collapsedButton.leadingAnchor,
                constant: -NativeGlassBarStyle.interItemSpacing
            ),
            notificationsCompactBottomBarView.heightAnchor.constraint(equalToConstant: FloatingBottomBarView.Metrics.height)
        ])

        view.bringSubviewToFront(notificationsCompactBottomBarView)
        view.bringSubviewToFront(bottomSearchHostView)
    }

    internal final func updateNotificationsCompactBottomBarState() {
        guard isViewLoaded else { return }
        defer {
            if let overlay = notificationCalendar?.viewIfLoaded, overlay.superview === view {
                view.bringSubviewToFront(overlay)
            }
        }

        if shouldUseNotificationsCompactBottomBar {
            configureNotificationsBottomSearchIfNeeded()
            installNotificationsCompactBottomBarIfNeeded()
        } else {
            configureNotificationsBottomSearchIfNeeded()
        }

        let hasMatchingUnreadNotifications = matchingUnreadNotificationCount() > 0
        defer { if isSelectingNotifications { notificationsCompactBottomBarView.centerButton.isEnabled = false } }
        if !hasMatchingUnreadNotifications, unreadOnly.value {
            unreadOnly.accept(false)
        }

        let isActive = unreadOnly.value
        notificationsCompactBottomBarView.leftButton.accessibilityIdentifier = "notifications_unread_filter_button"
        notificationsCompactBottomBarView.leftButton.accessibilityLabel = L10n.text("notifications__filter__unread_accessibility_label", fallback: "Unread notifications filter")
        notificationsCompactBottomBarView.updateLeftButton(
            imageName: isActive ? "bell.badge.fill" : "bell",
            isActive: isActive
        )

        let readAllTitle = "Read all".localizeString(id: "notifications_read_all_button", arguments: [])
        notificationsCompactBottomBarView.setCenterButtonTitle(
            readAllTitle,
            accessibilityIdentifier: "notifications_read_all_bottom_button",
            accessibilityLabel: readAllTitle
        )
        notificationsCompactBottomBarView.applyActionPresentation(
            .init(
                isLeftVisible: hasMatchingUnreadNotifications,
                isCenterVisible: hasMatchingUnreadNotifications
            )
        )
        notificationsCompactBottomBarView.isHidden = isSelectingNotifications || !shouldUseNotificationsCompactBottomBar ||
            bottomSearchHostView.hidesUnderlyingActions
        notificationsCompactBottomBarView.refreshAppearance()

        if notificationsCompactBottomBarView.superview != nil {
            view.bringSubviewToFront(notificationsCompactBottomBarView)
            view.bringSubviewToFront(bottomSearchHostView)
        }
        updateNotificationsTableInsetsForBottomSearch()
    }

    internal final func updateNotificationsTableInsetsForBottomSearch() {
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        let coversContent = searchPlacement == .regular && keyboard.height > view.safeAreaInsets.bottom
        bottomOverlayInsetCoordinator.apply(
            to: tableView,
            in: view,
            overlays: [notificationsCompactBottomBarView, bottomSearchHostView],
            additionalFrames: coversContent ? [keyboard] : []
        )
    }

    @objc
    private final func onNotificationsCompactUnreadFilterButtonTouchUpInside(_ sender: UIButton) {
        unreadOnly.accept(!unreadOnly.value)
        updateNotificationsCompactBottomBarState()
    }

    @objc
    private final func onNotificationsCompactReadAllButtonTouchUpInside(_ sender: UIButton) {
        markMatchingUnreadNotificationsRead()
    }
    
    func accountAction(owner: String, name: String, unread: Int) -> UIAction {
        let count = NumberFormatter.localizedString(from: NSNumber(value: unread), number: .decimal)
        let title = unread == 0 ? name : L10n.format("notifications__filter__account_count",
            fallback: "%1$@ (%2$@)", arguments: [name, count])
        let action = UIAction(title: title, image: imageLiteral("person.crop.circle"),
                              state: filterAccount.value == owner ? .on : .off) { [weak self] _ in
            self?.shouldFilterBy(account: owner)
        }
        action.accessibilityLabel = name
        action.accessibilityValue = L10n.format("notifications__filter__account_unread",
            fallback: "Unread notifications (%@)", arguments: [count])
        return action
    }

    func configureBars(animated: Bool = false) {
        if isSelectingNotifications {
            updateSelectionControls()
            return
        }
        title = L10n.text("notifications__screen__title", fallback: "Notifications")
        navigationTitleView.titleLabel.text = title
        if navigationItem.titleView !== navigationTitleView {
            navigationItem.titleView = navigationTitleView
        }
        lastConfiguredBarsState = (filter: filter.value, account: filterAccount.value, unreadOnly: unreadOnly.value)
        let symbol = UIDevice.current.userInterfaceIdiom == .phone ? "line.3.horizontal.decrease" : "ellipsis.circle"
        let button = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: nil)
        button.accessibilityIdentifier = "notifications_filter_menu_button"
        var childs: [UIMenuElement] = [
            UIAction(
                title: L10n.text("notifications__filter__all", fallback: "All"),
                image: imageLiteral("bell"),
                identifier: .none,
                discoverabilityTitle: L10n.text("notifications_list__discoverability_title__displays_all_notifications", fallback: "Displays all notifications"),
                attributes: [],
                state: filter.value == .all ? .on : .off,
                handler: { action in
                    self.shouldFilterBy(category: Filter.all.rawValue)
                }),
            UIAction(
                title: L10n.text("notifications__category__security", fallback: "Security"),
                image: imageLiteral("shield"),
                identifier: .none,
                discoverabilityTitle: nil,
                attributes: [],
                state: filter.value == .security ? .on : .off,
                handler: { action in
                    self.shouldFilterBy(category: Filter.security.rawValue)
                }),
            UIAction(
                title: L10n.text("notifications__category__mentions", fallback: "Mentions"),
                image: imageLiteral("at"),
                identifier: .none,
                discoverabilityTitle: nil,
                attributes: [],
                state: filter.value == .mentions ? .on : .off,
                handler: { action in
                    self.shouldFilterBy(category: Filter.mentions.rawValue)
                }),
            UIAction(
                title: L10n.text("notifications__category__information", fallback: "Information"),
                image: imageLiteral("info.circle"),
                identifier: .none,
                discoverabilityTitle: nil,
                attributes: [],
                state: filter.value == .info ? .on : .off,
                handler: { action in
                    self.shouldFilterBy(category: Filter.info.rawValue)
                }),
        ]
        switch CommonConfigManager.shared.interfaceType {
        case .tabs:
            break
        case .split:
            if UIDevice.current.userInterfaceIdiom == .pad {
                childs = []
            }
        }
        do {
            let realm = try WRealm.safe()
            let accountActions: [UIMenuElement] = realm
                .objects(AccountStorageItem.self)
                .filter("enabled == true")
                .toArray()
                .map { item in
                    accountAction(owner: item.jid, name: item.username, unread: unreadByAccount[item.jid] ?? 0)
                }

            if accountActions.count > 1 {
                childs.append(
                    UIMenu(
                        title: L10n.text("notifications__filter__accounts", fallback: "Accounts"),
                        options: [.displayInline],
                        children: accountActions
                    )
                )
            }
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
        }
        
        if childs.isEmpty { button.accessibilityIdentifier = "notifications_actions_menu_button" }
        let calendar = UIAction(title: L10n.text("chat_search_calendar", fallback: "Calendar"),
                                image: UIImage(systemName: "calendar")) { [weak self] _ in
            self?.showNotificationCalendar()
        }
        calendar.accessibilityIdentifier = "notifications_calendar"
        let select = UIAction(title: L10n.text("common__action__select", fallback: "Select"),
                              image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
            self?.beginNotificationSelection()
        }
        select.accessibilityIdentifier = "notifications_select"
        childs.append(UIMenu(options: .displayInline, children: [calendar, select]))
        filterMenu = UIMenu(children: childs)
        
        button.menu = filterMenu
        
        let readAllNotificationsButton = UIBarButtonItem(image: imageLiteral("checkmark"), style: .plain, target: self, action: #selector(onReadAllNotifications))
        readAllNotificationsButton.accessibilityIdentifier = "notifications_mark_all_read_button"
        updateNotificationsCompactBottomBarState()
        navigationItem.setRightBarButtonItems(
            shouldUseNotificationsCompactBottomBar ? [button] : [button, readAllNotificationsButton],
            animated: animated
        )
    }
        
    @objc
    private func onReadAllNotifications(_ sender: AnyObject) {
        markMatchingUnreadNotificationsRead()
    }

    private func markMatchingUnreadNotificationsRead() {
        guard !isSelectingNotifications, !deletingNotifications else { return }
        self.datasource.forEach {
            $0.childs.forEach {
                $0.isRead = true
            }
        }
        self.tableView.visibleCells.forEach {
            ($0 as? NotificationsSubscribtionsListViewController.ContactItemCell)?.updateReadState(true, animated: true)
            ($0 as? NotificationItemCell)?.updateReadState(true, animated: true)
        }
        do {
            let realm = try WRealm.safe()
            let owners = matchingEnabledOwners(in: realm)
            let targetPrimaries = NotificationsSupport.notifications(
                in: realm,
                owners: owners,
                filter: self.filter.value,
                unreadOnly: true
            ).map(\.primary)
            var messagePrimariesByOwner: [String: Set<String>] = [:]
            var affectedChatsByOwner: [String: Set<String>] = [:]
            let includesAllCategories = self.filter.value == .all
            var markers: [String: (id: String, node: String)] = [:]
            try realm.write {
                targetPrimaries.forEach { primary in
                    guard let item = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: primary),
                          item.isRead == false else {
                        return
                    }
                    item.markExplicitlyRead()
                    if includesAllCategories, markers[item.owner] == nil {
                        // A mention row's jid is the group. Markers always go
                        // to the account's discovered notification service.
                        let key = XMPPNotificationsManagerStorageItem.genPrimary(owner: item.owner)
                        if let node = realm.object(ofType: XMPPNotificationsManagerStorageItem.self,
                                                   forPrimaryKey: key)?.node {
                            markers[item.owner] = (item.messageId, node)
                        }
                    }
                    guard item.category == .mention else {
                        return
                    }
                    if let sourceChatJid = MentionNotificationSync.groupchatJidForLastChatMentionState(from: item) {
                        affectedChatsByOwner[item.owner, default: []].insert(sourceChatJid)
                    }
                    let result = MentionNotificationSync.reconcile(notification: item, in: realm)
                    if let messagePrimary = result.linkedMessagePrimaryToMarkRead {
                        messagePrimariesByOwner[item.owner, default: []].insert(messagePrimary)
                    }
                }
                markers = markers.filter { owner, _ in
                    realm.objects(NotificationStorageItem.self)
                        .filter("owner == %@ AND isRead == false", owner).isEmpty
                }
                affectedChatsByOwner.forEach { owner, chats in
                    MentionNotificationSync.refreshLastChatMentionIds(owner: owner, groupchatJids: chats, in: realm)
                }
            }
            messagePrimariesByOwner.forEach { owner, primaries in
                primaries.forEach {
                    AccountManager.shared.find(for: owner)?.messages.readMessage($0, last: false)
                }
            }
            for (owner, marker) in markers {
                guard let account = AccountManager.shared.find(for: owner),
                      account.xmppStream.isAuthenticated else { continue }
                account.action { user, stream in
                    user.notifications.acknowledgeReadSelection(stream, messageID: marker.id, node: marker.node)
                }
            }
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
        }
        updateNotificationsCompactBottomBarState()
        scheduleDatasourceReload()
    }

    private func headerSection(for filter: Filter) -> Datasource? {
        switch filter {
        case .all:
            return nil
        case .security:
            return Datasource(title: "", key: "", childs: [
                DatasourceChild(
                    primary: "security_item_header",
                    category: .device,
                    owner: "",
                    jid: "",
                    title: NSAttributedString(string: L10n.text("notifications__category__security", fallback: "Security")),
                    message: NSAttributedString(string: L10n.text("notifications__category__security_description", fallback: "Notifications about new logins, device changes, and activity on your account.")),
                    key: nil,
                    date: Date(),
                    avatarUrl: nil,
                    badgeIcon: "custom.shield.pattern.checkered.square.fill",
                    isRead: true,
                    isHeader: true
                )
            ])
        case .mentions:
            return Datasource(title: "", key: "", childs: [
                DatasourceChild(
                    primary: "mention_item_header",
                    category: .mention,
                    owner: "",
                    jid: "",
                    title: NSAttributedString(string: L10n.text("notifications__category__mentions", fallback: "Mentions")),
                    message: NSAttributedString(string: L10n.text("notifications__category__mentions_description", fallback: "Alerts when you are tagged in conversations, helping you stay aware of relevant discussions.")),
                    key: nil,
                    date: Date(),
                    avatarUrl: nil,
                    badgeIcon: NotificationsSupport.badgeIcon(for: .mention),
                    isRead: true,
                    isHeader: true
                )
            ])
        case .info:
            return Datasource(title: "", key: "", childs: [
                DatasourceChild(
                    primary: "info_item_header",
                    category: .info,
                    owner: "",
                    jid: "",
                    title: NSAttributedString(string: L10n.text("notifications__category__information", fallback: "Information")),
                    message: NSAttributedString(string: L10n.text("notifications__category__information_description", fallback: "Updates, tips, and system messages from server operators and various contacts to keep you informed about features, maintenance, and app-related news.")),
                    key: nil,
                    date: Date(),
                    avatarUrl: nil,
                    badgeIcon: "info.square.fill",
                    isRead: true,
                    isHeader: true
                )
            ])
        }
    }

    private func notificationItemToDatasourceChild(_ item: NotificationStorageItem, rosterMap: [String: RosterStorageItem],
                                                   card: MentionNotificationCard?) -> DatasourceChild? {
        guard item.category != .contact else {
            return nil
        }

        let title = card?.formattedTitle() ?? NSAttributedString(
            string: NotificationsSupport.titleText(for: item, rosterMap: rosterMap),
            attributes: [
                .font: UIFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: UIColor.label
            ]
        )
        let message = card?.formattedBody() ?? NotificationsSupport.messageText(for: item).map {
            NSAttributedString(
                string: $0,
                attributes: [
                    .font: UIFont.systemFont(ofSize: 14, weight: .regular),
                    .foregroundColor: UIColor.secondaryLabel
                ]
            )
        }

        let child = DatasourceChild(
            primary: item.primary,
            category: item.category,
            owner: item.owner,
            jid: item.jid,
            title: title,
            message: message,
            key: item.jid,
            date: item.date,
            avatarUrl: card?.group == nil ? NotificationsSupport.avatarUrl(for: item, rosterMap: rosterMap) : card?.avatar,
            badgeIcon: NotificationsSupport.badgeIcon(for: item.category),
            isRead: item.isRead,
            isHeader: false
        )
        child.mentionCard = card
        return child
    }

    private func mapResultByDate(_ items: [NotificationStorageItem], rosterMap: [String: RosterStorageItem],
                                 in realm: Realm, searchQuery: String?) -> [Datasource] {
        var currentDate: String? = nil
        var out: [Datasource] = []
        let cards = MentionNotificationCard.resolve(items, in: realm, rosterMap: rosterMap)
        let services = Dictionary(uniqueKeysWithValues: Set(items.map(\.owner)).map {
            ($0, NotificationSelectionKey.service(owner: $0, in: realm))
        })

        items.forEach { item in
            let card = cards[item.primary]
            guard !item.isMentionNotification || card != nil,
                  NotificationsSupport.notification(item, rosterMap: rosterMap,
                    matchesSearchQuery: searchQuery, mentionCard: card, in: realm) else { return }
            let newDate = NotificationsSupport.sectionTitle(for: item.date)
            guard let child = notificationItemToDatasourceChild(item, rosterMap: rosterMap, card: card) else {
                return
            }

            child.searchQuery = searchQuery ?? ""
            let key = NotificationSelectionKey(item, service: services[item.owner] ?? nil)
            child.notificationKey = key
            child.contextTarget = NotificationContextTarget(item, key: key, card: card, body: child.message?.string)
            if newDate != currentDate {
                currentDate = newDate
                out.append(
                    Datasource(
                        title: newDate,
                        key: "notifications",
                        childs: [child]
                    )
                )
            } else {
                out.last?.childs.append(child)
            }
        }

        return out
    }

    func buildDatasourceSnapshot(
        filter: Filter,
        filterAccount: String?,
        unreadOnly: Bool = false,
        searchQuery: String? = nil
    ) -> DatasourceSnapshot {
        do {
            let realm = try WRealm.safe()
            let owners = Self.enabledOwnerJids(in: realm)
            let counts = NotificationsSupport.accountUnreadCounts(in: realm, owners: owners)
            let datasource = NotificationsListCoordinator.deriveState(
                realm: realm,
                owners: owners,
                filter: filter,
                filterAccount: filterAccount,
                unreadOnly: unreadOnly,
                searchQuery: searchQuery,
                incoming: counts,
                headerBuilder: self.headerSection(for:),
                listMapper: { self.mapResultByDate($0, rosterMap: $1, in: realm, searchQuery: searchQuery) }
            ).listDatasource
            return DatasourceSnapshot(datasource: datasource, hasResolvedSnapshot: filterAccount != nil || owners.isNotEmpty,
                                      unreadByAccount: counts.total)
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
            return DatasourceSnapshot(datasource: [], hasResolvedSnapshot: false)
        }
    }

    private func childNeedsReload(old: DatasourceChild, new: DatasourceChild) -> Bool {
        old.primary != new.primary ||
        old.contextTarget != new.contextTarget ||
        old.notificationKey != new.notificationKey ||
        old.category != new.category ||
        old.owner != new.owner ||
        old.jid != new.jid ||
        old.title.string != new.title.string ||
        old.message?.string != new.message?.string ||
        old.searchQuery != new.searchQuery ||
        old.mentionCard != new.mentionCard ||
        old.key != new.key ||
        old.date != new.date ||
        old.avatarUrl != new.avatarUrl ||
        old.badgeIcon != new.badgeIcon ||
        old.isRead != new.isRead ||
        old.isHeader != new.isHeader
    }

    private func compatibleSectionShape(old: [Datasource], new: [Datasource]) -> Bool {
        guard old.count == new.count else { return false }
        return zip(old, new).allSatisfy { oldSection, newSection in
            oldSection.key == newSection.key &&
            oldSection.childs.count == newSection.childs.count &&
            zip(oldSection.childs, newSection.childs).allSatisfy { $0.primary == $1.primary }
        }
    }

    private func changedSectionsAndRows(old: [Datasource], new: [Datasource]) -> (sections: IndexSet, rows: [IndexPath]) {
        var changedSections = IndexSet()
        var changedRows: [IndexPath] = []

        for (sectionIndex, pair) in zip(old.indices, zip(old, new)) {
            let oldSection = pair.0
            let newSection = pair.1

            if oldSection.title != newSection.title || oldSection.key != newSection.key {
                changedSections.insert(sectionIndex)
                continue
            }

            for (rowIndex, childPair) in zip(oldSection.childs.indices, zip(oldSection.childs, newSection.childs)) {
                if childNeedsReload(old: childPair.0, new: childPair.1) {
                    changedRows.append(IndexPath(row: rowIndex, section: sectionIndex))
                }
            }
        }

        return (changedSections, changedRows)
    }

    private func updateBarsIfNeeded(filter: Filter, filterAccount: String?, unreadOnly: Bool, counts: [String: Int]) {
        let state = (filter: filter, account: filterAccount, unreadOnly: unreadOnly)
        guard unreadByAccount != counts || lastConfiguredBarsState?.filter != state.filter ||
            lastConfiguredBarsState?.account != state.account ||
            lastConfiguredBarsState?.unreadOnly != state.unreadOnly else {
            return
        }
        unreadByAccount = counts
        lastConfiguredBarsState = state
        configureBars(animated: false)
    }

    private func visibleNotificationAnchor() -> (String, CGFloat)? {
        guard !tableView.isDragging, !tableView.isDecelerating,
              tableView.contentOffset.y > -tableView.adjustedContentInset.top + 1,
              let path = tableView.indexPathsForVisibleRows?.sorted().first(where: {
                  datasource.indices.contains($0.section) && datasource[$0.section].key == "notifications" &&
                    datasource[$0.section].childs.indices.contains($0.row)
              }) else { return nil }
        return (datasource[path.section].childs[path.row].primary, tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
    }

    private func resizeMentionRow() {
        let anchor = visibleNotificationAnchor()
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates(nil)
            restoreNotificationAnchor(anchor)
        }
    }

    private func reloadNotifications(preserving anchor: (String, CGFloat)?) {
        tableView.reloadData()
        restoreNotificationAnchor(anchor)
    }

    private func restoreNotificationAnchor(_ anchor: (String, CGFloat)?) {
        guard let (primary, offset) = anchor, searchRoute == nil, highlightedNotificationKey == nil else { return }
        for (index, section) in datasource.enumerated() where section.key == "notifications" {
            guard let row = section.childs.firstIndex(where: { $0.primary == primary }) else { continue }
            let path = IndexPath(row: row, section: index)
            tableView.scrollToRow(at: path, at: .top, animated: false)
            tableView.layoutIfNeeded()
            let top = -tableView.adjustedContentInset.top
            let bottom = tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
            tableView.contentOffset.y = max(top, min(tableView.rectForRow(at: path).minY - offset, bottom))
            return
        }
    }

    private func scheduleDatasourceReload() {
        datasourceGeneration += 1
        let generation = datasourceGeneration
        let filter = self.filter.value
        let filterAccount = self.filterAccount.value
        let unreadOnly = self.unreadOnly.value
        let searchQuery = self.notificationSearchQuery

        datasourceQueue.async {
            let snapshot = self.buildDatasourceSnapshot(
                filter: filter,
                filterAccount: filterAccount,
                unreadOnly: unreadOnly,
                searchQuery: searchQuery
            )
            DispatchQueue.main.async {
                guard generation == self.datasourceGeneration else {
                    return
                }
                let previousDatasource = self.datasource
                let isCompatible = self.compatibleSectionShape(old: previousDatasource, new: snapshot.datasource)
                let anchor = isCompatible ? nil : self.visibleNotificationAnchor()
                self.datasource = snapshot.datasource
                defer { self.finishSearchRouteAfterReload() }
                self.expandedMentionPrimaries.formIntersection(snapshot.datasource.flatMap { $0.childs.map(\.primary) })
                // Updating the bars forces a synchronous table layout. Commit any
                // section/count changes before UIKit can request an old index path.
                if !isCompatible { self.reloadNotifications(preserving: anchor) }
                self.reconcileMentionOpenClaimsAfterApplying(snapshot.datasource)
                let descriptor = Self.emptyStateDescriptor(
                    filter: filter,
                    hasResolvedSnapshot: snapshot.hasResolvedSnapshot,
                    isLoading: false,
                    hasNotificationRows: Self.hasNotificationRows(snapshot.datasource)
                )
                if let descriptor = descriptor {
                    self.emptyView.accessibilityIdentifier = "notifications_empty_view"
                    self.emptyView.configure(descriptor: descriptor, onButtonTouchUp: nil)
                }
                let shouldShowEmptyState = descriptor != nil
                self.emptyScreenShowObserver.accept(shouldShowEmptyState)
                self.emptyView.isHidden = !shouldShowEmptyState
                self.updateBarsIfNeeded(filter: filter, filterAccount: filterAccount, unreadOnly: unreadOnly,
                                        counts: snapshot.unreadByAccount)
                self.updateNotificationsCompactBottomBarState()
                guard isCompatible else { return }

                let changes = self.changedSectionsAndRows(old: previousDatasource, new: snapshot.datasource)
                if changes.sections.isEmpty && changes.rows.isEmpty {
                    return
                }

                UIView.performWithoutAnimation {
                    if !changes.sections.isEmpty {
                        self.tableView.reloadSections(changes.sections, with: .none)
                    }
                    let rowReloads = changes.rows.filter { !changes.sections.contains($0.section) }
                    if rowReloads.isNotEmpty {
                        self.tableView.reloadRows(at: rowReloads, with: .none)
                    }
                }
            }
        }
    }
    
    private func makeNotificationsBackButton() -> UIBarButtonItem {
        let button = UIBarButtonItem(
            image: imageLiteral("chevron.left"),
            style: .plain,
            target: self,
            action: #selector(onBackButtonTouchUpInside)
        )
        button.accessibilityIdentifier = "notifications_back_to_chats_button"
        return button
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateRegularSearchWidth()
        refreshContinuousSplitBackgroundAppearance()
        updateNotificationsTableInsetsForBottomSearch()
    }

    override func observer() {
        super.observer()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadNotificationsBackground),
            name: .chatBackgroundChanged,
            object: nil
        )
    }

    @objc private func reloadNotificationsBackground() {
        chatBackgroundBackdropView.reloadFromSettings()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(notificationDayChanged),
            name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(notificationDayChanged),
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(notificationDayChanged),
            name: .NSSystemTimeZoneDidChange, object: nil)
        self.tabBarController?.tabBar.isHidden = false
        self.tabBarController?.tabBar.layoutIfNeeded()
        NavigationLargeTitlePolicy.apply(to: self)
        switch CommonConfigManager.shared.interfaceType {
            case .tabs:
                break
            case .split:
//                self.splitViewController?.navigationItem.setLeftBarButtonItems([], animated: true)
                
                if UIDevice.current.userInterfaceIdiom != .pad {
                    self.navigationItem.setHidesBackButton(true, animated: false)
                    self.navigationItem.setLeftBarButton(makeNotificationsBackButton(), animated: false)
                }
        }
        configureNotificationsBottomSearchIfNeeded()
        updateNotificationsCompactBottomBarState()
        configureBars(animated: false)
    }
    
    weak var leftMenuDelegate: LeftMenuSelectRootScreenDelegate? = nil
    
    @objc
    private final func onBackButtonTouchUpInside(_ sender: UIBarButtonItem) {
        performNotificationsBackAction(resolveNotificationsBackAction())
    }

    private func resolveNotificationsBackAction() -> NotificationsBackAction {
        let exitAction = NavigationExitPolicy.action(
            for: NavigationExitPolicyContext(destination: self, route: .currentNavigationPush)
        )
        return NotificationsBackPolicy.action(
            exitAction: exitAction,
            hasChatsRootFallback: leftMenuDelegate != nil
        )
    }

    private func performNotificationsBackAction(_ action: NotificationsBackAction) {
        switch action {
        case .dismissModal:
            dismiss(animated: true)
        case .popNavigationStack:
            navigationController?.popViewController(animated: true)
        case .revealSplitList:
            splitViewController?.show(.primary)
        case .selectChatsRoot:
            leftMenuDelegate?.selectRootScreenAndCategory(screen: "chat", category: nil)
        case .none:
            break
        }
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshContinuousSplitBackgroundAppearance()
        NavigationLargeTitlePolicy.apply(to: self)
        configureNotificationsBottomSearchIfNeeded()
        self.configureBars(animated: false)
        updateNotificationsCompactBottomBarState()
        self.tabBarController?.tabBar.isHidden = false
        self.tabBarController?.tabBar.layoutIfNeeded()
        AccountManager.shared.users.forEach {
            user in
            if user.xmppStream.isAuthenticated {
                user.action { user, stream in
                    user.notifications.update(stream)
//                    user.notifications.readAll(stream)
                }
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)

        if isViewLoaded, previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            tableView.reloadData()
        }
        guard previousTraitCollection?.horizontalSizeClass != effectiveHorizontalSizeClass else {
            return
        }

        configureNotificationsBottomSearchIfNeeded()
        configureBars(animated: false)
        updateNotificationsCompactBottomBarState()
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        listDidAppear = true
        advanceSearchRoute()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // The next appearance subscribes again with a fresh Realm snapshot.
        datasourceGeneration += 1
        dismissNotificationMenu()
        listDidAppear = false
        cancelSearchRoute()
        notificationCalendar?.reset()
        notificationCalendar = nil
        claimedMentionOpenNotificationPrimaries.removeAll()
#if DEBUG || CHAT_PERFORMANCE_LAB
        mentionOpenAttemptObserverForTests = nil
        mentionOpenDuplicateDropObserverForTests = nil
        mentionOpenRealmEntryObserverForTests = nil
#endif
    }
    
    override func subscribe() {
        super.subscribe()

        do {
            let realm = try WRealm.safe()
            let accountsObserver = realm.objects(AccountStorageItem.self).filter("enabled == true")
            let notificationObserver = realm.objects(NotificationStorageItem.self).filter("shouldShow == true")
            Observable.combineLatest(
                filter.distinctUntilChanged(),
                filterAccount.distinctUntilChanged(),
                unreadOnly.distinctUntilChanged()
            )
            .debounce(.milliseconds(50), scheduler: MainScheduler.asyncInstance)
            .subscribe(onNext: { [weak self] filter, account, unread in
                guard let self, self.filter.value == filter, self.filterAccount.value == account,
                      self.unreadOnly.value == unread, !self.awaitingRouteSnapshot else { return }
                if filter != .all || account != nil || unread { self.cancelSearchRoute() }
                self.scheduleDatasourceReload()
                self.updateNotificationsCompactBottomBarState()
            }).disposed(by: bag)

            Observable
                .merge([
                    Observable.collection(from: accountsObserver).map { _ in () },
                    Observable.collection(from: realm.objects(XMPPNotificationsManagerStorageItem.self), keyPaths: ["node"]).map { _ in () },
                    // Privacy controls the row's copy target, search results and spoken text.
                    Observable.collection(from: realm.objects(GroupSnapshotStorageItem.self), keyPaths: ["privacyRaw"]).map { _ in () },
                    Observable.collection(from: notificationObserver).map { _ in () }
                ])
                .debounce(.milliseconds(200), scheduler: MainScheduler.asyncInstance)
                .subscribe { _ in
                    self.scheduleDatasourceReload()
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }.disposed(by: self.bag)
            
            // A roster update changes neither XEN nor the message. Re-resolve
            // just the visible rows, including their first-level forwards.
            Observable.merge([
                Observable.collection(from: realm.objects(GroupMemberStorageItem.self),
                    keyPaths: ["memberID", "jid", "groupJID", "owner"]).skip(1).map { _ in () },
                Observable.collection(from: realm.objects(GroupSelfMembershipStorageItem.self),
                    keyPaths: ["memberID", "stateRaw"]).skip(1).map { _ in () },
                Observable.collection(from: realm.objects(GroupSnapshotStorageItem.self),
                    keyPaths: ["name", "privacyRaw", "lifecycleStateRaw", "parentJID"]).skip(1).map { _ in () }
            ])
            .debounce(.milliseconds(150), scheduler: MainScheduler.asyncInstance)
            .subscribe(onNext: { [weak self] in
                for case let cell as NotificationItemCell in self?.tableView.visibleCells ?? [] {
                    cell.refreshMentionMembers()
                }
            }).disposed(by: bag)

            self.emptyScreenShowObserver
                .asObservable()
                .debounce(.milliseconds(1), scheduler: MainScheduler.asyncInstance)
                .subscribe { value in
                    self.emptyView.isHidden = !value
                } onError: { _ in
                    
                } onCompleted: {
                    
                } onDisposed: {
                    
                }.disposed(by: self.bag)
            
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
}

extension NotificationsListViewController: UITableViewDataSource {
    
    func numberOfSections(in tableView: UITableView) -> Int {
        return self.datasource.count
    }
    
//    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
//        if section == 0 && self.filter.value != .all {
//            return
//        }
//        var configuration = UIListContentConfiguration.sidebarHeader()
//
//        configuration.text = self.datasource[section].title
//        
//        configuration.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 20, leading: 6, bottom: 0, trailing: 6)
//        
//        (view as? UITableViewHeaderFooterView)?.contentConfiguration = configuration
//    }
    
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 0 && self.filter.value != .all {
            return nil
        }
        return self.datasource[section].title
    }
    
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        return nil
    }
    
//    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
//        if section == 0 && self.filter.value != .all {
//            return nil
//        }
//        let frame = CGRect(
//            origin: CGPoint(
//                x: 0,
//                y: 0
//            ),
//            size: CGSize(
//                width: self.view.bounds.width,
//                height: 34
//            )
//        )
//        let view = ChatViewController.FloatDateView(frame: frame)
//        view.configure(NSAttributedString(
//            string: self.datasource[section].title,
//            attributes: [
//                .font: UIFont.preferredFont(forTextStyle: .caption1),
//                .foregroundColor: UIColor.black,
//            ])
//        )
//        view.messageLabel.backgroundColor = UIColor.black.withAlphaComponent(0.1)
//        return view
//    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if self.datasource[section].key == "contact" {
            return self.datasource[section].childs.count > 2 ? 2 : self.datasource[section].childs.count
        }
        return self.datasource[section].childs.count
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = self.datasource[indexPath.section]
        let item = section.childs[indexPath.row]
        if item.isHeader {
            guard let cell = tableView.dequeueReusableCell(withIdentifier: MenuItemHeaderTableCell.cellName, for: indexPath) as? MenuItemHeaderTableCell else {
                fatalError()
            }
            
            cell.configure(title: item.title.string, subtitle: item.message?.string ?? "", icon: item.badgeIcon, color: .tintColor)

            cell.configureAsInformationalHeader()
            cell.applyPlainGroupedSystemBackground(selectedColor: nil)

            return cell
        }
        switch section.key {
            case "subscribtion_requests":
                guard let cell = tableView.dequeueReusableCell(withIdentifier: NotificationsSubscribtionsListViewController.ContactItemCell.cellName, for: indexPath) as? NotificationsSubscribtionsListViewController.ContactItemCell else {
                    fatalError()
                }
                
                cell.selectionStyle = .none
                cell.configure(
                    owner: item.owner,
                    username: item.title,
                    jid: item.jid,
                    message: item.message,
                    icon: item.badgeIcon,
                    avatarUrl: item.avatarUrl,
                    uuid: item.key ?? "",
                    isRead: item.isRead
                )
                
                cell.addButtonAction = self.addButtonAction
                cell.declineButtonAction = self.declineButtonAction
                
//                let view = UIView()
//                view.backgroundColor = AccountColorManager.shared.palette(for: item.owner).tint50 | AccountColorManager.shared.palette(for: item.owner).tint900
//                cell.selectedBackgroundView = view
                
                cell.accessoryType = .detailButton
                cell.applyPlainGroupedSystemBackground()
                
                return cell
            case "notifications":
                guard let cell = tableView.dequeueReusableCell(withIdentifier: NotificationItemCell.cellName, for: indexPath) as? NotificationItemCell else {
                    fatalError()
                }
                cell.selectionStyle = .none
                cell.configure(
                    jid: item.jid,
                    owner: item.owner,
                    avatarUrl: item.avatarUrl,
                    icon: item.badgeIcon,
                    title: item.title,
                    message: item.message,
                    date: item.date,
                    isRead: item.isRead,
                    mentionCard: item.mentionCard,
                    isExpanded: expandedMentionPrimaries.contains(item.primary),
                    searchQuery: item.searchQuery,
                    didToggle: { [weak self, weak cell, primary = item.primary] expanded in
                        guard let self else { return }
                        if expanded { self.expandedMentionPrimaries.insert(primary) }
                        else { self.expandedMentionPrimaries.remove(primary) }
                        guard let cell, self.tableView.indexPath(for: cell) != nil else { return }
                        self.resizeMentionRow()
                    }
                )
                
//                let view = UIView()
//                view.backgroundColor = AccountColorManager.shared.palette(for: item.owner).tint50 | AccountColorManager.shared.palette(for: item.owner).tint900
//                cell.selectedBackgroundView = view
                
                applySelectionState(to: cell, item: item)
                cell.applyPlainGroupedSystemBackground()
                
                return cell
            default:
                fatalError()
        }
    }
}

extension NotificationsListViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard let section = datasource[safe: indexPath.section], section.key == "notifications",
              let item = section.childs[safe: indexPath.row], !item.isHeader,
              let target = item.contextTarget, canPerformNotificationAction(on: target) else { return nil }
        let id = UUID()
        contextID = id
        contextWatch = NotificationContextWatch(target) { [weak self] in
            guard self?.contextID == id else { return }
            self?.dismissNotificationMenu()
        }
        return UIContextMenuConfiguration(identifier: id as NSUUID, previewProvider: { [weak self] in
            guard let self, self.contextID == id, self.canPerformNotificationAction(on: target) else {
                return NotificationContextTarget.placeholderPreview()
            }
            let preview = target.preview()
            self.contextPreview = preview
            return preview
        }) { [weak self] _ in
            guard self?.contextID == id else { return nil }
            return self?.notificationMenu(for: target)
        }
    }

    func notificationMenu(for target: NotificationContextTarget) -> UIMenu? {
        guard canPerformNotificationAction(on: target) else { return nil }
        return UIMenu(children: target.actions.map { action in
            UIAction(title: action.title, image: UIImage(systemName: action.symbol),
                     attributes: action == .delete ? .destructive : []) { [weak self] _ in
                self?.performNotificationAction(action, on: target)
            }
        })
    }

    func tableView(_ tableView: UITableView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
                   animator: UIContextMenuInteractionAnimating?) {
        guard configuration.identifier as? UUID == contextID else { return }
        contextID = nil
        contextWatch = nil
        contextPreview = nil
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard let row = cell as? NotificationItemCell else { return }
        let key = datasource[safe: indexPath.section]?.childs[safe: indexPath.row]?.notificationKey
        row.setSearchHighlight(key != nil && key == highlightedNotificationKey)
        row.observeMentionDetails { [weak self, weak row] changed in
            guard let self, let row, self.tableView.indexPath(for: row) != nil else { return }
            if changed { self.scheduleDatasourceReload() }
            self.resizeMentionRow()
        }
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? NotificationItemCell)?.setSearchHighlight(false)
        (cell as? NotificationItemCell)?.stopMentionDetails()
    }

    private func synchronizeMentionNotificationRead(primary: String) {
        do {
            let realm = try WRealm.safe()
            var messagePrimariesByOwner: [String: Set<String>] = [:]
            var affectedChatsByOwner: [String: Set<String>] = [:]
            try realm.write {
                guard let instance = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: primary) else {
                    return
                }
                if let sourceChatJid = MentionNotificationSync.groupchatJidForLastChatMentionState(from: instance) {
                    affectedChatsByOwner[instance.owner, default: []].insert(sourceChatJid)
                }
                instance.markExplicitlyRead()
                let result = MentionNotificationSync.reconcile(notification: instance, in: realm)
                if let messagePrimary = result.linkedMessagePrimaryToMarkRead {
                    messagePrimariesByOwner[instance.owner, default: []].insert(messagePrimary)
                }
                affectedChatsByOwner.forEach { owner, chats in
                    MentionNotificationSync.refreshLastChatMentionIds(owner: owner, groupchatJids: chats, in: realm)
                }
            }
            messagePrimariesByOwner.forEach { owner, primaries in
                primaries.forEach {
                    AccountManager.shared.find(for: owner)?.messages.readMessage($0, last: false)
                }
            }
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        let section = self.datasource[indexPath.section]
        guard !deletingNotifications else { return nil }
        if isSelectingNotifications {
            return section.childs[indexPath.row].notificationKey == nil ? nil : indexPath
        }
        if section.childs[indexPath.row].category == .mention {
            return indexPath
        }
        section.childs[indexPath.row].isRead = true
        let primary = section.childs[indexPath.row].primary
        DispatchQueue.global(qos: .utility).async {
            do {
                let realm = try WRealm.safe()
                try realm.write {
                    realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: primary)?.isRead = true
                }
            } catch {
                DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
            }
        }
        
        switch section.key {
            case "subscribtion_requests":
                if let cell = tableView.cellForRow(at: indexPath) as? NotificationsSubscribtionsListViewController.ContactItemCell {
                    cell.updateReadState(true, animated: true)
                }
            case "notifications":
                if let cell = tableView.cellForRow(at: indexPath) as? NotificationItemCell {
                    cell.updateReadState(true, animated: true)
                }
            default:
                break
        }
        return indexPath
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let section = self.datasource[indexPath.section]
        let item = section.childs[indexPath.row]
        guard !deletingNotifications else { return }
        if isSelectingNotifications {
            tableView.deselectRow(at: indexPath, animated: false)
            guard let key = item.notificationKey else { return }
            if !selectedNotificationKeys.insert(key).inserted { selectedNotificationKeys.remove(key) }
            if let cell = tableView.cellForRow(at: indexPath) as? NotificationItemCell {
                applySelectionState(to: cell, item: item)
            }
            updateSelectionControls()
            return
        }
        let preclaimedNotificationRow: Bool
        if section.key == "notifications" {
            guard claimMentionOpenNotification(
                primary: item.primary
            ) else {
                return
            }
            preclaimedNotificationRow = true
        } else {
            preclaimedNotificationRow = false
        }
//        section.childs[indexPath.row].isRead = true
        let routeCategory: XMPPNotificationsManager.Category = {
            guard section.key == "notifications" else {
                return item.category
            }

            do {
#if DEBUG || CHAT_PERFORMANCE_LAB
                self.mentionOpenRealmEntryObserverForTests?(
                    NotificationsMentionOpenRealmEntryDiagnostics(
                        notificationPrimary: item.primary,
                        phase: .authoritativeCategory,
                        claimWasHeld:
                            self.claimedMentionOpenNotificationPrimaries
                                .contains(item.primary)
                    )
                )
#endif
                let realm = try WRealm.safe()
                return realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: item.primary)?.category ?? item.category
            } catch {
                DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
                return item.category
            }
        }()

        let presentation = NotificationsDetailPresentationPolicy.presentation(
            sectionKey: section.key,
            category: routeCategory
        )
        if preclaimedNotificationRow,
           presentation != .mentionChat {
            releaseMentionOpenNotificationClaim(
                primary: item.primary
            )
        }

        switch presentation {
            case .modalContainedContactInfo:
                let vc = ContactInfoViewController()
                vc.conversationType = ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular
                vc.owner = item.owner
                vc.jid = item.jid
                showModal(vc, parent: self)
//                if let cell = tableView.cellForRow(at: indexPath) as? NotificationsSubscribtionsListViewController.ContactItemCell {
//                    cell.updateReadState(true, animated: true)
//                }
            case .modalContainedDevices:
                do {
                    let realm = try WRealm.safe()
                    let currentItem = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: item.primary)
                    let vc = DevicesListViewController()
                    vc.configure(for: currentItem?.owner ?? item.owner)
                    showModal(vc, parent: self)
                } catch {
                    DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
                }
            case .mentionChat:
                if !preclaimedNotificationRow {
                    guard claimMentionOpenNotification(
                        primary: item.primary
                    ) else {
                        return
                    }
                }
                do {
#if DEBUG || CHAT_PERFORMANCE_LAB
                    self.mentionOpenRealmEntryObserverForTests?(
                        NotificationsMentionOpenRealmEntryDiagnostics(
                            notificationPrimary: item.primary,
                            phase: .mentionResolution,
                            claimWasHeld:
                                self.claimedMentionOpenNotificationPrimaries
                                    .contains(item.primary)
                        )
                    )
#endif
                    let realm = try WRealm.safe()
                    switch NotificationsMentionRoutePolicy.action(isBlockedByUnrelatedPresentedModal: hasUnrelatedPresentedModal()) {
                    case .openChat:
                        var selection = NotificationsMentionOpenSelection(
                            resolution: .unavailable(.notificationUnavailable),
                            selectedNotificationPrimary: nil
                        )
                        var sourceRemainsInAppliedDatasource = false
                        try realm.write {
                            selection = NotificationsMentionOpenRouter.resolveSelection(
                                notificationPrimary: item.primary,
                                in: realm
                            )
                            sourceRemainsInAppliedDatasource = realm.object(
                                ofType: NotificationStorageItem.self,
                                forPrimaryKey: item.primary
                            )?.shouldShow == true
                        }
                        var didNavigate = false
                        switch selection.resolution {
                        case .exact(let request, _):
                            didNavigate = self.leftMenuDelegate?.openChatlistWithChat(
                                owner: request.owner,
                                jid: request.chatJid,
                                conversationType: request.conversationType,
                                openMessageRequest: request,
                                configure: nil
                            ) ?? false
                        case .unavailable:
                            self.view.makeToast(L10n.text("notifications__mention__unavailable_toast", fallback: "Original mention is unavailable"))
                        }
#if DEBUG || CHAT_PERFORMANCE_LAB
                        self.mentionOpenAttemptObserverForTests?(
                            NotificationsMentionOpenAttemptDiagnostics(
                                tappedNotificationPrimary: item.primary,
                                resolution: selection.resolution,
                                selectedNotificationPrimary:
                                    selection.selectedNotificationPrimary,
                                didNavigate: didNavigate
                            )
                        )
#endif
                        if !didNavigate && sourceRemainsInAppliedDatasource {
                            releaseMentionOpenNotificationClaim(
                                primary: item.primary
                            )
                        }
                    case .ignore:
                        releaseMentionOpenNotificationClaim(
                            primary: item.primary
                        )
                        break
                    }
                } catch {
                    releaseMentionOpenNotificationClaim(
                        primary: item.primary
                    )
                    DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
                }
//                if let cell = tableView.cellForRow(at: indexPath) as? NotificationItemCell {
//                    cell.updateReadState(true, animated: true)
//                }
            case .none:
                break
        }
    }

    private func hasUnrelatedPresentedModal() -> Bool {
        guard let activePresentedController = ModalPresentationCurrentControllerAccess.application.get() else {
            return false
        }

        if activePresentedController === self {
            return false
        }

        if let navigationController,
           activePresentedController === navigationController {
            return false
        }

        return true
    }

    private func claimMentionOpenNotification(primary: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !claimedMentionOpenNotificationPrimaries.contains(primary) else {
#if DEBUG || CHAT_PERFORMANCE_LAB
            mentionOpenDuplicateDropObserverForTests?(primary)
#endif
            return false
        }
        claimedMentionOpenNotificationPrimaries.insert(primary)
        return true
    }

    private func releaseMentionOpenNotificationClaim(primary: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        claimedMentionOpenNotificationPrimaries.remove(primary)
    }

    private func reconcileMentionOpenClaimsAfterApplying(
        _ datasource: [Datasource]
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !claimedMentionOpenNotificationPrimaries.isEmpty else {
            return
        }
        let materializedPrimaries = Set(
            datasource.flatMap { section in
                section.childs.map(\.primary)
            }
        )
        claimedMentionOpenNotificationPrimaries.formIntersection(
            materializedPrimaries
        )
    }
}

extension NotificationsListViewController {
    public func addButtonAction(_ jid: String, _ owner: String, _ uuid: String) {
        AccountManager.shared.find(for: owner)?.action({ user, stream in
            user.presences.subscribe(stream, jid: jid)
            user.presences.subscribed(stream, jid: jid, storePreaproved: false)
            user.roster.setContact(stream, jid: jid, nickname: nil, groups: [], callback: nil)
        })
        do {
            let realm = try WRealm.safe()
            if let instance = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: NotificationStorageItem.genPrimary(owner: owner, jid: jid, uniqueId: uuid)) {
                try realm.write {
                    realm.delete(instance)
                }
            }
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
    public func declineButtonAction(_ jid: String, _ owner: String, _ uuid: String) {
        AccountManager.shared.find(for: owner)?.action({ user, stream in
            user.presences.unsubscribed(stream, jid: jid)
        })
        do {
            let realm = try WRealm.safe()
            if let instance = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: NotificationStorageItem.genPrimary(owner: owner, jid: jid, uniqueId: uuid)) {
                try realm.write {
                    realm.delete(instance)
                }
            }
        } catch {
            DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
        }
    }
}

extension NotificationsListViewController: NotificationsControllerFilterProtocol {
    func shouldFilterBy(account: String?) {
        if let account = account {
            self.filterAccount.accept(self.filterAccount.value == account ? nil : account)
        } else {
            self.filterAccount.accept(nil)
        }
        updateNotificationsCompactBottomBarState()
    }
    
    func shouldFilterBy(category: String?) {
        guard let category,
              category != Filter.all.rawValue,
              let filterValue = Filter(rawValue: category) else {
            filter.accept(.all)
            updateNotificationsCompactBottomBarState()
            return
        }
        filter.accept(filterValue)
        updateNotificationsCompactBottomBarState()
    }
}

extension NotificationsListViewController {
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard let item = datasource[safe: indexPath.section]?.childs[safe: indexPath.row],
              !item.isHeader, !isSelectingNotifications, !deletionInProgress,
              let target = item.contextTarget else { return nil }
        let deleteAction = UIContextualAction(style: .destructive,
            title: L10n.text("common__action__delete", fallback: "Delete")) { [weak self] _, _, handler in
            handler(false)
            self?.performNotificationAction(.delete, on: target)
        }

        let readAction = UIContextualAction(style: .destructive,
                                              title: "Read".localizeString(id: "action_mark_as_read", arguments: [])) {
            (action, view, handler) in
            if item.category == .mention {
                self.synchronizeMentionNotificationRead(primary: item.primary)
            } else {
                do {
                    let realm = try WRealm.safe()
                    try realm.write {
                        if let instance = realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: item.primary) {
                            instance.isRead = true
                        }
                    }
                } catch {
                    DDLogDebug("NotificationsListViewController: \(#function). \(error.localizedDescription)")
                }
            }
            handler(true)
        }
        
        deleteAction.image = imageLiteral( "trash")
        readAction.image = imageLiteral("checkmark")
        deleteAction.backgroundColor = .systemRed
        readAction.backgroundColor = .systemBlue
        if item.isRead {
            return UISwipeActionsConfiguration(actions: [deleteAction])
        } else {
            return UISwipeActionsConfiguration(actions: [deleteAction, readAction])
        }
    }
}

extension NotificationsListViewController {
    // Sections are already filtered and ordered. Use the actual timestamps,
    // never the localized section title or a fixed 24-hour duration.
    var notificationDates: [Date] {
        enum Row: Hashable {
            case notification(NotificationSelectionKey)
            case local(owner: String, primary: String)
        }
        var seen = Set<Row>()
        var dates: [Date] = []
        for section in datasource where section.key == "notifications" {
            for item in section.childs where !item.isHeader {
                let key = item.notificationKey.map(Row.notification) ?? .local(owner: item.owner, primary: item.primary)
                if seen.insert(key).inserted { dates.append(item.date) }
            }
        }
        return dates
    }

    func notificationIndexPath(for date: Date, calendar: Calendar = .current) -> IndexPath? {
        for (index, section) in datasource.enumerated() where section.key == "notifications" {
            if let row = section.childs.firstIndex(where: { !$0.isHeader && calendar.isDate($0.date, inSameDayAs: date) }) {
                return IndexPath(row: row, section: index)
            }
        }
        return nil
    }

    @objc private func notificationDayChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            notificationCalendar?.updateNotificationDates(notificationDates, resetCalendar: true)
            scheduleDatasourceReload()
        }
    }

    func showNotificationCalendar(animated: Bool = true) {
        guard notificationCalendar == nil, !isSelectingNotifications else { return }
        view.endEditing(true)
        let controller = ChatSearchCalendarViewController(
            model: .notifications(calendar: .current, locale: .current, now: Date(), dates: notificationDates),
            animationSpec: .production
        )
        notificationCalendar = controller
        controller.calendarView.titleLabel.text = L10n.text("chat_search_calendar", fallback: "Calendar")
        controller.onCancel = { [weak self] in self?.dismissNotificationCalendar(animated: animated) }
        controller.onComplete = { [weak self] day in self?.dismissNotificationCalendar(animated: animated, day: day) }
        controller.install(in: self, containerView: view)
        controller.present(generation: 0, animated: animated, focusReturnView: tableView) { [weak self, weak controller] _ in
            self?.notificationCalendar === controller
        }
    }

    private func dismissNotificationCalendar(animated: Bool, day: Date? = nil) {
        guard let controller = notificationCalendar else { return }
        controller.dismiss(generation: 0, animated: animated, isGenerationCurrent: { [weak self, weak controller] _ in
            self?.notificationCalendar === controller
        }) { [weak self, weak controller] in
            guard let self, self.notificationCalendar === controller else { return }
            self.notificationCalendar = nil
            guard let day, let path = self.notificationIndexPath(for: day) else { return }
            self.tableView.scrollToRow(at: path, at: .top, animated: false)
            UIAccessibility.post(notification: .layoutChanged, argument: self.tableView.cellForRow(at: path))
        }
    }
}

extension NotificationsListViewController {
    private var selectedRowsInOrder: [DatasourceChild] {
        datasource.filter { $0.key == "notifications" }.flatMap { section in
            section.childs.filter { $0.notificationKey.map(selectedNotificationKeys.contains) == true }
        }
    }

    var orderedNotificationSelection: [NotificationSelectionKey] {
        selectedRowsInOrder.compactMap(\.notificationKey)
    }

    func beginNotificationSelection(initial: NotificationSelectionKey? = nil) {
        guard !isSelectingNotifications, !deletionInProgress else { return }
        if let initial, searchIndexPath(initial) == nil { return }
        let anchor = visibleNotificationAnchor()
        cancelSearchRoute()
        view.endEditing(true)
        notificationCalendar?.reset()
        notificationCalendar = nil
        dismissNotificationMenu()
        isSelectingNotifications = true
        configureNotificationsBottomSearchIfNeeded()
        selectedNotificationKeys.removeAll()
        if let initial { selectedNotificationKeys.insert(initial) }
        updateSelectionControls()
        reloadNotifications(preserving: anchor)
    }

    @objc func cancelNotificationSelection() {
        guard !deletingNotifications else { return }
        isSelectingNotifications = false
        selectedNotificationKeys.removeAll()
        configureNotificationsBottomSearchIfNeeded()
        updateNotificationsCompactBottomBarState()
        configureBars()
        tableView.reloadData()
    }

    private func selectionItem(_ title: String, symbol: String, identifier: String,
                               action: Selector) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
        item.accessibilityIdentifier = identifier
        item.accessibilityLabel = title
        item.isEnabled = !selectedNotificationKeys.isEmpty && !deletingNotifications
        return item
    }

    private func updateSelectionControls() {
        guard isSelectingNotifications else { return }
        navigationTitleView.titleLabel.text = L10n.format("notifications__selection_count", fallback: "Selected (%@)",
            arguments: [String(selectedNotificationKeys.count)])
        let copy = selectionItem(L10n.text("common__action__copy", fallback: "Copy"), symbol: "doc.on.doc",
                                 identifier: "notifications_selection_copy", action: #selector(copyNotifications))
        let delete = selectionItem(L10n.text("common__action__delete", fallback: "Delete"), symbol: "trash",
                                   identifier: "notifications_selection_delete", action: #selector(confirmNotificationDeletion))
        delete.tintColor = .systemRed
        let cancel = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelNotificationSelection))
        cancel.accessibilityIdentifier = "notifications_selection_cancel"
        cancel.isEnabled = !deletingNotifications
        navigationItem.setRightBarButtonItems([cancel, delete, copy], animated: false)
        notificationsCompactBottomBarView.centerButton.isEnabled = false
    }

    private func applySelectionState(to cell: NotificationItemCell, item: DatasourceChild) {
        let selected = item.notificationKey.map(selectedNotificationKeys.contains) == true
        cell.accessoryType = selected ? .checkmark : .none
        if selected { cell.accessibilityTraits.insert(.selected) }
        else { cell.accessibilityTraits.remove(.selected) }
        cell.mentionExpansionButton.isUserInteractionEnabled = !isSelectingNotifications
        cell.moreTextButton.isUserInteractionEnabled = !isSelectingNotifications
        cell.loadOriginalButton.isUserInteractionEnabled = !isSelectingNotifications && !deletingNotifications
        guard !isSelectingNotifications, !deletingNotifications, !item.isHeader, let target = item.contextTarget else {
            cell.rowActions = []
            return
        }
        cell.rowActions = target.actions.map { action in
            UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
                self?.performNotificationAction(action, on: target) ?? false
            }
        }
    }

    private func displaysContextTarget(_ target: NotificationContextTarget) -> Bool {
        guard let path = searchIndexPath(target.key) else { return false }
        let row = datasource[path.section].childs[path.row]
        return !row.isHeader && row.contextTarget == target
    }

    private func displaysCopyTarget(_ target: NotificationCopyTarget) -> Bool {
        displaysContextTarget(target.context)
    }

    private func canPerformNotificationAction(on target: NotificationContextTarget) -> Bool {
        guard !isSelectingNotifications, !deletionInProgress, displaysContextTarget(target),
              let realm = try? WRealm.safe() else { return false }
        return target.isCurrent(in: realm)
    }

    /// Menu, swipe and VoiceOver may outlive the cell that created them.
    @discardableResult
    private func performNotificationAction(_ action: NotificationContextAction, on target: NotificationContextTarget) -> Bool {
        guard canPerformNotificationAction(on: target) else { return false }
        switch action {
        case .select:
            beginNotificationSelection(initial: target.key)
        case .text(let action):
            guard let text = target.copyTarget else { return false }
            performCopyAction(action, target: text)
        case .delete:
            presentDeletionChoices([target.key], target: target)
        }
        return true
    }

    private func dismissNotificationMenu() {
        guard contextID != nil else { return }
        contextID = nil
        contextWatch = nil
        (contextPreview?.viewIfLoaded as? UITextView)?.text = nil
        contextPreview = nil
        tableView.contextMenuInteraction?.dismissMenu()
    }

    private func showCopyResult(_ success: Bool) {
        let text = success
            ? L10n.text("common__toast__text_copied", fallback: "Text was copied to clipboard")
            : L10n.text("notifications__copy__changed", fallback: "Text changed or is unavailable. Select it again.")
        view.makeToast(text)
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func performCopyAction(_ action: NotificationCopyAction, target: NotificationCopyTarget) {
        guard !isSelectingNotifications, !deletingNotifications, displaysCopyTarget(target) else {
            showCopyResult(false)
            return
        }
        if action == .copy {
            copyTargets([target])
            return
        }
        let expanded = expandedMentionPrimaries
        datasourceQueue.async { [weak self] in
            let snapshot = (try? WRealm.safe()).flatMap {
                NotificationCopySnapshot.resolve([target.key], in: $0, expandedPrimaries: expanded).first
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewIfLoaded?.window != nil, self.presentedViewController == nil,
                      !self.isSelectingNotifications, !self.deletingNotifications else { return }
                guard let snapshot, target == snapshot.target, self.displaysCopyTarget(target),
                      let realm = try? WRealm.safe(), target.isCurrent(in: realm) else {
                    self.showCopyResult(false)
                    return
                }
                let reader = NotificationTextSelectionViewController(snapshot: snapshot)
                self.textSelection = reader
                reader.onCopy = { [weak self, weak reader] ranges in
                    guard let self, let reader, self.textSelection === reader else { return }
                    self.copyTargets([target], selection: (snapshot, ranges))
                }
                reader.onInvalidated = { [weak self] in self?.finishTextSelection(success: false) }
                let navigation = UINavigationController(rootViewController: reader)
                navigation.modalPresentationStyle = .formSheet
                self.present(navigation, animated: true)
            }
        }
    }

    private func finishTextSelection(success: Bool) {
        guard let reader = textSelection else { return }
        textSelection = nil
        reader.invalidate()
        reader.dismiss(animated: true) { [weak self] in self?.showCopyResult(success) }
    }

    @objc private func copyNotifications() {
        guard isSelectingNotifications, !deletingNotifications else { return }
        let rows = selectedRowsInOrder
        let targets = rows.compactMap(\.copyTarget)
        guard !targets.isEmpty else { showCopyResult(false); return }
        copyTargets(targets, selectedKeys: rows.compactMap(\.notificationKey))
    }

    private func copyTargets(_ targets: [NotificationCopyTarget], selectedKeys: [NotificationSelectionKey]? = nil,
                             selection: (NotificationCopySnapshot, [NSRange])? = nil) {
        let expanded = expandedMentionPrimaries
        let reader = textSelection
        datasourceQueue.async { [weak self, weak reader] in
            let payload = (try? WRealm.safe()).flatMap {
                NotificationCopyPayload.prepare(targets, in: $0, expandedPrimaries: expanded, selection: selection)
            }
            DispatchQueue.main.async { [weak self, weak reader] in
                guard let self, !self.deletingNotifications, self.isSelectingNotifications == (selectedKeys != nil) else { return }
                let visible: Bool
                if let selectedKeys {
                    let rows = self.selectedRowsInOrder
                    guard rows.compactMap(\.notificationKey) == selectedKeys else { return }
                    visible = rows.compactMap(\.copyTarget) == targets
                } else {
                    visible = targets.allSatisfy(self.displaysCopyTarget)
                }
                if selection != nil {
                    guard let reader, self.textSelection === reader, reader.snapshot != nil else { return }
                } else if self.viewIfLoaded?.window == nil { return }
                let success = visible &&
                    (try? WRealm.safe()).map { payload?.write(to: self.notificationPasteboard, in: $0) == true } == true
                if selection != nil {
                    self.finishTextSelection(success: success)
                } else {
                    if success && selectedKeys != nil { self.cancelNotificationSelection() }
                    self.showCopyResult(success)
                }
            }
        }
    }

    @objc private func confirmNotificationDeletion() {
        presentDeletionChoices(orderedNotificationSelection)
    }

    private func presentDeletionChoices(_ keys: [NotificationSelectionKey], target: NotificationContextTarget? = nil) {
        guard !keys.isEmpty, !deletionInProgress else { return }
        let owners = Set(keys.map(\.owner))
        guard keys.allSatisfy({ $0.service != nil }), owners.allSatisfy(MessageDeleteManager.availability) else {
            showDeletionChoices(keys, canRetract: false, target: target)
            return
        }
        preparingDeletion = true
        datasourceQueue.async { [weak self] in
            let canRetract = (try? WRealm.safe()).map { realm in
                keys.allSatisfy { NotificationRetraction($0, in: realm) != nil }
            } ?? false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.preparingDeletion = false
                guard self.viewIfLoaded?.window != nil, self.presentedViewController == nil else { return }
                self.showDeletionChoices(keys, canRetract: canRetract, target: target)
            }
        }
    }

    private func dismissDeletionChoices() {
        deletionWatch = nil
        deletionAlert?.dismiss(animated: false)
        deletionAlert = nil
    }

    private func showDeletionChoices(_ keys: [NotificationSelectionKey], canRetract: Bool,
                                     target: NotificationContextTarget?) {
        if let target {
            guard canPerformNotificationAction(on: target) else { return }
        } else {
            guard isSelectingNotifications, Set(keys) == selectedNotificationKeys else { return }
        }
        let title = canRetract
            ? L10n.format("notifications__archive_choice",
                fallback: "Remove notifications (%@)? Chat messages will stay.", arguments: [String(keys.count)])
            : L10n.format("notifications__delete_selection_local",
                fallback: "Remove selected notifications (%@) from this device only? Chat messages will stay.",
                arguments: [String(keys.count)])
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        deletionAlert = alert
        if let target {
            deletionWatch = NotificationContextWatch(target) { [weak self, weak alert] in
                guard let alert, self?.deletionAlert === alert else { return }
                self?.dismissDeletionChoices()
            }
        }
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel) {
            [weak self] _ in self?.deletionWatch = nil
        })
        if canRetract {
            alert.addAction(UIAlertAction(title: L10n.text("notifications__archive_all_devices",
                fallback: "Delete on my devices"), style: .destructive) { [weak self] _ in
                self?.removeNotifications(keys, fromArchive: true, target: target)
            })
        }
        alert.addAction(UIAlertAction(title: L10n.text("notifications__archive_local",
            fallback: "Delete on this device only"), style: .destructive) { [weak self] _ in
            self?.removeNotifications(keys, fromArchive: false, target: target)
        })
        self.present(alert, animated: true)
    }

    private func removeNotifications(_ requested: [NotificationSelectionKey], fromArchive: Bool,
                                     target: NotificationContextTarget? = nil) {
        deletionWatch = nil
        if let target {
            guard !isSelectingNotifications, displaysContextTarget(target),
                  let realm = try? WRealm.safe(), target.isCurrent(in: realm) else { return }
        }
        let visible = Set(datasource.flatMap { $0.childs.compactMap(\.notificationKey) })
        let keys = requested.filter { visible.contains($0) && (!isSelectingNotifications || selectedNotificationKeys.contains($0)) }
        guard !keys.isEmpty, !deletingNotifications else { return }
        deletingNotifications = true
        updateSelectionControls()
        let finish: ([NotificationSelectionKey]) -> Void = { [weak self] failures in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.deletingNotifications = false
                self.scheduleDatasourceReload()
                self.updateNotificationsCompactBottomBarState()
                if self.isSelectingNotifications {
                    self.selectedNotificationKeys.formIntersection(failures)
                    if self.selectedNotificationKeys.isEmpty { self.cancelNotificationSelection() }
                    else { self.updateSelectionControls(); self.tableView.reloadData() }
                }
                guard !failures.isEmpty, self.viewIfLoaded?.window != nil else { return }
                self.showRemovalFailures(failures, fromArchive: fromArchive)
            }
        }
        datasourceQueue.async {
            guard let realm = try? WRealm.safe() else { finish(keys); return }
            if let target, !target.isCurrent(in: realm) { finish([]); return }
            let owners = Set(Self.enabledOwnerJids(in: realm))
            let active = keys.filter { owners.contains($0.owner) }
            if fromArchive {
                NotificationSelectionActions.deleteFromArchive(active, in: realm, completion: finish)
            } else {
                finish(NotificationSelectionActions.delete(active, in: realm))
            }
        }
    }

    private func showRemovalFailures(_ failures: [NotificationSelectionKey], fromArchive: Bool) {
        let title = fromArchive
            ? L10n.format("notifications__archive_unconfirmed",
                fallback: "Deletion on your devices was not confirmed (%@).", arguments: [String(failures.count)])
            : L10n.format("notifications__delete_selection_failed",
                fallback: "Couldn’t remove notifications (%@). Try again when online.",
                arguments: [String(failures.count)])
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("common__action__retry", fallback: "Retry"),
            style: .default) { [weak self] _ in
            self?.removeNotifications(failures, fromArchive: fromArchive)
        })
        if fromArchive {
            alert.addAction(UIAlertAction(title: L10n.text("notifications__archive_local",
                fallback: "Delete on this device only"), style: .destructive) { [weak self] _ in
                self?.removeNotifications(failures, fromArchive: false)
            })
        }
        present(alert, animated: true)
    }
}

extension NotificationsListViewController {
    @discardableResult
    func openSearchNotification(_ hit: NotificationSearchHit) -> Bool {
        guard !deletingNotifications, let route = NotificationSearchRoute(hit, activeGeneration: hit.generation)
        else { return false }
        loadViewIfNeeded()
        cancelSearchRoute()
        view.endEditing(true)
        notificationCalendar?.reset()
        notificationCalendar = nil
        if isSelectingNotifications { cancelNotificationSelection() }
        awaitingRouteSnapshot = filter.value != .all || filterAccount.value != nil ||
            unreadOnly.value || !notificationSearchQuery.isEmpty
        movingSearch = true
        searchPlacementRevision += 1
        notificationSearchQuery = ""
        compactSearchExpanded = false
        searchSelection = nil
        bottomSearchHostView.setExpanded(false, animated: false)
        bottomSearchHostView.setQuery(nil, notify: false)
        if searchPlacement == .regular { regularSearchBar.text = "" }
        movingSearch = false
        filter.accept(.all)
        filterAccount.accept(nil)
        unreadOnly.accept(false)
        searchRoute = route
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.searchRoute?.id == route.id else { return }
            self.handleSearchRouteState(.retry)
        }
        searchRouteTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
        if awaitingRouteSnapshot { scheduleDatasourceReload() }
        else { advanceSearchRoute() }
        return true
    }

    private func searchIndexPath(_ key: NotificationSelectionKey) -> IndexPath? {
        for (index, section) in datasource.enumerated() where section.key == "notifications" {
            if let row = section.childs.firstIndex(where: { $0.notificationKey == key }) {
                return IndexPath(row: row, section: index)
            }
        }
        return nil
    }

    private func cancelSearchRoute() {
        if let id = searchRoute?.id { searchBackfill?.stopSearchBackfill(id: id) }
        searchBackfill = nil
        searchRoute = nil
        awaitingRouteSnapshot = false
        destinationKey = nil
        searchRouteTimeout?.cancel()
        searchRouteTimeout = nil
        clearSearchHighlight()
    }

    private func clearSearchHighlight() {
        searchHighlightTimeout?.cancel()
        searchHighlightTimeout = nil
        guard highlightedNotificationKey != nil else { return }
        highlightedNotificationKey = nil
        for case let cell as NotificationItemCell in tableView.visibleCells { cell.setSearchHighlight(false) }
    }

    private func finishSearchRouteAfterReload() {
        if let key = highlightedNotificationKey, searchIndexPath(key) == nil { clearSearchHighlight() }
        guard searchRoute != nil else { return }
        awaitingRouteSnapshot = false
        advanceSearchRoute()
    }

    private func advanceSearchRoute(_ event: NotificationArchiveProgress? = nil) {
        guard listDidAppear, !awaitingRouteSnapshot, var route = searchRoute else { return }
        guard let realm = try? WRealm.safe() else { handleSearchRouteState(.retry); return }
        let state = event.map { route.advance($0, in: realm) } ?? route.resolve(in: realm)
        searchRoute = route
        handleSearchRouteState(state)
    }

    private func handleSearchRouteState(_ state: NotificationSearchRoute.State) {
        guard let route = searchRoute else { return }
        let hit = route.hit
        switch state {
        case .ready(let key):
            guard destinationKey == nil || destinationKey == key else {
                handleSearchRouteState(.unavailable)
                return
            }
            let wasWaitingForRow = destinationKey != nil
            destinationKey = key
            searchBackfill?.stopSearchBackfill(id: route.id)
            searchBackfill = nil
            guard let path = searchIndexPath(key) else {
                // A page may be committed before the Realm list observer fires.
                guard !wasWaitingForRow else { handleSearchRouteState(.unavailable); return }
                awaitingRouteSnapshot = true
                scheduleDatasourceReload()
                return
            }
            tableView.layoutIfNeeded()
            guard path.section < tableView.numberOfSections, path.row < tableView.numberOfRows(inSection: path.section)
            else { handleSearchRouteState(.unavailable); return }
            tableView.scrollToRow(at: path, at: .middle, animated: false)
            tableView.layoutIfNeeded()
            guard let cell = tableView.cellForRow(at: path) as? NotificationItemCell else { return }
            cancelSearchRoute()
            highlightedNotificationKey = key
            cell.setSearchHighlight(true)
            UIAccessibility.post(notification: .layoutChanged, argument: cell)
            let clear = DispatchWorkItem { [weak self] in self?.clearSearchHighlight() }
            searchHighlightTimeout = clear
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: clear)
        case .waiting:
            guard destinationKey == nil else { handleSearchRouteState(.unavailable); return }
            guard searchBackfill == nil else { return }
            guard let manager = AccountManager.shared.find(for: hit.target.owner)?.notifications,
                  let service = hit.target.service, manager.observeSearchBackfill(id: route.id, service: service, onPage: {
                      [weak self] progress in
                      guard let self, self.searchRoute?.id == route.id else { return }
                      self.advanceSearchRoute(progress)
                  }) else {
                handleSearchRouteState(.retry)
                return
            }
            searchBackfill = manager
        case .unavailable:
            cancelSearchRoute()
            view.makeToast(L10n.text("notifications__search__unavailable", fallback: "Notification unavailable"))
        case .retry:
            cancelSearchRoute()
            guard listDidAppear, presentedViewController == nil else { return }
            let alert = UIAlertController(title: nil, message: L10n.text("notifications__search__retry",
                fallback: "Couldn’t load the notification. Check your connection and try again."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: L10n.text("common__action__retry", fallback: "Retry"),
                                         style: .default) { [weak self] _ in
                self?.openSearchNotification(hit)
            })
            present(alert, animated: true)
        }
    }
}

extension NotificationsListViewController: UISearchBarDelegate {
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        guard searchPlacement == .regular else { return }
        if searchText.isEmpty { compactSearchExpanded = false }
        setNotificationQuery(searchText)
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        guard searchPlacement == .regular else { return }
        searchBar.text = ""
        compactSearchExpanded = false
        setNotificationQuery(nil)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.searchTextField.resignFirstResponder()
    }
}
