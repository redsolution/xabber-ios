//
//  XMPPNotificationsManagerStorage.swift
//  xabber
//
//  Created by Игорь Болдин on 18.03.2024.
//  Copyright © 2024 Igor Boldin. All rights reserved.
//

import Foundation
import RealmSwift
import CocoaLumberjack
import XMPPFramework

class XMPPNotificationsManagerStorageItem: Object {
    override static func primaryKey() -> String? {
        return "primary"
    }
    
    @objc dynamic var primary: String = ""
    @objc dynamic var owner: String = ""
    
    @objc dynamic var lastItemId: String? = nil
    @objc dynamic var unread: Int = 0
    @objc dynamic var unreadAfterId: String? = nil
    
    @objc dynamic var node: String? = nil
    @objc dynamic var archiveSyncCompleted: Bool = false
    @objc dynamic var lastSyncedNotificationId: String? = nil
    @objc dynamic var lastSyncAt: Date? = nil
    
    static func genPrimary(owner: String) -> String {
        return [owner].prp()
    }
}

extension XMPPNotificationsManagerStorageItem {
    static func notificationUnreadBoundaryReadState(
        stanzaId: String?,
        storage: XMPPNotificationsManagerStorageItem?
    ) -> Bool? {
        guard let storage,
              let unreadAfterId = storage.unreadAfterId,
              storage.unread > 0,
              unreadAfterId.isNotEmpty,
              let isUnread = isArchiveId(stanzaId, newerThan: unreadAfterId) else {
            return nil
        }

        return !isUnread
    }

    static func reconcileStoredNotificationReadState(
        owner: String,
        storage: XMPPNotificationsManagerStorageItem,
        in realm: Realm
    ) {
        let notifications = realm.objects(NotificationStorageItem.self).filter("owner == %@", owner)
        let boundary = storage.unreadAfterId.flatMap { id in
            id.isEmpty ? nil : notifications.filter("stanzaId == %@", id).first?.date
        }
        guard storage.unread == 0 || boundary != nil else { return }
        var proofs: [String: MentionGroupReadBoundary] = [:]
        for row in notifications {
            let atBoundary = notificationUnreadBoundaryReadState(stanzaId: row.stanzaId, storage: storage)
            let read = storage.unread == 0 || (atBoundary ?? (boundary.map { row.date < $0 } ?? false))
            guard row.isMentionNotification else {
                row.isRead = read
                continue
            }
            if row.mentionConsumed || row.mentionLinkStatus == .missing || row.mentionLinkStatus == .invalidated {
                row.isRead = true
                continue
            }
            // A prior read of unknown origin may have been an explicit action
            // on an older client. Never undo it based on a later snapshot.
            guard !row.isRead || row.mentionReadByBoundary else { continue }
            // An older XEN snapshot can arrive after a newer one. A timestamp
            // in that snapshot cannot undo a prior read without group evidence.
            var inferred = read || row.mentionReadByBoundary
            if inferred, let group = MentionNotificationSync.groupchatJidForLastChatMentionState(from: row) {
                if proofs[group] == nil {
                    proofs[group] = MentionGroupReadBoundary(owner: owner, group: group, in: realm)
                }
                if let proof = proofs[group], proof.isAvailable,
                   let message = MentionNotificationSync.matchingMessage(for: row, in: realm),
                   proof.precedes(message) {
                    inferred = false
                }
            }
            row.applyMentionBoundary(inferred)
        }
        MentionNotificationSync.refreshLastChatMentionIds(owner: owner, in: realm)
    }
}

/// Read positions live in two independent archives. Only the same verified
/// group segment can establish order between the boundary and the target.
private struct MentionGroupReadBoundary {
    private let orderedPositions: [(ArchiveCoverageSegment, Int)]
    var isAvailable: Bool { !orderedPositions.isEmpty }

    init(owner: String, group: String, in realm: Realm) {
        let chatKey = LastChatsStorageItem.genPrimary(jid: group, owner: owner, conversationType: .group)
        let coverageKey = ConversationArchiveCoverageStorageItem.genPrimary(
            owner: owner, jid: group, conversationType: .group)
        guard let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: chatKey),
              chat.syncUnreadCount > 0, let id = chat.syncUnreadAfterId, !id.isEmpty,
              let coverage = realm.object(ofType: ConversationArchiveCoverageStorageItem.self,
                                          forPrimaryKey: coverageKey) else {
            orderedPositions = []
            return
        }
        // Some group snapshots point to stanza-id. Resolve it through the
        // group row before consulting MAM, without ordering opaque strings.
        let rows = realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND archivedId == %@",
            owner, group, ClientSynchronizationManager.ConversationType.group.rawValue, id)
        let rawID = rows.first?.mamArchiveId ?? id
        guard rows.count <= 1, let cursor = ArchiveCursor(rawValue: rawID) else {
            orderedPositions = []
            return
        }
        orderedPositions = coverage.segments.compactMap { segment in
            guard segment.isVerified, let position = segment.index(of: cursor) else { return nil }
            return (segment, position)
        }
    }

    func precedes(_ message: MessageStorageItem) -> Bool {
        guard !message.isDeleted, !message.outgoing, let cursor = ArchiveCursor(rawValue: message.mamArchiveId) else {
            return false
        }
        return orderedPositions.contains { segment, position in
            guard let target = segment.index(of: cursor) else { return false }
            return target > position
        }
    }
}

class NotificationStorageItem: Object {
    enum MentionLinkStatus: String {
        case pending = "pending"
        case resolved = "resolved"
        case invalidated = "invalidated"
        case missing = "missing"
    }

    private enum MetadataKeys {
        static let sourceConversationType = "sourceConversationType_"
        static let sourceChatJid = "sourceChatJid"
        static let sourceArchivedId = "sourceArchivedId"
        static let sourceMessageId = "sourceMessageId"
        static let sourceSenderId = "sourceSenderId"
        static let mentionTargetUserId = "mentionTargetUserId"
        static let personalMentionReference = "personalMentionReference"
        static let sourceMessageDate = "sourceMessageDate"
        static let sourceBodyFingerprint = "sourceBodyFingerprint"
        static let linkStatus = "linkStatus_"
        static let linkedAt = "linkedAt"
    }

    override static func primaryKey() -> String? {
        return "primary"
    }

    override static func indexedProperties() -> [String] {
        ["owner", "category_", "isRead", "associatedJid", "date"]
    }
    
    @objc dynamic var primary: String = ""
    @objc dynamic var owner: String = ""
    @objc dynamic var jid: String = ""
    @objc dynamic var uniqueId: String = ""
    @objc dynamic var messageId: String = ""
    @objc dynamic var stanzaId: String = ""
    
    @objc dynamic var category_: String = ""
    @objc dynamic var isRead: Bool = true
    @objc dynamic var associatedJid: String? = nil
    @objc dynamic var displayedNick: String? = nil
    @objc dynamic var text: String? = nil
    @objc dynamic var metadata_: String? = nil
    @objc dynamic var date: Date = Date()
    @objc dynamic var notificationType: String? = nil
    @objc dynamic var originalSenderJid: String? = nil
    @objc dynamic var fallbackText: String? = nil
    
    @objc dynamic var shouldShow: Bool = false
    
    static func genPrimary(owner: String, jid: String, uniqueId: String) -> String {
        return [owner, jid, uniqueId].prp()
    }
    
    var category: XMPPNotificationsManager.Category {
        get {
            return XMPPNotificationsManager.Category(rawValue: self.category_) ?? .device
        } set {
            self.category_ = newValue.rawValue
        }
    }
    
    var metadata: [String: Any]? {
        get {
            if let metadata = self.metadata_,
                let data = metadata.data(using: .utf8) {
                do {
                    return try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
                } catch {
                    DDLogDebug("NotificationStorageItem: \(#function). \(error.localizedDescription)")
                }
            }
            return nil
        } set {
            if let value = newValue {
                do {
                    let data = try JSONSerialization.data(withJSONObject: value, options: [])
                    self.metadata_ = String(data: data, encoding: .utf8) ?? ""
                } catch {
                    DDLogDebug("NotificationStorageItem: \(#function). \(error.localizedDescription)")
                }
            } else {
                self.metadata_ = nil
            }
        }
    }

    private func metadataString(forKey key: String) -> String? {
        self.metadata?[key] as? String
    }

    private func metadataDouble(forKey key: String) -> Double? {
        if let value = self.metadata?[key] as? Double {
            return value
        }
        if let value = self.metadata?[key] as? NSNumber {
            return value.doubleValue
        }
        return nil
    }

    private func setMetadataValue(_ value: Any?, forKey key: String) {
        var nextMetadata = self.metadata ?? [:]
        nextMetadata[key] = value
        if nextMetadata.isEmpty {
            self.metadata = nil
        } else {
            self.metadata = nextMetadata
        }
    }

    var sourceConversationType: ClientSynchronizationManager.ConversationType? {
        get {
            guard let rawValue = metadataString(forKey: MetadataKeys.sourceConversationType) else {
                return nil
            }
            return ClientSynchronizationManager.ConversationType(rawValue: rawValue)
        }
        set {
            setMetadataValue(newValue?.rawValue, forKey: MetadataKeys.sourceConversationType)
        }
    }

    var sourceChatJid: String? {
        get { metadataString(forKey: MetadataKeys.sourceChatJid) }
        set { setMetadataValue(newValue, forKey: MetadataKeys.sourceChatJid) }
    }

    var sourceArchivedId: String? {
        get { metadataString(forKey: MetadataKeys.sourceArchivedId) }
        set { setMetadataValue(newValue, forKey: MetadataKeys.sourceArchivedId) }
    }

    var sourceMessageId: String? {
        get { metadataString(forKey: MetadataKeys.sourceMessageId) }
        set { setMetadataValue(newValue, forKey: MetadataKeys.sourceMessageId) }
    }

    var sourceSenderId: String? {
        get { metadataString(forKey: MetadataKeys.sourceSenderId) }
        set { setMetadataValue(newValue, forKey: MetadataKeys.sourceSenderId) }
    }

    var mentionTargetUserId: String? {
        get { metadataString(forKey: MetadataKeys.mentionTargetUserId) }
        set { setMetadataValue(newValue, forKey: MetadataKeys.mentionTargetUserId) }
    }

    fileprivate var hadPersonalMentionReference: Bool {
        get { metadata?[MetadataKeys.personalMentionReference] as? Bool == true }
        set {
            if newValue != hadPersonalMentionReference {
                setMetadataValue(newValue ? true : nil, forKey: MetadataKeys.personalMentionReference)
            }
        }
    }

    var sourceMessageDate: Date? {
        get {
            guard let timestamp = metadataDouble(forKey: MetadataKeys.sourceMessageDate) else {
                return nil
            }
            return Date(timeIntervalSince1970: timestamp)
        }
        set {
            setMetadataValue(newValue?.timeIntervalSince1970, forKey: MetadataKeys.sourceMessageDate)
        }
    }

    var sourceBodyFingerprint: String? {
        get { metadataString(forKey: MetadataKeys.sourceBodyFingerprint) }
        set { setMetadataValue(newValue, forKey: MetadataKeys.sourceBodyFingerprint) }
    }

    var mentionLinkStatus: MentionLinkStatus? {
        get {
            guard let rawValue = metadataString(forKey: MetadataKeys.linkStatus) else {
                return nil
            }
            return MentionLinkStatus(rawValue: rawValue)
        }
        set {
            setMetadataValue(newValue?.rawValue, forKey: MetadataKeys.linkStatus)
        }
    }

    var linkedAt: Date? {
        get {
            guard let timestamp = metadataDouble(forKey: MetadataKeys.linkedAt) else {
                return nil
            }
            return Date(timeIntervalSince1970: timestamp)
        }
        set {
            setMetadataValue(newValue?.timeIntervalSince1970, forKey: MetadataKeys.linkedAt)
        }
    }

    // Metadata keeps legacy rows readable without guessing why they were read.
    var mentionConsumed: Bool { metadata?["mentionConsumed"] as? Bool == true }
    var mentionReadByBoundary: Bool { metadata?["mentionReadByBoundary"] as? Bool == true }

    func markExplicitlyRead() {
        if isMentionNotification {
            var values = metadata ?? [:]
            values["mentionConsumed"] = true
            values.removeValue(forKey: "mentionReadByBoundary")
            metadata = values
        }
        isRead = true
    }

    func applyMentionBoundary(_ read: Bool) {
        guard !mentionConsumed else {
            isRead = true
            return
        }
        if mentionReadByBoundary != read {
            setMetadataValue(read ? true : nil, forKey: "mentionReadByBoundary")
        }
        isRead = read
    }

    func mergeNotificationReadState(_ read: Bool) {
        if mentionConsumed {
            isRead = true
        } else if read && !isRead {
            applyMentionBoundary(true)
        }
    }

    var isMentionNotification: Bool {
        self.category == .mention
    }
}

struct MentionNotificationReconcileResult {
    let linkedMessagePrimaryToMarkRead: String?
}

/// Detached, display-only XEN content. No stanza, contact JID, file URL,
/// link target, nested message or unmasked spoiler crosses this boundary.
struct MentionNotificationPreview: Codable, Equatable {
    struct Run: Codable, Equatable {
        let begin: Int
        let end: Int
        let mention: Bool
        let quote: Bool
        let styles: [String]

        init?(_ ref: ChatAttributedBodyReference, length: Int) {
            guard let range = ref.intersectedRange(renderedUTF16Length: length) else { return nil }
            begin = range.location
            end = NSMaxRange(range)
            mention = ref.kind == .mention
            quote = ref.structure["quote"] != nil
            styles = ["bold", "italic", "underline", "strike"].filter { ref.styles.contains($0) }
            guard mention || quote || !styles.isEmpty else { return nil }
        }
    }

    let owner: String
    let group: String
    let author: String?
    let authorID: String?
    let avatar: String?
    let body: String
    let runs: [Run]
    let attachments: [LastChatAttachmentPreviewKind]
    let hasForward: Bool
    let hasContact: Bool
    let hasLocation: Bool
    let hasSticker: Bool

    // A compact snapshot may have been produced by an older client. Keep
    // its original wire shape and use the truncation mark as a hint only.
    var localTruncation: Bool? = nil
    var isTruncated: Bool { localTruncation ?? (body.hasSuffix("…") && body.utf8.count >= 4000) }

    static func bounded(_ value: String, bytes: Int = 4096) -> String {
        guard value.utf8.count > bytes else { return value }
        var result = ""
        for character in value {
            let next = String(character)
            if result.utf8.count + next.utf8.count + 3 > bytes { break }
            result += next
        }
        return result + "…"
    }

    static func safeAvatar(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 1024, let url = URL(string: value),
              url.scheme?.lowercased() == "https", url.host?.isNotEmpty == true,
              url.user == nil, url.password == nil else { return nil }
        return value
    }

    static func safeFallback(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              !text.lowercased().hasPrefix("xmpp:") else { return nil }
        return bounded(text)
    }

    static func forwarded(_ message: XMPPMessage, owner: String, group: String) -> Self? {
        let refs = SCEReceivePolicy.children(of: message, named: "reference", xmlns: "https://xabber.com/protocol/references")
        let raw = SCEReceivePolicy.children(of: message, named: "body", xmlns: SCEReceivePolicy.client)
            .first?.stringValue ?? ""
        // Never truncate the input before interpreting concealment ranges.
        guard refs.count <= 96, raw.utf8.count <= 65536,
              !((message.children ?? []).contains { $0.localName == "encrypted" }) else { return nil }
        let display = chatListDisplayBody(raw, references: refs, includeMentions: true)
        let text = bounded(display.text)
        let admitted = admittedMessageContentReferences(in: message)
        let kinds = Set(admitted.compactMap(getReferenceType))
        let member = SCEReceivePolicy.children(of: message, named: "x", xmlns: GroupProtocolNamespace.groups)
        let user = member.count == 1 ? try? GroupProtocolCodec.decodeMessageAuthor(member[0]) : nil
        return Self(
            owner: owner, group: group, author: user?.nickname.map { bounded($0, bytes: 256) },
            authorID: user?.id, avatar: safeAvatar(user?.avatar?.url), body: text,
            runs: display.runs.prefix(48).compactMap { Run($0, length: text.utf16.count) },
            attachments: Array(admitted.compactMap { LastChatListSyncPreviewParser.attachmentKind(in: $0) }.prefix(16)),
            hasForward: kinds.contains("forward"), hasContact: kinds.contains("contact"),
            hasLocation: kinds.contains("geoloc"), hasSticker: kinds.contains("sticker")
        )
    }

    static func unavailable(_ message: MessageStorageItem) -> Bool {
        let expiry = message.effectiveAutoDeleteExpiresAt
        return message.isDeleted || message.deleteState != .visible || message.isLocallyHiddenByReport ||
            message.localReportPlaceholderText != nil || (expiry > 0 && expiry <= Date().timeIntervalSince1970)
    }

    static func displayRuns(in message: MessageStorageItem, length: Int) -> [Run] {
        message.references.compactMap { ref -> Run? in
            guard !ref.isLocallyHiddenByReport, [.markup, .mention, .quote].contains(ref.kind) else { return nil }
            return Run(.init(storageReference: ref, mentionColor: nil), length: length)
        }
    }

    static func local(_ message: MessageStorageItem) -> Self {
        let full = message.previewBody
        let text = bounded(full)
        let refs = message.references.filter { !$0.isLocallyHiddenByReport }
        let runs = displayRuns(in: message, length: text.utf16.count)
        let attachments = refs.compactMap {
            LastChatAttachmentPreviewFormatter.kind(referenceKindRaw: $0.kind.rawValue,
                mimeType: $0.mimeType, mediaType: $0.metadata?["media-type"] as? String)
        }
        return Self(
            owner: message.owner, group: message.opponent,
            author: (message.groupchatMetadata?["nickname"] as? String).map { bounded($0, bytes: 256) },
            authorID: message.groupchatAuthorId, avatar: safeAvatar(message.groupchatAuthorAvatarURL),
            body: text, runs: Array(runs.prefix(48)), attachments: Array(attachments.prefix(16)),
            hasForward: !message.inlineForwards.isEmpty || refs.contains { $0.kind == .forward },
            hasContact: refs.contains { $0.kind == .contact }, hasLocation: refs.contains { $0.kind == .geoloc },
            hasSticker: refs.contains { $0.kind == .sticker }, localTruncation: full.utf8.count > 4096
        )
    }

    var dictionary: [String: Any]? {
        guard let data = try? JSONEncoder().encode(self), data.count <= 16384 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func stored(in notification: NotificationStorageItem) -> Self? {
        guard let data = notification.metadata?["mentionPreview"] as? [String: Any],
              let encoded = try? JSONSerialization.data(withJSONObject: data), encoded.count <= 16384,
              let value = try? JSONDecoder().decode(Self.self, from: encoded),
              value.owner == notification.owner, value.group == notification.sourceChatJid,
              value.authorID == notification.sourceSenderId else { return nil }
        return value
    }
}

enum MentionNotificationSync {

    static func normalizedBodyFingerprint(_ body: String?) -> String? {
        guard let body = body?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              body.isNotEmpty else {
            return nil
        }
        return body.lowercased()
    }

    static func currentGroupMemberId(owner: String, groupchatJid: String, in realm: Realm) -> String? {
        realm.object(
            ofType: GroupSelfMembershipStorageItem.self,
            forPrimaryKey: GroupStorageKey.groupPrimary(
                owner: owner,
                groupJID: groupchatJid
            )
        )?.memberID
    }

    static func unreadMentionNotificationPrimaries(
        owner: String,
        groupchatJid: String,
        matchingMessagePrimary: String,
        in realm: Realm
    ) -> Set<String> {
        guard matchingMessagePrimary.isNotEmpty,
              let message = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: matchingMessagePrimary),
              message.owner == owner, message.opponent == groupchatJid, message.conversationType == .group,
              !message.isDeleted, !message.outgoing else { return [] }

        // Resolve the visible row once. An unread page can contain hundreds of
        // notifications, including several wrappers for the same source.
        let group = ClientSynchronizationManager.ConversationType.group.rawValue
        let messages = realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND opponent == %@ AND conversationType_ == %@", owner, groupchatJid, group)
        let stanzaID = message.archivedId
        let originID = message.messageId
        let uniqueStanza = stanzaID.isNotEmpty && messages.filter("archivedId == %@", stanzaID).count == 1
        let uniqueOrigin = originID.isNotEmpty && messages.filter("messageId == %@", originID).count == 1
        guard uniqueStanza || uniqueOrigin else { return [] }

        let author = message.groupchatAuthorId
        let unread = realm.objects(NotificationStorageItem.self)
            .filter("owner == %@ AND category_ == %@ AND isRead == false AND (associatedJid == %@ OR associatedJid == nil)",
                    owner, XMPPNotificationsManager.Category.mention.rawValue, groupchatJid)
        var matches: Set<String> = []
        for notification in unread {
            guard let metadata = notification.metadata,
                  metadata["sourceChatJid"] as? String == groupchatJid,
                  (metadata["sourceConversationType_"] as? String ?? group) == group else { continue }
            let status = metadata["linkStatus_"] as? String
            guard status != NotificationStorageItem.MentionLinkStatus.missing.rawValue,
                  status != NotificationStorageItem.MentionLinkStatus.invalidated.rawValue else { continue }
            if let id = metadata["sourceArchivedId"] as? String, id.isNotEmpty {
                guard uniqueStanza, id == stanzaID else { continue }
            } else {
                guard uniqueOrigin, metadata["sourceMessageId"] as? String == originID else { continue }
                if let sender = metadata["sourceSenderId"] as? String, let author, sender != author { continue }
            }
            matches.insert(notification.primary)
        }
        return matches
    }

    // The XEN pointer identifies a stanza in the group. It is neither the
    // notification's own ID nor a MAM result cursor.
    private static func mentionPointer(_ element: DDXMLElement, group: String) -> String? {
        guard element.uri == "https://xabber.com/protocol/markup",
              !(element.children ?? []).contains(where: { $0 is DDXMLElement }),
              let uri = element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              uri.hasPrefix("xmpp:") else { return nil }
        let components = String(uri.dropFirst(5)).components(separatedBy: "?id=")
        guard components.count == 2,
              let jid = XMPPJID(string: components[0]), jid.full == group,
              components[1].isNotEmpty, components[1].utf8.count <= 1024,
              !components[1].contains(where: { $0.isWhitespace || "?;&#".contains($0) }),
              components[1].rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return components[1]
    }

    static func mentionMetadata(
        from notification: DDXMLElement,
        envelope: XMPPMessage,
        owner: String
    ) -> [String: Any]? {
        let addressNS = "http://jabber.org/protocol/address"
        let senders = SCEReceivePolicy.children(of: envelope, named: "addresses", xmlns: addressNS)
            .flatMap { SCEReceivePolicy.children(of: $0, named: "address", xmlns: addressNS) }
            .filter { $0.attributeStringValue(forName: "type") == "ofrom" }
        guard senders.count == 1, let raw = senders[0].attributeStringValue(forName: "jid"),
              let group = XMPPJID(string: raw), group.user != nil, group.resource == nil else { return nil }
        let children = (notification.children ?? []).compactMap { $0 as? DDXMLElement }
        let pointers = children.filter { $0.localName == "mention" }
        let copies = children.filter { $0.localName == "forwarded" }
        guard pointers.count <= 1, copies.count <= 1 else { return nil }

        var sourceID: String?
        if let pointer = pointers.first {
            // Legacy XEN carried a human-readable label in its own namespace.
            // That label never supplies identity, even when it resembles a URI.
            if pointer.uri != XMPPNotificationsManager.xmlns {
                guard let id = mentionPointer(pointer, group: group.bare) else { return nil }
                sourceID = id
            }
        }

        var metadata: [String: Any] = [
            "sourceConversationType_": ClientSynchronizationManager.ConversationType.group.rawValue,
            "sourceChatJid": group.bare,
            "linkStatus_": NotificationStorageItem.MentionLinkStatus.pending.rawValue
        ]
        if let copy = copies.first {
            let messages = SCEReceivePolicy.children(of: copy, named: "message", xmlns: SCEReceivePolicy.client)
            guard copy.uri == "urn:xmpp:forward:0", messages.count == 1 else { return nil }
            let forwarded = XMPPMessage(from: messages[0])
            guard forwarded.from?.bare == group.bare,
                  forwarded.to == nil || forwarded.to?.bare == owner else { return nil }
            let stanzaIDs = SCEReceivePolicy.children(of: forwarded, named: "stanza-id", xmlns: "urn:xmpp:sid:0")
            if !stanzaIDs.isEmpty {
                guard let target = RewriteV3.target(in: forwarded, by: group.bare),
                      sourceID == nil || sourceID == target.id else { return nil }
                sourceID = target.id
            }
            let origin = getOriginOrMessageId(forwarded)
            if origin.isNotEmpty { metadata["sourceMessageId"] = origin }
            let authors = SCEReceivePolicy.children(of: forwarded, named: "x", xmlns: GroupProtocolNamespace.groups)
            if !authors.isEmpty {
                guard authors.count == 1, let author = groupchatUserElement(from: forwarded)?
                    .attributeStringValue(forName: "id"), !author.isEmpty else { return nil }
                metadata["sourceSenderId"] = author
            }
            let date = forwarded.element(forName: "time", xmlns: "https://xabber.com/protocol/delivery")?
                .attributeStringValue(forName: "stamp")?.xmppDate
                ?? forwarded.element(forName: "delay", xmlns: "urn:xmpp:delay")?
                    .attributeStringValue(forName: "stamp")?.xmppDate
            metadata["sourceMessageDate"] = date?.timeIntervalSince1970
            let timer = forwarded.element(forName: "ephemeral", xmlns: "urn:xmpp:ephemeral:0")?
                .attributeDoubleValue(forName: "timer") ?? 0
            if timer > 0, let date, timer.isFinite {
                metadata["mentionExpiresAt"] = date.timeIntervalSince1970 + timer
            }
            if timer == 0 || (metadata["mentionExpiresAt"] as? Double ?? 0) > Date().timeIntervalSince1970,
               let preview = MentionNotificationPreview.forwarded(forwarded, owner: owner, group: group.bare),
               let value = preview.dictionary {
                metadata["mentionPreview"] = value
                metadata["sourceBodyFingerprint"] = normalizedBodyFingerprint(preview.body)
            }
        }
        guard sourceID != nil || metadata["sourceMessageId"] != nil else { return nil }
        metadata["sourceArchivedId"] = sourceID
        if let realm = try? WRealm.safe(),
           let memberID = currentGroupMemberId(owner: owner, groupchatJid: group.bare, in: realm),
           memberID.isNotEmpty {
            metadata["mentionTargetUserId"] = memberID
        }
        return metadata
    }

    static func existingMentionNotification(
        owner: String,
        metadata: [String: Any]?,
        in realm: Realm
    ) -> NotificationStorageItem? {
        guard let metadata, let group = metadata["sourceChatJid"] as? String, group.isNotEmpty else { return nil }
        let stanzaID = metadata["sourceArchivedId"] as? String
        let originID = metadata["sourceMessageId"] as? String
        let senderID = metadata["sourceSenderId"] as? String
        let notifications = realm.objects(NotificationStorageItem.self)
            .filter("owner == %@ AND category_ == %@ AND (associatedJid == %@ OR associatedJid == nil)",
                    owner, XMPPNotificationsManager.Category.mention.rawValue, group)
        var fallback: NotificationStorageItem?
        var ambiguous = false
        for row in notifications {
            guard row.sourceChatJid == group, (row.sourceConversationType ?? .group) == .group else { continue }
            if let stanzaID, stanzaID.isNotEmpty, let existing = row.sourceArchivedId, existing.isNotEmpty {
                if existing == stanzaID { return row }
                continue
            }
            // An origin ID belongs to an author. Names, bodies and timestamps
            // cannot prove that two different group messages are the same.
            if let originID, originID.isNotEmpty, row.sourceMessageId == originID,
               let senderID, senderID.isNotEmpty, row.sourceSenderId == senderID {
                if fallback != nil { ambiguous = true }
                fallback = row
            }
        }
        return ambiguous ? nil : fallback
    }

    static func matchingMessage(
        owner: String,
        sourceChatJid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        sourceArchivedId: String?,
        sourceMessageId: String?,
        sourceMessageDate: Date?,
        sourceSenderId: String?,
        sourceBodyFingerprint: String?,
        in realm: Realm
    ) -> MessageStorageItem? {
        if let sourceArchivedId,
           sourceArchivedId.isNotEmpty {
            let matches = realm.objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND archivedId == %@",
                    owner,
                    sourceChatJid,
                    conversationType.rawValue,
                    sourceArchivedId
                )
                .toArray()
            return matches.count == 1 ? matches.first : nil
        }

        if let sourceMessageId,
           sourceMessageId.isNotEmpty {
            let matches = realm.objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND messageId == %@",
                    owner,
                    sourceChatJid,
                    conversationType.rawValue,
                    sourceMessageId
                )
                .toArray()
            guard matches.count == 1, let match = matches.first else { return nil }
            if let sourceSenderId, let author = match.groupchatAuthorId, sourceSenderId != author { return nil }
            return match
        }

        guard let sourceMessageDate, let sourceSenderId, sourceSenderId.isNotEmpty,
              let sourceBodyFingerprint, sourceBodyFingerprint.isNotEmpty else { return nil }
        let candidates = realm.objects(MessageStorageItem.self)
            .filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND archivedId == '' AND messageId == ''",
                owner,
                sourceChatJid,
                conversationType.rawValue
            )
            .toArray()

        let filteredByDate = candidates.filter { candidate in
            abs(candidate.date.timeIntervalSince1970 - sourceMessageDate.timeIntervalSince1970) < 1
        }

        let filteredByFingerprint = filteredByDate.filter { candidate in
            candidate.groupchatAuthorId == sourceSenderId && normalizedBodyFingerprint(candidate.body) == sourceBodyFingerprint
        }

        return filteredByFingerprint.count == 1 ? filteredByFingerprint.first : nil
    }

    static func matchingMessage(
        for notification: NotificationStorageItem,
        in realm: Realm
    ) -> MessageStorageItem? {
        guard notification.isMentionNotification,
              let sourceChatJid = notification.sourceChatJid,
              sourceChatJid.isNotEmpty else {
            return nil
        }

        let conversationType = notification.sourceConversationType ?? .group
        guard conversationType == .group,
              notification.sourceArchivedId?.isNotEmpty == true || notification.sourceMessageId?.isNotEmpty == true else {
            return nil
        }

        return matchingMessage(
            owner: notification.owner,
            sourceChatJid: sourceChatJid,
            conversationType: conversationType,
            sourceArchivedId: notification.sourceArchivedId,
            sourceMessageId: notification.sourceMessageId,
            sourceMessageDate: notification.sourceMessageDate,
            sourceSenderId: notification.sourceSenderId,
            sourceBodyFingerprint: notification.sourceBodyFingerprint,
            in: realm
        )
    }

    static func groupchatJidForLastChatMentionState(
        from notification: NotificationStorageItem
    ) -> String? {
        guard notification.isMentionNotification,
              (notification.sourceConversationType ?? .group) == .group,
              let sourceChatJid = notification.sourceChatJid,
              sourceChatJid.isNotEmpty else {
            return nil
        }

        return sourceChatJid
    }

    struct UnreadTarget {
        let stanzaID: String?
        let originID: String?
    }

    /// The list hint, the count and navigation must agree on eligibility.
    /// Decode the JSON once per candidate, even for long notification archives.
    static func unreadTarget(
        _ row: NotificationStorageItem, group: String, currentMemberID: String?
    ) -> UnreadTarget? {
        guard row.isMentionNotification, !row.isRead,
              let data = row.metadata, data["sourceChatJid"] as? String == group,
              data["mentionConsumed"] as? Bool != true else { return nil }
        if let type = data["sourceConversationType_"] as? String,
           type != ClientSynchronizationManager.ConversationType.group.rawValue { return nil }
        if let status = data["linkStatus_"] as? String,
           status == NotificationStorageItem.MentionLinkStatus.invalidated.rawValue ||
           status == NotificationStorageItem.MentionLinkStatus.missing.rawValue { return nil }
        let recipient = data["mentionTargetUserId"] as? String ?? currentMemberID
        if let author = data["sourceSenderId"] as? String, !author.isEmpty, author == recipient { return nil }
        let stanzaID = (data["sourceArchivedId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let originID = (data["sourceMessageId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard stanzaID != nil || originID != nil else { return nil }
        return UnreadTarget(stanzaID: stanzaID, originID: originID)
    }

    private static func newestUnreadMentionArchivedId(
        owner: String,
        groupchatJid: String,
        in realm: Realm
    ) -> String? {
        let rows = realm.objects(NotificationStorageItem.self)
            .filter(
                "owner == %@ AND category_ == %@ AND isRead == false AND shouldShow == true AND (associatedJid == %@ OR associatedJid == nil)",
                owner, XMPPNotificationsManager.Category.mention.rawValue, groupchatJid
            )
            .sorted(by: [SortDescriptor(keyPath: "date", ascending: false),
                         SortDescriptor(keyPath: "primary", ascending: false)])
        let member = currentGroupMemberId(owner: owner, groupchatJid: groupchatJid, in: realm)
        for row in rows {
            if let id = unreadTarget(row, group: groupchatJid, currentMemberID: member)?.stanzaID {
                return id
            }
        }
        return nil
    }

    static func refreshLastChatMentionId(
        owner: String,
        groupchatJid: String,
        in realm: Realm
    ) {
        guard groupchatJid.isNotEmpty,
              let chat = realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: groupchatJid,
                    owner: owner,
                    conversationType: .group
                )
              ) else {
            return
        }

        chat.mentionId = newestUnreadMentionArchivedId(
            owner: owner,
            groupchatJid: groupchatJid,
            in: realm
        )
    }

    static func refreshLastChatMentionIds(
        owner: String,
        groupchatJids: Set<String>? = nil,
        in realm: Realm
    ) {
        let targetGroupchatJids: Set<String>
        if let groupchatJids, groupchatJids.isNotEmpty {
            targetGroupchatJids = Set(groupchatJids.filter { $0.isNotEmpty })
        } else {
            targetGroupchatJids = Set(
                realm.objects(LastChatsStorageItem.self)
                    .filter(
                        "owner == %@ AND conversationType_ == %@",
                        owner,
                        ClientSynchronizationManager.ConversationType.group.rawValue
                    )
                    .toArray()
                    .compactMap { $0.jid.isNotEmpty ? $0.jid : nil }
            )
        }

        targetGroupchatJids.forEach {
            refreshLastChatMentionId(owner: owner, groupchatJid: $0, in: realm)
        }
    }

    private enum RecipientEvidence {
        case addressed, personalReference, removedByEdit, unknown
    }

    private static func recipientEvidence(
        _ message: MessageStorageItem, notification: NotificationStorageItem
    ) -> RecipientEvidence {
        // The group may strip <mentions/> before distributing a message.
        // A missing personal decoration alone cannot disprove the XEN.
        if message.groupMentionIntent == .all { return .addressed }
        guard let target = notification.mentionTargetUserId, target.isNotEmpty else { return .unknown }
        switch message.groupMentionIntent {
        case .members(let ids):
            if ids.contains(target) { return .addressed }
            return message.editDate == nil ? .unknown : .removedByEdit
        case .invalid:
            return .unknown
        default:
            break
        }
        let references = message.references.filter { reference in
            reference.kind == .mention &&
                ((reference.metadata?["groupchatJid"] as? String) ?? message.opponent) == message.opponent
        }
        if references.contains(where: { ($0.metadata?["memberId"] as? String) == target }) {
            return .personalReference
        }
        // A group link is a presentation hint, not proof of a mass send.
        if references.contains(where: {
            (($0.metadata?["uri"] as? String) ?? $0.url) == "xmpp:\(message.opponent)?members"
        }) { return .unknown }
        // A server can strip the group recipient list, including "all".
        // Only a previously observed personal decoration can disappear here.
        if message.editDate != nil, message.groupMentionIntent == .absent,
           notification.hadPersonalMentionReference {
            return .removedByEdit
        }
        return .unknown
    }

    private static func hide(
        _ notification: NotificationStorageItem, as status: NotificationStorageItem.MentionLinkStatus
    ) {
        MentionNotificationCopies.shared.remove(primary: notification.primary)
        notification.isRead = true
        notification.shouldShow = false
        notification.text = nil
        notification.fallbackText = nil
        notification.displayedNick = nil
        var metadata = notification.metadata ?? [:]
        for key in ["mentionPreview", "mentionLocalSource", "mentionEditedAt", "sourceBodyFingerprint", "mentionExpiresAt"] {
            metadata.removeValue(forKey: key)
        }
        notification.metadata = metadata
        notification.mentionLinkStatus = status
        notification.linkedAt = notification.linkedAt ?? Date()
    }

    @discardableResult
    static func reconcile(
        notification: NotificationStorageItem,
        in realm: Realm
    ) -> MentionNotificationReconcileResult {
        let noRead = MentionNotificationReconcileResult(linkedMessagePrimaryToMarkRead: nil)
        guard notification.isMentionNotification else { return noRead }
        if let status = notification.mentionLinkStatus, status == .missing || status == .invalidated {
            if notification.shouldShow || !notification.isRead || notification.text != nil ||
                notification.fallbackText != nil || notification.sourceBodyFingerprint != nil ||
                notification.metadata?["mentionPreview"] != nil {
                hide(notification, as: status)
            }
            return noRead
        }
        if let expiry = notification.metadata?["mentionExpiresAt"] as? Double,
           expiry <= Date().timeIntervalSince1970 {
            hide(notification, as: .missing)
            return noRead
        }
        if let group = groupchatJidForLastChatMentionState(from: notification) {
            let key = ArchiveConversationKey(owner: notification.owner, jid: group, conversationType: .group)
            let retracted = notification.sourceArchivedId.map {
                !$0.isEmpty && MessageDeleteManager.isRetractedGroupMessage(
                    owner: notification.owner, group: group, stanzaID: $0, in: realm
                )
            } ?? false
            if retracted || MessageDeleteManager.isHiddenByLocalClear(
                key, archivedAt: notification.sourceMessageDate ?? notification.date, in: realm
            ) {
                hide(notification, as: .missing)
                return noRead
            }
        }
        guard let message = matchingMessage(for: notification, in: realm) else {
            if notification.mentionLinkStatus != .pending { notification.mentionLinkStatus = .pending }
            return noRead
        }
        if MentionNotificationPreview.unavailable(message) {
            hide(notification, as: .missing)
            return noRead
        }

        MentionNotificationCopies.shared.remove(primary: notification.primary)
        // After the original materializes it is the only content authority.
        // A replay cannot restore a previous revision after eviction or hiding.
        let fingerprint = normalizedBodyFingerprint(MentionNotificationPreview.bounded(message.previewBody))
        var metadata = notification.metadata ?? [:]
        if metadata["mentionLocalSource"] as? String != message.primary ||
            metadata["mentionEditedAt"] as? Double != message.editDate?.timeIntervalSince1970 ||
            metadata["sourceBodyFingerprint"] as? String != fingerprint || metadata["mentionPreview"] != nil {
            metadata.removeValue(forKey: "mentionPreview")
            metadata["mentionLocalSource"] = message.primary
            metadata["mentionEditedAt"] = message.editDate?.timeIntervalSince1970
            metadata["sourceBodyFingerprint"] = fingerprint
            notification.metadata = metadata
            notification.text = nil
            notification.fallbackText = nil
        }

        // A later group page can prove position even if the server stripped
        // the recipient markup. Only reconsider reads inferred from XEN.
        if notification.mentionReadByBoundary, !notification.mentionConsumed,
           MentionGroupReadBoundary(owner: notification.owner, group: message.opponent, in: realm)
            .precedes(message) {
            notification.applyMentionBoundary(false)
        }

        if notification.mentionTargetUserId == nil,
           let currentMemberId = currentGroupMemberId(owner: message.owner, groupchatJid: message.opponent, in: realm) {
            notification.mentionTargetUserId = currentMemberId
        }
        switch recipientEvidence(message, notification: notification) {
        case .unknown:
            notification.mentionLinkStatus = .pending
            notification.linkedAt = nil
            return noRead
        case .removedByEdit:
            hide(notification, as: .invalidated)
            return noRead
        case .addressed:
            notification.hadPersonalMentionReference = false
        case .personalReference:
            notification.hadPersonalMentionReference = true
        }

        if notification.sourceConversationType == nil {
            notification.sourceConversationType = message.conversationType
        }
        if notification.sourceChatJid == nil || notification.sourceChatJid?.isEmpty == true {
            notification.sourceChatJid = message.opponent
        }
        if notification.sourceArchivedId == nil || notification.sourceArchivedId?.isEmpty == true {
            notification.sourceArchivedId = message.archivedId
        }
        if notification.sourceMessageId == nil || notification.sourceMessageId?.isEmpty == true {
            notification.sourceMessageId = message.messageId
        }
        if notification.sourceSenderId == nil || notification.sourceSenderId?.isEmpty == true {
            notification.sourceSenderId = message.groupchatAuthorId
        }
        if notification.sourceMessageDate == nil {
            notification.sourceMessageDate = message.date
        }
        notification.associatedJid = notification.sourceChatJid ?? notification.associatedJid
        notification.linkedAt = notification.linkedAt ?? Date()
        notification.mentionLinkStatus = .resolved

        let linkedMessagePrimaryToMarkRead = notification.isRead && !notification.mentionReadByBoundary
            && !message.isRead && !message.outgoing
            ? message.primary
            : nil

        return MentionNotificationReconcileResult(linkedMessagePrimaryToMarkRead: linkedMessagePrimaryToMarkRead)
    }

    static func reconcileMentionNotifications(
        for owner: String,
        chats: Set<String>? = nil,
        in realm: Realm
    ) -> Set<String> {
        let notifications = realm.objects(NotificationStorageItem.self)
            .filter("owner == %@ AND category_ == %@", owner, XMPPNotificationsManager.Category.mention.rawValue)
            .toArray()
            .filter {
                guard let chats, chats.isNotEmpty else {
                    return true
                }
                guard let sourceChatJid = $0.sourceChatJid else {
                    return false
                }
                return chats.contains(sourceChatJid)
            }

        var messagePrimariesToMarkRead: Set<String> = []
        notifications.forEach { notification in
            let result = reconcile(notification: notification, in: realm)
            if let messagePrimary = result.linkedMessagePrimaryToMarkRead,
               messagePrimary.isNotEmpty {
                messagePrimariesToMarkRead.insert(messagePrimary)
            }
        }

        refreshLastChatMentionIds(owner: owner, groupchatJids: chats, in: realm)

        return messagePrimariesToMarkRead
    }
}
