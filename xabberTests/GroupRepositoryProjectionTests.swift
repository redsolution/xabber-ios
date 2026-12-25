import XCTest
import RealmSwift
@testable import xabber

final class GroupRepositoryProjectionTests: XCTestCase {
    private let owner = "romeo@example.com/ios"
    private let group = "Stage@Example.com/Group"

    func testMemberRefreshRequiresCompleteActiveListAndExpiresAtFiveMinutes() throws {
        let realm = try makeRealm()
        var now = Date(timeIntervalSince1970: 1000)
        let repository = GroupRepository(realm: realm, now: { now })
        let members = (1...10).map { GroupMember(id: "\($0)", role: .member) }
        func needsRefresh() throws -> Bool {
            try GroupRepository(realm: realm, now: { now }).needsMemberRefresh(
                owner: "ROMEO@example.com", groupJID: "stage@example.com"
            )
        }

        try repository.applySnapshot(GroupSnapshot(jid: group, memberCount: 10), owner: owner, groupJID: group)
        XCTAssertTrue(try needsRefresh())
        try repository.replaceMembers(members, owner: owner, groupJID: group)
        now.addTimeInterval(299)
        XCTAssertFalse(try needsRefresh())
        try repository.applySnapshot(
            GroupSnapshot(jid: group, memberCount: 10, info: GroupInfo(name: "New")),
            owner: owner, groupJID: group
        )
        XCTAssertThrowsError(try repository.replaceMembers(members + [members[0]], owner: owner, groupJID: group))
        now.addTimeInterval(1)
        XCTAssertTrue(try needsRefresh())
        try repository.replaceMembers(members, owner: owner, groupJID: group)
        XCTAssertFalse(try needsRefresh())

        // A missing active row wins over a fresh stamp, even with 10 stored rows.
        let item = try XCTUnwrap(realm.objects(GroupMemberStorageItem.self).first)
        try realm.write { item.roleRaw = GroupMemberRole.none.rawValue }
        XCTAssertTrue(try needsRefresh())
        try realm.write { realm.delete(item) }
        XCTAssertTrue(try needsRefresh())
    }

    func testMemberRefreshCannotBorrowAnotherOwnerOrReadmitADeletedGroupAsFresh() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        let second = "juliet@example.com"
        let member = GroupMember(id: "me", jid: owner, role: .owner)
        try repository.admitSnapshot(
            GroupSnapshot(jid: group, memberCount: 1), membership: .both, memberID: "me",
            owner: owner, groupJID: group, members: [member]
        )
        XCTAssertFalse(try repository.needsMemberRefresh(owner: owner, groupJID: group))
        try repository.admitCreatedOwner(
            GroupSnapshot(jid: group), creator: GroupMember(id: "me", jid: second, role: .owner),
            owner: second, groupJID: group
        )
        XCTAssertTrue(try repository.needsMemberRefresh(owner: second, groupJID: group))
        try repository.recordLeave(owner: owner, groupJID: group)
        XCTAssertEqual(
            try repository.replaceMembers([member], owner: owner, groupJID: group), .ignoredInactiveMembership
        )
        XCTAssertFalse(try repository.needsMemberRefresh(owner: owner, groupJID: group))
        try repository.admitCreatedOwner(
            GroupSnapshot(jid: group), creator: member, owner: owner, groupJID: group
        )
        XCTAssertTrue(try repository.needsMemberRefresh(owner: owner, groupJID: group))
    }

    func testFailedAdmissionPreservesLastFullRefreshAndIncompleteListCannotRefreshStamp() throws {
        let repository = GroupRepository(realm: try makeRealm())
        let snapshot = GroupSnapshot(jid: group, memberCount: 2)
        let members = [GroupMember(id: "me", role: .member), GroupMember(id: "other", role: .member)]
        try repository.admitSnapshot(
            snapshot, membership: .both, memberID: "me", owner: owner, groupJID: group, members: members
        )
        XCTAssertFalse(try repository.needsMemberRefresh(owner: owner, groupJID: group))
        XCTAssertThrowsError(try repository.admitSnapshot(
            snapshot, membership: .wait, memberID: "me", owner: owner, groupJID: group,
            additionalMutation: { _ in throw GroupRepositoryError.invalidOwner }
        ))
        XCTAssertFalse(try repository.needsMemberRefresh(owner: owner, groupJID: group))
        try repository.replaceMembers([members[0]], owner: owner, groupJID: group)
        try repository.applySnapshot(GroupSnapshot(jid: group), owner: owner, groupJID: group)
        XCTAssertTrue(try repository.needsMemberRefresh(owner: owner, groupJID: group))
    }

    @MainActor
    func testMemberRefreshDefersThreeSecondsAndRetriesOnlyMissedConnection() {
        let opened = Date(timeIntervalSince1970: 1000)
        let check = ChatMemberRefreshCheck(openedAt: opened)
        XCTAssertFalse(check.claim(at: opened.addingTimeInterval(2), connection: 1))
        XCTAssertFalse(check.claim(at: opened.addingTimeInterval(3), connection: nil))
        XCTAssertTrue(check.claim(at: opened.addingTimeInterval(4), connection: 2))
        XCTAssertFalse(check.claim(at: opened.addingTimeInterval(5), connection: 2))
        XCTAssertTrue(check.claim(at: opened.addingTimeInterval(6), connection: 3))
        check.finish()
        XCTAssertFalse(check.claim(at: opened.addingTimeInterval(7), connection: 4))

        let reopened = ChatMemberRefreshCheck(openedAt: opened)
        XCTAssertTrue(reopened.claim(at: opened.addingTimeInterval(3), connection: 1))
        let empty = ChatMemberRefreshCheck(openedAt: opened)
        let allowed = (1...10).filter { _ in
            empty.claim(at: opened, connection: 1, emptyQuery: true)
        }
        XCTAssertEqual(allowed.count, 1)
        XCTAssertFalse(empty.claim(at: opened.addingTimeInterval(3), connection: 1))
    }

    @MainActor
    func testChangingChatIgnoresLateMemberRefreshEvenAfterReopeningTheSameRoom() throws {
        let repository = GroupRepository(realm: try makeRealm())
        let ownerMember = CanonicalGroupSelfIdentity.provisionalCreatedOwner(ownerJID: owner)
        try repository.admitCreatedOwner(
            GroupSnapshot(jid: group, privacy: .incognito), creator: ownerMember, owner: owner, groupJID: group
        )
        let chat = ChatViewController()
        chat.owner = owner
        chat.jid = group
        chat.conversationType = .group
        let projection = try repository.projection(owner: owner, groupJID: group)
        chat.canonicalGroupProjectionState = ChatGroupProjectionAdapter.map(projection)
        let check = ChatMemberRefreshCheck()
        chat.mentionMemberRefresh = check
        chat.jid = "elsewhere@example.com"
        XCTAssertNil(chat.mentionMemberRefresh)
        chat.jid = group
        let reopened = ChatMemberRefreshCheck()
        chat.mentionMemberRefresh = reopened
        let list = [GroupMember(id: "server-me", role: .owner), GroupMember(id: "guest", role: .member)]
        try chat.applyMentionMemberRefresh(list, for: check, primary: projection.groupPrimary, repository: repository)
        XCTAssertTrue(try repository.needsMemberRefresh(owner: owner, groupJID: group))
        XCTAssertEqual(try repository.projection(owner: owner, groupJID: group).selfMemberID, ownerMember.id)
        try chat.applyMentionMemberRefresh(list, for: reopened, primary: projection.groupPrimary, repository: repository)
        XCTAssertFalse(try repository.needsMemberRefresh(owner: owner, groupJID: group))
        XCTAssertEqual(try repository.projection(owner: owner, groupJID: group).selfMemberID, "server-me")
        chat.owner = "juliet@example.com"
        XCTAssertNil(chat.mentionMemberRefresh)
    }

    func testMentionProjectionChangesWhenOnlyGroupPrivacyOrParentChanges() throws {
        let repository = GroupRepository(realm: try makeRealm())
        func state(_ privacy: GroupPrivacy, parent: String? = nil) throws -> ChatGroupProjectionState {
            try repository.applySnapshot(
                GroupSnapshot(jid: group, privacy: privacy, parentJID: parent),
                owner: owner, groupJID: group
            )
            return ChatGroupProjectionAdapter.map(try repository.projection(owner: owner, groupJID: group))
        }

        let open = try state(.publicGroup)
        let incognito = try state(.incognito)
        let privateChat = try state(.incognito, parent: "parent@example.com")
        XCTAssertNotEqual(open, incognito)
        XCTAssertNotEqual(incognito, privateChat)
        XCTAssertEqual(open.members, privateChat.members)
    }

    func testMentionBadgeChecksParentForCurrentOwnerWithoutClearingUnreadIdentity() throws {
        let realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: UUID().uuidString))
        let repository = GroupRepository(realm: realm)
        func insert(_ account: String) throws -> LastChatsStorageItem {
            let item = LastChatsStorageItem()
            item.jid = "stage@example.com"
            item.owner = account
            item.conversationType = .group
            item.primary = LastChatsStorageItem.genPrimary(jid: item.jid, owner: account, conversationType: .group)
            item.mentionId = "pending"
            try realm.write { realm.add(item) }
            return item
        }

        let first = try insert("first@example.com")
        let second = try insert("second@example.com")
        XCTAssertTrue(first.hasUnreadMention)
        try repository.applySnapshot(
            GroupSnapshot(jid: first.jid, privacy: .incognito, parentJID: "parent@example.com"),
            owner: first.owner, groupJID: first.jid
        )
        XCTAssertFalse(first.hasUnreadMention)
        XCTAssertEqual(first.mentionId, "pending")
        XCTAssertTrue(second.hasUnreadMention)
        let hidden = Set(LastChatsStorageItem.peerToPeerGroups(
            in: realm, owners: [first.owner, second.owner]
        ).map(\.primary))
        XCTAssertFalse(first.hasUnreadMention(peerToPeerGroups: hidden))
        XCTAssertTrue(second.hasUnreadMention(peerToPeerGroups: hidden))
        try repository.applySnapshot(
            GroupSnapshot(jid: second.jid, privacy: .incognito),
            owner: second.owner, groupJID: second.jid
        )
        XCTAssertTrue(second.hasUnreadMention)
    }

    @MainActor
    func testMentionAllCandidateRequiresCurrentWritableGroupAndPrivilegedSelf() throws {
        let repository = GroupRepository(realm: try makeRealm())
        let chat = ChatViewController()
        chat.owner = owner
        chat.jid = group
        chat.conversationType = .group
        XCTAssertTrue(chat.canReadGroupMentions)
        XCTAssertFalse(chat.canComposeGroupMentions)
        XCTAssertNil(chat.mentionAllCandidate(for: "all"))
        try repository.setSelfMembership(.both, memberID: "me", owner: owner, groupJID: group)
        try repository.applySnapshot(GroupSnapshot(jid: group), owner: owner, groupJID: group)
        try repository.replaceMembers(
            [GroupMember(id: "me", role: .owner, nickname: "Me")], owner: owner, groupJID: group
        )
        chat.canonicalGroupProjectionState = ChatGroupProjectionAdapter.map(
            try repository.projection(owner: owner, groupJID: group)
        )
        XCTAssertNotNil(chat.mentionAllCandidate(for: "all"))

        try repository.applySnapshot(
            GroupSnapshot(jid: group, parentJID: "parent@example.com"), owner: owner, groupJID: group
        )
        chat.canonicalGroupProjectionState = ChatGroupProjectionAdapter.map(
            try repository.projection(owner: owner, groupJID: group)
        )
        XCTAssertNil(chat.mentionAllCandidate(for: "all"))
        XCTAssertFalse(chat.canReadGroupMentions)
        XCTAssertFalse(chat.canComposeGroupMentions)
        XCTAssertTrue(chat.mentionCandidates(for: "").isEmpty)
    }

    @MainActor
    func testMentionsUseTheCurrentOwnerRoleWithoutRosterSubscriptionAndStopAfterRemoval() throws {
        let repository = GroupRepository(realm: try makeRealm())
        let chat = ChatViewController()
        chat.owner = owner
        chat.jid = group
        chat.conversationType = .group
        func refreshProjection() throws {
            chat.canonicalGroupProjectionState = ChatGroupProjectionAdapter.map(
                try repository.projection(owner: owner, groupJID: group)
            )
        }
        try repository.admitCreatedOwner(
            GroupSnapshot(jid: group),
            creator: GroupMember(id: "me", jid: owner, role: .owner),
            owner: owner, groupJID: group
        )
        try refreshProjection()
        XCTAssertTrue(chat.canComposeGroupMentions)
        XCTAssertNotNil(chat.mentionAllCandidate(for: "all"))

        try repository.applySnapshot(
            GroupSnapshot(jid: group, settings: GroupSettings(state: .inactive)),
            owner: owner, groupJID: group
        )
        try refreshProjection()
        XCTAssertFalse(chat.canComposeGroupMentions)
        XCTAssertTrue(chat.canReadGroupMentions)

        try repository.applySnapshot(GroupSnapshot(jid: group), owner: owner, groupJID: group)
        try repository.replaceMembers(
            [GroupMember(id: "me", jid: owner, role: .some(.none))], owner: owner, groupJID: group
        )
        try refreshProjection()
        XCTAssertFalse(chat.canComposeGroupMentions)
        XCTAssertNil(chat.mentionAllCandidate(for: "all"))

        try repository.setSelfMembership(.none, memberID: nil, owner: owner, groupJID: group)
        try refreshProjection()
        XCTAssertEqual(chat.canonicalGroupProjectionState?.isDeleted, true)
        XCTAssertFalse(chat.canComposeGroupMentions)
        XCTAssertTrue(chat.canReadGroupMentions)
    }

    @MainActor
    func testMentionCandidatesAreScopedToTheActiveGroupOwnerAndCurrentPermissions() throws {
        let repository = GroupRepository(realm: try makeRealm())
        let chat = ChatViewController()
        chat.owner = "first@example.com"
        chat.jid = "stage@example.com"
        chat.conversationType = .group
        let initialOwner = chat.owner
        let initialGroup = chat.jid
        func apply(_ role: GroupMemberRole) throws {
            try repository.replaceMembers(
                [GroupMember(id: "me", role: role), GroupMember(id: "alex", role: .member, nickname: "Alex")],
                owner: initialOwner, groupJID: initialGroup
            )
            chat.canonicalGroupProjectionState = ChatGroupProjectionAdapter.map(
                try repository.projection(owner: initialOwner, groupJID: initialGroup)
            )
        }
        try repository.setSelfMembership(.both, memberID: "me", owner: initialOwner, groupJID: initialGroup)
        try repository.applySnapshot(
            GroupSnapshot(jid: initialGroup, privacy: .incognito), owner: initialOwner, groupJID: initialGroup
        )
        try apply(.member)
        XCTAssertTrue(chat.canReadGroupMentions)
        XCTAssertFalse(chat.canComposeGroupMentions)
        XCTAssertTrue(chat.mentionCandidates(for: "Alex").isEmpty)
        XCTAssertNil(chat.mentionAllCandidate(for: "all"))

        try repository.replacePermissionSet(
            GroupPermissionSet(
                scope: .direct, target: "me",
                permissions: [GroupPermission(name: "send-messages", level: "member", status: true)]
            ),
            owner: initialOwner, groupJID: initialGroup
        )
        try apply(.member)
        XCTAssertTrue(chat.canComposeGroupMentions)
        XCTAssertEqual(chat.mentionCandidates(for: "Alex").map(\.memberId), ["alex"])
        XCTAssertNil(chat.mentionAllCandidate(for: "all"))

        try apply(.admin)
        XCTAssertEqual(chat.mentionCandidates(for: "Alex").map(\.memberId), ["alex"])
        XCTAssertNotNil(chat.mentionAllCandidate(for: "all"))
        chat.owner = "second@example.com"
        XCTAssertTrue(chat.mentionCandidates(for: "Alex").isEmpty)
        XCTAssertNil(chat.mentionAllCandidate(for: "all"))
        chat.owner = initialOwner
        chat.jid = "other@example.com"
        XCTAssertTrue(chat.mentionCandidates(for: "Alex").isEmpty)
        chat.jid = initialGroup
        chat.conversationType = .regular
        XCTAssertFalse(chat.canReadGroupMentions)
        XCTAssertTrue(chat.mentionCandidates(for: "Alex").isEmpty)
        chat.conversationType = .omemo
        XCTAssertFalse(chat.canReadGroupMentions)
        XCTAssertTrue(chat.mentionCandidates(for: "Alex").isEmpty)
    }

    func testViewStateIsAnImmutableProjectionOfCanonicalRealmRows() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(
            .both,
            memberID: "self-1",
            owner: owner,
            groupJID: group
        )
        try repository.applySnapshot(
            GroupSnapshot(
                jid: group,
                privacy: .incognito,
                memberCount: 2,
                info: GroupInfo(name: "Stage"),
                settings: GroupSettings(membership: .privateGroup, index: .none),
                pinnedMessageIDs: ["stanza-1", "stanza-2"]
            ),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [
                GroupMember(id: "self-1", role: .owner, nickname: "Romeo"),
                GroupMember(id: "member-2", role: .member, nickname: "Juliet")
            ],
            owner: owner,
            groupJID: group
        )
        try repository.replacePermissionSet(
            GroupPermissionSet(
                scope: .direct,
                target: "self-1",
                permissions: [
                    GroupPermission(name: "send-messages", level: "member", status: true)
                ]
            ),
            owner: owner,
            groupJID: group
        )

        let projection = try repository.projection(owner: owner, groupJID: group)

        XCTAssertEqual(projection.selfMemberID, "self-1")
        XCTAssertEqual(projection.state.selfSubscription, .both)
        XCTAssertTrue(projection.state.isActive)
        XCTAssertEqual(projection.state.snapshot.jid, "stage@example.com")
        XCTAssertEqual(projection.state.snapshot.privacy, .incognito)
        XCTAssertEqual(projection.state.snapshot.info?.name, "Stage")
        XCTAssertEqual(projection.state.snapshot.settings?.membership, .privateGroup)
        XCTAssertEqual(projection.state.snapshot.pinnedMessageIDs, ["stanza-1", "stanza-2"])
        XCTAssertEqual(projection.state.members.map(\.id), ["member-2", "self-1"])
        XCTAssertEqual(projection.state.permissionSets.count, 1)

        try realm.write {
            realm.object(
                ofType: GroupSnapshotStorageItem.self,
                forPrimaryKey: GroupStorageKey.groupPrimary(owner: owner, groupJID: group)
            )?.name = "Changed behind the projection"
        }
        XCTAssertEqual(projection.state.snapshot.info?.name, "Stage")
    }

    func testProjectionDerivesCapabilitiesFromSelfMemberAndPersonalPermissions() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(.both, memberID: "self-1", owner: owner, groupJID: group)
        try repository.applySnapshot(
            GroupSnapshot(jid: group),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [GroupMember(id: "self-1", role: .member, nickname: "Romeo")],
            owner: owner,
            groupJID: group
        )
        try repository.replacePermissionSet(
            GroupPermissionSet(
                scope: .direct,
                target: "self-1",
                permissions: [
                    GroupPermission(name: "send-messages", level: "member", status: true),
                    GroupPermission(name: "pin-messages", level: "member", status: false)
                ]
            ),
            owner: owner,
            groupJID: group
        )

        let projection = try repository.projection(owner: owner, groupJID: group)

        XCTAssertTrue(projection.capabilities.sendMessages)
        XCTAssertFalse(projection.capabilities.pinMessages)
        XCTAssertFalse(projection.capabilities.changePermissions)
    }

    func testProjectionPreservesAbsentAndExplicitEmptyContainers() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(.both, memberID: "self-1", owner: owner, groupJID: group)

        try repository.applySnapshot(
            GroupSnapshot(jid: group),
            owner: owner,
            groupJID: group
        )

        var projection = try repository.projection(owner: owner, groupJID: group)
        XCTAssertNil(projection.state.snapshot.settings)
        XCTAssertNil(projection.state.snapshot.pinnedMessageIDs)

        try repository.applySnapshot(
            GroupSnapshot(
                jid: group,
                settings: GroupSettings(contacts: [], domains: nil),
                pinnedMessageIDs: []
            ),
            owner: owner,
            groupJID: group
        )

        projection = try repository.projection(owner: owner, groupJID: group)
        XCTAssertNotNil(projection.state.snapshot.settings)
        XCTAssertEqual(projection.state.snapshot.settings?.contacts, [])
        XCTAssertNil(projection.state.snapshot.settings?.domains)
        XCTAssertEqual(projection.state.snapshot.pinnedMessageIDs, [])

        try repository.applyPatch(
            GroupPatch(
                settings: .value(
                    GroupSettingsPatch(
                        contacts: .value(nil),
                        domains: .value([])
                    )
                ),
                pinnedMessageIDs: .value(nil)
            ),
            owner: owner,
            groupJID: group
        )

        projection = try repository.projection(owner: owner, groupJID: group)
        XCTAssertNotNil(projection.state.snapshot.settings)
        XCTAssertNil(projection.state.snapshot.settings?.contacts)
        XCTAssertEqual(projection.state.snapshot.settings?.domains, [])
        XCTAssertNil(projection.state.snapshot.pinnedMessageIDs)

        try repository.applyPatch(
            GroupPatch(settings: .value(nil)),
            owner: owner,
            groupJID: group
        )

        projection = try repository.projection(owner: owner, groupJID: group)
        XCTAssertNil(projection.state.snapshot.settings)
    }

    func testObservationEmitsUpdatedImmutableProjection() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(.both, memberID: "self-1", owner: owner, groupJID: group)
        try repository.applySnapshot(
            GroupSnapshot(jid: group, info: GroupInfo(name: "Before")),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [GroupMember(id: "self-1", jid: owner, role: .owner)],
            owner: owner,
            groupJID: group
        )
        let updated = expectation(description: "updated projection")
        var observedNames: [String] = []
        let observation = try repository.observeProjection(owner: owner, groupJID: group) { projection in
            observedNames.append(projection.state.snapshot.info?.name ?? "")
            if projection.state.snapshot.info?.name == "After" {
                updated.fulfill()
            }
        }

        try repository.applyPatch(
            GroupPatch(info: .value(GroupInfoPatch(name: .value("After")))),
            owner: owner,
            groupJID: group
        )

        wait(for: [updated], timeout: 1)
        observation.invalidate()
        XCTAssertEqual(observedNames.last, "After")
    }

    func testObservationCoalescesOneTransactionIntoOneFinalProjection() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(.both, memberID: "self-1", owner: owner, groupJID: group)
        try repository.applySnapshot(
            GroupSnapshot(jid: group, info: GroupInfo(name: "Before")),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [GroupMember(id: "self-1", role: .owner)],
            owner: owner,
            groupJID: group
        )
        try repository.replacePermissionSet(
            GroupPermissionSet(
                scope: .direct,
                target: "self-1",
                permissions: [GroupPermission(name: "send-messages", status: true)]
            ),
            owner: owner,
            groupJID: group
        )

        let initial = expectation(description: "initial projection")
        let terminal = expectation(description: "terminal projection")
        var projections: [GroupRepositoryProjection] = []
        let observation = try repository.observeProjection(owner: owner, groupJID: group) { projection in
            projections.append(projection)
            if projections.count == 1 {
                initial.fulfill()
            }
            if projection.state.isDeleted {
                terminal.fulfill()
            }
        }

        wait(for: [initial], timeout: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(projections.count, 1)

        try repository.recordLeave(owner: owner, groupJID: group)

        wait(for: [terminal], timeout: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        observation.invalidate()

        XCTAssertEqual(projections.count, 2)
        XCTAssertEqual(projections.first?.state.snapshot.info?.name, "Before")
        XCTAssertEqual(projections.last?.state.snapshot.info?.name, nil)
        XCTAssertEqual(
            projections.last?.state.selfSubscription,
            GroupSelfSubscription.none
        )
        XCTAssertTrue(projections.last?.state.members.isEmpty == true)
        XCTAssertTrue(projections.last?.state.permissionSets.isEmpty == true)
    }

    func testListStateReturnsImmutableActiveGroupsAndIncomingInvitesForSelectedOwners() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(
            .both,
            memberID: "self-1",
            owner: owner,
            groupJID: group
        )
        try repository.applySnapshot(
            GroupSnapshot(jid: group, info: GroupInfo(name: "Before")),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [GroupMember(id: "self-1", jid: owner, role: .owner)],
            owner: owner,
            groupJID: group
        )
        try repository.storeInvite(
            GroupInviteRecord(
                groupJID: "invite@example.com",
                direction: .incoming,
                target: "member-2"
            ),
            owner: owner
        )
        try repository.storeInvite(
            GroupInviteRecord(
                groupJID: "outgoing@example.com",
                direction: .outgoing,
                target: "target@example.com"
            ),
            owner: owner
        )
        try repository.setSelfMembership(
            .both,
            memberID: "other-self",
            owner: "other@example.com",
            groupJID: "other-group@example.com"
        )
        try repository.applySnapshot(
            GroupSnapshot(jid: "other-group@example.com", info: GroupInfo(name: "Other")),
            owner: "other@example.com",
            groupJID: "other-group@example.com"
        )
        try repository.replaceMembers(
            [GroupMember(id: "other-self", jid: "other@example.com", role: .owner)],
            owner: "other@example.com",
            groupJID: "other-group@example.com"
        )

        let state = try repository.listState(owners: [owner])

        XCTAssertEqual(state.activeGroups.map(\.groupJID), ["stage@example.com"])
        XCTAssertEqual(state.activeGroups.first?.projection.state.snapshot.info?.name, "Before")
        XCTAssertEqual(state.incomingInvites.map(\.groupJID), ["invite@example.com"])
        XCTAssertTrue(state.incomingInvites.allSatisfy { $0.direction == .incoming })

        try repository.applyPatch(
            GroupPatch(info: .value(GroupInfoPatch(name: .value("After")))),
            owner: owner,
            groupJID: group
        )
        XCTAssertEqual(state.activeGroups.first?.projection.state.snapshot.info?.name, "Before")
    }

    func testListObservationPublishesImmutableStateAfterGroupAndInviteChanges() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        let activeGroupObserved = expectation(description: "active group observed")
        let inviteObserved = expectation(description: "incoming invite observed")
        var states: [GroupRepositoryListState] = []
        var didFulfillActiveGroup = false
        var didFulfillInvite = false
        let observation = try repository.observeList(owners: [owner]) { state in
            states.append(state)
            if !didFulfillActiveGroup,
               state.activeGroups.map(\.groupJID) == ["stage@example.com"] {
                didFulfillActiveGroup = true
                activeGroupObserved.fulfill()
            }
            if !didFulfillInvite,
               state.incomingInvites.map(\.groupJID) == ["invite@example.com"] {
                didFulfillInvite = true
                inviteObserved.fulfill()
            }
        }

        try repository.setSelfMembership(
            .both,
            memberID: "self-1",
            owner: owner,
            groupJID: group
        )
        try repository.applySnapshot(
            GroupSnapshot(jid: group, info: GroupInfo(name: "Stage")),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [GroupMember(id: "self-1", jid: owner, role: .owner)],
            owner: owner,
            groupJID: group
        )
        try repository.storeInvite(
            GroupInviteRecord(
                groupJID: "invite@example.com",
                direction: .incoming,
                target: "member-2"
            ),
            owner: owner
        )

        wait(for: [activeGroupObserved, inviteObserved], timeout: 1)
        observation.invalidate()

        XCTAssertEqual(states.first, GroupRepositoryListState())
        XCTAssertEqual(states.last?.activeGroups.first?.projection.state.snapshot.info?.name, "Stage")
        XCTAssertEqual(states.last?.incomingInvites.first?.target, "member-2")
    }

    func testOpaqueListObservationRetainsRepositoryBoundaryUntilInvalidated() throws {
        let realm = try makeRealm()
        let inviteObserved = expectation(description: "invite observed after repository scope ends")
        let observation: GroupRepositoryListObservation
        do {
            let scopedRepository = GroupRepository(realm: realm)
            observation = try scopedRepository.observeList(owners: [owner]) { state in
                if state.incomingInvites.map(\.groupJID) == ["invite@example.com"] {
                    inviteObserved.fulfill()
                }
            }
        }

        try GroupRepository(realm: realm).storeInvite(
            GroupInviteRecord(
                groupJID: "invite@example.com",
                direction: .incoming,
                target: "member-2"
            ),
            owner: owner
        )

        wait(for: [inviteObserved], timeout: 1)
        observation.invalidate()
    }

    func testIncomingInviteObservationPublishesOnlyImmutableSelectedOwnerRecords() throws {
        let realm = try makeRealm()
        let inviteObserved = expectation(description: "selected incoming invite observed")
        var observed: [[GroupInviteRecord]] = []
        let observation: GroupRepositoryIncomingInvitesObservation
        do {
            let scopedRepository = GroupRepository(realm: realm)
            observation = scopedRepository.observeIncomingInvites(owners: [owner]) { invites in
                observed.append(invites)
                if invites.map(\.groupJID) == ["invite@example.com"] {
                    inviteObserved.fulfill()
                }
            }
        }
        let writer = GroupRepository(realm: realm)
        try writer.storeInvite(
            GroupInviteRecord(
                groupJID: "outgoing@example.com",
                direction: .outgoing,
                target: "target@example.com"
            ),
            owner: owner
        )
        try writer.storeInvite(
            GroupInviteRecord(
                groupJID: "other@example.com",
                direction: .incoming,
                target: "other-member"
            ),
            owner: "other-owner@example.com"
        )
        try writer.storeInvite(
            GroupInviteRecord(
                groupJID: "invite@example.com",
                direction: .incoming,
                target: "member-2"
            ),
            owner: owner
        )

        wait(for: [inviteObserved], timeout: 1)
        observation.invalidate()

        XCTAssertEqual(observed.first ?? [], [])
        XCTAssertEqual(observed.last?.map(\.owner), ["romeo@example.com"])
        XCTAssertEqual(observed.last?.map(\.target), ["member-2"])
    }

    func testChatProjectionUsesLastCanonicalPinAndActiveCapabilities() {
        let projection = GroupRepositoryProjection(
            state: GroupViewState(
                snapshot: GroupSnapshot(
                    jid: group,
                    pinnedMessageIDs: ["group-stanza-1", "group-stanza-2"]
                ),
                members: [
                    GroupMember(id: "member-2", nickname: "Juliet"),
                    GroupMember(id: "self-1", nickname: "Romeo")
                ],
                selfSubscription: .both
            ),
            selfMemberID: "self-1",
            capabilities: GroupCapabilities(
                sendMessages: true,
                sendMedia: true,
                addMembers: false,
                pinMessages: true,
                changeGroupInfo: false,
                changeGroupSettings: false,
                changeUserInfo: false,
                deleteMessages: false,
                changePermissions: false,
                changeDefaultPermissions: false,
                blockUsers: false,
                createAdmins: false
            )
        )

        let state = ChatGroupProjectionAdapter.map(projection)

        XCTAssertEqual(state.pinnedMessageIDs, ["group-stanza-1", "group-stanza-2"])
        XCTAssertEqual(state.lastPinnedMessageID, "group-stanza-1")
        XCTAssertEqual(state.selfMemberID, "self-1")
        XCTAssertEqual(state.selfMember?.nickname, "Romeo")
        XCTAssertEqual(state.members.map(\.id), ["member-2", "self-1"])
        XCTAssertTrue(state.isActive)
        XCTAssertTrue(state.isComposerActive)
        XCTAssertTrue(state.canPinMessages)
        XCTAssertTrue(state.canUnpinLastMessage)
        XCTAssertTrue(
            ChatGroupProjectionAdapter.allowsComposer(
                baseEnabled: true,
                isGroupConversation: true,
                state: state
            )
        )
    }

    func testChatProjectionResolvesNavbarMemberCountForPublicAndIncognitoGroups() {
        for privacy in [GroupPrivacy.publicGroup, .incognito] {
            let projection = GroupRepositoryProjection(
                state: GroupViewState(
                    snapshot: GroupSnapshot(
                        jid: group,
                        privacy: privacy,
                        memberCount: 5
                    ),
                    members: [
                        GroupMember(id: "self-1", role: .member),
                        GroupMember(id: "member-2", role: .member)
                    ],
                    selfSubscription: .both
                ),
                selfMemberID: "self-1",
                capabilities: GroupCapabilities.derive(role: nil, permissionSet: nil)
            )

            XCTAssertEqual(
                ChatGroupProjectionAdapter.map(projection).memberCount,
                5,
                "privacy=\(privacy)"
            )
        }
    }

    func testChatProjectionMemberCountFallsBackToAndNeverUndercountsLoadedMembers() {
        for snapshotCount in [Int?.none, 1] {
            let projection = GroupRepositoryProjection(
                state: GroupViewState(
                    snapshot: GroupSnapshot(
                        jid: group,
                        memberCount: snapshotCount
                    ),
                    members: [
                        GroupMember(id: "self-1"),
                        GroupMember(id: "member-2"),
                        GroupMember(id: "member-3")
                    ],
                    selfSubscription: .both
                ),
                selfMemberID: "self-1",
                capabilities: GroupCapabilities.derive(role: nil, permissionSet: nil)
            )

            XCTAssertEqual(ChatGroupProjectionAdapter.map(projection).memberCount, 3)
        }
    }

    func testCanonicalGroupChatPresenceRequiresActiveGroupAndDeduplicatesState() {
        let active = ChatGroupProjectionState(
            pinnedMessageIDs: nil,
            selfMemberID: "self-1",
            members: [GroupMember(id: "self-1", role: .member)],
            memberCount: 1,
            capabilities: GroupCapabilities(
                sendMessages: true,
                sendMedia: true,
                addMembers: false,
                pinMessages: false,
                changeGroupInfo: false,
                changeGroupSettings: false,
                changeUserInfo: false,
                deleteMessages: false,
                changePermissions: false,
                changeDefaultPermissions: false,
                blockUsers: false,
                createAdmins: false
            ),
            isActive: true,
            isDeleted: false
        )
        let waiting = ChatGroupProjectionState(
            pinnedMessageIDs: nil,
            selfMemberID: "self-1",
            members: [],
            memberCount: 0,
            capabilities: active.capabilities,
            isActive: false,
            isDeleted: false
        )

        XCTAssertTrue(
            ChatCanonicalGroupPresencePolicy.shouldSend(
                .active,
                conversationIsGroup: true,
                projection: active,
                lastSent: nil
            )
        )
        XCTAssertTrue(
            ChatCanonicalGroupPresencePolicy.shouldSend(
                .inactive,
                conversationIsGroup: true,
                projection: active,
                lastSent: .active
            )
        )
        XCTAssertFalse(
            ChatCanonicalGroupPresencePolicy.shouldSend(
                .active,
                conversationIsGroup: true,
                projection: active,
                lastSent: .active
            )
        )
        XCTAssertFalse(
            ChatCanonicalGroupPresencePolicy.shouldSend(
                .active,
                conversationIsGroup: true,
                projection: waiting,
                lastSent: nil
            )
        )
        XCTAssertFalse(
            ChatCanonicalGroupPresencePolicy.shouldSend(
                .active,
                conversationIsGroup: false,
                projection: active,
                lastSent: nil
            )
        )
    }

    func testChatUIKitReadsCanonicalGroupEntitiesOnlyThroughProjection() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let relativePaths = [
            "xabber/controllers/chats/chat/ChatViewController.swift",
            "xabber/controllers/chats/chat/rx/ChatViewController+HighPrioritySubscribtions.swift",
            "xabber/controllers/chats/chat/rx/ChatViewController+LowPrioritySubscribtions.swift"
        ]

        for relativePath in relativePaths {
            let source = try String(
                contentsOf: repositoryRoot.appendingPathComponent(relativePath),
                encoding: .utf8
            )
            XCTAssertFalse(source.contains("realm.objects(GroupMemberStorageItem.self)"), relativePath)
            XCTAssertFalse(source.contains("ofType: GroupMemberStorageItem.self"), relativePath)
            XCTAssertFalse(source.contains("ofType: GroupSelfMembershipStorageItem.self"), relativePath)
        }
    }

    func testChatLifecyclePublishesCanonicalXEP0085StatesThroughTypedService() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/controllers/chats/chat/ChatViewController.swift"
            ),
            encoding: .utf8
        )

        XCTAssertTrue(source.contains("self.sendCanonicalGroupChatPresence(.active)"))
        XCTAssertTrue(source.contains("self.sendCanonicalGroupChatPresence(.inactive)"))
        XCTAssertTrue(source.contains("self.sendCanonicalGroupChatPresence(.gone)"))
        XCTAssertTrue(source.contains("account.groupchatService.sendChatPresence"))
        XCTAssertFalse(source.contains("#present"))
        XCTAssertFalse(source.contains("#not-present"))
    }

    func testChatProjectionKeepsComposerAndPinMutationInactiveForInactiveOrDeletedGroup() {
        let capabilities = GroupCapabilities(
            sendMessages: true,
            sendMedia: true,
            addMembers: true,
            pinMessages: true,
            changeGroupInfo: true,
            changeGroupSettings: true,
            changeUserInfo: true,
            deleteMessages: true,
            changePermissions: true,
            changeDefaultPermissions: true,
            blockUsers: true,
            createAdmins: true
        )
        let inactiveProjection = GroupRepositoryProjection(
            state: GroupViewState(
                snapshot: GroupSnapshot(
                    jid: group,
                    settings: GroupSettings(state: .inactive),
                    pinnedMessageIDs: ["group-stanza-1"]
                )
            ),
            selfMemberID: "self-1",
            capabilities: capabilities
        )
        let deletedProjection = GroupRepositoryProjection(
            state: GroupViewState(
                snapshot: GroupSnapshot(jid: group, pinnedMessageIDs: ["group-stanza-1"]),
                isDeleted: true
            ),
            selfMemberID: "self-1",
            capabilities: capabilities
        )

        for state in [
            ChatGroupProjectionAdapter.map(inactiveProjection),
            ChatGroupProjectionAdapter.map(deletedProjection)
        ] {
            XCTAssertFalse(state.isActive)
            XCTAssertFalse(state.isComposerActive)
            XCTAssertFalse(state.canUnpinLastMessage)
            XCTAssertFalse(
                ChatGroupProjectionAdapter.allowsComposer(
                    baseEnabled: true,
                    isGroupConversation: true,
                    state: state
                )
            )
        }
    }

    func testChatProjectionRequiresSendPermissionAndPreservesAbsentPinList() {
        let projection = GroupRepositoryProjection(
            state: GroupViewState(
                snapshot: GroupSnapshot(jid: group, pinnedMessageIDs: nil),
                selfSubscription: .both
            ),
            selfMemberID: "self-1",
            capabilities: GroupCapabilities(
                sendMessages: false,
                sendMedia: false,
                addMembers: false,
                pinMessages: true,
                changeGroupInfo: false,
                changeGroupSettings: false,
                changeUserInfo: false,
                deleteMessages: false,
                changePermissions: false,
                changeDefaultPermissions: false,
                blockUsers: false,
                createAdmins: false
            )
        )

        let state = ChatGroupProjectionAdapter.map(projection)

        XCTAssertNil(state.pinnedMessageIDs)
        XCTAssertNil(state.lastPinnedMessageID)
        XCTAssertTrue(state.isActive)
        XCTAssertFalse(state.isComposerActive)
        XCTAssertFalse(state.canUnpinLastMessage)
        XCTAssertFalse(
            ChatGroupProjectionAdapter.allowsComposer(
                baseEnabled: true,
                isGroupConversation: true,
                state: state
            )
        )
        XCTAssertTrue(
            ChatGroupProjectionAdapter.allowsComposer(
                baseEnabled: true,
                isGroupConversation: false,
                state: nil
            )
        )
        XCTAssertFalse(
            ChatGroupProjectionAdapter.allowsComposer(
                baseEnabled: false,
                isGroupConversation: false,
                state: nil
            )
        )
    }

    func testMigratedPinnedSubscriptionHasNoLegacyGroupStorageRead() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceURL = repositoryRoot.appendingPathComponent(
            "xabber/controllers/chats/chat/rx/ChatViewController+HighPrioritySubscribtions.swift"
        )
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "internal func observeCanonicalGroupProjection() throws"))
        let suffix = source[start.lowerBound...]
        let end = try XCTUnwrap(suffix.range(of: "\n    }"))
        let migratedBlock = String(suffix[..<end.upperBound])

        XCTAssertTrue(migratedBlock.contains("ChatGroupProjectionObserver"))
        XCTAssertFalse(migratedBlock.contains("GroupChatStorageItem"))
        XCTAssertFalse(migratedBlock.contains("realm.write"))
    }

    func testChatProjectionObserverPublishesCanonicalPinUpdates() throws {
        let realm = try makeRealm()
        let repository = GroupRepository(realm: realm)
        try repository.setSelfMembership(
            .both,
            memberID: "self-1",
            owner: owner,
            groupJID: group
        )
        try repository.applySnapshot(
            GroupSnapshot(jid: group, pinnedMessageIDs: ["group-stanza-1"]),
            owner: owner,
            groupJID: group
        )
        try repository.replaceMembers(
            [GroupMember(id: "self-1", role: .owner)],
            owner: owner,
            groupJID: group
        )
        let updated = expectation(description: "canonical pin update")
        var states: [ChatGroupProjectionState] = []
        let observer = ChatGroupProjectionObserver()
        try observer.observe(repository: repository, owner: owner, groupJID: group) { state in
            states.append(state)
            if state.lastPinnedMessageID == "group-stanza-2" {
                updated.fulfill()
            }
        }

        try repository.applyPatch(
            GroupPatch(pinnedMessageIDs: .value(["group-stanza-2", "group-stanza-1"])),
            owner: owner,
            groupJID: group
        )

        wait(for: [updated], timeout: 1)
        observer.invalidate()
        XCTAssertEqual(states.first?.lastPinnedMessageID, "group-stanza-1")
        XCTAssertEqual(states.last?.lastPinnedMessageID, "group-stanza-2")
        XCTAssertEqual(states.last?.pinnedMessageIDs, ["group-stanza-2", "group-stanza-1"])
    }

    func testPinnedMessageSelectionUsesEveryCanonicalIDWithNewestFirst() {
        XCTAssertEqual(
            ChatPinnedMessageSelectionPolicy.displayedMessageIDs(
                ["group-stanza-1", "", "0", "group-stanza-2", "group-stanza-1"]
            ),
            ["group-stanza-1", "group-stanza-2"]
        )
    }

    func testPinCapabilityDoesNotDependOnAnExistingPin() {
        let state = ChatGroupProjectionState(
            pinnedMessageIDs: [],
            selfMemberID: "self-1",
            members: [GroupMember(id: "self-1", role: .admin)],
            memberCount: 1,
            capabilities: GroupCapabilities(
                sendMessages: true,
                sendMedia: true,
                addMembers: false,
                pinMessages: true,
                changeGroupInfo: false,
                changeGroupSettings: false,
                changeUserInfo: false,
                deleteMessages: false,
                changePermissions: false,
                changeDefaultPermissions: false,
                blockUsers: false,
                createAdmins: false
            ),
            isActive: true,
            isDeleted: false
        )

        XCTAssertTrue(state.canPinMessages)
        XCTAssertFalse(state.canUnpinLastMessage)
        XCTAssertEqual(
            ChatPinnedMessageActionPolicy.action(
                groupStanzaID: "group-stanza-1",
                pinnedMessageIDs: state.pinnedMessageIDs,
                canPin: state.canPinMessages
            ),
            .pin
        )
    }

    func testPinnedMessageActionUsesCanonicalGroupStanzaIDAndCurrentSnapshot() {
        XCTAssertEqual(
            ChatPinnedMessageActionPolicy.action(
                groupStanzaID: "group-stanza-2",
                pinnedMessageIDs: ["group-stanza-2", "group-stanza-1"],
                canPin: true
            ),
            .unpin
        )
        XCTAssertNil(
            ChatPinnedMessageActionPolicy.action(
                groupStanzaID: "",
                pinnedMessageIDs: [],
                canPin: true
            )
        )
        XCTAssertNil(
            ChatPinnedMessageActionPolicy.action(
                groupStanzaID: "group-stanza-3",
                pinnedMessageIDs: [],
                canPin: false
            )
        )
    }

    func testCellMenuRoutesCanonicalPinActionThroughTypedService() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let menu = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/controllers/chats/chat/delegate/action/ChatViewController+CellDelegate.swift"
            ),
            encoding: .utf8
        )
        let mutation = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/controllers/chats/chat/extension/ChatViewController+AdditionalNavbarPanel.swift"
            ),
            encoding: .utf8
        )

        XCTAssertTrue(menu.contains("pinnedMessageContextMenuItem(for: item)"))
        XCTAssertTrue(menu.contains("groupStanzaID = item.archivedId"))
        XCTAssertTrue(menu.contains("performPinnedMessageMutation("))
        XCTAssertTrue(mutation.contains("account.groupchatService.pin("))
        XCTAssertTrue(mutation.contains("account.groupchatService.unpin("))
    }

    func testPinnedMessageSelectionFallsBackToCurrentPinBeforeProjectionArrives() {
        XCTAssertEqual(
            ChatPinnedMessageSelectionPolicy.displayedMessageIDs(
                nil,
                fallbackMessageID: "group-stanza-current"
            ),
            ["group-stanza-current"]
        )
    }

    func testChatInputBindsMentionAllToCanonicalSelfRoleOnly() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let chat = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/controllers/chats/chat/ChatViewController.swift"
            ),
            encoding: .utf8
        )
        let projection = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/controllers/chats/chat/rx/ChatViewController+HighPrioritySubscribtions.swift"
            ),
            encoding: .utf8
        )

        XCTAssertTrue(chat.contains("mentionSnapshotProvider"))
        XCTAssertTrue(chat.contains("self?.mentionSnapshot"))
        XCTAssertTrue(chat.contains("groupMentionSenderRole = nil"))
        XCTAssertTrue(chat.contains("groupMentionAllCapabilityGranted = false"))
        XCTAssertTrue(projection.contains("groupMentionSenderRole = state.selfMember?.role"))
        XCTAssertFalse(chat.contains("GroupMemberStorageItem"))
    }
}

private extension GroupRepositoryProjectionTests {
    func makeRealm() throws -> Realm {
        var configuration = Realm.Configuration()
        configuration.inMemoryIdentifier = UUID().uuidString
        configuration.objectTypes = [
            GroupSnapshotStorageItem.self,
            GroupSelfMembershipStorageItem.self,
            GroupMemberStorageItem.self,
            GroupPermissionSetStorageItem.self,
            GroupPermissionStorageItem.self,
            GroupInviteStorageItem.self
        ]
        return try Realm(configuration: configuration)
    }
}
