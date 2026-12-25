import Foundation

/// Immutable group state consumed by the chat screen.
///
/// The adapter deliberately exposes no Realm objects. A projection received by
/// UIKit remains a stable value even while the repository applies a later
/// server snapshot.
struct ChatGroupProjectionState: Equatable, Sendable {
    let pinnedMessageIDs: [String]?
    let selfMemberID: String?
    let members: [GroupMember]
    let memberCount: Int
    let capabilities: GroupCapabilities
    let isActive: Bool
    let isDeleted: Bool
    var groupPrimary: String? = nil
    var parentJID: String? = nil
    var privacy: GroupPrivacy? = nil

    var lastPinnedMessageID: String? {
        pinnedMessageIDs?.first
    }

    var isComposerActive: Bool {
        isActive && capabilities.sendMessages
    }

    var selfMember: GroupMember? {
        guard let selfMemberID else { return nil }
        return members.first { $0.id == selfMemberID }
    }

    var canUnpinLastMessage: Bool {
        canPinMessages && lastPinnedMessageID != nil
    }

    var canPinMessages: Bool {
        isActive && capabilities.pinMessages
    }
}

enum ChatGroupProjectionAdapter {
    static func map(
        _ projection: GroupRepositoryProjection
    ) -> ChatGroupProjectionState {
        ChatGroupProjectionState(
            pinnedMessageIDs: projection.state.snapshot.pinnedMessageIDs,
            selfMemberID: projection.selfMemberID,
            members: projection.state.members,
            memberCount: max(
                projection.state.snapshot.memberCount ?? 0,
                projection.state.members.count
            ),
            capabilities: projection.capabilities,
            isActive: projection.state.isActive,
            isDeleted: projection.state.isDeleted,
            groupPrimary: projection.groupPrimary,
            parentJID: projection.state.snapshot.parentJID,
            privacy: projection.state.snapshot.privacy
        )
    }

    static func allowsComposer(
        baseEnabled: Bool,
        isGroupConversation: Bool,
        state: ChatGroupProjectionState?
    ) -> Bool {
        guard baseEnabled else { return false }
        guard isGroupConversation else { return true }
        return state?.isComposerActive == true
    }
}

extension ChatViewController {
    var mentionGroupState: ChatGroupProjectionState? {
        guard conversationType == .group,
              let state = canonicalGroupProjectionState,
              state.groupPrimary == GroupStorageKey.groupPrimary(owner: owner, groupJID: jid)
        else { return nil }
        return state
    }

    var canReadGroupMentions: Bool {
        GroupMentionAvailability.canRead(
            conversationType: conversationType,
            hasParent: mentionGroupState?.parentJID?.isEmpty == false
        )
    }

    var canComposeGroupMentions: Bool {
        guard let state = mentionGroupState, canReadGroupMentions else { return false }
        // A newly created group can already have an authorized owner without
        // a roster subscription. The repository derives rights from their role.
        return state.isComposerActive && !state.isDeleted && state.selfMemberID != nil
    }

    var mentionSnapshot: ComposerMentionSnapshot? {
        guard canComposeGroupMentions, let state = mentionGroupState else { return nil }
        if let cachedMentionSnapshot, cachedMentionSnapshot.groupPrimary == state.groupPrimary {
            return cachedMentionSnapshot
        }
        guard let selfMember = state.selfMember, let role = selfMember.role, role != .none else { return nil }
        let snapshot = ComposerMentionSnapshot(
            owner: owner, groupJID: jid, selfMemberID: selfMember.id, senderRole: role,
            members: state.members, privacy: state.privacy
        )
        cachedMentionSnapshot = snapshot
        return snapshot
    }
}

/// One account-scoped value serves the query and its membership count. The
/// text field and its selection live in the individual suggestion session.
struct ComposerMentionSnapshot {
    let groupPrimary: String
    let senderRole: GroupMemberRole?
    private let owner: String
    private let groupJID: String
    private let selfMemberID: String
    private let members: [GroupMember]
    private let privacy: GroupPrivacy?
    private var searchIndex = MentionSearchIndex([])

    init(
        owner: String, groupJID: String, selfMemberID: String, senderRole: GroupMemberRole?,
        members: [GroupMember], privacy: GroupPrivacy? = nil
    ) {
        self.owner = GroupStorageKey.bareJID(owner)
        self.groupJID = GroupStorageKey.bareJID(groupJID)
        self.groupPrimary = GroupStorageKey.groupPrimary(owner: owner, groupJID: groupJID)
        self.selfMemberID = selfMemberID
        self.senderRole = senderRole
        self.members = members
        self.privacy = privacy
        var seen = Set<String>()
        searchIndex = MentionSearchIndex(members.compactMap { member in
            guard let candidate = candidate(for: member), seen.insert(member.id).inserted else { return nil }
            return candidate
        })
    }

    var memberCount: Int { members.count }

    func candidates(for query: String) -> [ComposerMentionCandidate] {
        var candidates = memberCandidates(for: query)
        if let all = allCandidate(for: query) { candidates.append(all) }
        return candidates
    }

    func allCandidate(for query: String) -> ComposerMentionCandidate? {
        guard ComposerMentionAllPolicy.canPresent(senderRole: senderRole) else { return nil }
        let prefix = normalized(query)
        var candidate = ComposerMentionCandidate.mentionAll(groupJID: groupJID)
        guard ["all", "everyone", ComposerMentionCandidate.everyoneAlias, candidate.displayName]
            .contains(where: { normalized($0).hasPrefix(prefix) }) else { return nil }
        candidate.groupPrimary = groupPrimary
        return candidate
    }

    func memberCandidates(for query: String) -> [ComposerMentionCandidate] {
        searchIndex.results(for: query)
    }

    func candidate(memberID: String) -> ComposerMentionCandidate? {
        guard let member = members.first(where: { $0.id == memberID }) else { return nil }
        return candidate(for: member)
    }

    static func safeName(_ text: String?, privacy: GroupPrivacy?) -> String? {
        guard let text, privacy == .incognito, text.contains("@") else { return text }
        return text.range(of: #"[^\s@]+@[^\s@]+"#, options: .regularExpression) == nil ? text : nil
    }

    private func candidate(for member: GroupMember) -> ComposerMentionCandidate? {
        guard !member.id.isEmpty, member.role != .some(.none), member.id != selfMemberID,
              owner.isEmpty || member.jid.map(GroupStorageKey.bareJID) != owner else { return nil }
        let jid = privacy == .incognito ? "" : (member.jid ?? "")
        let storedNickname = Self.safeName(member.nickname, privacy: privacy) ?? ""
        let nickname = storedNickname.isEmpty
            ? (jid.split(separator: "@").first.map(String.init) ?? member.id)
            : storedNickname
        var candidate = ComposerMentionCandidate(
            memberId: member.id, nickname: nickname, uri: "xmpp:\(groupJID)?members;id=\(member.id)",
            node: nil, jid: jid.isEmpty ? nil : jid, secondaryText: jid.isEmpty ? member.id : jid
        )
        candidate.groupPrimary = groupPrimary
        candidate.avatarOwner = owner
        candidate.avatarURL = member.avatar?.url.flatMap(URL.init(string:))
        candidate.badge = GroupMentionAppearance.visibleLabel(member.badge, privacy: privacy)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.memberColorKey = GroupMentionAppearance.key(
            groupJID: groupJID, memberID: member.id, jid: member.jid, privacy: privacy
        )
        return candidate
    }

    private func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ChatGroupNavbarStatusPolicy {
    static func allowsResourcePresence(
        conversationType: ClientSynchronizationManager.ConversationType
    ) -> Bool {
        conversationType != .group
    }

    static func localizedText(memberCount: Int) -> String {
        localizedText(memberCount: memberCount) { fallback, id, arguments in
            fallback.localizeString(id: id, arguments: arguments)
        }
    }

    static func localizedText(
        memberCount: Int,
        localize: (_ fallback: String, _ id: String, _ arguments: [String]) -> String
    ) -> String {
        let normalizedCount = max(0, memberCount)
        switch normalizedCount {
        case 0:
            return localize("No members", "groupchats_no_members", [])
        case 1:
            return localize("1 member", "groupchats_one_member", [])
        default:
            return localize(
                "%@ members",
                "groupchats_some_members",
                [String(normalizedCount)]
            )
        }
    }
}

enum ChatCanonicalGroupPresencePolicy {
    static func shouldSend(
        _ state: GroupChatPresenceState,
        conversationIsGroup: Bool,
        projection: ChatGroupProjectionState?,
        lastSent: GroupChatPresenceState?
    ) -> Bool {
        guard conversationIsGroup,
              projection?.isActive == true else {
            return false
        }
        return state != lastSent
    }
}

/// Owns both the repository and its Realm notification token for one chat
/// controller subscription. Replacing or invalidating the observer guarantees
/// that a controller never retains live persistence entities.
final class ChatGroupProjectionObserver {
    private var repository: GroupRepository?
    private var observation: GroupRepositoryObservation?

    func observe(
        repository: GroupRepository,
        owner: String,
        groupJID: String,
        onChange: @escaping (ChatGroupProjectionState) -> Void
    ) throws {
        invalidate()
        self.repository = repository
        do {
            observation = try repository.observeProjection(
                owner: owner,
                groupJID: groupJID
            ) { projection in
                onChange(ChatGroupProjectionAdapter.map(projection))
            }
        } catch {
            self.repository = nil
            throw error
        }
    }

    func invalidate() {
        observation?.invalidate()
        observation = nil
        repository = nil
    }

    deinit {
        invalidate()
    }
}
