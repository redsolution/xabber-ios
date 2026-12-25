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
import RealmSwift

/// The last accepted XEP-SYNC message identity, separate from the mutable
/// Recents preview and from the outer MAM result IDs used for archive coverage.
struct ChatArchiveSyncHead: Codable, Equatable, Sendable {
    let stanzaID: String?
    let messageID: String?
    var awaitsFirstPage: Bool
    let revision: UUID

    init(stanzaID: String?, messageID: String?, awaitsFirstPage: Bool, revision: UUID = UUID()) {
        self.stanzaID = stanzaID
        self.messageID = messageID
        self.awaitsFirstPage = awaitsFirstPage
        self.revision = revision
    }

    func matches(_ row: MessageStorageItem) -> Bool {
        refersToSameMessage(stanzaID: row.archivedId.isEmpty ? nil : row.archivedId,
                            messageID: row.messageId.isEmpty ? nil : row.messageId)
    }

    func refersToSameMessage(stanzaID: String?, messageID: String?) -> Bool {
        if let known = self.stanzaID, let stanzaID {
            return Data(known.utf8) == Data(stanzaID.utf8)
        }
        guard let known = self.messageID, let messageID else { return false }
        return Data(known.utf8) == Data(messageID.utf8)
    }
}

class LastChatsStorageItem: Object {
    
    override static func primaryKey() -> String? {
        return "primary"
    }
    
    @objc dynamic var primary: String = ""
    @objc dynamic var owner: String = ""
    @objc dynamic var jid: String = ""
    
//    @objc dynamic var messageText: String = ""
    
    @objc dynamic var messageDate: Date = Date(timeIntervalSince1970: 0)
    @objc dynamic var lastReadMessageDate: Date = Date()
    
    @objc dynamic var rosterItem: RosterStorageItem? = nil
//    var rosterItem: RosterStorageItem {
//        get {
//            return self.rosterItem_ ?? RosterStorageItem()
//        } set {
//            self.rosterItem_ = newValue
//        }
//    }
    
    @objc dynamic var lastMessage: MessageStorageItem?
    
    @objc dynamic var lastMessageId: String = ""
    @objc dynamic var isSynced: Bool = true
    @objc dynamic var isInitialArchiveLoaded: Bool = false
    @objc dynamic var isHistoryGapFixedForSession: Bool = false
    @objc dynamic var isArchived: Bool = false
    
    @objc dynamic var fullArchiveLoaded: Bool = false

//  XEP-0CCC
    @objc dynamic var retractVersion: String? = nil
    @objc dynamic var mentionId: String? = nil
    @objc dynamic var lastReadId: String? = nil
    @objc dynamic var displayedId: String? = nil
    @objc dynamic var deliveredId: String? = nil
    @objc dynamic var lastLoadedMessageHistoryId: String? = nil
    @objc dynamic var unread: Int = 0
    @objc dynamic var syncUnreadCount: Int = 0
    @objc dynamic var syncUnreadAfterId: String? = nil
    @objc dynamic var syncSnapshotLastArchiveId: String? = nil
    @objc dynamic var archiveSyncHeadData: Data? = nil
    @objc dynamic var runtimeUnreadCount: Int = 0
//    @objc dynamic var isMuted: Bool = false
    @objc dynamic var isBlocked: Bool = false // TODO: make deprecated
    
    @objc dynamic var draftMessage: String? = nil
    @objc dynamic var draftFormatting: Data? = nil
    
    @objc dynamic var isPrereaded: Bool = false
    
    @objc dynamic var pinnedPosition: Double = 0
    @objc dynamic var isPinned: Bool = false
    
    @objc dynamic var muteExpired: Double = -1
    
    @objc dynamic var afterburnInterval: Double = -1
    @objc dynamic var afterburnIntervalLastUpdate: Double = -1
    @objc dynamic var autoDeleteTTLSeconds: Double = -1
    @objc dynamic var autoDeletePolicyVersion: Int = 0
    @objc dynamic var autoDeleteUpdatedAt: Double = -1
    @objc dynamic var autoDeleteUpdatedBy: String? = nil
    @objc dynamic var isAllHistoryLoaded: Bool = false
    @objc dynamic var isFreshNotEmptyEncryptedChat: Bool = false
    
    @objc dynamic var hasErrorInChat: Bool = false
    
    @objc dynamic var updateTS: Double = 0
    
    @objc dynamic var conversationType_: String = ClientSynchronizationManager.ConversationType.omemo.rawValue
    
    @objc dynamic var lastChatOffset: Float = 0
    @objc dynamic var lastVisibleMessagePrimary: String? = nil
    @objc dynamic var lastVisibleMessageArchivedId: String? = nil
    @objc dynamic var lastVisibleMessageId: String? = nil
    @objc dynamic var lastVisibleMessageDate: Date? = nil
    @objc dynamic var lastVisiblePositionSavedAtLastMessageId: String? = nil
    @objc dynamic var lastVisiblePositionSavedAtSnapshotLastArchiveId: String? = nil
    @objc dynamic var lastVisiblePositionUpdatedAt: Date? = nil

    var archiveSyncHead: ChatArchiveSyncHead? {
        get {
            archiveSyncHeadData.flatMap { try? JSONDecoder().decode(ChatArchiveSyncHead.self, from: $0) }
        }
        set {
            archiveSyncHeadData = newValue.flatMap { try? JSONEncoder().encode($0) }
        }
    }
    
    var conversationType: ClientSynchronizationManager.ConversationType {
        get {
            return ClientSynchronizationManager
                .ConversationType(rawValue: self.conversationType_) ?? .regular
        } set {
            self.conversationType_ = newValue.rawValue
        }
    }
    
    var isAfterburnEnabled: Bool {
        get {
            return self.afterburnInterval > 0
        }
    }

    var isAutoDeleteEnabled: Bool {
        self.autoDeleteTTLSeconds > 0 || self.afterburnInterval > 0
    }

    func applyAutoDeleteTimer(_ timer: Double, updatedAt: Double, updatedBy: String?) {
        let shouldAdvancePolicyVersion = self.autoDeleteTTLSeconds != timer || self.autoDeleteUpdatedAt < 0
        self.afterburnInterval = timer
        self.afterburnIntervalLastUpdate = updatedAt
        self.autoDeleteTTLSeconds = timer
        self.autoDeleteUpdatedAt = updatedAt
        self.autoDeleteUpdatedBy = updatedBy
        if shouldAdvancePolicyVersion {
            self.autoDeletePolicyVersion += 1
        }
    }
    
    var isMuted: Bool {
        get {
//            print("mute", self.jid, Date().timeIntervalSince1970, self.muteExpired, Date().timeIntervalSince1970 < self.muteExpired)
            return Date().timeIntervalSince1970 < self.muteExpired //self.muteExpired >= 0
        }
    }

    var hasUnreadMention: Bool {
        hasUnreadMention(peerToPeerGroups: nil)
    }

    static func peerToPeerGroups(in realm: Realm, owners: [String]) -> Results<GroupSnapshotStorageItem> {
        realm.objects(GroupSnapshotStorageItem.self).filter(
            "owner IN %@ AND parentJID != nil AND parentJID != ''",
            owners.map(GroupStorageKey.bareJID)
        )
    }

    /// Recents supplies the whole set once per batch. A standalone row only
    /// needs a primary key lookup when there is a pending group mention.
    func hasUnreadMention(peerToPeerGroups: Set<String>?) -> Bool {
        guard conversationType == .group, mentionId?.isNotEmpty == true else { return false }
        let primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: jid)
        let hasParent: Bool
        if let peerToPeerGroups {
            hasParent = peerToPeerGroups.contains(primary)
        } else if let realm, realm.schema[GroupSnapshotStorageItem.className()] != nil {
            hasParent = realm.object(ofType: GroupSnapshotStorageItem.self, forPrimaryKey: primary)?
                .parentJID?.isEmpty == false
        } else {
            hasParent = false
        }
        return GroupMentionAvailability.canRead(conversationType: conversationType, hasParent: hasParent)
    }
    
    override static func indexedProperties() -> [String] {
        return ["owner", "jid", "messageDate", "isArchived"]
    }
    
    @objc dynamic var chatState_: Int = 0
    var chatState: ChatStatesManager.ComposingType {
        get {
            switch self.chatState_ {
            case ChatStatesManager.ComposingType.none.rawValue: return .none
            case ChatStatesManager.ComposingType.typing.rawValue: return .typing
            case ChatStatesManager.ComposingType.voice.rawValue: return .voice
            case ChatStatesManager.ComposingType.video.rawValue: return .video
            case ChatStatesManager.ComposingType.uploadFile.rawValue: return .uploadFile
            case ChatStatesManager.ComposingType.uploadImage.rawValue: return .uploadImage
            case ChatStatesManager.ComposingType.uploadAudio.rawValue: return .uploadAudio
            default: return .none
            }
        } set {
            self.chatState_ = newValue.rawValue
        }
    }
    
    @objc dynamic var chatMarkersSupport: Bool = false
    
    static public func genPrimary(jid: String, owner: String, conversationType: ClientSynchronizationManager.ConversationType) -> String {
        return [jid, owner, conversationType.rawValue].prp()
    }
    
    func setPrimary(withOwner owner: String) {
        self.primary = [jid, owner, conversationType.rawValue].prp()
        self.owner = owner
    }
}

enum LastChatUnreadCounter {

    /// Snapshot totals and live arrivals may overlap. Preserve the per-row
    /// evidence until a later scoped proof resolves it, without double-counting
    /// it as an independently known runtime contribution.
    static func preserveUnresolvedLiveRowsForSnapshot(
        owner: String, jid: String,
        conversationType: ClientSynchronizationManager.ConversationType, in realm: Realm
    ) {
        guard conversationType == .regular else { return }
        let rows = realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND unreadCounterBucket_ == %@ AND outgoing == false AND isRead == false",
            owner, jid, conversationType.rawValue, MessageStorageItem.UnreadCounterBucket.runtime.rawValue)
        for row in rows {
            row.unreadCounterBucket = .unresolvedSnapshotOverlap
            // Only a row with authenticated live provenance may enter the
            // exact-live read path; legacy rows retain evidence without
            // acquiring a provenance that was never recorded.
            if ["direct", "carbon"].contains(row.liveUnreadIngressKind_) {
                row.liveUnreadMembershipUnknown = true
            }
        }
    }

    static func applySynchronizationSnapshot(
        to chat: LastChatsStorageItem,
        count: Int,
        afterId: String?,
        snapshotLastArchiveId: String?,
        in realm: Realm
    ) {
        chat.syncUnreadCount = max(count, 0)
        chat.syncUnreadAfterId = normalizedId(afterId)
        chat.syncSnapshotLastArchiveId = normalizedId(snapshotLastArchiveId)
        chat.lastReadId = chat.syncUnreadAfterId
        reconcileRuntimeContributionsAfterSnapshot(for: chat, in: realm)
        refreshTotal(for: chat)
    }

    static func recordRuntimeUnread(for message: MessageStorageItem, in chat: LastChatsStorageItem) {
        guard message.countsAsRuntimeUnread,
              !message.outgoing,
              !message.isRead,
              !message.isDeleted,
              message.unreadCounterBucket == .none,
              isMessageAfterSnapshotBoundary(message, chat: chat) else {
            refreshTotal(for: chat)
            return
        }

        message.unreadCounterBucket = .runtime
        chat.runtimeUnreadCount = max(chat.runtimeUnreadCount, 0) + 1
        refreshTotal(for: chat)
    }

    static func clearAll(
        to chat: LastChatsStorageItem,
        boundaryId: String?,
        realm: Realm
    ) {
        clearRuntimeContributions(for: chat, in: realm)
        chat.syncUnreadCount = 0
        chat.runtimeUnreadCount = 0
        let normalizedBoundary = normalizedId(boundaryId)
        chat.syncUnreadAfterId = normalizedBoundary
        chat.lastReadId = normalizedBoundary
        refreshTotal(for: chat)
    }

    static func markRead(
        through message: MessageStorageItem,
        in chat: LastChatsStorageItem,
        clearWholeDialog: Bool,
        realm: Realm
    ) {
        let boundaryId = readBoundaryId(from: message)
        if clearWholeDialog {
            clearAll(to: chat, boundaryId: boundaryId, realm: realm)
            return
        }

        clearRuntimeContributions(
            for: chat,
            in: realm,
            upTo: message.date
        )

        if isMessageAtOrAfterSnapshotLast(message, chat: chat) {
            chat.syncUnreadCount = 0
            chat.syncUnreadAfterId = normalizedId(boundaryId)
            chat.lastReadId = chat.syncUnreadAfterId
        }
        refreshTotal(for: chat)
    }

    static func removeUnreadContribution(
        for message: MessageStorageItem,
        from chat: LastChatsStorageItem
    ) {
        if message.unreadCounterBucket == .unresolvedSnapshotOverlap {
            message.unreadCounterBucket = .none
            refreshTotal(for: chat)
            return
        }
        guard message.unreadCounterBucket == .runtime else {
            refreshTotal(for: chat)
            return
        }

        message.unreadCounterBucket = .none
        chat.runtimeUnreadCount = max(chat.runtimeUnreadCount - 1, 0)
        refreshTotal(for: chat)
    }

    static func ignoreUnresolvedDisplayedMarker(on chat: LastChatsStorageItem) {
        refreshTotal(for: chat)
    }

    static func setRuntimeUnreadCount(_ count: Int, for chat: LastChatsStorageItem) {
        chat.runtimeUnreadCount = max(count, 0)
        refreshTotal(for: chat)
    }

    static func recalculateRuntimeUnreadCount(for chat: LastChatsStorageItem, in realm: Realm) {
        chat.runtimeUnreadCount = realm
            .objects(MessageStorageItem.self)
            .filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND unreadCounterBucket_ == %@",
                chat.owner,
                chat.jid,
                chat.conversationType.rawValue,
                MessageStorageItem.UnreadCounterBucket.runtime.rawValue
            )
            .count
        refreshTotal(for: chat)
    }

    static func refreshTotal(for chat: LastChatsStorageItem) {
        chat.syncUnreadCount = max(chat.syncUnreadCount, 0)
        chat.runtimeUnreadCount = max(chat.runtimeUnreadCount, 0)
        chat.unread = max(0, chat.syncUnreadCount + chat.runtimeUnreadCount)
    }

    static func readBoundaryId(from message: MessageStorageItem?) -> String? {
        guard let message else { return nil }
        if let archivedId = normalizedId(message.archivedId) {
            return archivedId
        }
        return normalizedId(message.messageId)
    }

    private static func reconcileRuntimeContributionsAfterSnapshot(
        for chat: LastChatsStorageItem,
        in realm: Realm
    ) {
        let snapshotLastArchiveId = normalizedId(chat.syncSnapshotLastArchiveId)
        let runtimeMessages = realm
            .objects(MessageStorageItem.self)
            .filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND unreadCounterBucket_ == %@",
                chat.owner,
                chat.jid,
                chat.conversationType.rawValue,
                MessageStorageItem.UnreadCounterBucket.runtime.rawValue
            )

        var preservedCount = 0
        runtimeMessages.forEach { message in
            if let snapshotLastArchiveId,
               snapshotOrder(of: message, boundary: snapshotLastArchiveId, chat: chat) == .orderedDescending {
                preservedCount += 1
            } else {
                message.unreadCounterBucket = .none
            }
        }
        chat.runtimeUnreadCount = preservedCount
    }

    private static func clearRuntimeContributions(
        for chat: LastChatsStorageItem,
        in realm: Realm,
        upTo date: Date? = nil
    ) {
        var predicate = "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND unreadCounterBucket_ == %@"
        var args: [Any] = [
            chat.owner,
            chat.jid,
            chat.conversationType.rawValue,
            MessageStorageItem.UnreadCounterBucket.runtime.rawValue
        ]
        if let date {
            predicate += " AND date <= %@"
            args.append(date)
        }

        let runtimeMessages = realm
            .objects(MessageStorageItem.self)
            .filter(NSPredicate(format: predicate, argumentArray: args))

        var removed = 0
        runtimeMessages.forEach { message in
            if message.unreadCounterBucket == .runtime {
                message.unreadCounterBucket = .none
                removed += 1
            }
        }
        chat.runtimeUnreadCount = max(chat.runtimeUnreadCount - removed, 0)
    }

    private static func isMessageAfterSnapshotBoundary(
        _ message: MessageStorageItem,
        chat: LastChatsStorageItem
    ) -> Bool {
        guard let snapshotLastArchiveId = normalizedId(chat.syncSnapshotLastArchiveId) else {
            return true
        }
        guard let order = snapshotOrder(of: message, boundary: snapshotLastArchiveId, chat: chat) else {
            // Admission already requires authoritative live ingress. An unavailable
            // snapshot row cannot prove that this newly persisted message was counted.
            return true
        }
        return order == .orderedDescending
    }

    private static func isMessageAtOrAfterSnapshotLast(
        _ message: MessageStorageItem,
        chat: LastChatsStorageItem
    ) -> Bool {
        guard let snapshotLastArchiveId = normalizedId(chat.syncSnapshotLastArchiveId) else {
            return false
        }
        let order = snapshotOrder(
            of: message, boundary: snapshotLastArchiveId, chat: chat,
            equalMillisecondIsUnknown: true
        )
        return order == .orderedSame || order == .orderedDescending
    }

    private static func snapshotOrder(
        of message: MessageStorageItem, boundary: String, chat: LastChatsStorageItem,
        equalMillisecondIsUnknown: Bool = false
    ) -> ComparisonResult? {
        if message.archivedId == boundary { return .orderedSame }
        guard let realm = message.realm ?? chat.realm,
              let anchor = realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND archivedId == %@",
                chat.owner, chat.jid, chat.conversationType.rawValue, boundary
              ).first else { return nil }
        let key = MessageHistoryOrderKey(message: message)
        let anchorKey = MessageHistoryOrderKey(message: anchor)
        if equalMillisecondIsUnknown {
            // The identity tie-break gives a stable display order, but cannot
            // prove that reading this row reached the snapshot boundary.
            let milliseconds = (key.date.timeIntervalSince1970 * 1_000).rounded(.towardZero)
            let anchorMilliseconds = (anchorKey.date.timeIntervalSince1970 * 1_000).rounded(.towardZero)
            guard milliseconds != anchorMilliseconds else { return nil }
        }
        return key < anchorKey ? .orderedAscending : .orderedDescending
    }

    private static func normalizedId(_ value: String?) -> String? {
        guard let value, value.isNotEmpty else { return nil }
        return value
    }

}

struct RegularChatArchiveIDRange: Codable, Equatable {
    let oldestArchiveId: String
    let newestArchiveId: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.oldestArchiveId.utf8.elementsEqual(rhs.oldestArchiveId.utf8) &&
            lhs.newestArchiveId.utf8.elementsEqual(rhs.newestArchiveId.utf8)
    }
}

struct RegularChatArchiveGap: Codable, Equatable {
    let olderRangeNewestArchiveId: String
    let newerRangeOldestArchiveId: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.olderRangeNewestArchiveId.utf8.elementsEqual(rhs.olderRangeNewestArchiveId.utf8) &&
            lhs.newerRangeOldestArchiveId.utf8.elementsEqual(rhs.newerRangeOldestArchiveId.utf8)
    }
}

enum RegularArchiveCoverageUpdateKind: Equatable, Hashable {
    case bootstrapNewest
    case pageOlder(cursorArchiveId: String?)
    case pageNewer(cursorArchiveId: String?)
    case gapRepairOlder(cursorArchiveId: String?)
    case gapRepairNewer(cursorArchiveId: String?)
    case disjointWindow
    case none

    var adjacencyCursorArchiveId: String? {
        switch self {
        case .pageOlder(let cursorArchiveId),
             .pageNewer(let cursorArchiveId),
             .gapRepairOlder(let cursorArchiveId),
             .gapRepairNewer(let cursorArchiveId):
            return RegularChatArchiveSyncStateStorageItem.normalizedArchiveId(cursorArchiveId)
        case .bootstrapNewest, .disjointWindow, .none:
            return nil
        }
    }

    var shouldMutateCoverage: Bool {
        self != .none
    }
}

class RegularChatArchiveSyncStateStorageItem: Object {

    override static func primaryKey() -> String? {
        return "primary"
    }

    override static func indexedProperties() -> [String] {
        return ["owner", "jid", "conversationType_"]
    }

    @objc dynamic var primary: String = ""
    @objc dynamic var owner: String = ""
    @objc dynamic var jid: String = ""
    @objc dynamic var conversationType_: String = ClientSynchronizationManager.ConversationType.regular.rawValue
    @objc dynamic var oldestLoadedArchiveId: String? = nil
    @objc dynamic var newestLoadedArchiveId: String? = nil
    @objc dynamic var loadedRangesJSON: String = "[]"
    @objc dynamic var knownGapsJSON: String = "[]"
    @objc dynamic var olderArchiveEndReached: Bool = false
    @objc dynamic var newerLiveEdgeReached: Bool = false
    @objc dynamic var lastSnapshotArchiveId: String? = nil
    @objc dynamic var lastSnapshotMessageId: String? = nil
    @objc dynamic var lastSnapshotSenderId: String? = nil
    @objc dynamic var lastSnapshotBodyFingerprint: String? = nil
    @objc dynamic var lastSnapshotDate: Date? = nil
    @objc dynamic var updatedAt: Date = Date()

    var conversationType: ClientSynchronizationManager.ConversationType {
        get {
            return ClientSynchronizationManager.ConversationType(rawValue: conversationType_) ?? .regular
        }
        set {
            conversationType_ = newValue.rawValue
        }
    }

    var loadedRanges: [RegularChatArchiveIDRange] {
        get {
            Self.decodeRanges(loadedRangesJSON)
        }
        set {
            loadedRangesJSON = Self.encode(newValue)
        }
    }

    var knownGaps: [RegularChatArchiveGap] {
        get {
            Self.decodeGaps(knownGapsJSON)
        }
        set {
            knownGapsJSON = Self.encode(newValue)
        }
    }

    static func genPrimary(
        jid: String,
        owner: String,
        conversationType: ClientSynchronizationManager.ConversationType = .regular
    ) -> String {
        return [jid, owner, conversationType.rawValue].prp()
    }

    @discardableResult
    static func ensure(owner: String, jid: String, in realm: Realm) -> RegularChatArchiveSyncStateStorageItem {
        ensure(owner: owner, jid: jid, conversationType: .regular, in: realm)
    }

    @discardableResult
    static func ensure(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        in realm: Realm
    ) -> RegularChatArchiveSyncStateStorageItem {
        let primary = genPrimary(jid: jid, owner: owner, conversationType: conversationType)
        if let existing = realm.object(ofType: RegularChatArchiveSyncStateStorageItem.self, forPrimaryKey: primary) {
            return existing
        }

        let state = RegularChatArchiveSyncStateStorageItem()
        state.primary = primary
        state.owner = owner
        state.jid = jid
        state.conversationType = conversationType
        realm.add(state, update: .modified)
        return state
    }

    static func normalizedArchiveId(_ value: String?) -> String? {
        guard let value, value.isNotEmpty else { return nil }
        return value
    }

    static func orderedRange(first: String, last: String) -> RegularChatArchiveIDRange? {
        guard let first = normalizedArchiveId(first), let last = normalizedArchiveId(last) else { return nil }
        // Endpoint order must already have been established by the page.
        return RegularChatArchiveIDRange(oldestArchiveId: first, newestArchiveId: last)
    }

    func mergeLoadedRange(first: String, last: String, updateKind: RegularArchiveCoverageUpdateKind) {
        guard updateKind.shouldMutateCoverage else {
            return
        }
        guard let range = Self.orderedRange(first: first, last: last) else {
            return
        }

        let currentRanges = loadedRanges
        var ranges: [RegularChatArchiveIDRange]
        if let cursorArchiveId = updateKind.adjacencyCursorArchiveId,
           let adjacencyIndex = currentRanges.firstIndex(where: {
               switch updateKind {
               case .pageOlder, .gapRepairOlder:
                   return $0.oldestArchiveId.utf8.elementsEqual(cursorArchiveId.utf8)
               case .pageNewer, .gapRepairNewer:
                   return $0.newestArchiveId.utf8.elementsEqual(cursorArchiveId.utf8)
               default:
                   return false
               }
           }) {
            ranges = currentRanges
            let adjacentRange = currentRanges[adjacencyIndex]
            switch updateKind {
            case .pageOlder, .gapRepairOlder:
                ranges[adjacencyIndex] = RegularChatArchiveIDRange(
                    oldestArchiveId: range.oldestArchiveId,
                    newestArchiveId: adjacentRange.newestArchiveId
                )
            case .pageNewer, .gapRepairNewer:
                ranges[adjacencyIndex] = RegularChatArchiveIDRange(
                    oldestArchiveId: adjacentRange.oldestArchiveId,
                    newestArchiveId: range.newestArchiveId
                )
            default:
                break
            }
        } else {
            ranges = currentRanges + [range]
        }

        loadedRanges = Self.normalizedRanges(ranges)
        recomputeBoundsAndGaps()
    }

    private static func normalizedRanges(_ ranges: [RegularChatArchiveIDRange]) -> [RegularChatArchiveIDRange] {
        // Legacy endpoint-only rows cannot prove overlap or interior members.
        // Active archive coverage uses the explicit server-order ledger.
        var result: [RegularChatArchiveIDRange] = []
        for range in ranges where !result.contains(range) { result.append(range) }
        return result
    }

    func recordKnownNewerGap(to snapshotArchiveId: String) {
        recomputeBoundsAndGaps()
    }

    func containsArchiveId(_ archiveId: String?) -> Bool {
        guard let archiveId = Self.normalizedArchiveId(archiveId) else {
            return false
        }
        return loadedRange(containing: archiveId) != nil
    }

    func loadedRange(containing archiveId: String?) -> RegularChatArchiveIDRange? {
        guard let archiveId = Self.normalizedArchiveId(archiveId) else {
            return nil
        }
        return loadedRanges.first { Self.range($0, contains: archiveId) }
    }

    func containsArchiveIdsInSameLoadedRange(_ archiveIds: [String?]) -> Bool {
        let archiveIds = archiveIds.compactMap { Self.normalizedArchiveId($0) }
        guard let firstArchiveId = archiveIds.first else {
            return true
        }
        guard let firstRange = loadedRange(containing: firstArchiveId) else {
            return false
        }
        return archiveIds.dropFirst().allSatisfy { Self.range(firstRange, contains: $0) }
    }

    func recomputeBoundsAndGaps() {
        let ranges = Self.normalizedRanges(loadedRanges)
        loadedRanges = ranges
        oldestLoadedArchiveId = ranges.count == 1 ? ranges[0].oldestArchiveId : nil
        newestLoadedArchiveId = ranges.count == 1 ? ranges[0].newestArchiveId : nil
        knownGaps = []
        updatedAt = Date()
    }

    private static func decodeRanges(_ json: String) -> [RegularChatArchiveIDRange] {
        guard let data = json.data(using: .utf8) else {
            return []
        }
        return (try? JSONDecoder().decode([RegularChatArchiveIDRange].self, from: data)) ?? []
    }

    private static func decodeGaps(_ json: String) -> [RegularChatArchiveGap] {
        guard let data = json.data(using: .utf8) else {
            return []
        }
        return (try? JSONDecoder().decode([RegularChatArchiveGap].self, from: data)) ?? []
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private static func range(_ range: RegularChatArchiveIDRange, contains archiveId: String) -> Bool {
        archiveId.utf8.elementsEqual(range.oldestArchiveId.utf8) ||
            archiveId.utf8.elementsEqual(range.newestArchiveId.utf8)
    }
}
