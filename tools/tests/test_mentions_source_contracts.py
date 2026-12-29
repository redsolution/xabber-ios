"""Mac/CI source checks. Keep the original XCTest class and method names for traceability."""

from pathlib import Path
import tempfile
import unittest


APP = Path(__file__).resolve().parents[2] / "xabber"
PREVIEW = "xmpp/XEP-0CCC/LastChatListSyncPreviewStore.swift"
CHATS = "controllers/chats/"
CHAT = CHATS + "chat/ChatViewController.swift"
HIGH = CHATS + "chat/rx/ChatViewController+HighPrioritySubscribtions.swift"
LOW = CHATS + "chat/rx/ChatViewController+LowPrioritySubscribtions.swift"
PIN = CHATS + "chat/extension/ChatViewController+AdditionalNavbarPanel.swift"
HEADER = CHATS + "info_screens/groupchat_info/GroupchatInfoViewController+InfoScreenHeaderButtonDelegate.swift"


class SourceCase(unittest.TestCase):
    root = APP

    def read(self, path):
        return (self.root / path).read_text(encoding="utf-8")

    def check(self, path, *, required=(), forbidden=(), section=None):
        text = self.read(path)
        if section:
            start, end = section
            offset = text.index(start)
            text = text[offset:text.index(end, offset + len(start))]
        for value in required:
            self.assertTrue(value in text, f"{path} missing {value}")
        for value in forbidden:
            self.assertFalse(value in text, f"{path} contains {value}")
        return text

    def check_production(self, forbidden):
        files = sorted(path.relative_to(self.root) for path in self.root.rglob("*.swift"))
        self.assertTrue(Path(PREVIEW) in files, f"Missing required source {PREVIEW}")
        for path in files:
            self.check(path, forbidden=forbidden)


class ChatListUnreadMentionBadgeTests(SourceCase):
    def testLastChatsUnreadMentionResolverPredicatesAndCapsBeforeMaterialization(self):
        path = CHATS + "last_chats_list/LastChatsViewController+UITableViewDelegate.swift"
        predicates = ("owner == %@", "category_ == %@", "associatedJid == %@",
                      "metadata_ CONTAINS %@", '.filter("isRead == false")')
        resolver = self.check(
            path,
            section=("internal static func unreadMentionOpenRequest(", "internal static func initialOpenRequest("),
            required=predicates + (".prefix(",),
            forbidden=(".toArray()",),
        )
        for predicate in predicates:
            self.assertLess(resolver.index(predicate), resolver.index(".prefix("), predicate)


class GroupChatCanonicalMembersUITests(SourceCase):
    def testCommonMemberCellUsesCanonicalRoleAndHasNoLegacyRightsDelegateSurface(self):
        self.check(CHATS + "info_screens/cells/CommonMemberTableCell.swift",
                   required=("role: GroupMemberRole",),
                   forbidden=("GroupchatUserStorageItem", "GroupchatPermission"))
        self.assertFalse((self.root / "xmpp/groupchat/GroupchatRightsDelegateProtocol.swift").exists())

    def testMentionCandidatesUseCanonicalMemberStorageAndTypedRefresh(self):
        self.check(CHAT, required=("let state = mentionGroupState", "groupchatService.refreshMembers",
                                   "repository.needsMemberRefresh", "repository.replaceMembers"),
                   forbidden=("Results<GroupchatUserStorageItem>",))
        self.check(HIGH, required=("self.canonicalGroupProjectionState = state", "GroupchatService.transportDidPrepare",
                                   "previousState?.members != state.members"),
                   forbidden=("groupchats.requestMyPermissions", "groupchats.getDefaultPermissions"))

    def testGroupCopyAndEditPresentationNeverReadsMutableLegacyMemberCards(self):
        self.check(CHATS + "chat/extension/ChatViewController+SelectionPanel.swift",
                   required=("groupchatAuthorNickname",), forbidden=("GroupchatUserStorageItem",))
        self.check(LOW, required=("canonicalGroupProjectionState", ".selfMember?"),
                   forbidden=("GroupchatUserStorageItem",))


class GroupLegacyXMLHardCutTests(SourceCase):
    def testRetrySenderForwardsPersistedMentionAuthorizationSnapshot(self):
        self.check("xmpp/messages/messages_manager/MessageManager+CommonSender.swift", required=(
            "groupMentionIntent: instance.groupMentionIntent",
            "groupMentionSenderRole: instance.groupMentionSenderRole",
            "groupMentionAllCapabilityGranted: instance.groupMentionAllCapabilityGranted",
        ))

    def testPinnedPanelNeverUsesLegacyZeroIDUnpin(self):
        self.check(PIN, required=("groupchatService.unpin", "groupStanzaID: groupStanzaID"),
                   forbidden=("groupchats.unpinMessage",))

    def testProductionHasNoLegacyGroupNamespaceLiteralsOrRejectionHelpers(self):
        self.check_production((
            "https://xabber.com/protocol/groups#",
            "http://xabber.com/protocol/groups",
            "http://xabber.com/protocol/groupchat",
            "https://xabber.com/protocol/groupchat",
            "#system-message",
            "containsLegacyGroupNamespace",
            "isLegacyGroupNamespace",
        ))

    def testRemovedLegacyGroupUIKitControllersDoNotReturnToProductionSources(self):
        self.check_production((
            "GroupchatEditContactViewController",
            "GroupchatSettingsUserPermissionsViewController",
            "GroupchatInfoViewControllerSecondary",
            "GroupchatDefaultRightsViewController",
        ))

    def testCanonicalGroupInfoAndModerationUIKitUsesTypedBoundaryOnly(self):
        for path in (
            CHATS + "info_screens/groupchat_info/GroupchatInfoViewController.swift",
            HEADER,
            CHATS + "info_screens/groupchat_contact_info/GroupchatContactInfoViewController.swift",
            CHATS + "info_screens/groupchat_contact_info/GroupchatContactInfoViewController+InfoScreenHeaderButtonDelegate.swift",
            CHATS + "groupchats/blocked_list/GroupchatBlockedViewController.swift",
            CHATS + "groupchats/blocked_list/GroupchatBlockAddViewController.swift",
            CHATS + "groupchats/info/GroupchatMembersListViewController.swift",
        ):
            self.check(path, forbidden=(
                ".groupchats", "session.groupchat", "XMPPUIActionManager.shared.groupchat",
                "GroupChatStorageItem", "GroupchatUserStorageItem", "try realm.write",
                'user: "0"', 'userId: ""', "GroupchatInfoViewControllerSecondary",
                "GroupchatDefaultRightsViewController", "Clear avatar",
            ))

    def testCanonicalGroupInfoRoutesToRetainedTypedScreens(self):
        self.check(HEADER, required=("GroupchatSettingsViewControllerT",),
                   forbidden=("GroupchatInfoViewControllerSecondary", "GroupchatDefaultRightsViewController"))
        self.check(CHATS + "groupchats/groupchat_settings/GroupchatSettingsViewControllerT.swift",
                   required=("GroupchatSettingsPermissionsViewController",))


class GroupRepositoryProjectionTests(SourceCase):
    def testChatUIKitReadsCanonicalGroupEntitiesOnlyThroughProjection(self):
        for path in (CHAT, HIGH, LOW):
            self.check(path, forbidden=("realm.objects(GroupMemberStorageItem.self)",
                                        "ofType: GroupMemberStorageItem.self",
                                        "ofType: GroupSelfMembershipStorageItem.self"))

    def testChatLifecyclePublishesCanonicalXEP0085StatesThroughTypedService(self):
        self.check(CHAT, required=("self.sendCanonicalGroupChatPresence(.active)",
                                   "self.sendCanonicalGroupChatPresence(.inactive)",
                                   "self.sendCanonicalGroupChatPresence(.gone)",
                                   "account.groupchatService.sendChatPresence"),
                   forbidden=("#present", "#not-present"))

    def testMigratedPinnedSubscriptionHasNoLegacyGroupStorageRead(self):
        self.check(HIGH, section=("internal func observeCanonicalGroupProjection() throws", "\n    }"),
                   required=("ChatGroupProjectionObserver",), forbidden=("GroupChatStorageItem", "realm.write"))

    def testCellMenuRoutesCanonicalPinActionThroughTypedService(self):
        self.check(CHATS + "chat/delegate/action/ChatViewController+CellDelegate.swift",
                   required=("pinnedMessageContextMenuItem(for: item)", "groupStanzaID = item.archivedId",
                             "performPinnedMessageMutation("))
        self.check(PIN, required=("account.groupchatService.pin(", "account.groupchatService.unpin("))

    def testChatInputBindsMentionAllToCanonicalSelfRoleOnly(self):
        self.check(CHAT, required=("mentionSnapshotProvider", "self?.mentionSnapshot",
                                   "groupMentionSenderRole = nil", "groupMentionAllCapabilityGranted = false"),
                   forbidden=("GroupMemberStorageItem",))
        self.check(HIGH, required=("groupMentionSenderRole = state.selfMember?.role",))


class ContractFixtureTests(unittest.TestCase):
    """Exercise the original six rules and both production scans on deliberately broken files."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def test_rejects_broken_sources(self):
        unread = ChatListUnreadMentionBadgeTests()
        members = GroupChatCanonicalMembersUITests()
        legacy = GroupLegacyXMLHardCutTests()
        projection = GroupRepositoryProjectionTests()
        for case in (unread, members, legacy, projection):
            case.root = self.root

        self.write(CHATS + "last_chats_list/LastChatsViewController+UITableViewDelegate.swift", """
            internal static func unreadMentionOpenRequest() {
                rows.filter("owner == %@ AND category_ == %@ AND associatedJid == %@ AND metadata_ CONTAINS %@")
                    .filter("isRead == false").toArray().prefix(limit)
            }
            internal static func initialOpenRequest() {}
        """)
        with self.assertRaisesRegex(AssertionError, r"contains \.toArray"):
            unread.testLastChatsUnreadMentionResolverPredicatesAndCapsBeforeMaterialization()

        self.write(CHATS + "info_screens/cells/CommonMemberTableCell.swift", "role: GroupMemberRole, GroupchatPermission")
        with self.assertRaisesRegex(AssertionError, "contains GroupchatPermission"):
            members.testCommonMemberCellUsesCanonicalRoleAndHasNoLegacyRightsDelegateSurface()
        self.write(CHATS + "chat/extension/ChatViewController+SelectionPanel.swift",
                   "groupchatAuthorNickname = GroupchatUserStorageItem()")
        with self.assertRaisesRegex(AssertionError, "contains GroupchatUserStorageItem"):
            members.testGroupCopyAndEditPresentationNeverReadsMutableLegacyMemberCards()
        self.write(CHAT, "let state = mentionGroupState\ngroupchatService.refreshMembers\nrepository.needsMemberRefresh")
        with self.assertRaisesRegex(AssertionError, "missing repository.replaceMembers"):
            members.testMentionCandidatesUseCanonicalMemberStorageAndTypedRefresh()

        self.write("xmpp/messages/messages_manager/MessageManager+CommonSender.swift",
                   "groupMentionIntent: instance.groupMentionIntent, groupMentionSenderRole: instance.groupMentionSenderRole")
        with self.assertRaisesRegex(AssertionError, "missing groupMentionAllCapabilityGranted"):
            legacy.testRetrySenderForwardsPersistedMentionAuthorizationSnapshot()
        self.write(CHAT, "mentionSnapshotProvider = self?.mentionSnapshot\n"
                         "groupMentionSenderRole = nil\ngroupMentionAllCapabilityGranted = false")
        self.write(HIGH, "groupMentionSenderRole = state.members.first?.role")
        with self.assertRaisesRegex(AssertionError, "missing groupMentionSenderRole"):
            projection.testChatInputBindsMentionAllToCanonicalSelfRoleOnly()

        self.write(PREVIEW, "https://xabber.com/protocol/groups#system-message")
        with self.assertRaisesRegex(AssertionError, "contains https://xabber.com/protocol/groups#"):
            legacy.testProductionHasNoLegacyGroupNamespaceLiteralsOrRejectionHelpers()
        self.write("Other.swift", "GroupchatDefaultRightsViewController")
        with self.assertRaisesRegex(AssertionError, "contains GroupchatDefaultRightsViewController"):
            legacy.testRemovedLegacyGroupUIKitControllersDoNotReturnToProductionSources()

    def test_missing_and_unreadable_sources_fail(self):
        case = GroupLegacyXMLHardCutTests()
        case.root = self.root
        self.write("Other.swift", "")
        with self.assertRaisesRegex(AssertionError, "Missing required source"):
            case.testProductionHasNoLegacyGroupNamespaceLiteralsOrRejectionHelpers()
        with self.assertRaises(FileNotFoundError):
            case.testRetrySenderForwardsPersistedMentionAuthorizationSnapshot()
        self.write(PREVIEW, "")
        (self.root / "Other.swift").write_bytes(b"\xff")
        with self.assertRaises(UnicodeDecodeError):
            case.testProductionHasNoLegacyGroupNamespaceLiteralsOrRejectionHelpers()
