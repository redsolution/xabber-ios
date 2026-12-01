//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import Foundation
import UIKit
import RealmSwift
import RxSwift
import RxCocoa
import RxRealm
import DeepDiff
import CocoaLumberjack
import YubiKit
import MaterialComponents.MDCPalettes

protocol ContactsCategoryDelegate {
    func filterDidSelect(category: String?)
    func filterDidSelect(account: String?)
    func filterDidSelect(groups: [String])
}

struct ContactsFilterState: Equatable {
    let category: String?
    let filteredAccounts: Set<String>
    let filteredGroups: Set<String>
    let showOffline: Bool
    let isGroup: Bool
    let searchQuery: String?

    var presenceAvailabilityScope: Self {
        Self(
            category: category,
            filteredAccounts: filteredAccounts,
            filteredGroups: filteredGroups,
            showOffline: true,
            isGroup: isGroup,
            searchQuery: nil
        )
    }
}

/// Immutable presentation values derived only from the canonical invite row.
/// Embedded group data is preview-only and is never promoted to group, roster,
/// resource, member, message, or Last Chats storage before successful join.
struct CanonicalGroupInvitePresentation: Equatable, Sendable {
    let primary: String
    let owner: String
    let groupJID: String
    let title: String
    let subtitle: String
    let description: String?
    let avatarURL: String?
    let inviterName: String
    let inviterJID: String?
    let inviterAvatarURL: String?
    let inviterID: String
    let memberCount: Int
    let privacy: GroupPrivacy?
    let parentJID: String?

    init(_ invite: GroupInviteRecord) {
        let preview = invite.preview
        let inviter = invite.inviter
        primary = invite.primary
        owner = invite.owner
        groupJID = invite.groupJID
        title = Self.nonEmpty(preview?.info?.name)
            ?? Self.nonEmpty(preview?.localpart)
            ?? invite.groupJID
        subtitle = invite.reason ?? ""
        description = Self.nonEmpty(preview?.info?.description)
        avatarURL = Self.nonEmpty(preview?.info?.avatar?.url)
        inviterName = Self.nonEmpty(inviter?.nickname)
            ?? Self.nonEmpty(inviter?.jid)
            ?? Self.nonEmpty(inviter?.id)
            ?? invite.target
        inviterJID = Self.nonEmpty(inviter?.jid)
        inviterAvatarURL = Self.nonEmpty(inviter?.avatar?.url)
        inviterID = Self.nonEmpty(inviter?.id) ?? invite.target
        memberCount = preview?.memberCount ?? 0
        privacy = preview?.privacy
        parentJID = preview?.parentJID
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

enum CanonicalGroupInviteUIQuery {
    static func incoming(
        in realm: Realm,
        owners: [String]
    ) throws -> [GroupInviteRecord] {
        GroupRepository(realm: realm).incomingInvites(owners: owners)
    }
}

struct CanonicalGroupMemberListPresentation: Equatable, Sendable {
    let memberID: String
    let jid: String?
    let nickname: String
    let avatarURL: String?

    init(_ member: GroupMember) {
        memberID = member.id
        jid = member.jid
        nickname = Self.nonEmpty(member.nickname)
            ?? Self.nonEmpty(member.jid)
            ?? member.id
        avatarURL = Self.nonEmpty(member.avatar?.url)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

struct CanonicalGroupListPresentation: Equatable, Sendable {
    let primary: String
    let owner: String
    let groupJID: String
    let title: String
    let subtitle: String
    let avatarURL: String?
    let privacy: GroupPrivacy?
    let parentJID: String?
    let memberCount: Int?
    let presentCount: Int?
    let status: String?
    let lifecycleState: GroupLifecycleState?
    let members: [CanonicalGroupMemberListPresentation]
    private let rosterEntity: RosterItemEntity?

    init(
        primary: String,
        owner: String,
        groupJID: String,
        projection: GroupRepositoryProjection
    ) {
        let snapshot = projection.state.snapshot
        self.primary = primary
        self.owner = GroupStorageKey.bareJID(owner)
        self.groupJID = GroupStorageKey.bareJID(snapshot.jid ?? groupJID)
        title = Self.nonEmpty(snapshot.info?.name)
            ?? Self.nonEmpty(snapshot.localpart)
            ?? self.groupJID
        subtitle = Self.nonEmpty(snapshot.info?.description) ?? ""
        avatarURL = Self.nonEmpty(snapshot.info?.avatar?.url)
        privacy = snapshot.privacy
        parentJID = snapshot.parentJID.map(GroupStorageKey.bareJID)
        memberCount = snapshot.memberCount
        presentCount = snapshot.presentCount
        status = Self.nonEmpty(snapshot.info?.status)
        lifecycleState = snapshot.settings?.state
        members = projection.state.members.map(CanonicalGroupMemberListPresentation.init)
        rosterEntity = nil
    }

    init(
        roster: RosterStorageItem,
        snapshot: GroupSnapshot?,
        entity: RosterItemEntity?
    ) {
        owner = GroupStorageKey.bareJID(roster.owner)
        groupJID = GroupStorageKey.bareJID(roster.jid)
        primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: groupJID)
        title = Self.nonEmpty(snapshot?.info?.name)
            ?? Self.nonEmpty(roster.customUsername)
            ?? Self.nonEmpty(roster.username)
            ?? Self.nonEmpty(snapshot?.localpart)
            ?? groupJID
        subtitle = Self.nonEmpty(snapshot?.info?.description) ?? ""
        avatarURL = Self.nonEmpty(snapshot?.info?.avatar?.url) ?? roster.avatarUrl
        privacy = snapshot?.privacy
            ?? (entity == .groupchat ? .publicGroup : entity == .incognitoChat ? .incognito : nil)
        parentJID = snapshot?.parentJID.map(GroupStorageKey.bareJID)
        memberCount = snapshot?.memberCount
        presentCount = snapshot?.presentCount
        status = Self.nonEmpty(snapshot?.info?.status)
        lifecycleState = snapshot?.settings?.state
        members = []
        rosterEntity = entity
    }

    var isPeerToPeer: Bool {
        parentJID != nil || rosterEntity == .privateChat
    }

    var statusDisplayed: ResourceStatus {
        if lifecycleState == .inactive {
            return .offline
        }
        switch status?.lowercased() {
        case "xa": return .xa
        case "away": return .away
        case "dnd": return .dnd
        case "online", "chat", "active": return .online
        default: return .offline
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

enum CanonicalGroupListUIQuery {
    static let groupResourceTypes: [RosterItemEntity] = [.groupchat, .incognitoChat, .privateChat]

    static func active(
        in realm: Realm,
        owners: [String]
    ) -> [CanonicalGroupListPresentation] {
        let normalizedOwners = Array(Set(owners.map(GroupStorageKey.bareJID)))
            .filter { !$0.isEmpty }
            .sorted()
        guard normalizedOwners.isNotEmpty else { return [] }

        let repository = GroupRepository(realm: realm)
        return ((try? repository.activeGroups(owners: normalizedOwners)) ?? [])
            .map { record in
                return CanonicalGroupListPresentation(
                    primary: record.primary,
                    owner: record.owner,
                    groupJID: record.groupJID,
                    projection: record.projection
                )
            }
    }

    /// The roster answers who participates for the list. Cached group data
    /// identifies the address and supplies display metadata, without admitting
    /// it to the chat timeline or deriving any group permissions.
    static func joined(
        in realm: Realm,
        owners: [String],
        rosterItems: [RosterStorageItem]
    ) -> [CanonicalGroupListPresentation] {
        var groups = active(in: realm, owners: owners)
        var shown = Set(groups.map(\.primary))
        let candidates = rosterItems.filter { $0.subscribtion == .both }
        guard !candidates.isEmpty else { return groups }

        let groupChats = realm.objects(LastChatsStorageItem.self)
            .filter("owner IN %@ AND conversationType_ == %@", owners, ClientSynchronizationManager.ConversationType.group.rawValue)
        let groupChatKeys = Set(groupChats.map {
            GroupStorageKey.groupPrimary(owner: $0.owner, groupJID: $0.jid)
        })
        let resources = realm.objects(ResourceStorageItem.self)
            .filter("owner IN %@ AND statusExt IN %@", owners, groupResourceTypes.map(\.rawValue))
            .sorted(by: [
                SortDescriptor(keyPath: "timestamp", ascending: false),
                SortDescriptor(keyPath: "priority", ascending: false)
            ])
        var groupEntities: [String: RosterItemEntity] = [:]
        for resource in resources {
            let key = GroupStorageKey.groupPrimary(owner: resource.owner, groupJID: resource.jid)
            if groupEntities[key] == nil {
                groupEntities[key] = resource.entity
            }
        }

        let repository = GroupRepository(realm: realm)
        for roster in candidates {
            let key = GroupStorageKey.groupPrimary(owner: roster.owner, groupJID: roster.jid)
            guard !shown.contains(key),
                  let metadata = try? repository.rosterListMetadata(owner: roster.owner, groupJID: roster.jid),
                  !metadata.isTerminal else { continue }
            let entity = groupEntities[key]
            // Older builds marked group roster entries as non-contacts.
            guard metadata.snapshot != nil || entity != nil || groupChatKeys.contains(key) || !roster.isContact else {
                continue
            }
            groups.append(CanonicalGroupListPresentation(roster: roster, snapshot: metadata.snapshot, entity: entity))
            shown.insert(key)
        }
        return groups
    }

    static func changes(in realm: Realm) -> Observable<Void> {
        let groupChats = realm.objects(LastChatsStorageItem.self)
            .filter("conversationType_ == %@", ClientSynchronizationManager.ConversationType.group.rawValue)
        let resources = realm.objects(ResourceStorageItem.self)
            .filter("statusExt IN %@", groupResourceTypes.map(\.rawValue))
        let metadata = Observable<Void>.create { observer in
            let tokens = GroupRepository(realm: realm).observeRosterListMetadata { observer.onNext(()) }
            return Disposables.create { tokens.forEach { $0.invalidate() } }
        }

        return Observable.merge([
            Observable.collection(from: groupChats, keyPaths: ["owner", "jid", "conversationType_"]).map { _ in () },
            Observable.collection(from: resources, keyPaths: ["owner", "jid", "status_", "statusExt", "isTemporary", "timestamp", "priority"]).map { _ in () },
            metadata
        ])
    }
}

struct ContactsListCoordinator {
    struct DerivedState {
        let context: ContactsListSupport.Context
        let datasource: [[ContactsViewController.Datasource]]
        let categoryDatasource: [[ContactsCategoryViewController.Datasource]]
        let circleCounts: [(name: String, count: Int)]
        let filterablePresenceRowCount: Int
    }

    static func deriveState(realm: Realm, state: ContactsFilterState, datasourceBuilder: (ContactsFilterState, ContactsListSupport.Context) -> [[ContactsViewController.Datasource]]) -> DerivedState {
        let context = ContactsListSupport.makeContext(realm: realm, state: state)
        return DerivedState(
            context: context,
            datasource: datasourceBuilder(state, context),
            categoryDatasource: ContactsListSupport.categoryDatasource(context: context),
            circleCounts: ContactsListSupport.circleCounts(context: context),
            filterablePresenceRowCount: ContactsListSupport.filterablePresenceRowCount(
                context: context,
                state: state.presenceAvailabilityScope
            )
        )
    }
}

extension ContactsViewController: LeftMenuRootNavigationChromeRefreshable {
    func refreshLeftMenuRootNavigationChromeAfterModalDismiss() {
        UIView.performWithoutAnimation {
            configureBars(animated: false, updateNavigationItems: true)
        }
    }
}

enum ContactsListSupport {

    struct Context {
        let state: ContactsFilterState
        let accountJids: [String]
        let ignoredJids: [String]
        let contactRosterItems: [RosterStorageItem]
        let joinedContactRosterItems: [RosterStorageItem]
        let botPrimaryKeys: Set<String>
        let groupRosterItemsByKey: [String: RosterStorageItem]
        let joinedGroups: [CanonicalGroupListPresentation]
        let invites: [GroupInviteRecord]
        let groups: [RosterGroupStorageItem]
        let contactJids: Set<String>
    }

    static func makeContext(realm: Realm, state: ContactsFilterState) -> Context {
        let accountJids = selectedAccountJids(realm: realm, state: state)
        let ignoredJids = buildIgnoredJids(realm: realm, accountJids: accountJids)

        let contactRosterItems = realm
            .objects(RosterStorageItem.self)
            .filter("owner IN %@ AND isHidden == false AND removed == false AND isContact == true AND NOT (jid IN %@)", accountJids, ignoredJids)
            .toArray()
        let joinedContactRosterItems = contactRosterItems.filter {
            ["both", "from", "to"].contains($0.subscription_)
        }

        let groupRosterItems = state.isGroup
            ? realm.objects(RosterStorageItem.self)
                .filter("owner IN %@ AND isHidden == false AND removed == false AND NOT (jid IN %@)", accountJids, ignoredJids)
                .toArray()
            : []
        let groupRosterItemsByKey = Dictionary(
            groupRosterItems.map { (GroupStorageKey.groupPrimary(owner: $0.owner, groupJID: $0.jid), $0) },
            uniquingKeysWith: { $0.subscribtion == .both ? $0 : $1 }
        )

        let joinedGroups = state.isGroup
            ? CanonicalGroupListUIQuery.joined(in: realm, owners: accountJids, rosterItems: Array(groupRosterItemsByKey.values))
            : []

        let invites = (try? CanonicalGroupInviteUIQuery.incoming(
            in: realm,
            owners: accountJids
        )) ?? []

        let groups = realm
            .objects(RosterGroupStorageItem.self)
            .filter("owner IN %@ AND isSystemGroup == false", accountJids)
            .toArray()

        let visibleContactJids: Set<String> = Set(joinedContactRosterItems.compactMap { item in
            guard item.subscribtion == .both else {
                return nil
            }
            return GroupStorageKey.bareJID(item.jid)
        })

        return Context(
            state: state,
            accountJids: accountJids,
            ignoredJids: ignoredJids,
            contactRosterItems: contactRosterItems,
            joinedContactRosterItems: joinedContactRosterItems,
            botPrimaryKeys: Set(realm.objects(BotCatalogStorageItem.self)
                .filter("owner IN %@ AND isBot == true", accountJids).map(\.primary)),
            groupRosterItemsByKey: groupRosterItemsByKey,
            joinedGroups: joinedGroups,
            invites: invites,
            groups: groups,
            contactJids: visibleContactJids
        )
    }

    static func categoryDatasource(context: Context) -> [[ContactsCategoryViewController.Datasource]] {
        context.state.isGroup ? groupCategoryDatasource(context: context) : contactCategoryDatasource(context: context)
    }

    static func circleCounts(context: Context) -> [(name: String, count: Int)] {
        let items = context.state.isGroup
            ? visibleJoinedGroupRosterItems(context: context)
            : context.joinedContactRosterItems.filter { filteredGroupsMatch(itemGroups: Set($0.groups), state: context.state) }

        return context.groups
            .map { group in
                let count = items.filter { Set($0.groups).contains(group.name) }.count
                return (name: group.name, count: count)
            }
            .sorted { lhs, rhs in
                if lhs.count == rhs.count {
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                return lhs.count > rhs.count
            }
    }

    static func hasAnyContactAreaContent(context: Context) -> Bool {
        context.joinedContactRosterItems.isNotEmpty ||
        context.contactRosterItems.contains { $0.ask_ == "in" || $0.ask_ == "out" }
    }

    static func hasAnyGroupAreaContent(context: Context) -> Bool {
        context.joinedGroups.contains { !context.ignoredJids.contains($0.groupJID) } ||
            context.invites.isNotEmpty
    }

    static func filterablePresenceRowCount(
        context: Context,
        state: ContactsFilterState
    ) -> Int {
        if state.isGroup {
            guard state.category != "invitations" else {
                return 0
            }

            return context.joinedGroups.reduce(into: 0) { count, group in
                let rosterItem = rosterItem(
                    for: group.groupJID,
                    owner: group.owner,
                    context: context
                )
                guard !context.ignoredJids.contains(group.groupJID),
                      groupMatchesCategory(group, category: state.category),
                      includeGroup(group, contact: rosterItem, state: state) else {
                    return
                }
                count += 1
            }
        }

        guard state.category == nil ||
                state.category == "all" ||
                state.category == "online" else {
            return 0
        }

        return context.joinedContactRosterItems.reduce(into: 0) { count, contact in
            if includeContact(contact, state: state) {
                count += 1
            }
        }
    }

    static func filteredGroupsMatch(itemGroups: Set<String>, state: ContactsFilterState) -> Bool {
        guard state.filteredGroups.isNotEmpty else {
            return true
        }
        return state.filteredGroups.isSubset(of: itemGroups)
    }

    static func includeContact(_ contact: RosterStorageItem, state: ContactsFilterState) -> Bool {
        guard filteredGroupsMatch(itemGroups: Set(contact.groups), state: state) else {
            return false
        }
        guard state.filteredAccounts.isEmpty || state.filteredAccounts.contains(contact.owner) else {
            return false
        }
        guard state.showOffline == false else {
            return true
        }
        guard let primaryResource = contact.getPrimaryResource() else {
            return false
        }
        guard primaryResource.isTemporary == false else {
            return false
        }
        return primaryResource.status != .offline
    }

    static func includeGroup(
        _ group: CanonicalGroupListPresentation,
        contact: RosterStorageItem?,
        state: ContactsFilterState
    ) -> Bool {
        let rosterGroups = contact.map { Set($0.groups) } ?? Set<String>()
        guard filteredGroupsMatch(itemGroups: rosterGroups, state: state) else {
            return false
        }
        let filteredOwners = Set(state.filteredAccounts.map(GroupStorageKey.bareJID))
        guard filteredOwners.isEmpty || filteredOwners.contains(group.owner) else {
            return false
        }
        guard state.showOffline == false else {
            return true
        }
        if let primaryResource = contact?.getPrimaryResource() {
            guard primaryResource.isTemporary == false else {
                return false
            }
            return primaryResource.status != .offline
        }
        return group.statusDisplayed != .offline
    }

    static func hasSearchQuery(_ query: String?) -> Bool {
        normalizedSearchQuery(query) != nil
    }

    static func filteredDatasourceRows(
        _ rows: [ContactsViewController.Datasource],
        searchQuery: String?
    ) -> [ContactsViewController.Datasource] {
        guard let query = normalizedSearchQuery(searchQuery) else {
            return rows
        }

        return rows.filter { item in
            guard !item.isHeader, !item.isButton else {
                return false
            }
            return datasourceItem(item, matches: query)
        }
    }

    private static func datasourceItem(
        _ item: ContactsViewController.Datasource,
        matches query: String
    ) -> Bool {
        let values = [
            item.owner,
            item.jid,
            item.title,
            item.subtitle,
            item.bottomLine ?? "",
            item.descr ?? "",
            item.groups.joined(separator: " "),
            item.members.map(\.name).joined(separator: " "),
            item.members.compactMap(\.jid).joined(separator: " ")
        ]
        return values.contains {
            $0.localizedCaseInsensitiveContains(query)
        }
    }

    private static func normalizedSearchQuery(_ query: String?) -> String? {
        let normalized = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return normalized.isEmpty ? nil : normalized
    }

    static func memberStats(
        group: CanonicalGroupListPresentation,
        context: Context
    ) -> (members: Int, contacts: Int, membersList: [ContactsViewController.GroupDisplayMember]) {
        let memberIdentifiers = Set(group.members.map(\.memberID))
        let memberJIDs = Set(group.members.compactMap { member in
            member.jid.map(GroupStorageKey.bareJID)
        })
        let members = group.members.map {
            ContactsViewController.GroupDisplayMember(
                name: $0.nickname,
                jid: $0.jid,
                avatarUrl: $0.avatarURL,
                uuid: $0.memberID
            )
        }
        let authoritativeCount = max(group.memberCount ?? 0, memberIdentifiers.count)
        return (
            authoritativeCount,
            memberJIDs.intersection(context.contactJids).count,
            members
        )
    }

    static func rosterItem(for jid: String, owner: String, context: Context) -> RosterStorageItem? {
        context.groupRosterItemsByKey[GroupStorageKey.groupPrimary(owner: owner, groupJID: jid)]
    }

    private static func selectedAccountJids(realm: Realm, state: ContactsFilterState) -> [String] {
        if state.filteredAccounts.isNotEmpty {
            return Array(state.filteredAccounts).sorted()
        }
        return realm.objects(AccountStorageItem.self)
            .filter("enabled == true")
            .toArray()
            .compactMap(\.jid)
    }

    private static func buildIgnoredJids(realm: Realm, accountJids: [String]) -> [String] {
        XMPPServiceJidsSupport.ignoredServiceJids(in: realm, accountJids: accountJids)
    }

    private static func contactCategoryDatasource(context: Context) -> [[ContactsCategoryViewController.Datasource]] {
        let contacts = context.joinedContactRosterItems
        let contactsCount = contacts.filter { ($0.getPrimaryResource()?.entity ?? .contact) == .contact }.count
        let subscriptionsCount = context.contactRosterItems.filter { $0.ask_ == "in" }.count
        let requestsCount = context.contactRosterItems.filter { $0.ask_ == "out" }.count

        let circles = circleCounts(context: context).map {
            ContactsCategoryViewController.Datasource(
                title: $0.name,
                icon: "tag",
                key: $0.name,
                subtitle: "\($0.count)",
                color: .tintColor,
                isImportant: false,
                value: $0.count,
                isHeader: false
            )
        }

        return [
            [
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts", fallback: "Contacts"), icon: "person.fill", key: "all", subtitle: L10n.text("contacts__list__text_about_contacts_circles_and_other", fallback: "Contacts, circles, and more"), color: .tintColor, isImportant: false, value: 0, isHeader: true, isSelectable: false),
            ],
            [
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts", fallback: "Contacts"), icon: "person.crop.rectangle.stack", key: "all", subtitle: "\(contactsCount)", color: .tintColor, isImportant: false, value: contactsCount, isHeader: false),
            ],
            [
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__contact_requests", fallback: "Contact Requests"), icon: "person.text.rectangle", key: "subscribtions", subtitle: "\(subscriptionsCount)", color: .tintColor, isImportant: true, value: subscriptionsCount, isHeader: false),
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__outgoing_requests", fallback: "Outgoing Requests"), icon: "xabber.person.plus", key: "requests", subtitle: "\(requestsCount)", color: .tintColor, isImportant: false, value: requestsCount, isHeader: false)
            ],
            circles
        ]
    }

    private static func groupCategoryDatasource(context: Context) -> [[ContactsCategoryViewController.Datasource]] {
        let visibleGroups = visibleJoinedGroups(context: context)
        let allCount = visibleGroups.filter { groupMatchesCategory($0, category: "all") }.count
        let publicCount = visibleGroups.filter {
            $0.privacy == .publicGroup && !$0.isPeerToPeer
        }.count
        let incognitoCount = visibleGroups.filter {
            $0.privacy == .incognito && !$0.isPeerToPeer
        }.count
        let privateCount = visibleGroups.filter {
            $0.isPeerToPeer
        }.count
        let invitationsCount = context.invites.count

        let circles = circleCounts(context: context).map {
            ContactsCategoryViewController.Datasource(
                title: $0.name,
                icon: "tag",
                key: $0.name,
                subtitle: "\($0.count)",
                color: .tintColor,
                isImportant: false,
                value: $0.count,
                isHeader: false
            )
        }

        return [
            [
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__groups", fallback: "Groups"), icon: "person.2.fill", key: "all", subtitle: L10n.text("contacts__list__text_about_groups_incognito_groups_and_private_chats", fallback: "Public groups, incognito groups, and private chats"), color: .tintColor, isImportant: false, value: 0, isHeader: true, isSelectable: false),
            ],
            [
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__groups", fallback: "Groups"), icon: "person.2.fill", key: "all", subtitle: "\(allCount)", color: .tintColor, isImportant: false, value: allCount, isHeader: false),
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__public_groups", fallback: "Public Groups"), icon: "person.2", key: "public", subtitle: "\(publicCount)", color: .tintColor, isImportant: false, value: publicCount, isHeader: false),
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__incognito_groups", fallback: "Incognito Groups"), icon: "xabber.incognito.variant", key: "incognito", subtitle: "\(incognitoCount)", color: .tintColor, isImportant: false, value: incognitoCount, isHeader: false),
                ContactsCategoryViewController.Datasource(title: L10n.text("contacts__list__private_chats", fallback: "Private Chats"), icon: "bubble", key: "private", subtitle: "\(privateCount)", color: .tintColor, isImportant: false, value: privateCount, isHeader: false)
            ],
            [
                ContactsCategoryViewController.Datasource(title: L10n.text("groupchat_invitations", fallback: "Invitations"), icon: "xabber.invite", key: "invitations", subtitle: "\(invitationsCount)", color: .tintColor, isImportant: true, value: invitationsCount, isHeader: false)
            ],
            circles
        ]
    }

    private static func visibleJoinedGroupRosterItems(context: Context) -> [RosterStorageItem] {
        context.joinedGroups.compactMap { group in
            guard let rosterItem = rosterItem(
                for: group.groupJID,
                owner: group.owner,
                context: context
            ) else {
                return nil
            }
            guard includeGroup(group, contact: rosterItem, state: context.state) else {
                return nil
            }
            return rosterItem
        }
    }

    private static func visibleJoinedGroups(
        context: Context
    ) -> [CanonicalGroupListPresentation] {
        context.joinedGroups.filter { group in
            guard !context.ignoredJids.contains(group.groupJID) else { return false }
            let rosterItem = rosterItem(
                for: group.groupJID,
                owner: group.owner,
                context: context
            )
            return includeGroup(group, contact: rosterItem, state: context.state)
        }
    }

    static func groupMatchesCategory(
        _ group: CanonicalGroupListPresentation,
        category: String?
    ) -> Bool {
        switch category {
        case "public":
            return group.privacy == .publicGroup && !group.isPeerToPeer
        case "incognito":
            return group.privacy == .incognito && !group.isPeerToPeer
        case "private":
            return group.isPeerToPeer
        case nil, "all":
            return !group.isPeerToPeer
        default:
            return false
        }
    }
}

class ContactsViewController: BaseViewController, LeftMenuFirstPresentationQuieting {
    
    class EmptyView: UIView {
        
        let stack: UIStackView = {
            let stack = UIStackView()
            
            stack.axis = .vertical
            stack.alignment = .center
            stack.distribution = .equalSpacing
            
            return stack
        }()
        
        let centerStack: UIStackView = {
            let stack = UIStackView()
            
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 16
            
            stack.isLayoutMarginsRelativeArrangement = true
            stack.layoutMargins = UIEdgeInsets(top: 8, bottom: 8, left: 24, right: 24)
            
            return stack
        }()
        
        let titleLabel: UILabel = {
            let label = UILabel()
            
            label.font = UIFont.preferredFont(forTextStyle: .title2)
            //            if #available(iOS 13.0, *) {
            //                label.textColor = .label
            //            } else {
            label.textColor = MDCPalette.grey.tint500//.systemGray
            //            }//MDCPalette.grey.tint900
            
            return label
        }()
        
        let newChatButton: UIButton = {
            let button = UIButton()
            
            button.setTitleColor(MDCPalette.grey.tint500, for: .normal)
            
            return button
        }()
        
        internal var callback: (() -> Void)? = nil
        
        internal func activaateConstraints() {
            //            titleLabel.heightAnchor.constraint(lessThanOrEqualToConstant: 64).isActive = true
        }
        
        open func configure(onCreateChatCallback: @escaping (() -> Void)) {
            if #available(iOS 13.0, *) {
                backgroundColor = .systemBackground
            } else {
                backgroundColor = .white
            }
            addSubview(stack)
            stack.fillSuperview()
            stack.addArrangedSubview(UIStackView())
            stack.addArrangedSubview(centerStack)
            stack.addArrangedSubview(UIStackView())
            centerStack.addArrangedSubview(titleLabel)
//            centerStack.addArrangedSubview(newChatButton)
            titleLabel.text = "You don't have any contacts".localizeString(id: "you_dont_have_any_contacts_message", arguments: [])
            newChatButton.setTitle("Add someone to your contacts, then send some messages.".localizeString(id: "chat_add_contacts_hint", arguments: []), for: .normal)
            newChatButton.titleLabel?.numberOfLines = 0
            newChatButton.titleLabel?.textAlignment = .center
            activaateConstraints()
            callback = onCreateChatCallback
        }
        
        
        @objc
        internal func onButtonPressed(_ sender: UIButton) {
            callback?()
        }
    }
    
    class GroupDisplayMember {
        var name: String
        var jid: String?
        var avatarUrl: String?
        var uuid: String
        
        init(name: String, jid: String?, avatarUrl: String? = nil, uuid: String) {
            self.name = name
            self.jid = jid
            self.avatarUrl = avatarUrl
            self.uuid = uuid
        }
    }
    
    class Datasource: DiffAware, Equatable, Hashable {
        typealias DiffId = String
        
        var diffId: String {
            get {
                return [owner, jid].prp()
            }
        }
        
        static func == (lhs: Datasource, rhs: Datasource) -> Bool {
            return lhs.owner == rhs.owner &&
            lhs.jid == rhs.jid
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(owner)
            hasher.combine(jid)
            hasher.combine(title)
        }
        
        static func compareContent(_ a: ContactsViewController.Datasource, _ b: ContactsViewController.Datasource) -> Bool {
            return a.owner == b.owner &&
            a.jid == b.jid &&
            a.title == b.title &&
            a.subtitle == b.subtitle &&
            a.bottomLine == b.bottomLine &&
            a.avatarUrl == b.avatarUrl &&
            a.status == b.status &&
            a.entity == b.entity &&
            a.groups.sorted().joined() == b.groups.sorted().joined()
        }
        
        enum Kind {
            case contact
        }
        
        var primary: String = ""
        var owner: String
        var jid: String
        var title: String
        var subtitle: String
        var bottomLine: String?
        var groups: [String] = []
        var avatarUrl: String? = nil
        var conversationType: ClientSynchronizationManager.ConversationType = .regular
        
        var isSubscribtionRequest: Bool = false
        var isContactRequest: Bool = false
        var isInvite: Bool = false
        var isButton: Bool = false
        var value: String = ""
        var descr: String? = nil
        var members: [GroupDisplayMember] = []
        var status: ResourceStatus = .online
        var entity: RosterItemEntity = .contact
        var icon: String
        var isHeader: Bool
        
        init(owner: String, title: String, jid: String, subtitle: String, avatarUrl: String? = nil, groups: [String], conversationType: ClientSynchronizationManager.ConversationType, isContactRequest: Bool = false, isSubscribtionRequest: Bool = false, isInvite: Bool = false, isButton: Bool = false, value: String = "", bottomLine: String? = nil, descr: String? = nil, members: [GroupDisplayMember] = [], status: ResourceStatus = .online, entity: RosterItemEntity = .contact, primary: String = "", isHeader: Bool = false, icon: String = "") {
            self.primary = primary
            self.owner = owner
            self.title = title
            self.subtitle = subtitle
            self.jid = jid
            self.avatarUrl = avatarUrl
            self.groups = groups
            self.conversationType = conversationType
            self.isContactRequest = isContactRequest
            self.isSubscribtionRequest = isSubscribtionRequest
            self.isInvite = isInvite
            self.isButton = isButton
            self.value = value
            self.bottomLine = bottomLine
            self.descr = descr
            self.members = members
            self.status = status
            self.entity = entity
            self.isHeader = isHeader
            self.icon = icon
        }
        
    }
    
    struct EnabledAccount {
        let jid: String
        let isCollapsed: Bool
        let contactsCount: Int
    }
    
    internal let tableView: UITableView = {
        let view = UITableView(frame: .zero, style: .insetGrouped)
        
        view.register(ContactCell.self, forCellReuseIdentifier: ContactCell.cellName)
//        view.register(GroupCell.self, forCellReuseIdentifier: GroupCell.cellName)
        view.register(AddContactCell.self, forCellReuseIdentifier: AddContactCell.cellName)
        view.register(GroupInviteCell.self, forCellReuseIdentifier: GroupInviteCell.cellName)
        view.register(RequestContactCell.self, forCellReuseIdentifier: RequestContactCell.cellName)
        view.register(ButtonTableCell.self, forCellReuseIdentifier: ButtonTableCell.cellName)
        view.register(MenuItemHeaderTableCell.self, forCellReuseIdentifier: MenuItemHeaderTableCell.cellName)
        
        view.separatorStyle = .singleLine
        
        return view
    }()
    
    internal let emptyView: EmptyStateView = {
        let view = EmptyStateView()
        
        return view
    }()

    private let chatBackgroundBackdropView = ChatBackgroundBackdropView()
    private lazy var navigationTitleView = ListNavigationTitleView(
        accessibilityIdentifier: "\(contactsNavigationPrefix).navigation.title"
    )
    
    internal var isCellTapped: Bool = false
    
    var statusBarView: UIView?
    var blurredEffectView: UIVisualEffectView?
    
    internal var topAccountJid: String = ""
    
    internal var isEmptyViewShowed: BehaviorRelay<Bool> = BehaviorRelay(value: false)
    
    internal var bag: DisposeBag = DisposeBag()
    internal var accountsBag: DisposeBag = DisposeBag()
    internal var enabledAccounts: BehaviorRelay<Set<String>> = BehaviorRelay(value: Set())
    
    internal var datasource: [[Datasource]] = []
    internal var datasetGeneration: Int = 0
    private var appliedDatasetFilterState: ContactsFilterState?
    internal var currentFeatureHasAnyContent: Bool = false
    internal var currentSnapshotIsResolved: Bool = false
    internal var currentFilterablePresenceRowCount: Int?
    
    var pinnedAccount: Int = 0
    
    var lastScrollPosition: CGFloat = 0
    
    var collapsedAccounts: Set<String> = Set<String>()
    
    var showOffline: Bool = true
    open var isGroup: Bool = false {
        didSet {
            searchController.searchBar.placeholder = contactsSearchPlaceholderText
            bottomSearchHostView.searchTextField.placeholder = contactsSearchPlaceholderText
        }
    }
    
    internal var isFirstLayout: Bool = false
    
    open var categoryDelegate: ContactsCategoryDelegate? = nil
    
    internal let updateQueue: DispatchQueue = {
        let queue = DispatchQueue(
            label: "com.xabber.contacts.updater",
            qos: .utility,
            attributes: [],
            autoreleaseFrequency: .never,
            target: nil
        )
        return queue
    }()
    
    private let localSearchResultsUpdater = EmptySearchResultsUpdater()
    internal var contactsSearchQuery: String? = nil

    internal lazy var searchController: UISearchController = {
        InPlaceSearchHostHelper.makeSearchController(
            updater: localSearchResultsUpdater,
            placeholder: contactsSearchPlaceholderText
        )
    }()

    internal let bottomSearchHostView = BottomSearchHostView(frame: .zero)
    internal let bottomOverlayInsetCoordinator = BottomOverlayInsetCoordinator()

    internal let contactsCompactBottomBarView = FloatingBottomBarView(frame: .zero)
    
    internal let addButton: UIBarButtonItem = {
        let button = UIBarButtonItem(barButtonSystemItem: .add, target: nil, action: nil)
        button.tintColor = .systemGray
        return button
    }()
    
    internal let accountNavButton: AccountNavButton = {
        let button = AccountNavButton(frame: CGRect(width: 64, height: 40))
        
        return button
    }()
    
    override func resetState() {
        super.resetState()
        self.filteredGroups.removeAll()
        self.filteredAccounts.removeAll()
    }
    
    internal final func updateSectionHeaders(for accounts: [EnabledAccount]) {
        for (index, element) in accounts.enumerated() {
            guard let accountHeaderView = self.tableView.headerView(forSection: index) as? SectionHeader else {
                return
            }
            DispatchQueue.main.async {
                LeftMenuFirstPresentationPolicy.performWithoutAnimationsIfNeeded(
                    isQuietModeActive: self.isLeftMenuFirstPresentationQuietModeActive
                ) {
                    self.tableView.performBatchUpdates {
                        accountHeaderView.configure(collapsed: element.isCollapsed,
                                                    title: AccountManager.shared.find(for: element.jid)?.username ?? element.jid,
                                                    jid: element.jid,
                                                    subtitle: "\(element.contactsCount)",
                                                    color: AccountColorManager.shared.palette(for: element.jid).tint700)
                        accountHeaderView.layoutIfNeeded()
                    }
                }
            }
            
        }
    }
    
    var filteredAccounts: Set<String> = Set()
    var filteredGroups: Set<String> = Set()
    var category: String? = nil //{
    //        didSet {
    //            if UIDevice.current.userInterfaceIdiom == .pad {
    //                self.navigationItem.title = nil
    //            } else {
    //                switch self.category {
    //                    case "all": self.navigationItem.title = "All"
    //                    case "online": self.navigationItem.title = "Online"
    //                    case "subscribtions": self.navigationItem.title = "Contact requests"
    //                    case "requests": self.navigationItem.title = "Outgoing requests"
    //                    default: self.navigationItem.title = "All"
    //                }
    //            }
    //        }
    //    }
    
    internal var contactsSearchPlaceholderText: String {
        isGroup
            ? "Search groups".localizeString(id: "groups_search_hint", arguments: [])
            : "Search contacts".localizeString(id: "contact_search_hint", arguments: [])
    }
    
    internal func currentFilterState() -> ContactsFilterState {
        ContactsFilterState(
            category: category,
            filteredAccounts: filteredAccounts,
            filteredGroups: filteredGroups,
            showOffline: showOffline,
            isGroup: isGroup,
            searchQuery: contactsSearchQuery
        )
    }

    internal final var isContactsCompactBottomBarHidden: Bool {
        contactsCompactBottomBarView.superview == nil || contactsCompactBottomBarView.isHidden
    }

    internal final var contactsCompactBottomBarCenterTitle: String? {
        contactsCompactBottomBarView.centerButton.title(for: .normal)
    }

    internal final var isContactsCompactOnlineFilterActive: Bool {
        showOffline == false
    }

    internal final var contactsCompactBottomBarFilterButton: UIButton {
        contactsCompactBottomBarView.leftButton
    }

    internal final var contactsCompactBottomBarPrimaryButton: UIButton {
        contactsCompactBottomBarView.centerButton
    }

    internal static func visibleDatasourceIsEmpty(_ datasource: [[Datasource]]) -> Bool {
        !datasource.contains { section in
            section.contains { !$0.isHeader }
        }
    }

    internal static func emptyStateDescriptor(
        isGroup: Bool,
        category: String?,
        filteredGroups: Set<String>,
        hasResolvedSnapshot: Bool,
        visibleDatasourceIsEmpty: Bool,
        featureHasAnyContent: Bool,
        isSearchActive: Bool
    ) -> CoreListEmptyStateDescriptor? {
        guard hasResolvedSnapshot, visibleDatasourceIsEmpty, !isSearchActive else {
            return nil
        }

        if !featureHasAnyContent {
            if isGroup {
                return CoreListEmptyStateDescriptor(
                    iconSystemName: "person.2.circle",
                    title: "No groups yet".localizeString(id: "groups_empty_title", arguments: []),
                    subtitle: "Create a public group to start a shared conversation.".localizeString(id: "groups_empty_subtitle", arguments: []),
                    buttonTitle: "Create Public Group".localizeString(id: "groups_empty_create_public_group", arguments: []),
                    buttonAccessibilityIdentifier: "groups_empty_create_public_group_button",
                    action: .createPublicGroup
                )
            }

            return CoreListEmptyStateDescriptor(
                iconSystemName: "person.crop.circle.badge.plus",
                title: "No contacts yet".localizeString(id: "contacts_empty_title", arguments: []),
                subtitle: "Add your first contact to start messaging and calling.".localizeString(id: "contacts_empty_subtitle", arguments: []),
                buttonTitle: "Add Contact".localizeString(id: "contacts_empty_add_contact", arguments: []),
                buttonAccessibilityIdentifier: "contacts_empty_add_contact_button",
                action: .addContact
            )
        }

        return CoreListEmptyStateDescriptor(
            iconSystemName: isGroup ? "person.2.circle" : "person.crop.circle",
            title: emptyStateTitle(isGroup: isGroup, category: category, filteredGroups: filteredGroups),
            subtitle: "",
            buttonTitle: nil,
            buttonAccessibilityIdentifier: nil,
            action: nil
        )
    }

    internal static func emptyStateTitle(isGroup: Bool, category: String?, filteredGroups: Set<String>) -> String {
        let groupsString = filteredGroups.sorted().joined(separator: ", ")
        if isGroup, category == nil || category == "all" {
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_groups_found_for_groups_format", fallback: "No groups found for %1$@", arguments: [groupsString]) : L10n.text("contacts__empty_state__no_groups_found", fallback: "No groups found")
        }
        switch category {
        case "all":
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_contacts_found_for_groups_format", fallback: "No contacts found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("application_state_nobody_by_filter", fallback: "No contacts found")
        case "online":
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_online_contacts_found_for_groups_format", fallback: "No online contacts found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("contacts__empty_state__no_contacts_online", fallback: "No contacts online")
        case "subscriptions", "subscribtions":
            return L10n.text("contacts__empty_state__no_contact_requests", fallback: "No contact requests")
        case "requests":
            return L10n.text("contacts__empty_state__no_outgoing_contact_requests", fallback: "No outgoing contact requests")
        case "public":
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_public_groups_found_for_groups_format", fallback: "No public groups found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("contacts__empty_state__no_public_groups_found", fallback: "No public groups found")
        case "incognito":
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_incognito_groups_found_for_groups_format", fallback: "No incognito groups found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("contacts__empty_state__no_incognito_groups_found", fallback: "No incognito groups found")
        case "private":
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_private_chats_found_for_groups_format", fallback: "No private chats found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("contacts__empty_state__no_private_chats_found", fallback: "No private chats found")
        case "invitations":
            return L10n.text("contacts__empty_state__no_invitations_found", fallback: "No invitations found")
        default:
            if isGroup {
                return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_groups_found_for_groups_format", fallback: "No groups found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("contacts__empty_state__no_groups_found", fallback: "No groups found")
            }
            return filteredGroups.isNotEmpty ? L10n.format("contacts__empty_state__no_contacts_found_for_groups_format", fallback: "No contacts found for %1$@", arguments: [String(describing: groupsString)]) : L10n.text("application_state_nobody_by_filter", fallback: "No contacts found")
        }
    }
    
    private final func mapDataset(state: ContactsFilterState, context: ContactsListSupport.Context) -> [[Datasource]] {
        do {
            if state.isGroup {
                return try self.mapDatasetGroups(state: state, context: context)
            } else {
                return try self.mapDatasetContacts(state: state, context: context)
            }
        } catch {
            return [[]]
        }
        
    }
    
    private final func mapDatasetContacts(state: ContactsFilterState, context: ContactsListSupport.Context) throws -> [[Datasource]] {
        var categoryHeader: [Datasource] = []
        var out: [Datasource] = []
        
        let requests = context.contactRosterItems.filter { $0.ask_ == "in" }
        let outgoingRequests = context.contactRosterItems.filter { $0.ask_ == "out" }
        
        if state.category == nil && state.filteredGroups.isEmpty {
            if requests.isNotEmpty {
                out.append(Datasource(
                    owner: "",
                    title: L10n.text("contacts__list__contact_requests", fallback: "Contact Requests"),
                    jid: "",
                    subtitle: "\(requests.count)",
                    groups: [],
                    conversationType: .regular,
                    isButton: true,
                    value: "show_all_contacts"
                ))
            }
            out.append(contentsOf: requests.sorted(by: { $0.jid > $1.jid }).prefix(3).compactMap {
                contact in
                return Datasource(
                    owner: contact.owner,
                    title: contact.displayName,
                    jid: contact.jid,
                    subtitle: contact.jid,
                    avatarUrl: contact.avatarUrl,
                    groups: Array(Set((contact.groups).toArray())).sorted(),
                    conversationType: ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular,
                    isSubscribtionRequest: true
                )
            })
            
        }
        if state.category == "subscribtions" {
            categoryHeader.append(Datasource(
                owner: "",
                title: L10n.text("contacts__list__contact_requests", fallback: "Contact Requests"),
                jid: "",
                subtitle: L10n.text("contacts__list__incoming_requests_description", fallback: "List of incoming contact requests. After accepting, contacts can message freely and share presence information."),
                groups: [],
                conversationType: .regular,
                isHeader: true,
                icon: "custom.person.text.rectangle.square.fill"
            ))
            out.append(contentsOf: requests.sorted(by: { $0.jid > $1.jid }).compactMap {
                contact in
                return Datasource(
                    owner: contact.owner,
                    title: contact.displayName,
                    jid: contact.jid,
                    subtitle: contact.jid,
                    avatarUrl: contact.avatarUrl,
                    groups: Array(Set((contact.groups).toArray())).sorted(),
                    conversationType: ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular,
                    isSubscribtionRequest: true
                )
            })
        }
        if state.category == "requests" {
            categoryHeader.append(Datasource(
                owner: "",
                title: L10n.text("contacts__list__outgoing_requests", fallback: "Outgoing Requests"),
                jid: "",
                subtitle: L10n.text("contacts__list__outgoing_requests_description", fallback: "List of outgoing contact requests. After accepting, contacts would start sharing presence information."),
                groups: [],
                conversationType: .regular,
                isHeader: true,
                icon: "xabber.person.plus.square.fill"
            ))
            out.append(contentsOf: outgoingRequests.sorted(by: { $0.jid > $1.jid }).compactMap {
                contact in
                return Datasource(
                    owner: contact.owner,
                    title: contact.displayName,
                    jid: contact.jid,
                    subtitle: contact.jid,
                    avatarUrl: contact.avatarUrl,
                    groups: Array(Set((contact.groups).toArray())).sorted(),
                    conversationType: ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular,
                    isContactRequest: true
                )
            })
        }
        if state.category == nil || state.category == "online" || state.category == "all" {
            out.append(contentsOf: context.joinedContactRosterItems
                .sorted(by: { ($0.displayName.lowercased() < $1.displayName.lowercased()) })
                .compactMap({
                    contact in
                    guard ContactsListSupport.includeContact(contact, state: state) else {
                        return nil
                    }
                    let resource = contact.getPrimaryResource()
                    return Datasource(
                        owner: contact.owner,
                        title: contact.displayName,
                        jid: contact.jid,
                        subtitle: contact.jid,
                        avatarUrl: contact.avatarUrl,
                        groups: Array(Set((contact.groups).toArray())).sorted(),
                        conversationType: ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular,
                        isSubscribtionRequest: false,
                        status: resource?.status ?? .offline,
                        entity: BotBadgeProjection.entity(
                            resource: resource?.entity,
                            isBot: context.botPrimaryKeys.contains([contact.jid, contact.owner].prp()),
                            conversationType: ClientSynchronizationManager.ConversationType(
                                rawValue: CommonConfigManager.shared.config.locked_conversation_type
                            ) ?? .regular
                        )
                    )
                }))
        }
        
        if categoryHeader.isNotEmpty {
            if ContactsListSupport.hasSearchQuery(state.searchQuery) {
                return [ContactsListSupport.filteredDatasourceRows(out, searchQuery: state.searchQuery)]
            }
            return [categoryHeader, ContactsListSupport.filteredDatasourceRows(out, searchQuery: state.searchQuery)]
        } else {
            return [ContactsListSupport.filteredDatasourceRows(out, searchQuery: state.searchQuery)]
        }
    }
    
    private final func mapDatasetGroups(state: ContactsFilterState, context: ContactsListSupport.Context) throws -> [[Datasource]] {
        var categoryHeader: [Datasource] = []
        var out: [Datasource] = []
        
        let requests = context.invites
        
        if state.category == nil && state.filteredGroups.isEmpty {
            if requests.isNotEmpty {
                out.append(Datasource(
                    owner: "",
                    title: L10n.text("contacts__list__invites", fallback: "Invites"),
                    jid: "",
                    subtitle: L10n.text("contacts__list__show_all", fallback: "Show all"),
                    groups: [],
                    conversationType: .regular,
                    isButton: true,
                    value: "show_all_invites"
                ))
            }
            out.append(contentsOf: requests
                .sorted { $0.primary < $1.primary }
                .prefix(3)
                .map(makeInviteDatasource))
        }
        
        if state.category == "invitations" {
            categoryHeader.append(Datasource(
                owner: "",
                title: L10n.text("groupchat_invitations", fallback: "Invitations"),
                jid: "",
                subtitle: L10n.text("contacts__list__group_invitations_description", fallback: "View the list of received invitations to join both public and incognito groups."),
                groups: [],
                conversationType: .regular,
                isHeader: true,
                icon: "xabber.invite.square.fill"
            ))
            out.append(contentsOf: requests
                .sorted { $0.primary < $1.primary }
                .map(makeInviteDatasource))
        }
        if state.category == "public" {
            categoryHeader.append(Datasource(
                owner: "",
                title: L10n.text("contacts__list__public_groups", fallback: "Public Groups"),
                jid: "",
                subtitle: L10n.text("contacts__list__public_groups_description", fallback: "In public groups, members can see XMPP IDs of other participants."),
                groups: [],
                conversationType: .regular,
                isHeader: true,
                icon: "custom.person.2.square.fill"
            ))
        }
        if state.category == "incognito" {
            categoryHeader.append(Datasource(
                owner: "",
                title: L10n.text("contacts__list__incognito_groups", fallback: "Incognito Groups"),
                jid: "",
                subtitle: L10n.text("contacts__list__incognito_groups_description", fallback: "In incognito groups, members use pseudonyms, hiding XMPP IDs from others."),
                groups: [],
                conversationType: .regular,
                isHeader: true,
                icon: "xabber.incognito.square.fill"
            ))
        }
        if state.category == "private" {
            categoryHeader.append(Datasource(
                owner: "",
                title: L10n.text("contacts__list__private_chats", fallback: "Private Chats"),
                jid: "",
                subtitle: L10n.text("contacts__list__private_chats_description", fallback: "One-on-one chats with users of incognito groups, with real XMPP IDs hidden."),
                groups: [],
                conversationType: .regular,
                isHeader: true,
                icon: "custom.bubble.square.fill"
            ))
        }
        let groups = context.joinedGroups.filter {
            !context.ignoredJids.contains($0.groupJID) &&
                ContactsListSupport.groupMatchesCategory($0, category: state.category)
        }
        let isAll = state.category == nil || state.category == "all"
        out.append(contentsOf: groups
            .sorted {
                if isAll, $0.title != $1.title { return $0.title < $1.title }
                return ($0.groupJID, $0.owner) > ($1.groupJID, $1.owner)
            }
            .compactMap {
                makeGroupDatasource($0, state: state, context: context)
            })
        out = out.sorted(by: { $0.isHeader == true && $0.status.statusToSortedItem() > $1.status.statusToSortedItem() })
        if categoryHeader.isNotEmpty {
            if ContactsListSupport.hasSearchQuery(state.searchQuery) {
                return [ContactsListSupport.filteredDatasourceRows(out, searchQuery: state.searchQuery)]
            }
            return [categoryHeader, ContactsListSupport.filteredDatasourceRows(out, searchQuery: state.searchQuery)]
        } else {
            return [ContactsListSupport.filteredDatasourceRows(out, searchQuery: state.searchQuery)]
        }
    }

    private func makeGroupDatasource(
        _ group: CanonicalGroupListPresentation,
        state: ContactsFilterState,
        context: ContactsListSupport.Context
    ) -> Datasource? {
        let contact = ContactsListSupport.rosterItem(
            for: group.groupJID,
            owner: group.owner,
            context: context
        )
        guard ContactsListSupport.includeGroup(
            group,
            contact: contact,
            state: state
        ) else {
            return nil
        }

        let memberStats = ContactsListSupport.memberStats(
            group: group,
            context: context
        )
        let canonicalEntity: RosterItemEntity
        if group.isPeerToPeer {
            canonicalEntity = .privateChat
        } else if group.privacy == .incognito {
            canonicalEntity = .incognitoChat
        } else {
            canonicalEntity = .groupchat
        }
        let resource = contact?.getPrimaryResource()

        return Datasource(
            owner: group.owner,
            title: group.title,
            jid: group.groupJID,
            subtitle: group.subtitle,
            avatarUrl: group.avatarURL ?? contact?.avatarUrl,
            groups: contact.map { Array(Set($0.groups.toArray())).sorted() } ?? [],
            conversationType: .group,
            bottomLine: group.memberCount != nil || !group.members.isEmpty
                ? String.membersAndContactsString(members: memberStats.members, contacts: memberStats.contacts)
                : nil,
            status: !group.isPeerToPeer
                ? (resource?.status ?? group.statusDisplayed)
                : group.statusDisplayed,
            entity: canonicalEntity
        )
    }

    private func makeInviteDatasource(_ invite: GroupInviteRecord) -> Datasource {
        let presentation = CanonicalGroupInvitePresentation(invite)
        let entity: RosterItemEntity
        if presentation.parentJID != nil {
            entity = .privateChat
        } else if presentation.privacy == .incognito {
            entity = .incognitoChat
        } else {
            entity = .groupchat
        }
        let members = invite.inviter.map {
            [GroupDisplayMember(
                name: presentation.inviterName,
                jid: presentation.inviterJID,
                avatarUrl: presentation.inviterAvatarURL,
                uuid: $0.id
            )]
        } ?? []
        return Datasource(
            owner: presentation.owner,
            title: presentation.title,
            jid: presentation.groupJID,
            subtitle: presentation.subtitle,
            avatarUrl: presentation.avatarURL,
            groups: [],
            conversationType: .group,
            isInvite: true,
            value: presentation.inviterName,
            bottomLine: String.membersAndContactsString(
                members: presentation.memberCount,
                contacts: 0
            ),
            descr: presentation.description,
            members: members,
            status: .away,
            entity: entity,
            primary: presentation.primary
        )
    }
    
    private struct DatasetSnapshot {
        let rows: [[Datasource]]
        let featureHasAnyContent: Bool
        let hasResolvedSnapshot: Bool
        let filterablePresenceRowCount: Int
    }

    private func makeDatasetSnapshot(state: ContactsFilterState) -> DatasetSnapshot {
        guard let realm = try? WRealm.safe() else {
            return DatasetSnapshot(rows: [[]], featureHasAnyContent: false, hasResolvedSnapshot: false, filterablePresenceRowCount: 0)
        }

        let context = ContactsListSupport.makeContext(realm: realm, state: state)
        let featureContext: ContactsListSupport.Context
        if state.filteredAccounts.isEmpty {
            featureContext = context
        } else {
            let unfilteredState = ContactsFilterState(
                category: nil,
                filteredAccounts: [],
                filteredGroups: [],
                showOffline: true,
                isGroup: state.isGroup,
                searchQuery: nil
            )
            featureContext = ContactsListSupport.makeContext(realm: realm, state: unfilteredState)
        }

        return DatasetSnapshot(
            rows: mapDataset(state: state, context: context),
            featureHasAnyContent: state.isGroup
                ? ContactsListSupport.hasAnyGroupAreaContent(context: featureContext)
                : ContactsListSupport.hasAnyContactAreaContent(context: featureContext),
            hasResolvedSnapshot: context.accountJids.isNotEmpty || featureContext.accountJids.isNotEmpty,
            filterablePresenceRowCount: ContactsListSupport.filterablePresenceRowCount(
                context: context,
                state: state.presenceAvailabilityScope
            )
        )
    }

    private func publishDatasetSnapshot(_ snapshot: DatasetSnapshot, state: ContactsFilterState, force: Bool) {
        appliedDatasetFilterState = state
        applyMappedDataset(
            snapshot.rows,
            featureHasAnyContent: snapshot.featureHasAnyContent,
            hasResolvedSnapshot: snapshot.hasResolvedSnapshot,
            filterablePresenceRowCount: snapshot.filterablePresenceRowCount,
            forceFullReload: force
        )
    }

    private func prepareDatasetForPresentation() {
        let state = currentFilterState()
        guard state != appliedDatasetFilterState else { return }
        // The first visible frame needs rows or a resolved empty state. Realm
        // observations continue to map subsequent changes on the worker queue.
        datasetGeneration += 1
        let snapshot = makeDatasetSnapshot(state: state)
        UIView.performWithoutAnimation {
            publishDatasetSnapshot(snapshot, state: state, force: true)
        }
    }
    
    public final func runDatasetUpdateTask(force: Bool = false) {
        let generation = datasetGeneration + 1
        datasetGeneration = generation
        let state = currentFilterState()
        
        updateQueue.async { [weak self] in
            guard let self = self else { return }
            let snapshot = self.makeDatasetSnapshot(state: state)
            
            DispatchQueue.main.async {
                guard self.datasetGeneration == generation else { return }
                self.publishDatasetSnapshot(snapshot, state: state, force: force)
            }
        }
    }
    
    internal final func applyMappedDataset(
        _ newDatasource: [[Datasource]],
        featureHasAnyContent: Bool,
        hasResolvedSnapshot: Bool,
        filterablePresenceRowCount: Int,
        forceFullReload: Bool
    ) {
        currentFeatureHasAnyContent = featureHasAnyContent
        currentSnapshotIsResolved = hasResolvedSnapshot
        currentFilterablePresenceRowCount = filterablePresenceRowCount
        normalizeActivePresenceFilterIfUnavailable(
            filterablePresenceRowCount: filterablePresenceRowCount
        )
        updateContactsCompactBottomBarState()

        func refreshEmptyStateAfterDatasourceUpdate() {
            self.updateEmptyState(
                for: self.datasource,
                featureHasAnyContent: featureHasAnyContent,
                hasResolvedSnapshot: hasResolvedSnapshot,
                isSearchActive: self.bottomSearchHostView.isExpanded
            )
        }

        func forceReload() {
            LeftMenuFirstPresentationPolicy.performWithoutAnimationsIfNeeded(
                isQuietModeActive: self.isLeftMenuFirstPresentationQuietModeActive
            ) {
                self.datasource = newDatasource
                self.tableView.reloadData()
            }
        }
        func reloadCompatibleSections(_ sections: IndexSet) {
            self.datasource = newDatasource
            guard !sections.isEmpty else { return }
            UIView.performWithoutAnimation {
                self.tableView.reloadSections(sections, with: .none)
            }
        }
        if forceFullReload {
            forceReload()
            refreshEmptyStateAfterDatasourceUpdate()
        } else if newDatasource.isEmpty {
            forceReload()
            refreshEmptyStateAfterDatasourceUpdate()
        } else if self.datasource.count != newDatasource.count {
            forceReload()
            refreshEmptyStateAfterDatasourceUpdate()
        } else {
            guard let lastPartOldDatasource = self.datasource.last,
                  !(lastPartOldDatasource.first?.isHeader ?? false),
                  let lastPartNewDatasource = newDatasource.last,
                  !(lastPartNewDatasource.first?.isHeader ?? false) else {
                forceReload()
                refreshEmptyStateAfterDatasourceUpdate()
                return
            }
            let changes = diff(old: lastPartOldDatasource, new: lastPartNewDatasource)
            let indexPaths = self.convertChangeset(changes: changes, section: newDatasource.count - 1)
            let changedPrefixSections = self.changedNonContentSections(newDatasource: newDatasource)
            UIView.performWithoutAnimation {
                self.apply(changes: indexPaths) {
                    self.datasource = newDatasource
                }
            }
            if !changedPrefixSections.isEmpty {
                reloadCompatibleSections(changedPrefixSections)
            }
            refreshEmptyStateAfterDatasourceUpdate()
        }
    }

    internal final func refreshEmptyStateVisibility(isSearchActive: Bool? = nil) {
        updateEmptyState(
            for: datasource,
            featureHasAnyContent: currentFeatureHasAnyContent,
            hasResolvedSnapshot: currentSnapshotIsResolved,
            isSearchActive: isSearchActive ?? bottomSearchHostView.isExpanded
        )
    }

    private final func updateEmptyState(for datasource: [[Datasource]], featureHasAnyContent: Bool, hasResolvedSnapshot: Bool, isSearchActive: Bool) {
        let descriptor = Self.emptyStateDescriptor(
            isGroup: isGroup,
            category: category,
            filteredGroups: filteredGroups,
            hasResolvedSnapshot: hasResolvedSnapshot,
            visibleDatasourceIsEmpty: Self.visibleDatasourceIsEmpty(datasource),
            featureHasAnyContent: featureHasAnyContent,
            isSearchActive: isSearchActive
        )

        if let descriptor = descriptor {
            configureEmptyView(with: descriptor)
        }

        let shouldShowEmptyState = descriptor != nil
        if isEmptyViewShowed.value != shouldShowEmptyState {
            isEmptyViewShowed.accept(shouldShowEmptyState)
        }
        emptyView.isHidden = !shouldShowEmptyState
    }

    private final func configureEmptyView(with descriptor: CoreListEmptyStateDescriptor) {
        emptyView.accessibilityIdentifier = isGroup ? "groups_empty_view" : "contacts_empty_view"
        emptyView.configure(descriptor: descriptor) { [weak self] in
            self?.performEmptyStateAction(descriptor.action)
        }
    }

    private final func performEmptyStateAction(_ action: CoreListEmptyStateAction?) {
        switch action {
        case .addContact:
            openAddContactFlow()
        case .createPublicGroup:
            openCreatePublicGroupFlow()
        case .startCall, .none:
            break
        }
    }

    private final func changedNonContentSections(newDatasource: [[Datasource]]) -> IndexSet {
        guard datasource.count == newDatasource.count, datasource.count > 1 else {
            return []
        }

        var changedSections = IndexSet()
        for section in 0..<(newDatasource.count - 1) {
            let oldSection = datasource[section]
            let newSection = newDatasource[section]
            guard oldSection.count == newSection.count else {
                changedSections.insert(section)
                continue
            }
            if zip(oldSection, newSection).contains(where: { $0 != $1 || !ContactsViewController.Datasource.compareContent($0, $1) }) {
                changedSections.insert(section)
            }
        }
        return changedSections
    }
    
    private final func apply(changes: ChangesWithIndexPath, prepare: @escaping (() -> Void)) {
        
        if changes.deletes.isEmpty &&
            changes.inserts.isEmpty &&
            changes.moves.isEmpty &&
            changes.replaces.isEmpty {
            prepare()
            return
        }
        
        let rowAnimation = LeftMenuFirstPresentationPolicy.rowAnimation(
            requested: .automatic,
            isQuietModeActive: isLeftMenuFirstPresentationQuietModeActive
        )
        LeftMenuFirstPresentationPolicy.performWithoutAnimationsIfNeeded(
            isQuietModeActive: isLeftMenuFirstPresentationQuietModeActive
        ) {
            self.tableView.performBatchUpdates({
                prepare()
                if !changes.deletes.isEmpty {
                    self.tableView.deleteRows(at: changes.deletes, with: rowAnimation)
                }
                if !changes.inserts.isEmpty {
                    self.tableView.insertRows(at: changes.inserts, with: rowAnimation)
                }
                if changes.moves.isNotEmpty {
                    changes.moves.forEach {
                        (from, to) in
                        self.tableView.moveRow(at: from, to: to)
                    }
                }
            }, completion: { result in
                if changes.replaces.isEmpty { return }
                UIView.performWithoutAnimation {
                    //may be increase performance
                    self.tableView.reconfigureRows(at: changes.replaces)
//                    self.tableView.reloadRows(at: changes.replaces, with: .none)
                }
            })
        }
    }
    
    private final func convertChangeset(changes: [Change<Datasource>], section: Int) -> ChangesWithIndexPath {
        let inserts =  changes.compactMap { return $0.insert?.index }.compactMap({ return IndexPath(row:$0, section:  section)})
        let deletes =  changes.compactMap { return $0.delete?.index }.compactMap({ return IndexPath(row:$0, section:  section )})
        var replaces = changes.compactMap { return $0.replace?.index }.compactMap({ return IndexPath(row:$0, section: section )})
        
        let moves = changes.compactMap({ $0.move }).map({
          (
            from: IndexPath(item: $0.fromIndex, section: section),
            to: IndexPath(item: $0.toIndex, section: section)
          )
        })
        if section != 0 {
            replaces.append(IndexPath(row: 0, section: 0))
        }
        return ChangesWithIndexPath(
            inserts: inserts,
            deletes: deletes,
            replaces: replaces,
            moves: moves
        )
    }
    
    internal func subscribe() {
        accountsBag = DisposeBag()
        bag = DisposeBag()
        do {
            let realm = try  WRealm.safe()
            let accountsCollection = realm.objects(AccountStorageItem.self).filter("enabled == true")
            let rosterCollection = realm.objects(RosterStorageItem.self)
            let groupsCollection = realm.objects(RosterGroupStorageItem.self).filter("isSystemGroup == false")
            let contactResources = realm.objects(ResourceStorageItem.self)
                .filter("statusExt == %@", RosterItemEntity.contact.rawValue)
            
            var invalidations: [Observable<Void>] = [
                Observable.collection(from: accountsCollection).map { _ in () },
                Observable.collection(from: rosterCollection).map { _ in () },
                Observable.collection(from: groupsCollection).map { _ in () },
                Observable.collection(from: realm.objects(BotCatalogStorageItem.self)).map { _ in () },
                Observable.collection(
                    from: contactResources,
                    keyPaths: ["status_", "statusExt", "timestamp", "priority"]
                ).map { _ in () }
            ]
            
            if isGroup {
                invalidations.append(CanonicalGroupListUIQuery.changes(in: realm))
            }
            
            Observable.merge(invalidations)
                .debounce(.milliseconds(150), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { [weak self] in
                    self?.runDatasetUpdateTask()
                })
                .disposed(by: self.bag)

        } catch {
            DDLogDebug("ContactsViewController: \(#function). \(error.localizedDescription)")
        }
        
        AccountManager
            .shared
            .connectingUsers
            .asObservable()
            .debounce(.milliseconds(250), scheduler: MainScheduler.asyncInstance)
            .subscribe(onNext: { (results) in
                DispatchQueue.main.async {
                    self.updateTitle()
                }
            })
            .disposed(by: accountsBag)
        
        isEmptyViewShowed
            .asObservable()
            .subscribe(onNext: { (value) in
                self.emptyView.isHidden = !value
            })
            .disposed(by: bag)
        
        
        
    }
    
    internal func unsubscribe() {
        accountsBag = DisposeBag()
        bag = DisposeBag()
    }
    
    @objc
    internal func onAccountNavButtonPress(_ sender: UIButton) {
        let vc = SettingsViewController() //AccountInfoViewController()
        vc.jid = self.topAccountJid
        self.navigationController?.pushViewController(vc, animated: true)
    }
    
    internal let bottomBar: BottomBarView = {
        let view = BottomBarView(frame: .zero)
        
        return view
    }()
    
    var leftMenuDelegate: LeftMenuSelectRootScreenDelegate? = nil
    
    @objc
    private final func onBackButtonTouchUpInside(_ sender: UIBarButtonItem) {
        self.leftMenuDelegate?.selectRootScreenAndCategory(screen: "chat", category: nil)
    }
    
    @objc
    private func onSidebarButtonTouchUp(_ sender: UIBarButtonItem) {
        self.splitViewController?.show(.primary)
    }
    
    internal let securityButton: UIBarButtonItem = {
        let button = UIBarButtonItem(image: UIImage(named: "security"), style: UIBarButtonItem.Style.plain, target: nil, action: nil)
        
        button.tintColor = .systemGray
        
        return button
    }()
    
    @objc
    func showSettings(_ sender: AnyObject) {
        let vc = SettingsViewController()
        vc.jid = AccountManager.shared.users.first?.jid ?? ""
        vc.owner = AccountManager.shared.users.first?.jid ?? ""
        showModal(vc, parent: self)
    }
    
    @objc
    func onAddButtonTouchUpInside(_ sender: AnyObject) {
        let vc = CreateNewEntityViewController()
        
        showModal(vc, parent: self)
    }

    internal func openAddContactFlow() {
        showModal(makeAddContactFlowViewController(), parent: self)
    }

    internal func openCreatePublicGroupFlow() {
        showModal(makeCreatePublicGroupFlowViewController(), parent: self)
    }

    internal func makeAddContactFlowViewController() -> UIViewController {
        let vc = AddNewContactViewController()
        vc.leftMenuSelectRootCategoryDelegate = leftMenuDelegate
        return vc
    }

    internal func makeCreatePublicGroupFlowViewController() -> UIViewController {
        let vc = CreateNewGroupViewController()
        vc.createIncognitoGroup = false
        vc.leftMenuSelectRootCategoryDelegate = leftMenuDelegate
        return vc
    }
    
    internal final func showRegisterYubikeyDialog() {
        if SignatureManager.shared.certificate != nil {
            let vc = YubikeySetupViewController()
            vc.isFromOnboarding = false
            vc.isModal = true
            vc.owner = AccountManager.shared.users.first?.jid ?? ""
            self.navigationController?.pushViewController(vc, animated: true)
        } else {
            SignatureManager.shared.delegate = self
            FeedbackManager.shared.tap()
            if #available(iOS 13.0, *) {
                if YubiKitDeviceCapabilities.supportsISO7816NFCTags {
                    YubiKitExternalLocalization.nfcScanAlertMessage = L10n.text("last_calls__nfc_scan_alert_message__register_yubikey_for_account", fallback: "Register Yubikey for account")
                    YubiKitManager.shared.startNFCConnection()
                    YubiKitManager.shared.delegate = SignatureManager.shared
                    SignatureManager.shared.currentAction = .certificate
                }
            }
        }
    }
    
    @objc
    internal func onRegisterYubikey() {
        showRegisterYubikeyDialog()
    }
    
    enum Filter: String {
        case all = "all"
        case online = "online"
        case subscribtions = "subscribtions"
        case requests = "requests"
    }
    
    var filter: BehaviorRelay<Filter> = BehaviorRelay(value: .all)
    var filterAccount: BehaviorRelay<String?> = BehaviorRelay(value: nil)
    var filterMenu: UIMenu = UIMenu()

    private var contactsNavigationPrefix: String {
        isGroup ? "groups" : "contacts"
    }

    private lazy var contactsBackButton: UIBarButtonItem = {
        let button = UIBarButtonItem(
            image: imageLiteral("chevron.left"),
            style: .plain,
            target: self,
            action: #selector(onBackButtonTouchUpInside)
        )
        button.accessibilityIdentifier = "\(contactsNavigationPrefix)_back_to_chats_button"
        return button
    }()

    private lazy var contactsFilterButton: UIBarButtonItem = {
        let symbol = UIDevice.current.userInterfaceIdiom == .phone ? "line.3.horizontal.decrease" : "ellipsis.circle"
        let button = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain, target: self, action: nil)
        button.accessibilityIdentifier = "\(contactsNavigationPrefix)_filter_menu_button"
        return button
    }()

    private lazy var contactsAddButton: UIBarButtonItem = {
        let button = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(onAddButtonTouchUpInside)
        )
        button.accessibilityIdentifier = "\(contactsNavigationPrefix)_add_button"
        return button
    }()

    private func makeContactsBackButton() -> UIBarButtonItem {
        contactsBackButton
    }

    private func makeContactsFilterButton() -> UIBarButtonItem {
        contactsFilterButton
    }

    private func makeContactsAddButton() -> UIBarButtonItem {
        contactsAddButton
    }

    private var shouldUseContactsCompactBottomBar: Bool {
        effectiveHorizontalSizeClass == .compact
    }

    private var effectiveHorizontalSizeClass: UIUserInterfaceSizeClass {
        if let navigationSizeClass = navigationController?.traitCollection.horizontalSizeClass,
           navigationSizeClass != .unspecified {
            return navigationSizeClass
        }
        return traitCollection.horizontalSizeClass
    }

    private var contactsCompactBottomBarPrimaryTitle: String {
        if isGroup {
            return "Create Group".localizeString(id: "create_group", arguments: [])
        }
        return "Add Contact".localizeString(id: "contacts_empty_add_contact", arguments: [])
    }

    internal final func installContactsCompactBottomBarIfNeeded() {
        guard isViewLoaded, shouldUseContactsCompactBottomBar else { return }
        guard contactsCompactBottomBarView.superview == nil else {
            view.bringSubviewToFront(contactsCompactBottomBarView)
            view.bringSubviewToFront(bottomSearchHostView)
            return
        }

        view.addSubview(contactsCompactBottomBarView)
        contactsCompactBottomBarView.leftButton.addTarget(
            self,
            action: #selector(onContactsCompactFilterButtonTouchUpInside),
            for: .touchUpInside
        )
        contactsCompactBottomBarView.centerButton.addTarget(
            self,
            action: #selector(onContactsCompactPrimaryButtonTouchUpInside),
            for: .touchUpInside
        )

        NSLayoutConstraint.activate([
            contactsCompactBottomBarView.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -FloatingBottomBarView.Metrics.bottomOffset
            ),
            contactsCompactBottomBarView.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: FloatingBottomBarView.Metrics.horizontalInset
            ),
            contactsCompactBottomBarView.trailingAnchor.constraint(
                equalTo: bottomSearchHostView.collapsedButton.leadingAnchor,
                constant: -NativeGlassBarStyle.interItemSpacing
            ),
            contactsCompactBottomBarView.heightAnchor.constraint(equalToConstant: FloatingBottomBarView.Metrics.height)
        ])

        view.bringSubviewToFront(contactsCompactBottomBarView)
        view.bringSubviewToFront(bottomSearchHostView)
    }

    internal final func updateContactsCompactBottomBarState() {
        guard isViewLoaded else { return }

        if shouldUseContactsCompactBottomBar {
            installContactsCompactBottomBarIfNeeded()
        }

        let prefix = contactsNavigationPrefix
        let active = isContactsCompactOnlineFilterActive
        contactsCompactBottomBarView.leftButton.accessibilityIdentifier = "\(prefix)_online_filter_button"
        contactsCompactBottomBarView.leftButton.accessibilityLabel = isGroup ? L10n.text("contacts__accessibility_label__online_groups_filter", fallback: "Online groups filter") : L10n.text("contacts__accessibility_label__online_contacts_filter", fallback: "Online contacts filter")
        contactsCompactBottomBarView.updateLeftButton(
            imageName: active ? "person.fill" : "person",
            isActive: active
        )
        contactsCompactBottomBarView.applyActionPresentation(
            FloatingBottomBarView.ActionPresentation(
                isLeftVisible: currentFilterablePresenceRowCount.map { $0 > 0 } ?? true,
                isCenterVisible: true
            )
        )

        contactsCompactBottomBarView.setCenterButtonTitle(
            contactsCompactBottomBarPrimaryTitle,
            accessibilityIdentifier: isGroup
                ? "groups_create_group_bottom_button"
                : "contacts_add_contact_bottom_button",
            accessibilityLabel: contactsCompactBottomBarPrimaryTitle
        )
        contactsCompactBottomBarView.isHidden = !shouldUseContactsCompactBottomBar ||
            bottomSearchHostView.hidesUnderlyingActions
        contactsCompactBottomBarView.refreshAppearance()

        if contactsCompactBottomBarView.superview != nil {
            view.bringSubviewToFront(contactsCompactBottomBarView)
            view.bringSubviewToFront(bottomSearchHostView)
        }
        updateTableInsetsForBottomSearch()
    }

    private final func normalizeActivePresenceFilterIfUnavailable(
        filterablePresenceRowCount: Int
    ) {
        guard filterablePresenceRowCount == 0, showOffline == false else {
            return
        }

        showOffline = true
        guard !isGroup, category == Filter.online.rawValue else {
            return
        }

        category = Filter.all.rawValue
        filter.accept(.all)
        categoryDelegate?.filterDidSelect(category: Filter.all.rawValue)
        updateTitle()
    }

    @objc
    private final func onContactsCompactFilterButtonTouchUpInside(_ sender: UIButton) {
        if isGroup {
            showOffline.toggle()
            runDatasetUpdateTask(force: true)
            updateContactsCompactBottomBarState()
            return
        }

        shouldFilterBy(category: isContactsCompactOnlineFilterActive ? Filter.all.rawValue : Filter.online.rawValue)
    }

    @objc
    private final func onContactsCompactPrimaryButtonTouchUpInside(_ sender: UIButton) {
        if isGroup {
            openCreatePublicGroupFlow()
        } else {
            openAddContactFlow()
        }
    }

    func configureBars(animated: Bool = false, updateNavigationItems: Bool = true) {
        switch CommonConfigManager.shared.interfaceType {
            case .tabs:
                break
            case .split:
//                break
//                self.splitViewController?.navigationItem.setLeftBarButtonItems([], animated: true)

                if UIDevice.current.userInterfaceIdiom != .pad {
//                    self.navigationItem.setHidesBackButton(true, animated: false)
                    if updateNavigationItems {
                        NavigationBarItemOwnership.setIfChanged(
                            .item(makeContactsBackButton()),
                            on: navigationItem,
                            side: .left,
                            animated: animated
                        )
                    }
                }
        }
        securityButton.target = self
        securityButton.action = #selector(onRegisterYubikey)
        
        let button = makeContactsFilterButton()
        var childs: [UIMenuElement] = []
        if isGroup {
            childs = [
                UIMenu(title: "", subtitle: nil, image: nil, identifier: nil, options: .displayInline, children: [
                    UIAction(
                        title: L10n.text("contacts__list__groups", fallback: "Groups"),
                        image: imageLiteral("person.2.fill"),
                        state: category == nil || category == "all" ? .on : .off,
                        handler: { [weak self] _ in
                            self?.selectCategoryFromFilterMenu("all")
                        }),
                    UIAction(
                        title: UIDevice.current.userInterfaceIdiom == .phone
                            ? L10n.text("contacts__list__public_groups", fallback: "Public Groups")
                            : L10n.text("groupchat_privacy_type_public", fallback: "Public"),
                        image: imageLiteral("person.2"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_all_contacts", fallback: "Show all contacts"),
                        attributes: [],
                        state: category == "public" ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu("public")
                        }),
                    UIAction(
                        title: UIDevice.current.userInterfaceIdiom == .phone
                            ? L10n.text("contacts__list__incognito_groups", fallback: "Incognito Groups")
                            : L10n.text("groupchat_privacy_type_incognito", fallback: "Incognito"),
                        image: imageLiteral("xabber.incognito.variant"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_only_online", fallback: "Show only online"),
                        attributes: [],
                        state: category == "incognito" ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu("incognito")
                        }),
                    UIAction(
                        title: L10n.text("contacts__list__private_chats", fallback: "Private Chats"),
                        image: imageLiteral("bubble"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_only_online", fallback: "Show only online"),
                        attributes: [],
                        state: category == "private" ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu("private")
                        })
                ]),
                UIMenu(title: "", subtitle: nil, image: nil, identifier: nil, options: .displayInline, children: [
                    UIAction(
                        title: L10n.text("groupchat_invitations", fallback: "Invitations"),
                        image: imageLiteral("xabber.invite"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_contact_requests", fallback: "Show contact requests"),
                        attributes: [],
                        state: category == "invitations" ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu("invitations")
                        })
                ]),
            ]
        } else {
//            if isGroup {
//                childs = [
//                    UIMenu(title: "", subtitle: nil, image: nil, identifier: nil, options: .displayInline, children: [
//                        UIAction(
//                            title: "Create group",
//                            image: imageLiteral("plus"),
//                            identifier: .none,
//                            discoverabilityTitle: "Create group",
//                            attributes: [],
//                            state: .off,
//                            handler: { action in
//                                let vc = CreateNewEntityViewController()
//                                vc.filterGroupCreation = true
//                                showModal(vc, parent: self)
//                            }),
//                    ]),
//                ]
//            } else {
//                childs = [
//                    UIMenu(title: "", subtitle: nil, image: nil, identifier: nil, options: .displayInline, children: [
//                        UIAction(
//                            title: "Add contact",
//                            image: imageLiteral("plus"),
//                            identifier: .none,
//                            discoverabilityTitle: "Add contact",
//                            attributes: [],
//                            state: .off,
//                            handler: { action in
//                                let vc = CreateNewEntityViewController()
//                                vc.filterGroupCreation = false
//                                showModal(vc, parent: self)
//                            }),
//                    ]),
//                ]
//            }
            childs.append(contentsOf: [
                UIMenu(title: "", subtitle: nil, image: nil, identifier: nil, options: .displayInline, children: [
                    UIAction(
                        title: L10n.text("contacts", fallback: "Contacts"),
                        image: imageLiteral("person.crop.rectangle.stack"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_all_contacts", fallback: "Show all contacts"),
                        attributes: [],
                        state: filter.value == .all ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu(Filter.all.rawValue)
                        }),
                    UIAction(
                        title: L10n.text("online", fallback: "Online"),
                        image: imageLiteral("person"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_only_online", fallback: "Show only online"),
                        attributes: [],
                        state: filter.value == .online ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu(Filter.online.rawValue)
                        }),
                ]),
                UIMenu(title: "", subtitle: nil, image: nil, identifier: nil, options: .displayInline, children: [
                    UIAction(
                        title: L10n.text("contacts__list__contact_requests", fallback: "Contact Requests"),
                        image: imageLiteral("xabber.person.plus"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_contact_requests", fallback: "Show contact requests"),
                        attributes: [],
                        state: filter.value == .subscribtions ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu(Filter.subscribtions.rawValue)
                        }),
                    UIAction(
                        title: L10n.text("contacts__list__outgoing_requests", fallback: "Outgoing Requests"),
                        image: imageLiteral("person.text.rectangle"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contacts__discoverability_title__show_outgoing_requests", fallback: "Show outgoing requests"),
                        attributes: [],
                        state: filter.value == .requests ? .on : .off,
                        handler: { action in
                            self.selectCategoryFromFilterMenu(Filter.requests.rawValue)
                        })
                ]),
            ])
        }
        
        switch CommonConfigManager.shared.interfaceType {
            case .tabs:
                break
            case .split:
                if UIDevice.current.userInterfaceIdiom == .pad {
                    childs = []
                }
        }
        if (UIDevice.current.userInterfaceIdiom == .phone || !shouldUseContactsCompactBottomBar) &&
            !(CommonConfigManager.shared.interfaceType == .split && UIDevice.current.userInterfaceIdiom == .pad) {
            do {
                let realm = try WRealm.safe()
                let context = ContactsListSupport.makeContext(realm: realm, state: currentFilterState())
                let groups = ContactsListSupport.circleCounts(context: context).map { group in
                    UIAction(
                        title: group.name,
                        subtitle: "\(group.count)",
                        image: imageLiteral("tag"),
                        discoverabilityTitle: group.name,
                        state: filteredGroups.contains(group.name) ? .on : .off
                    ) { [weak self] _ in
                        guard let self else { return }
                        self.toggleCircleFromFilterMenu(group.name)
                    }
                }
                childs.append(UIMenu(
                    title: L10n.text("contact_circle", fallback: "Circles"),
                    subtitle: " ",
                    options: .displayInline,
                    children: groups
                ))
            } catch {
                DDLogDebug("ContactsViewController: \(#function). \(error.localizedDescription)")
            }
        }

        filterMenu = UIMenu(options: UIDevice.current.userInterfaceIdiom == .phone ? [] : [.singleSelection], children: childs)
        button.menu = filterMenu

        updateContactsCompactBottomBarState()

        if shouldUseContactsCompactBottomBar {
            if updateNavigationItems {
                NavigationBarItemOwnership.setIfChanged(
                    UIDevice.current.userInterfaceIdiom == .phone ? .item(button) : .none,
                    on: navigationItem,
                    side: .right,
                    animated: animated
                )
            }
            return
        }
        
        let addBarButton = makeContactsAddButton()
        let rightAssignment: NavigationBarItemOwnership.Assignment
        if isGroup {
            if childs.count > 0 {
                rightAssignment = .items([button, addBarButton])
            } else {
                rightAssignment = .item(addBarButton)
            }
        } else {
            if childs.count > 0 {
                rightAssignment = .items([button, addBarButton])
            } else {
                rightAssignment = .items([addBarButton])
            }
        }
        if updateNavigationItems {
            NavigationBarItemOwnership.setIfChanged(
                rightAssignment,
                on: navigationItem,
                side: .right,
                animated: animated
            )
        }
    }
    
    internal func selectCategoryFromFilterMenu(_ category: String) {
        if UIDevice.current.userInterfaceIdiom == .phone, !filteredGroups.isEmpty {
            shouldFilterBy(groups: [])
        }
        shouldFilterBy(category: category)
    }

    internal func toggleCircleFromFilterMenu(_ circle: String) {
        if UIDevice.current.userInterfaceIdiom == .phone {
            let categoriesWithCircles: Set<String> = isGroup
                ? ["all", "public", "incognito", "private"] : ["all"]
            if !categoriesWithCircles.contains(category ?? "all") {
                shouldFilterBy(category: "all")
            }
        }
        var selected = filteredGroups
        if selected.remove(circle) == nil {
            selected.insert(circle)
        }
        shouldFilterBy(groups: Array(selected))
        configureBars(animated: false)
    }

    @objc
    internal func showOfflineSelector(_ sender: UIBarButtonItem) {
        let result = self.changeOfflineVisibilityState()
        if result {
            sender.image = imageLiteral("person")
        } else {
            sender.image = imageLiteral("person.fill")
        }
    }
    
    func onLeftBarButtonTouchUp() {
//        self.showOffline = !self.showOffline
//        self.bottomBar.leftButton.setImage(UIImage(systemName: self.showOffline ? "circle" : "circle.fill")?.upscale(dimension: 24), for: .normal)
        
//        if #available(iOS 17.0, *) {
//            if let image = UIImage(systemName: self.showOffline ? "circle" : "circle.fill")?.upscale(dimension: 24).withRenderingMode(.alwaysTemplate) {
//                self.bottomBar.leftButton.imageView?.setSymbolImage(image, contentTransition: .replace)
//            }
//        } else {
        self.bottomBar.leftButton.setImage(UIImage(systemName: self.showOffline ? "person.crop.circle" : "person.crop.circle.badge")?.upscale(dimension: 24).withRenderingMode(.alwaysTemplate), for: .normal)
//        }
        
        self.runDatasetUpdateTask(force: true)
    }
    
    override func shouldChangeFrame() {
        super.shouldChangeFrame()
        var inputHeight: CGFloat = 49
        if let bottomInset = (UIApplication.shared.delegate as? AppDelegate)?.window?.safeAreaInsets.bottom {
            inputHeight += bottomInset
        }
        
        let frame = CGRect(origin: CGPoint(x: 0, y: self.view.bounds.height - inputHeight), size: CGSize(width: self.view.bounds.width, height: inputHeight))
        bottomBar.updateFrame(to: frame)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        configureContactsBackground()
        updateTableInsetsForBottomSearch()
    }

    private func configureContactsBackground() {
        chatBackgroundBackdropView.applyListBackground(to: tableView, emptyView: emptyView, in: self)
    }

    @objc private func reloadContactsBackground() {
        chatBackgroundBackdropView.reloadFromSettings()
    }
    
    internal func updateTitle() {
        let listTitle: String
        switch category ?? "" {
        case "all" where isGroup:
            listTitle = L10n.text("contacts__list__groups", fallback: "Groups")
        case "all":
            listTitle = L10n.text("contacts", fallback: "Contacts")
        case "online":
            listTitle = L10n.text("contacts__list__online_contacts", fallback: "Online contacts")
        case "subscribtions":
            listTitle = L10n.text("contacts__list__contact_requests", fallback: "Contact Requests")
        case "requests":
            listTitle = L10n.text("contacts__list__outgoing_requests", fallback: "Outgoing Requests")
        case "public":
            listTitle = L10n.text("contacts__list__public_groups", fallback: "Public Groups")
        case "incognito":
            listTitle = L10n.text("contacts__list__incognito_groups", fallback: "Incognito Groups")
        case "private":
            listTitle = L10n.text("contacts__list__private_groups", fallback: "Private groups")
        case "invitations":
            listTitle = L10n.text("contacts__list__group_invitations", fallback: "Group invitations")
        default:
            listTitle = isGroup
                ? L10n.text("contacts__list__groups", fallback: "Groups")
                : L10n.text("contacts", fallback: "Contacts")
        }

        title = listTitle
        navigationTitleView.titleLabel.text = listTitle
        if navigationItem.titleView !== navigationTitleView {
            navigationItem.titleView = navigationTitleView
        }
    }

    internal func configure() {
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(self)
        NavigationLargeTitlePolicy.apply(to: self)
        view.addSubview(tableView)
        tableView.fillSuperview()
        configureContactsBackground()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 92
        
        emptyView.isHidden = true
        view.addSubview(emptyView)
        emptyView.fillSuperview()
        view.bringSubviewToFront(emptyView)
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        configure()
        configureSearchBar()
        updateContactsCompactBottomBarState()
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(reloadDatasource),
                                               name: .newMaskSelected,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(reloadDatasource),
                                               name: .appearanceDidChange,
                                               object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadContactsBackground),
            name: .chatBackgroundChanged,
            object: nil
        )
        if self.category == nil {
            self.category = "all"
            self.categoryDelegate?.filterDidSelect(category: "all")
        }
        prepareDatasetForPresentation()
        configureBars(animated: false)
        self.updateTitle()
    }
    
    override func reloadDatasource() {
        tableView.reloadData()
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        prepareDatasetForPresentation()
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(self)
        configureContactsBackground()
        NavigationLargeTitlePolicy.apply(to: self)
        let updateNavigationItems = !isSearchHostNavigationTransitionActive
        configureBars(animated: false, updateNavigationItems: updateNavigationItems)
        if !updateNavigationItems {
            deferConfigureBarsUntilSearchHostNavigationTransitionCompletes()
        }
        subscribe()
        NotifyManager.shared.setLastChats(displayed: false)
        updateTitle()
        self.tabBarController?.tabBar.isHidden = false
        self.tabBarController?.tabBar.layoutIfNeeded()
        if SignatureManager.shared.certificate != nil {
            self.securityButton.tintColor = .systemGreen
        } else {
            self.securityButton.tintColor = .systemRed
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)

        guard previousTraitCollection?.horizontalSizeClass != effectiveHorizontalSizeClass else {
            return
        }

        configureBars(animated: false)
        updateContactsCompactBottomBarState()
    }

    private var isSearchHostNavigationTransitionActive: Bool {
        transitionCoordinator != nil ||
            navigationController?.transitionCoordinator != nil ||
            splitViewController?.transitionCoordinator != nil
    }

    private func deferConfigureBarsUntilSearchHostNavigationTransitionCompletes() {
        guard let coordinator = transitionCoordinator
            ?? navigationController?.transitionCoordinator
            ?? splitViewController?.transitionCoordinator else {
            return
        }

        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.configureBars(animated: false, updateNavigationItems: true)
            self?.updateTitle()
        }
    }
    
    override func viewDidAppear(_ animated: Bool) {
        updateTitle()
        super.viewDidAppear(animated)
//        self.navigationController?.setNavigationBarHidden(true, animated: false)
        if #available(iOS 14.0, *) {
            navigationItem.backButtonDisplayMode = .minimal
        }
//        self.navigationItem.backButtonTitle = "Contacts".localizeString(id: "contacts", arguments: [])
        isFirstLayout = true
        AccountManager.shared.users.compactMap { $0.jid }.forEach {
            activeUser in
            AccountManager.shared.find(for: activeUser)?.action({ user, stream in
                user.vcards.lazyLoadMissedVCards(stream)
            })
        }
        completeLeftMenuFirstPresentationQuietModeAfterFirstStableFrame()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
    }
    
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        endLeftMenuFirstPresentationQuietMode()
        self.navigationController?.setNavigationBarHidden(false, animated: true)
    }
    
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
    }
    
    deinit {
        unsubscribe()
    }
}

extension ContactsViewController: ContactsControllerFilterProtocol {
    func changeOfflineVisibilityState() -> Bool {
        self.showOffline = !self.showOffline
        self.runDatasetUpdateTask(force: true)
        self.updateContactsCompactBottomBarState()
        return self.showOffline
    }
    
    func shouldFilterBy(groups: [String]) {
        self.filteredGroups = Set(groups)
        self.categoryDelegate?.filterDidSelect(groups: groups)
        self.runDatasetUpdateTask(force: true)
        self.updateContactsCompactBottomBarState()
    }
    
    func shouldFilterBy(account: String?) {
        if let account = account {
            if self.filteredAccounts.contains(account) {
                self.filteredAccounts.remove(account)
            } else {
                self.filteredAccounts.removeAll()
                self.filteredAccounts.insert(account)
            }
        } else {
            self.filteredAccounts = Set()
        }
        self.categoryDelegate?.filterDidSelect(account: self.filteredAccounts.first)
        self.runDatasetUpdateTask(force: true)
        self.configureBars(animated: false)
        self.updateContactsCompactBottomBarState()
    }
    
    func shouldFilterBy(category: String?) {
        self.category = category
        if category == "all" {
            self.showOffline = true
        }
        if category == nil {
            self.showOffline = true
        }
        if category == "online" {
            self.showOffline = false
        }
        self.categoryDelegate?.filterDidSelect(category: category)
        self.runDatasetUpdateTask(force: true)
        if let category = category,
           let filter = Filter(rawValue: category) {
            self.filter.accept(filter)
        } else {
            self.filter.accept(.all)
        }
        self.configureBars(animated: false)
        self.updateContactsCompactBottomBarState()
        self.updateTitle()
    }
}
