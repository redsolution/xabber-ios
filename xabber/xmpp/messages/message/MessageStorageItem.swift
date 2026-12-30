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
import XMPPFramework
import RealmSwift
//import RxSwift
import UIKit
import MaterialComponents.MDCPalettes
import CryptoSwift
import CryptoKit

enum GroupMessageMentionIntent: Equatable, Sendable {
    case absent
    case members([String])
    case all
    case invalid
}

enum GroupMessageMentionsCodec {
    private static let groupsNamespace = "https://xabber.com/protocol/groups"

    /// A persisted role describes what was selected, not the current permission.
    /// Consult the same account's live group projection again at each send boundary.
    static func canSubmit(_ intent: GroupMessageMentionIntent?, role: GroupMemberRole?,
                          owner: String, groupJID: String, type: ClientSynchronizationManager.ConversationType,
                          in realm: Realm) -> Bool {
        guard intent == .all else { return intent != .invalid }
        guard type == .group, role == .admin || role == .owner,
              let group = try? GroupRepository(realm: realm).projection(owner: owner, groupJID: groupJID),
              group.state.isActive, !group.state.isDeleted, group.capabilities.sendMessages,
              group.state.snapshot.parentJID?.isEmpty != false, let selfID = group.selfMemberID,
              let current = group.state.members.first(where: { $0.id == selfID })?.role else { return false }
        return current == .admin || current == .owner
    }

    static func decode(from message: DDXMLElement) -> GroupMessageMentionIntent {
        let namedContainers = directChildren(of: message).filter { $0.name == "mentions" }
        let containers = namedContainers.filter { effectiveNamespace(of: $0) == groupsNamespace }
        guard namedContainers.count == containers.count else { return .invalid }
        guard !containers.isEmpty else { return .absent }
        guard message.attributeStringValue(forName: "type") == "chat",
              containers.count == 1,
              let mentions = containers.first,
              (mentions.attributes ?? []).isEmpty,
              normalizedText(mentions.stringValue) == nil else {
            return .invalid
        }

        let users = directChildren(of: mentions)
        guard users.allSatisfy({
            $0.name == "user" && effectiveNamespace(of: $0) == groupsNamespace
        }) else {
            return .invalid
        }
        if users.isEmpty {
            return .all
        }

        var memberIDs: [String] = []
        var seenMemberIDs: Set<String> = []
        for user in users {
            let attributes = user.attributes ?? []
            guard attributes.count == 1,
                  attributes.first?.name == "id",
                  directChildren(of: user).isEmpty,
                  normalizedText(user.stringValue) == nil,
                  let memberID = canonicalMemberID(user.attributeStringValue(forName: "id")),
                  seenMemberIDs.insert(memberID).inserted else {
                return .invalid
            }
            memberIDs.append(memberID)
        }
        return .members(memberIDs)
    }

    static func encode(
        _ intent: GroupMessageMentionIntent,
        capabilityGranted _: Bool,
        senderRole: GroupMemberRole?
    ) -> DDXMLElement? {
        switch intent {
        case .absent, .invalid:
            return nil
        case .all:
            guard senderRole == .admin || senderRole == .owner else {
                return nil
            }
            return DDXMLElement(name: "mentions", xmlns: groupsNamespace)
        case let .members(rawMemberIDs):
            var memberIDs: [String] = []
            var seenMemberIDs: Set<String> = []
            for rawMemberID in rawMemberIDs {
                guard let memberID = canonicalMemberID(rawMemberID) else { return nil }
                if seenMemberIDs.insert(memberID).inserted {
                    memberIDs.append(memberID)
                }
            }
            guard !memberIDs.isEmpty else { return nil }

            let mentions = DDXMLElement(name: "mentions", xmlns: groupsNamespace)
            memberIDs.forEach { memberID in
                let user = DDXMLElement(name: "user")
                user.addAttribute(withName: "id", stringValue: memberID)
                mentions.addChild(user)
            }
            return mentions
        }
    }

    static func storageValue(for intent: GroupMessageMentionIntent?) -> String? {
        guard let intent else { return nil }
        switch intent {
        case .absent:
            return "absent"
        case .all:
            return "all"
        case .invalid:
            return "invalid"
        case let .members(memberIDs):
            guard let data = try? JSONSerialization.data(withJSONObject: memberIDs),
                  let json = String(data: data, encoding: .utf8) else {
                return "invalid"
            }
            return "members:\(json)"
        }
    }

    static func intent(fromStorageValue value: String?) -> GroupMessageMentionIntent? {
        guard let value else { return nil }
        switch value {
        case "absent":
            return .absent
        case "all":
            return .all
        case "invalid":
            return .invalid
        default:
            let prefix = "members:"
            guard value.hasPrefix(prefix),
                  let data = String(value.dropFirst(prefix.count)).data(using: .utf8),
                  let memberIDs = try? JSONSerialization.jsonObject(with: data) as? [String] else {
                return .invalid
            }
            return .members(memberIDs)
        }
    }

    static func memberIDs<S: Sequence>(from references: S) -> [String]
    where S.Element == MessageReferenceStorageItem {
        var memberIDs: [String] = []
        var seenMemberIDs: Set<String> = []
        for reference in references where reference.kind == .mention {
            guard let memberID = memberID(from: reference),
                  seenMemberIDs.insert(memberID).inserted else {
                continue
            }
            memberIDs.append(memberID)
        }
        return memberIDs
    }

    static func memberID(from reference: MessageReferenceStorageItem) -> String? {
        let uri = reference.metadata?["uri"] as? String ?? reference.url
        let uriMemberID: String?
        if let uri {
            guard let canonicalURIValue = canonicalMentionMemberID(from: uri) else { return nil }
            uriMemberID = canonicalURIValue
        } else {
            uriMemberID = nil
        }
        if let rawMemberID = reference.metadata?["memberId"] as? String {
            guard let memberID = canonicalMemberID(rawMemberID) else { return nil }
            guard uriMemberID == nil || uriMemberID == memberID else { return nil }
            return memberID
        }
        return uriMemberID
    }

    static func canonicalMentionMemberID(from uri: String) -> String? {
        guard uri.hasPrefix("xmpp:") else { return nil }
        let addressAndQuery = uri.dropFirst("xmpp:".count)
        let parts = addressAndQuery.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let groupJID = parts.first.map(String.init) ?? ""
        guard parts.count == 2,
              !groupJID.isEmpty,
              !groupJID.contains(where: { $0.isWhitespace }),
              let parsedGroupJID = XMPPJID(string: groupJID),
              parsedGroupJID.resource == nil,
              parsedGroupJID.bare == groupJID else {
            return nil
        }
        let queryParts = parts[1].split(separator: ";", omittingEmptySubsequences: false)
        guard queryParts.count == 2,
              queryParts[0] == "members",
              queryParts[1].hasPrefix("id=") else {
            return nil
        }
        let memberID = String(queryParts[1].dropFirst("id=".count))
        guard !memberID.contains("&"),
              !memberID.contains("#") else {
            return nil
        }
        return canonicalMemberID(memberID)
    }

    private static func canonicalMemberID(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == rawValue,
              !rawValue.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        return rawValue
    }

    private static func normalizedText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func directChildren(of element: DDXMLElement) -> [DDXMLElement] {
        element.children?.compactMap { $0 as? DDXMLElement } ?? []
    }

    private static func effectiveNamespace(of element: DDXMLElement) -> String? {
        var current: DDXMLElement? = element
        while let candidate = current {
            if let namespace = candidate.xmlns() {
                return namespace
            }
            current = candidate.parent as? DDXMLElement
        }
        return nil
    }
}

struct MessageHistoryOrderKey: Comparable, Equatable {
    let date: Date
    let cursorId: String
    let messageId: String
    let primary: String

    init(primary: String, archivedId: String?, messageId: String?, date: Date) {
        self.date = date
        self.cursorId = Self.normalized(archivedId) ?? Self.normalized(messageId) ?? primary
        self.messageId = Self.normalized(messageId) ?? ""
        self.primary = primary
    }

    init(message: MessageStorageItem) {
        self.init(
            primary: message.primary,
            archivedId: message.mamArchiveCursorID,
            messageId: message.messageId,
            date: message.date
        )
    }

    static func < (lhs: MessageHistoryOrderKey, rhs: MessageHistoryOrderKey) -> Bool {
        // This is only the deterministic local cache order. Verified MAM
        // windows use their server page ledger, never the spelling of a UID.
        MessageHistoryPositionComponents.make(primary: lhs.primary, archivedId: nil,
            messageId: lhs.messageId, date: lhs.date)
            < MessageHistoryPositionComponents.make(primary: rhs.primary, archivedId: nil,
                messageId: rhs.messageId, date: rhs.date)
    }

    static func == (lhs: MessageHistoryOrderKey, rhs: MessageHistoryOrderKey) -> Bool {
        MessageHistoryPositionComponents.make(primary: lhs.primary, archivedId: nil,
            messageId: lhs.messageId, date: lhs.date)
            == MessageHistoryPositionComponents.make(primary: rhs.primary, archivedId: nil,
                messageId: rhs.messageId, date: rhs.date)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value, value.isNotEmpty else { return nil }
        return value
    }
}

struct MessageHistoryPositionComponents: Comparable, Equatable {
    let ordinal: Int64
    let kind: Int
    let high: Int64
    let low: Int64
    let discriminator: Int64

    static func make(
        primary: String,
        archivedId: String?,
        messageId: String?,
        date: Date
    ) -> MessageHistoryPositionComponents {
        // A local primary is stable when an archive replay adds/replaces its
        // opaque MAM token. No part of that token supplies chronology.
        let identity = primary.isNotEmpty ? primary : (messageId ?? "")
        let discriminator = stableDiscriminator(identity)
        return MessageHistoryPositionComponents(
            ordinal: chronologicalOrdinal(date: date, tie: 0),
            kind: 0,
            high: localIdentityChunk(Array(identity.utf8), offset: 0),
            low: localIdentityChunk(Array(identity.utf8), offset: 7),
            discriminator: discriminator
        )
    }

    static func < (lhs: MessageHistoryPositionComponents, rhs: MessageHistoryPositionComponents) -> Bool {
        if lhs.ordinal != rhs.ordinal { return lhs.ordinal < rhs.ordinal }
        if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
        if lhs.high != rhs.high { return lhs.high < rhs.high }
        if lhs.low != rhs.low { return lhs.low < rhs.low }
        return lhs.discriminator < rhs.discriminator
    }

    private static func localIdentityChunk(_ bytes: [UInt8], offset: Int) -> Int64 {
        var value: UInt64 = 0
        for index in 0..<7 {
            value <<= 8
            if offset + index < bytes.count { value |= UInt64(bytes[offset + index]) }
        }
        return Int64(value)
    }

    private static func stableDiscriminator(_ identity: String) -> Int64 {
        let digest = CryptoKit.SHA256.hash(data: Data(identity.utf8))
        var value: UInt64 = 0
        for byte in digest.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        return Int64(value & UInt64(Int64.max))
    }

    private static func chronologicalOrdinal(date: Date, tie: Int64) -> Int64 {
        let millisecondsSinceUnixEpoch = Int64((date.timeIntervalSince1970 * 1_000).rounded(.towardZero))
        let millisecondsAtReferenceEpoch: Int64 = 946_684_800_000
        let timeComponent = millisecondsSinceUnixEpoch - millisecondsAtReferenceEpoch
        let scale: Int64 = 1_048_576
        let tieRange: Int64 = 1_000_000
        let (scaled, overflow) = timeComponent.multipliedReportingOverflow(by: scale)
        guard !overflow else {
            return timeComponent >= 0 ? Int64.max - tieRange + tie : Int64.min + tie
        }
        return scaled + tie
    }
}

final class ChatLocalHistoryIndexStorageItem: Object {
    static let currentVersion = 1

    override static func primaryKey() -> String? { "primary" }
    override static func indexedProperties() -> [String] {
        ["owner", "jid", "conversationType_"]
    }

    @objc dynamic var primary: String = ""
    @objc dynamic var owner: String = ""
    @objc dynamic var jid: String = ""
    @objc dynamic var conversationType_: String = ClientSynchronizationManager.ConversationType.regular.rawValue
    @objc dynamic var oldestMessagePrimary: String? = nil
    @objc dynamic var newestMessagePrimary: String? = nil
    @objc dynamic var indexedVisibleCount: Int = 0
    @objc dynamic var version: Int = 0

    static func genPrimary(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType
    ) -> String {
        ["chat-local-history-index", owner, jid, conversationType.rawValue].prp()
    }
}

/// A protocol-defined self-destruct timer change carried by the existing
/// `ephemeral-timer` system-message reference metadata.
///
/// New messages retain a stable English body for older clients and wire-level
/// fallback. User-visible copy is resolved from the semantic timer value so
/// changing the in-app language also updates history.
enum EphemeralTimerSystemEvent: Equatable {
    static let metadataKey = "ephemeral-timer"

    case disabled
    case enabled(seconds: Int)

    init(timerValue: ChatMarkersManager.BurnMessagesTimerValues) {
        if timerValue == .off {
            self = .disabled
        } else {
            self = .enabled(seconds: timerValue.rawValue)
        }
    }

    init?(timerSeconds: Int) {
        guard let timerValue = ChatMarkersManager.BurnMessagesTimerValues(rawValue: timerSeconds) else {
            return nil
        }
        self.init(timerValue: timerValue)
    }

    /// Stable body used for local persistence and XMPP interoperability with
    /// clients that do not understand the semantic system-message reference.
    /// It intentionally does not depend on the current in-app language.
    var canonicalEnglishBody: String {
        switch self {
        case .disabled:
            return "Self-destruct timer was disabled"
        case .enabled(let seconds) where seconds.isMultiple(of: 60):
            let minutes = seconds / 60
            let unit = minutes == 1 ? "minute" : "minutes"
            return "Self-destruct timer was set to \(minutes) \(unit)"
        case .enabled(let seconds):
            let unit = seconds == 1 ? "second" : "seconds"
            return "Self-destruct timer was set to \(seconds) \(unit)"
        }
    }

    var localizedText: String {
        switch self {
        case .disabled:
            return L10n.text(
                "chat__system_message__self_destruct_timer_disabled",
                fallback: "Self-destruct timer was disabled"
            )
        case .enabled(let seconds) where seconds.isMultiple(of: 60):
            return L10n.plural(
                "chat__system_message__self_destruct_timer_set_minutes",
                count: seconds / 60,
                fallback: "Self-destruct timer was set to %lld minutes"
            )
        case .enabled(let seconds):
            return L10n.plural(
                "chat__system_message__self_destruct_timer_set_seconds",
                count: seconds,
                fallback: "Self-destruct timer was set to %lld seconds"
            )
        }
    }
}

/// Semantic local-only events emitted by the authenticated key exchange flow.
///
/// The raw value is persisted in `MessageStorageItem.systemMetadata_`; rendered
/// text is deliberately resolved from the current localization context.
enum AuthenticatedKeyExchangeSystemEvent: String, CaseIterable {
    case outgoingVerificationRequest = "outgoing_verification_request"
    case acceptedVerificationRequest = "accepted_verification_request"
    case incomingVerificationRequest = "incoming_verification_request"
    case verificationRejected = "verification_rejected"
    case verificationTimedOut = "verification_timed_out"
    case verificationFailed = "verification_failed"
    case verificationSucceeded = "verification_succeeded"

    var localizationKey: String {
        switch self {
        case .outgoingVerificationRequest:
            return "authenticated_key_exchange__body__outgoing_verification_request"
        case .acceptedVerificationRequest:
            return "authenticated_key_exchange__body__you_accepted_the_verification_request"
        case .incomingVerificationRequest:
            return "authenticated_key_exchange__body__incoming_verification_request"
        case .verificationRejected:
            return "authenticated_key_exchange__body__verification_rejected"
        case .verificationTimedOut:
            return "authenticated_key_exchange__body__verification_timed_out"
        case .verificationFailed:
            return "authenticated_key_exchange__body__verification_failed"
        case .verificationSucceeded:
            return "authenticated_key_exchange__body__verification_succeeded"
        }
    }

    var englishFallback: String {
        switch self {
        case .outgoingVerificationRequest:
            return "Outgoing verification request"
        case .acceptedVerificationRequest:
            return "You accepted the verification request"
        case .incomingVerificationRequest:
            return "Incoming verification request"
        case .verificationRejected:
            return "Verification rejected"
        case .verificationTimedOut:
            return "Verification timed out"
        case .verificationFailed:
            return "Verification failed"
        case .verificationSucceeded:
            return "Verification succeeded"
        }
    }

    var localizedText: String {
        // Keep the lookup keys literal here so localization-manifest scanning
        // continues to prove that every member of this closed enum is active.
        switch self {
        case .outgoingVerificationRequest:
            return L10n.text(
                "authenticated_key_exchange__body__outgoing_verification_request",
                fallback: "Outgoing verification request"
            )
        case .acceptedVerificationRequest:
            return L10n.text(
                "authenticated_key_exchange__body__you_accepted_the_verification_request",
                fallback: "You accepted the verification request"
            )
        case .incomingVerificationRequest:
            return L10n.text(
                "authenticated_key_exchange__body__incoming_verification_request",
                fallback: "Incoming verification request"
            )
        case .verificationRejected:
            return L10n.text(
                "authenticated_key_exchange__body__verification_rejected",
                fallback: "Verification rejected"
            )
        case .verificationTimedOut:
            return L10n.text(
                "authenticated_key_exchange__body__verification_timed_out",
                fallback: "Verification timed out"
            )
        case .verificationFailed:
            return L10n.text(
                "authenticated_key_exchange__body__verification_failed",
                fallback: "Verification failed"
            )
        case .verificationSucceeded:
            return L10n.text(
                "authenticated_key_exchange__body__verification_succeeded",
                fallback: "Verification succeeded"
            )
        }
    }
}


class MessageStorageItem: Object {
    
    static let addContactLocalArchivedId: String = "add-contact-local-archived-id"
    
    enum MessageDisplayType: String {
        case text = "text"
        case call = "call"
        case system = "system"
        case sticker = "sticker"
    }
    
    public enum MessageSendingState: Int {
        case sended
        case deliver
        case read
        case error
        case none
        case notSended
        case sending
        case uploading
    }

    enum DeleteState: String {
        case visible
        case autoDeleted
    }

    enum UnreadCounterBucket: String {
        case none
        case runtime
        /// The server snapshot may already include this local live row. Keep
        /// the evidence without adding it again to the server's aggregate.
        case unresolvedSnapshotOverlap
    }
    
    override static func primaryKey() -> String? {
        return "primary"
    }
    
    override static func indexedProperties() -> [String] {
        return [
            "opponent", "owner", "date", "conversationType_", "archivedId",
            "rawProtocolStanzaIDNumericValue", "mamArchiveId", "messageId",
            "isDeleted", "deleteState_", "historyPositionOrdinal", "historyPositionKind",
            "historyPositionHigh", "historyPositionLow", "historyPositionDiscriminator"
        ]
    }
    
    @objc dynamic var primary: String = "" {
        didSet { refreshHistoryPositionComponents() }
    }
    
    @objc dynamic var owner: String = ""
    @objc dynamic var opponent: String = ""
    
    @objc dynamic var body: String = ""
    @objc dynamic var legacyBody: String = ""

    /// The sender's original callback address, distinct from archive and Realm IDs.
    @objc dynamic var botKeyboardCallbackSourceID: String? = nil
    /// Non-positive values mean no safe interactive keyboard revision exists.
    @objc dynamic var botKeyboardRevision: Int64 = 0
    
    @objc dynamic var date: Date = Date() {
        didSet { refreshHistoryPositionComponents() }
    }
    @objc dynamic var sentDate: Date = Date()
    @objc dynamic var editDate: Date? = nil
    @objc dynamic var outgoing: Bool = false
    @objc dynamic var isRead: Bool = false
    /// A visibly read incoming message still awaiting a proof-gated marker.
    @objc dynamic var pendingDeferredDisplayed: Bool = false
    @objc dynamic var deferredDisplayedStanzaID: String = ""
    @objc dynamic var deferredDisplayedAttemptGeneration: String = ""
    /// Marker attempt and acknowledged frontier are distinct from local reads.
    @objc dynamic var normalDisplayedStanzaID: String = ""
    @objc dynamic var displayedMarkerAcked: Bool = false
    @objc dynamic var normalDisplayedAttemptBinding: String = ""
    @objc dynamic var deferredDisplayedAttemptBinding: String = ""
    @objc dynamic var displayedMarkerAcknowledgedBinding: String = ""
    /// Durable provenance for live rows whose snapshot membership is unknown.
    @objc dynamic var liveUnreadIngressKind_: String = ""
    @objc dynamic var liveUnreadMembershipUnknown: Bool = false
    
    @objc dynamic var messageType: String = MessageDisplayType.text.rawValue
    
    @objc dynamic var messageId: String = "" {
        didSet { refreshHistoryPositionComponents() }
    }
    
    @objc dynamic var trustedSource: Bool = false
    @objc dynamic var previousId: String? = nil
    @objc dynamic var queryIds: String? = nil
    
    @objc dynamic var archivedId: String = "" {
        didSet {
            rawProtocolStanzaIDNumericValue = 0
            refreshHistoryPositionComponents()
        }
    }

    /// Legacy schema column retained for non-destructive upgrades. Archive
    /// and stanza IDs are opaque; runtime code never derives a number here.
    @objc dynamic var rawProtocolStanzaIDNumericValue: Int64 = 0

    /// The outer XEP-0313 `<result id>` assigned by the archive. Unlike
    /// `archivedId`, this is not used for stanza mutation, markers or delivery
    /// receipts; it is solely the durable MAM/RSM cursor identity.
    @objc dynamic var mamArchiveId: String = "" {
        didSet { refreshHistoryPositionComponents() }
    }

    @objc dynamic var historyPositionOrdinal: Int64 = 0
    @objc dynamic var historyPositionKind: Int = 0
    @objc dynamic var historyPositionHigh: Int64 = 0
    @objc dynamic var historyPositionLow: Int64 = 0
    @objc dynamic var historyPositionDiscriminator: Int64 = 0
    @objc dynamic var historyPreviousMessagePrimary: String? = nil
    @objc dynamic var historyNextMessagePrimary: String? = nil
    @objc dynamic var historyLinkedIndexVersion: Int = 0
    
    @objc dynamic var isDeleted: Bool = false
    @objc dynamic var state_: Int = 0
    
    /// Immutable saved-message envelope facts. Group authorship itself lives
    /// exclusively in the message's canonical group reference snapshot.
    @objc dynamic var isSavedForward: Bool = false
    @objc dynamic var savedForwardAuthorJid: String = ""
    
    @objc dynamic var envelopeContainer: String? = nil
    @objc dynamic var afterburnInterval: Double = -1
    @objc dynamic var burnDate: Double = -1
    @objc dynamic var readDate: Double = -1
    @objc dynamic var autoDeleteTTLSeconds: Double = -1
    @objc dynamic var autoDeleteExpiresAt: Double = -1
    @objc dynamic var autoDeletePolicyVersion: Int = 0
    @objc dynamic var deleteState_: String = DeleteState.visible.rawValue
    @objc dynamic var unreadCounterBucket_: String = UnreadCounterBucket.none.rawValue
    
    @objc dynamic var errorMetadata_: String? = nil
    @objc dynamic var systemMetadata_: String? = nil
    @objc dynamic var groupMentionIntent_: String? = nil
    @objc dynamic var groupMentionSenderRole_: String? = nil
    @objc dynamic var groupMentionAllCapabilityGranted: Bool = false
    @objc dynamic var isLocallyHiddenByReport: Bool = false
    @objc dynamic var localReportState: String? = nil
    @objc dynamic var lastReportedAt: Date? = nil
    @objc dynamic var lastReportReason: String? = nil
    @objc dynamic var reportCount: Int = 0
    
    var references: List<MessageReferenceStorageItem> = List<MessageReferenceStorageItem>()
    
    @objc dynamic var messageError: String? = nil
    @objc dynamic var messageErrorCode: String? = nil
    
    @objc dynamic var conversationType_: String = ClientSynchronizationManager.ConversationType.regular.rawValue
    
    var inlineForwards: List<MessageForwardsInlineStorageItem> = List<MessageForwardsInlineStorageItem>()

    /// Returns every reference owned by this persisted message graph together
    /// with the primary of the container that owns it. Forward trees are
    /// walked iteratively so malformed/cyclic Realm graphs cannot recurse the
    /// call stack indefinitely.
    internal func referencesIncludingInlineForwards() -> [
        (reference: MessageReferenceStorageItem, containerPrimary: String)
    ] {
        var result = Array(references).map {
            (reference: $0, containerPrimary: self.primary)
        }
        var pendingForwards = Array(inlineForwards.reversed())
        var visitedForwards: Set<ObjectIdentifier> = []

        while let forward = pendingForwards.popLast() {
            guard visitedForwards.insert(ObjectIdentifier(forward)).inserted else {
                continue
            }
            result.append(contentsOf: forward.references.map {
                (reference: $0, containerPrimary: forward.primary)
            })
            pendingForwards.append(contentsOf: forward.subforwards.reversed())
        }

        return result
    }

    internal func pendingMediaAttachmentsIncludingInlineForwards() -> [
        MessageMediaAttachmentStorageItem
    ] {
        var seenPrimaryKeys: Set<String> = []
        return referencesIncludingInlineForwards().compactMap { entry in
            guard let attachment = entry.reference.pendingMediaAttachment,
                  attachment.primary.isNotEmpty,
                  seenPrimaryKeys.insert(attachment.primary).inserted else {
                return nil
            }
            return attachment
        }
    }

    internal func durableMediaAttachmentPrimaryKeys() -> Set<String> {
        Set(referencesIncludingInlineForwards().compactMap { entry in
            guard entry.reference.kind == .media,
                  let url = entry.reference.url,
                  url.isNotEmpty,
                  entry.containerPrimary.isNotEmpty else {
                return nil
            }
            return MessageMediaAttachmentStorageItem.genPrimary(
                jid: entry.reference.jid,
                owner: entry.reference.owner,
                url: url,
                messagePrimary: entry.containerPrimary
            )
        })
    }

    /// Persists parser-staged media rows only after their owning reference
    /// graph is visible in the same Realm transaction. Existing rows are kept
    /// intact so local download and sensitivity state is never overwritten by
    /// a repeated stanza.
    internal static func persistPendingMediaAttachments(
        _ attachments: [MessageMediaAttachmentStorageItem],
        forMessagePrimary messagePrimary: String,
        in realm: Realm
    ) {
        guard attachments.isNotEmpty,
              let storedMessage = realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: messagePrimary
              ) else {
            return
        }
        let durablePrimaryKeys = storedMessage.durableMediaAttachmentPrimaryKeys()
        var seenPrimaryKeys: Set<String> = []

        attachments.forEach { attachment in
            guard attachment.primary.isNotEmpty,
                  seenPrimaryKeys.insert(attachment.primary).inserted,
                  durablePrimaryKeys.contains(attachment.primary),
                  realm.object(
                    ofType: MessageMediaAttachmentStorageItem.self,
                    forPrimaryKey: attachment.primary
                  ) == nil else {
                return
            }
            realm.add(attachment)
        }
    }

    func refreshHistoryPositionComponents() {
        let components = MessageHistoryPositionComponents.make(
            primary: primary,
            archivedId: mamArchiveCursorID,
            messageId: messageId,
            date: date
        )
        guard historyPositionOrdinal != components.ordinal
                || historyPositionKind != components.kind
                || historyPositionHigh != components.high
                || historyPositionLow != components.low
                || historyPositionDiscriminator != components.discriminator else {
            return
        }
        historyPositionOrdinal = components.ordinal
        historyPositionKind = components.kind
        historyPositionHigh = components.high
        historyPositionLow = components.low
        historyPositionDiscriminator = components.discriminator
    }
    
    var conversationType: ClientSynchronizationManager.ConversationType {
        get {
            return ClientSynchronizationManager.ConversationType(rawValue: self.conversationType_) ?? .regular
        } set {
            self.conversationType_ = newValue.rawValue
        }
    }
    
    var isHasAttachedMessages: Bool {
        get {
            return false
        }
    }
    
    final var groupchatMetadata: [String: Any]? {
        get {
            return references.first(where: { $0.kind == .groupchat })?.metadata
        }
    }
    
    final var groupchatAuthorId: String? {
        get {
            if displayAs == .system { return nil }
            return Self.nonEmptyGroupAuthorValue(groupchatMetadata?["id"])
        }
    }
    
    final var groupchatAuthorNickname: String? {
        get {
            if displayAs == .system { return nil }
            return Self.nonEmptyGroupAuthorValue(groupchatMetadata?["nickname"])
                ?? Self.nonEmptyGroupAuthorValue(groupchatMetadata?["jid"])
        }
    }
    
    final var groupchatAuthorBadge: String? {
        get {
            let role = Self.nonEmptyGroupAuthorValue(groupchatMetadata?["role"])
            let badge = Self.nonEmptyGroupAuthorValue(groupchatMetadata?["badge"])
            if role?.lowercased() == "member" {
                return badge
            } else {
                return badge ?? role.map(Self.groupchatRoleLabel)
            }
        }
    }

    final var groupchatAuthorAvatarURL: String? {
        Self.nonEmptyGroupAuthorValue(groupchatMetadata?["avatar_uri"])
    }
    
    final var groupchatDisplayedNickname: String? {
        get {
            if let nick = groupchatAuthorNickname,
                self.displayAs != .system {
                return outgoing ? L10n.text("groupchat__message_preview__sender_you", fallback: "You:") : nick
            }
            return nil
        }
    }
    
    final var groupchatUserAvatarPath: String? {
        get {
            guard let avatarURL = groupchatAuthorAvatarURL else { return nil }
            return [avatarURL, opponent].prp()
        }
    }

    private static func nonEmptyGroupAuthorValue(_ value: Any?) -> String? {
        guard let value = value as? String,
              value.isNotEmpty else {
            return nil
        }
        return value
    }

    /// Localizes only protocol-defined role tokens. Unknown values may be
    /// server-provided copy and must be preserved verbatim.
    private static func groupchatRoleLabel(_ role: String) -> String {
        guard let knownRole = GroupMemberRole(rawValue: role.lowercased()) else {
            return role
        }
        switch knownRole {
        case .owner: return L10n.text("groupchat__message_author_role__owner", fallback: "Owner")
        case .admin: return L10n.text("groupchat__message_author_role__admin", fallback: "Admin")
        case .none: return L10n.text("groupchat__message_author_role__none", fallback: "None")
        case .member: return role
        }
    }
    
    var errorMetadata: [String: Any]? {
        get {
            if let metadata = errorMetadata_,
                let data = metadata.data(using: .utf8) {
                do {
                    return try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
                } catch {
                    DDLogDebug("cant create json object from reference metadata with id: \(messageId)")
                }
            }
            return nil
        } set {
            if let value = newValue {
                do {
                    let data = try JSONSerialization.data(withJSONObject: value, options: [])
                    errorMetadata_ = String(data: data, encoding: .utf8) ?? ""
                } catch {
                    DDLogDebug("cant encode reference metadata with id: \(messageId)")
                }
            } else {
                errorMetadata_ = nil
            }
        }
    }
    
    var systemMetadata: [String: Any]? {
        get {
            if let metadata = systemMetadata_,
                let data = metadata.data(using: .utf8) {
                do {
                    return try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
                } catch {
                    DDLogDebug("cant create json object from reference metadata with id: \(messageId)")
                }
            }
            return nil
        } set {
            if let value = newValue {
                do {
                    let data = try JSONSerialization.data(withJSONObject: value, options: [])
                    systemMetadata_ = String(data: data, encoding: .utf8) ?? ""
                } catch {
                    DDLogDebug("cant encode reference metadata with id: \(messageId)")
                }
            } else {
                systemMetadata_ = nil
            }
        }
    }
    
    var forceUnreadState: Bool? = nil
    var isInvite: Bool = false
    var shouldPersistArchiveQueryId: Bool = false
    var shouldReconcileMAMArchiveIdentity: Bool = false
    var countsAsRuntimeUnread: Bool = false
    var isLiveIncomingForTimeline: Bool = false
    var liveIncomingConnectionGeneration: UInt64?
    var liveIncomingIngressKind: String = ""
    var authenticatedScheduledDeliveryID: String?

    /// New rows use the outer MAM result ID. Legacy rows intentionally fall
    /// back to their protocol stanza ID until a MAM replay repairs them,
    /// because a migration cannot prove that an old stanza ID was a MAM cursor.
    var mamArchiveCursorID: String {
        mamArchiveId.isNotEmpty ? mamArchiveId : archivedId
    }

    var usesDisambiguatedArchiveIdentity: Bool {
        guard primary.hasPrefix("mam-disambiguated:"),
              conversationType == .regular, owner.isNotEmpty, opponent.isNotEmpty,
              messageId.isNotEmpty, ArchiveCursor(rawValue: mamArchiveId) != nil else { return false }
        return Data(primary.utf8) == Data(Self.disambiguatedArchivePrimary(
            messageId: messageId, owner: owner, opponent: opponent,
            conversationType: conversationType, mamArchiveId: mamArchiveId).utf8)
    }

    static func disambiguatedArchivePrimary(
        messageId: String,
        owner: String,
        opponent: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        mamArchiveId: String
    ) -> String {
        var input = Data()
        for value in [messageId, owner, opponent, conversationType.rawValue, mamArchiveId] {
            var length = UInt64(value.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { input.append(contentsOf: $0) }
            input.append(contentsOf: value.utf8)
        }
        let digest = CryptoKit.SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
        return "mam-disambiguated:\(digest)"
    }

    static func rawProtocolStanzaIDNumericValue(from rawValue: String?) -> Int64 {
        0
    }

    var groupMentionIntent: GroupMessageMentionIntent? {
        get { GroupMessageMentionsCodec.intent(fromStorageValue: groupMentionIntent_) }
        set { groupMentionIntent_ = GroupMessageMentionsCodec.storageValue(for: newValue) }
    }
    var groupMentionSenderRole: GroupMemberRole? {
        get { groupMentionSenderRole_.flatMap(GroupMemberRole.init(rawValue:)) }
        set { groupMentionSenderRole_ = newValue?.rawValue }
    }

    override static func ignoredProperties() -> [String] {
        return [
            "originalStanza",
            "archiveNotification",
            "incomingEncryption",
            "incomingReplayFingerprint",
            "forceUnreadState",
            "isInvite",
            "shouldPersistArchiveQueryId",
            "shouldReconcileMAMArchiveIdentity",
            "archivePrimarySelectionConflict",
            "verifiedRewriteArchive",
            "incomingAuthenticatedSender",
            "countsAsRuntimeUnread",
            "isLiveIncomingForTimeline",
            "liveIncomingConnectionGeneration",
            "liveIncomingIngressKind",
            "groupMentionIntent",
            "groupMentionSenderRole"
        ]
    }
    
    var archiveNotification: ArchiveNotificationIdentity?
    var originalStanza: XMPPMessage? = nil
    var incomingEncryption: MessageEncryptionProvenance = .plaintext
    /// A query-local identity selection failure; never persisted as authority.
    var archivePrimarySelectionConflict = false
    /// Set only by the bound archive response pipeline and consumed by persistence.
    var verifiedRewriteArchive: String?
    var incomingAuthenticatedSender: OMEMOAuthenticatedSender?
    /// Prepared before opening a Realm write, preserving storage lock order.
    var incomingReplayFingerprint: Data? = nil

    /// Local receive evidence binds the entire reconstructed source, including
    /// opaque authenticated extensions. Ciphertext replay evidence and XML
    /// success markers deliberately cannot grant this authority.
    private static let authenticatedForwardSourceMetadataKey = "omemo_authenticated_forward_source_v1"

    func canForwardAuthenticatedPlaintext(stanzaXML: String, owner expectedOwner: String) -> Bool {
        guard realm != nil, !isInvalidated, owner == expectedOwner, primary.isNotEmpty,
              let proof = systemMetadata?[Self.authenticatedForwardSourceMetadataKey] as? [String: Any],
              proof["owner"] as? String == expectedOwner,
              proof["primary"] as? String == primary,
              proof["xmlSHA256"] as? String == Self.forwardSourceDigest(stanzaXML) else { return false }
        return true
    }

    private static func forwardSourceDigest(_ xml: String) -> String {
        CryptoKit.SHA256.hash(data: Data(xml.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func persistAuthenticatedForwardSourceProof(stanza: XMPPMessage, xml: String, in realm: Realm) {
        guard let stored = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
              stored.owner == owner else { return }
        var metadata = stored.systemMetadata ?? [:]
        let hasReconstructedContent =
            !SCEReceivePolicy.children(of: stanza, named: "body", xmlns: "jabber:client").isEmpty ||
            !SCEReceivePolicy.children(of: stanza, named: "reference", xmlns: "https://xabber.com/protocol/references").isEmpty
        if !isSavedForward, incomingEncryption == .authenticatedSCE(profile: .omemo2),
           SCEReceivePolicy.matches(stanza, name: "message", namespace: "jabber:client"),
           SCEReceivePolicy.children(of: stanza, named: "encrypted", xmlns: OmemoManager.xmlns).count == 1,
           hasReconstructedContent {
            metadata[Self.authenticatedForwardSourceMetadataKey] = [
                "owner": owner, "primary": primary, "xmlSHA256": Self.forwardSourceDigest(xml)
            ]
        } else if isSavedForward || !stored.canForwardAuthenticatedPlaintext(stanzaXML: xml, owner: owner) {
            // An identical repeat can keep existing authority; a replaced raw
            // stanza cannot leave its predecessor's proof available.
            metadata.removeValue(forKey: Self.authenticatedForwardSourceMetadataKey)
        }
        stored.systemMetadata = metadata.isEmpty ? nil : metadata
    }

    var unreadCounterBucket: UnreadCounterBucket {
        get {
            return UnreadCounterBucket(rawValue: unreadCounterBucket_) ?? .none
        } set {
            unreadCounterBucket_ = newValue.rawValue
        }
    }

    static var reportHiddenMessageText: String {
        "This message was hidden after your report."
            .localizeString(id: "report_hidden_message_placeholder", arguments: [])
    }

    static var reportHiddenMediaText: String {
        "This media was hidden after your report."
            .localizeString(id: "report_hidden_media_placeholder", arguments: [])
    }

    static var omemoUntrustedContactDevicesWarningText: String {
        "This message was not sent to one or more untrusted devices."
            .localizeString(id: "chat_omemo_untrusted_contact_devices_warning", arguments: [])
    }
    static var omemoUntrustedSenderWarningText: String {
        "This message was received from an untrusted device."
            .localizeString(id: "chat_omemo_untrusted_sender_warning", arguments: [])
    }

    func applyIncomingSenderTrust(_ sender: OMEMOAuthenticatedSender?,
                                  encryption: MessageEncryptionProvenance) {
        guard encryption == .authenticatedSCE(profile: .omemo2),
              let sender, sender.owner == owner, sender.deviceID > 0,
              sender.identityFingerprint.isNotEmpty,
              let stanza = originalStanza, stanza.from?.bare == sender.jid,
              let encrypted = SCEReceivePolicy.children(of: stanza, named: "encrypted", xmlns: OmemoManager.xmlns).first else { return }
        // Reconstruction retains the actual outer ciphertext before appending
        // client content, which may itself contain an encrypted extension.
        let headers = SCEReceivePolicy.children(of: encrypted, named: "header", xmlns: OmemoManager.xmlns)
        guard headers.count == 1,
              headers[0].attributeStringValue(forName: "sid").flatMap(Int.init) == sender.deviceID else { return }
        var metadata = systemMetadata ?? [:]
        metadata[Self.incomingSenderTrustMetadataKey] = [
            "owner": sender.owner, "jid": sender.jid, "deviceID": sender.deviceID,
            "fingerprint": sender.identityFingerprint, "trusted": sender.isTrusted
        ]
        systemMetadata = metadata
    }
    private static let incomingSenderTrustMetadataKey = "omemo_authenticated_sender_v1"

    private var incomingSenderTrustMetadata: [String: Any]? {
        guard let value = systemMetadata?[Self.incomingSenderTrustMetadataKey] as? [String: Any],
              value["owner"] as? String == owner,
              let jid = value["jid"] as? String, jid.isNotEmpty,
              let deviceID = value["deviceID"] as? Int, deviceID > 0,
              let fingerprint = value["fingerprint"] as? String, fingerprint.isNotEmpty,
              value["trusted"] is Bool else { return nil }
        return value
    }

    private func mergeIncomingSenderTrust(into stored: MessageStorageItem, in realm: Realm) {
        guard incomingEncryption == .authenticatedSCE(profile: .omemo2),
              owner == stored.owner, opponent == stored.opponent,
              conversationType == stored.conversationType,
              hasSameIncomingContent(as: stored),
              let metadata = incomingSenderTrustMetadata,
              let sourceXML = originalStanza?.xmlString else { return }
        let persistedStanza = realm.object(ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: "\(stored.primary)_stanza")
        guard stored.originalStanza != nil || (inlineForwards.isEmpty && stored.inlineForwards.isEmpty) else { return }
        let storedXML = stored.originalStanza?.xmlString ??
            (persistedStanza?.owner == owner ? persistedStanza?.stanza : nil)
        guard storedXML == sourceXML else { return }
        var combined = stored.systemMetadata ?? [:]
        combined[Self.incomingSenderTrustMetadataKey] = metadata
        stored.systemMetadata = combined
    }

    /// Cached rows may retain their content while later arrivals overwrite the
    /// separate raw stanza. Compare content before associating a fresh proof.
    func hasSameIncomingContent(as stored: MessageStorageItem) -> Bool {
        guard body == stored.body, legacyBody == stored.legacyBody,
              references.count == stored.references.count else { return false }
        return zip(references, stored.references).allSatisfy { incoming, existing in
            incoming.kind_ == existing.kind_ && incoming.mimeType == existing.mimeType &&
            incoming.begin == existing.begin && incoming.end == existing.end &&
            incoming.url == existing.url &&
            NSDictionary(dictionary: incoming.metadata ?? [:]).isEqual(to: existing.metadata ?? [:])
        }
    }
    static let messageWarningMetadataKey: String = "warning"
    static let omemoUntrustedContactDevicesWarningCode: String = "omemo_untrusted_contact_devices"
    static let authenticatedKeyExchangeEventMetadataKey: String = "authenticated_key_exchange_event_v1"

    /// Recognized semantic AKE events are accepted only for the exact local
    /// message shape created by `AuthenticatedKeyExchangeManager`. Unknown or
    /// legacy metadata therefore cannot replace a server-authored body.
    var authenticatedKeyExchangeSystemEvent: AuthenticatedKeyExchangeSystemEvent? {
        guard displayAs == .system,
              conversationType == .omemo,
              outgoing,
              let rawValue = systemMetadata?[Self.authenticatedKeyExchangeEventMetadataKey] as? String else {
            return nil
        }
        return AuthenticatedKeyExchangeSystemEvent(rawValue: rawValue)
    }

    func markAuthenticatedKeyExchangeSystemEvent(_ event: AuthenticatedKeyExchangeSystemEvent) {
        var metadata = systemMetadata ?? [:]
        metadata[Self.authenticatedKeyExchangeEventMetadataKey] = event.rawValue
        systemMetadata = metadata
    }

    /// Only an actual system-message reference with a known timer value is
    /// interpreted semantically. Missing, malformed, and future values keep the
    /// stored body as a backward-compatible fallback.
    var ephemeralTimerSystemEvent: EphemeralTimerSystemEvent? {
        guard displayAs == .system,
              let timerReference = references.first(where: {
                  $0.kind == .systemMessage
                      && $0.metadata?[EphemeralTimerSystemEvent.metadataKey] != nil
              }),
              let timerSeconds = timerReference.metadata?[EphemeralTimerSystemEvent.metadataKey] as? Int else {
            return nil
        }
        return EphemeralTimerSystemEvent(timerSeconds: timerSeconds)
    }

    private var semanticSystemMessageBody: String? {
        if let authenticatedKeyExchangeSystemEvent {
            return authenticatedKeyExchangeSystemEvent.localizedText
        }
        if let ephemeralTimerSystemEvent {
            return ephemeralTimerSystemEvent.localizedText
        }
        return nil
    }

    /// The body shown to the user. Existing rows without recognized semantic
    /// metadata retain their stored text verbatim for backward compatibility.
    var userVisibleBody: String {
        semanticSystemMessageBody ?? body
    }

    var previewBody: String {
        ChatSpoilers.preview(userVisibleBody, references: references.toArray() + storedDisplayMarkup(spoilersOnly: true))
    }

    var messageWarningText: String? {
        var warnings: [String] = []
        if systemMetadata?[Self.messageWarningMetadataKey] as? String == Self.omemoUntrustedContactDevicesWarningCode {
            warnings.append(Self.omemoUntrustedContactDevicesWarningText)
        }
        if incomingSenderTrustMetadata?["trusted"] as? Bool == false {
            warnings.append(Self.omemoUntrustedSenderWarningText)
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
    }

    func markOmemoUntrustedContactDevicesWarning() {
        var metadata = systemMetadata ?? [:]
        metadata[MessageStorageItem.messageWarningMetadataKey] = MessageStorageItem.omemoUntrustedContactDevicesWarningCode
        systemMetadata = metadata
    }

    func clearOmemoUntrustedContactDevicesWarning() {
        guard var metadata = systemMetadata,
              metadata[MessageStorageItem.messageWarningMetadataKey] as? String == MessageStorageItem.omemoUntrustedContactDevicesWarningCode else {
            return
        }
        metadata.removeValue(forKey: MessageStorageItem.messageWarningMetadataKey)
        systemMetadata = metadata.isEmpty ? nil : metadata
    }

    var localReportPlaceholderText: String? {
        if isLocallyHiddenByReport {
            return MessageStorageItem.reportHiddenMessageText
        }
        let hiddenMedia = references.contains { reference in
            reference.isLocallyHiddenByReport && [.media, .voice].contains(reference.kind)
        }
        let visibleMedia = references.contains { reference in
            !reference.isLocallyHiddenByReport && [.media, .voice].contains(reference.kind)
        }
        if hiddenMedia && !visibleMedia && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return MessageStorageItem.reportHiddenMediaText
        }
        return nil
    }
    
    var displayAs: MessageDisplayType {
        get {
            return MessageDisplayType(rawValue: self.messageType) ?? .text
        } set {
            messageType = newValue.rawValue
        }
    }
    
    var state: MessageSendingState {
        get {
            if displayAs == .system {
                return .none
            }
            return MessageSendingState(rawValue: self.state_) ?? .none
        } set {
            self.state_ = newValue.rawValue
        }
    }

    var deleteState: DeleteState {
        get {
            return DeleteState(rawValue: deleteState_) ?? .visible
        } set {
            deleteState_ = newValue.rawValue
        }
    }

    var effectiveAutoDeleteExpiresAt: Double {
        if autoDeleteExpiresAt > 0 {
            return autoDeleteExpiresAt
        }
        return burnDate
    }

    func applyAutoDeleteTTL(_ ttlSeconds: Double, startsAt date: Date, policyVersion: Int = 0) {
        guard ttlSeconds > 0 else {
            self.autoDeleteTTLSeconds = ttlSeconds
            self.autoDeleteExpiresAt = -1
            self.autoDeletePolicyVersion = policyVersion
            self.afterburnInterval = ttlSeconds
            self.burnDate = -1
            self.deleteState = .visible
            return
        }

        let expiresAt = date.timeIntervalSince1970 + ttlSeconds
        self.autoDeleteTTLSeconds = ttlSeconds
        self.autoDeleteExpiresAt = expiresAt
        self.autoDeletePolicyVersion = policyVersion
        self.afterburnInterval = ttlSeconds
        self.burnDate = expiresAt
        self.deleteState = .visible
    }

    func markAutoDeleted() {
        self.isDeleted = true
        self.body = ""
        self.legacyBody = ""
        self.deleteState = .autoDeleted
        synchronizeLocalHistoryIndexAfterVisibilityChange()
    }

    func markDeleted() {
        self.isDeleted = true
        synchronizeLocalHistoryIndexAfterVisibilityChange()
    }

    private func synchronizeLocalHistoryIndexAfterVisibilityChange() {
        guard let realm = self.realm,
              realm.isInWriteTransaction else {
            return
        }
        ChatLocalHistoryLinkedIndex.upsert(self, in: realm)
    }

    private var visibleGeolocReferences: [MessageReferenceStorageItem] {
        references.toArray().filter {
            !$0.isLocallyHiddenByReport && $0.kind == .geoloc
        }
    }

    private var visibleContactReferences: [MessageReferenceStorageItem] {
        references.toArray().filter {
            !$0.isLocallyHiddenByReport && $0.kind == .contact
        }
    }

    static var locationDisplayText: String {
        "Location".localizeString(id: "plurals.recent_chat__last_message__locations.item_0", arguments: [])
    }

    private static func nonEmptyContactText(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func contactDisplayTitle(for reference: MessageReferenceStorageItem) -> String? {
        guard let metadata = reference.metadata,
              let jid = nonEmptyContactText(metadata["contact_jid"]) else {
            return nil
        }

        if let displayTitle = nonEmptyContactText(metadata["display_title"]) {
            return displayTitle
        }

        if let nickname = nonEmptyContactText(metadata["nickname"]) {
            return nickname
        }

        let fullName = [
            nonEmptyContactText(metadata["given"]),
            nonEmptyContactText(metadata["family"])
        ]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if fullName.isNotEmpty {
            return fullName
        }

        return jid
    }

    private static func contactFallbackBody(for reference: MessageReferenceStorageItem) -> String? {
        guard let metadata = reference.metadata,
              let jid = nonEmptyContactText(metadata["contact_jid"]) else {
            return nil
        }

        let fullName = [
            nonEmptyContactText(metadata["given"]),
            nonEmptyContactText(metadata["family"])
        ]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let display = fullName.isNotEmpty
            ? fullName
            : (nonEmptyContactText(metadata["display_title"]) ?? nonEmptyContactText(metadata["nickname"]) ?? jid)

        return display == jid ? jid : "\(display) (\(jid))"
    }

    private func bodyExcludingContactFallback(_ rawBody: String) -> String {
        var result = rawBody
        let sortedReferences = visibleContactReferences.sorted { $0.begin > $1.begin }
        for reference in sortedReferences {
            guard let fallback = Self.contactFallbackBody(for: reference),
                  reference.begin >= 0,
                  reference.end >= reference.begin,
                  reference.end <= (result as NSString).length else {
                continue
            }
            let range = NSRange(
                location: reference.begin,
                length: reference.end - reference.begin
            )
            let segment = (result as NSString).substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard segment == fallback else {
                continue
            }
            result = (result as NSString).replacingCharacters(in: range, with: "")
        }
        return result
    }

    final var bodyForAttachmentRendering: String {
        let sourceBody = userVisibleBody
        let trimmedBody = sourceBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedBody.isNotEmpty else { return sourceBody }
        let bodyMatchesLocationFallback = visibleGeolocReferences.contains { reference in
            let candidates = [
                reference.url,
                reference.metadata?["uri"] as? String
            ]
            return candidates.compactMap { $0 }.contains(trimmedBody)
        }
        if bodyMatchesLocationFallback {
            return ""
        }
        return bodyExcludingContactFallback(sourceBody)
    }

    final func copyableBodyText() -> String {
        if let semanticSystemMessageBody {
            return semanticSystemMessageBody
        }
        let preview = previewBody
        if preview != body { return preview }
        let rawBody = legacyBody.trimmingCharacters(in: .whitespacesAndNewlines).isNotEmpty ? legacyBody : body
        if rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isNotEmpty {
            return rawBody
        }
        return visibleGeolocReferences
            .compactMap { $0.url ?? $0.metadata?["uri"] as? String }
            .first ?? ""
    }
    
    public final func shouldShowAsSystemMessage() -> Bool {
        if localReportPlaceholderText != nil {
            return false
        }
        switch displayAs {
            case .text, .system:
                var resultBody: String = ""
	                let images: [ImageAttachment] = self.references.toArray().filter {
	                    item in
	                    !item.isLocallyHiddenByReport &&
	                    SensitiveMediaAnalysisService.sensitiveAnalyzableMediaType(kind: item.kind, mimeType: item.mimeType, mediaType: item.metadata?["media-type"] as? String) == .image
                }.compactMap {
                    item in
                    guard let url = item.downloadUrl else {
                        return nil
                    }
                    return ImageAttachment(primary: item.primary, url: url, size: item.sizeInPx ?? CGSize(square: 128), isSensitive: item.isSensitive)
                }
                
	                let videos: [VideoAttachment] = self.references.toArray().filter {
	                    !$0.isLocallyHiddenByReport && SensitiveMediaAnalysisService.sensitiveAnalyzableMediaType(kind: $0.kind, mimeType: $0.mimeType, mediaType: $0.metadata?["media-type"] as? String) == .video
                } .compactMap {
                    item in
                    guard let url = item.downloadUrl else {
                        return nil
                    }
                    return VideoAttachment(primary: item.primary, url: url, size: item.sizeInPx ?? CGSize(square: 128), previewUrl: nil, duration: 0, downloaded: item.isDownloaded, isSensitive: item.isSensitive)
                }
                
                let audio: [AudioAttachment] = self.references.toArray().filter {
                    !$0.isLocallyHiddenByReport && $0.kind_ == "voice"
                } .compactMap {
                    item in
                    return AudioAttachment(primary: item.primary, url: item.decodedUrl, size: 10, name: "name", duration: Double(item.duration ?? 0), downloaded: item.isDownloaded, pcm: item.meteringLevels ?? [])
                }
                let contacts = visibleContactReferences
                
	                let files: [FileAttachment] = self.references.toArray().filter {
	                    return !$0.isLocallyHiddenByReport && $0.kind == .media && SensitiveMediaAnalysisService.sensitiveAnalyzableMediaType(kind: $0.kind, mimeType: $0.mimeType, mediaType: $0.metadata?["media-type"] as? String) == .unsupported && MimeIcon($0.mimeType).value != .audio
                } .compactMap {
                    item in
                    if item.kind_ == "groupchat" {
                        return nil
                    }
                    guard let url = item.downloadUrl else {
                        return nil
                    }
                    return FileAttachment(primary: item.primary, url: url, size: Double(item.sizeInBytesRaw), name: item.filename ?? item.name ?? "file", mimeType: item.mimeType, downloaded: item.isDownloaded)
                }
                resultBody += previewBody.trimmingCharacters(in: .whitespacesAndNewlines)
                if resultBody.isEmpty {
                    if images.count > 0 {
                        return true
                    }
                                    
                    if audio.count > 0 {
                        return true
                    }
                    
                    if videos.count > 0 {
                        return true
                    }
                    
                    if files.count > 0 {
                        return true
                    }
                    if contacts.count > 0 {
                        return true
                    }
                    if inlineForwards.count > 0 {
                        return true
                    }
                }
                
                return false
        case .call:
            return true
        case .sticker:
            return true
        }
    }
    
    public final func displayedBody() -> String {
        if let placeholder = localReportPlaceholderText {
            return placeholder
        }
        switch displayAs {
            case .text, .system:
                var resultBody: String = ""
	                let images: [ImageAttachment] = self.references.toArray().filter {
	                    item in
	                    !item.isLocallyHiddenByReport &&
	                    SensitiveMediaAnalysisService.sensitiveAnalyzableMediaType(kind: item.kind, mimeType: item.mimeType, mediaType: item.metadata?["media-type"] as? String) == .image
                }.compactMap {
                    item in
                    guard let url = item.downloadUrl else {
                        return nil
                    }
                    return ImageAttachment(primary: item.primary, url: url, size: item.sizeInPx ?? CGSize(square: 128), isSensitive: item.isSensitive)
                }
                
	                let videos: [VideoAttachment] = self.references.toArray().filter {
	                    !$0.isLocallyHiddenByReport && SensitiveMediaAnalysisService.sensitiveAnalyzableMediaType(kind: $0.kind, mimeType: $0.mimeType, mediaType: $0.metadata?["media-type"] as? String) == .video
                } .compactMap {
                    item in
                    guard let url = item.downloadUrl else {
                        return nil
                    }
                    return VideoAttachment(primary: item.primary, url: url, size: item.sizeInPx ?? CGSize(square: 128), previewUrl: nil, duration: 0, downloaded: item.isDownloaded, isSensitive: item.isSensitive)
                }
                
                let audio: [AudioAttachment] = self.references.toArray().filter {
                    !$0.isLocallyHiddenByReport && $0.kind_ == "voice"
                } .compactMap {
                    item in
                    return AudioAttachment(primary: item.primary, url: item.decodedUrl, size: 10, name: "name", duration: Double(item.duration ?? 0), downloaded: item.isDownloaded, pcm: item.meteringLevels ?? [])
                }
                let contacts = visibleContactReferences
                
	                let files: [FileAttachment] = self.references.toArray().filter {
	                    return !$0.isLocallyHiddenByReport && $0.kind == .media && SensitiveMediaAnalysisService.sensitiveAnalyzableMediaType(kind: $0.kind, mimeType: $0.mimeType, mediaType: $0.metadata?["media-type"] as? String) == .unsupported && MimeIcon($0.mimeType).value != .audio
                } .compactMap {
                    item in
                    if item.kind_ == "groupchat" {
                        return nil
                    }
                    guard let url = item.downloadUrl else {
                        return nil
                    }
                    return FileAttachment(primary: item.primary, url: url, size: Double(item.sizeInBytesRaw), name: item.filename ?? item.name ?? "file", mimeType: item.mimeType, downloaded: item.isDownloaded)
                }
                let locations = visibleGeolocReferences
                resultBody += previewBody.trimmingCharacters(in: .whitespacesAndNewlines)
                if resultBody.isEmpty {
                    
                    if images.count == 1 {
                        resultBody += "Image".localizeString(id: "chat_message_image", arguments: [])
                    } else if images.count > 1 {
                        resultBody += "Image, %@".localizeString(id: "chat_message_image_count", arguments: ["\(images.count)"])
                    }
                                    
                    if audio.count == 1 {
                        resultBody += "Voice message".localizeString(id: "chat_message_voice", arguments: [])
                    } else if audio.count > 1 {
                        resultBody += "Voice message, %@".localizeString(id: "chat_message_voice_duration", arguments: ["\(audio.count)"])
                    }
                    
                    if videos.count == 1 {
                        resultBody += "Video".localizeString(id: "chat_message_video", arguments: [])
                    } else if videos.count > 1 {
                        resultBody += "Video, %@".localizeString(id: "chat_message_video_count", arguments: ["\(videos.count)"])
                    }
                    
                    if files.count == 1 {
                        resultBody += "File".localizeString(id: "chat_message_file", arguments: [])
                    } else if files.count > 1 {
                        resultBody += "File, %@".localizeString(id: "chat_message_file_count", arguments: ["\(files.count)"])
                    }

                    if locations.isNotEmpty {
                        resultBody += Self.locationDisplayText
                    }

                    if contacts.count == 1,
                       let title = Self.contactDisplayTitle(for: contacts[0]) {
                        resultBody += title
                    } else if contacts.count > 1 {
                        resultBody += "Contact".localizeString(id: "chat_message_contact_count", arguments: [])
                    }
                    
                    if inlineForwards.count == 1 {
                        resultBody += "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])
                    } else if inlineForwards.count > 1 {
                        resultBody += "%@ forwarded messages".localizeString(id: "chat_message_some_forwarded_messages", arguments: ["\(inlineForwards.count)"])
                    }
                }
                
                return resultBody
        case .call:
            return "Call".localizeString(id: "chat_message_call", arguments: []) // TODO change text
        case .sticker:
            return "Sticker".localizeString(id: "chat_message_sticker", arguments: []) // TODO: fix to sticker
        }
    }
    
    //TODO: foreignKey to CallStorageItem
    var callMetadata: [String: Any]? {
        get {
            return references.first(where: { $0.kind == .call })?.metadata
        }
    }
    
    public static func messageIdForAuthRequest(jid: String) -> String {
        return ["subscribtion", jid].prp()
    }
    
    
    public static func messageIdForContact(owner: String, jid: String, ts: String) -> String {
        return ["contact", ts, jid, owner].prp()
    }
    
    public static func messageIdForVoIPCall(owner: String, jid: String, callId: String) -> String {
        return ["voip", owner, jid, callId].prp()
    }
    
    public static func messageIdForInitial(jid: String, conversationType: ClientSynchronizationManager.ConversationType) -> String {
        return [jid, conversationType.rawValue, "initial_message"].prp()
    }
    
    public static func genPrimary(messageId: String, owner: String) -> String {
        var primary: String = ""
        primary = messageId
        primary += "_\(owner)"
        return primary
    }
    
    func updatePrimary(system: Bool = false, auth: Bool = false) {
        if self.primary.isNotEmpty { return }
        self.primary = MessageStorageItem.genPrimary(messageId: messageId,
                                                     owner: owner)
        if system {
            self.primary += "_sys"
        }
        if auth {
            self.primary += "_auth"
        }
        if isInvite {
            self.primary += "_invite"
        }
    }
    
    func prepareIncomingReplayFingerprint() {
        guard let realm = try? WRealm.safe(), !realm.isInWriteTransaction else { return }
        incomingReplayFingerprint = nil
        guard incomingEncryption == .authenticatedSCE(profile: .omemo2),
              let stanza = originalStanza,
              let storage = AccountManager.shared.find(for: owner)?.omemo.omemo2Storage,
              let bundle = try? storage.localBundle() else { return }
        incomingReplayFingerprint = OMEMO2ReplayProtection.fingerprint(
            for: stanza,
            owner: owner,
            localDeviceID: bundle.deviceID
        )
    }

    func storeStanza() {
        guard originalStanza != nil,
            primary.isNotEmpty else {
                return
        }
        do {
            let realm = try  WRealm.safe()
            if !realm.isInWriteTransaction { prepareIncomingReplayFingerprint() }
            if realm.isInWriteTransaction {
                storeStanza(in: realm)
            } else {
                try realm.write {
                    storeStanza(in: realm)
                }
            }
        } catch {
            DDLogDebug("cant store stanza for message \(messageId)")
        }
    }

    func storeStanza(in realm: Realm) {
        guard let stanza = originalStanza,
            primary.isNotEmpty else {
                return
        }
        let instance = MessageStanzaStorageItem()
        instance.set(messageId, for: owner, with: stanza.xmlString, at: date, primary: self.primary)
        instance.omemo2ReplayFingerprint = realm.object(
            ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: instance.primary
        )?.omemo2ReplayFingerprint
        if incomingEncryption == .authenticatedSCE(profile: .omemo2),
           let fingerprint = incomingReplayFingerprint {
            instance.omemo2ReplayFingerprint = fingerprint
        }
        realm.add(instance, update: .modified)
        persistAuthenticatedForwardSourceProof(stanza: stanza, xml: instance.stanza, in: realm)
    }
    
    func saveStanze(_ message: XMPPMessage, at date: Date) {
        if self.primary.isEmpty { return }
        let stanza = MessageStanzaStorageItem()
        stanza.set(messageId, for: owner, with: message.xmlString, at: date, primary: self.primary)
        do {
            let realm = try  WRealm.safe()
            if realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: stanza.primary) == nil {
                try realm.write {
                    realm.add(stanza, update: .modified)
                }
            }
        } catch {
            DDLogDebug("cant save message stanza for \(messageId)")
        }
    }
    
    /// Pending sends can still carry escaped wire offsets. Recover the display
    /// projection from the exact authored stanza without modifying retry data.
    func referencesForEditing() -> [MessageReferenceStorageItem] {
        let saved = references.toArray()
        guard outgoing, conversationType == .regular, displayAs == .text, !isDeleted,
              !isLocallyHiddenByReport, deleteState == .visible, inlineForwards.isEmpty,
              saved.allSatisfy({ $0.kind == .markup && !$0.isLocallyHiddenByReport }),
              let realm, let stored = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: primary + "_stanza"),
              stored.owner == owner, stored.messageId == messageId, stored.stanza.utf8.count <= 262144,
              let source = try? ForwardStanzaCompatibility.message(xml: stored.stanza),
              source.type == "chat", source.from?.bare == owner, source.to?.bare == opponent,
              RewriteV3.origin(in: source) == messageId, !SCEReceivePolicy.containsOMEMO2(source),
              source.element(forName: "encrypted") == nil, source.body?.utf8.elementsEqual(body.utf8) == true
        else { return saved }
        let markup = SCEReceivePolicy.children(of: source, named: "reference", xmlns: "https://xabber.com/protocol/references")
        guard !markup.isEmpty, markup.allSatisfy({ getReferenceType($0) == "markup" }) else { return saved }
        let parsed = parseReferences(source, primary: primary, jid: opponent, owner: owner, sourceDate: sentDate)
        return parsed.count == markup.count && parsed.count >= saved.count ? parsed : saved
    }

    /// Older rows may retain the stanza but lack structural decorations.
    /// Recover presentation only. Preview destinations must already appear in the unchanged body.
    func storedDisplayMarkup(spoilersOnly: Bool = false, includePreviews: Bool = false) -> [MessageReferenceStorageItem] {
        guard displayAs == .text, conversationType == .regular, !body.isEmpty,
              !isDeleted, deleteState == .visible, !isLocallyHiddenByReport, editDate == nil,
              inlineForwards.isEmpty, references.allSatisfy({
                  !$0.isLocallyHiddenByReport && [.markup, .mention].contains($0.kind)
                      && !$0.metadata_.contains("markupLeaves")
              }),
              !primary.isEmpty, !messageId.isEmpty, let realm,
              realm.schema[MessageStanzaStorageItem.className()] != nil,
              let stored = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: primary + "_stanza"),
              stored.owner == owner, stored.messageId == messageId,
              stored.stanza.utf8.count <= 262144,
              stored.stanza.contains(spoilersOnly ? "spoiler" : "https://xabber.com/protocol/markup")
                || (includePreviews && stored.stanza.contains("https://xabber.com/protocol/ogp")),
              let stanza = try? XMPPMessage(xmlString: stored.stanza),
              stanza.attributeStringValue(forName: "type") == "chat",
              stanza.from?.bare == (outgoing ? owner : opponent),
              stanza.to?.bare == (outgoing ? opponent : owner),
              stanza.element(forName: "encrypted") == nil, !SCEReceivePolicy.containsOMEMO2(stanza),
              let original = SCEReceivePolicy.children(of: stanza, named: "body", xmlns: "jabber:client").first?.stringValue,
              original.utf8.elementsEqual(body.utf8),
              SCEReceivePolicy.children(of: stanza, named: "reference", xmlns: "https://xabber.com/protocol/references")
                .allSatisfy({ ["markup", "ogp"].contains(getReferenceType($0) ?? "") }) else { return [] }

        return parseReferences(stanza, primary: primary, jid: opponent, owner: owner, sourceDate: sentDate)
            .compactMap { reference in
                if reference.kind == .ogp, includePreviews, !spoilersOnly { return reference }
                guard reference.kind == .markup else { return nil }
                let fields = MessageMarkup.fields(in: reference.metadata)
                guard !fields.isEmpty else { return nil }
                reference.metadata = ["structure": fields]
                reference.url = nil
                return reference
            }
    }

    /// Older clients could store a sticker as its emoji fallback while retaining
    /// the original plaintext stanza. Rebuild only the display reference.
    func recoverStoredStickerReference() -> MessageReferenceStorageItem? {
        guard displayAs == .text, conversationType == .regular,
              !isDeleted, deleteState == .visible, !isLocallyHiddenByReport, editDate == nil,
              references.isEmpty, inlineForwards.isEmpty,
              body.trimmingCharacters(in: .whitespacesAndNewlines).count == 1,
              primary.isNotEmpty, messageId.isNotEmpty, let realm,
              let stored = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: primary + "_stanza"),
              stored.owner == owner, stored.messageId == messageId,
              stored.stanza.contains(ChatStickerWireCodec.namespace),
              let stanza = try? XMPPMessage(xmlString: stored.stanza),
              stanza.attributeStringValue(forName: "type") == "chat",
              stanza.from?.bare == (outgoing ? owner : opponent),
              stanza.to?.bare == (outgoing ? opponent : owner),
              SCEReceivePolicy.children(of: stanza, named: "body", xmlns: SCEReceivePolicy.client).first?.stringValue == body,
              stanza.element(forName: "encrypted") == nil,
              !SCEReceivePolicy.containsOMEMO2(stanza) else { return nil }

        let recovered = parseReferences(stanza, primary: primary, jid: opponent, owner: owner, sourceDate: sentDate)
        guard recovered.count == 1, let sticker = recovered.first, sticker.kind == .sticker else { return nil }
        sticker.messageId = primary
        sticker.primary = primary + "_stored_sticker"
        return sticker
    }

    internal func updateDisplayMode() {
        let contentReferences = references.filter { $0.kind != .groupchat }
        displayAs = contentReferences.count == 1 && contentReferences.first?.kind == .sticker
            && inlineForwards.isEmpty && body.trimmingCharacters(in: .whitespacesAndNewlines).count <= 1
            ? .sticker : .text
//        print(#function, self.references.toArray(), self.legacyBody, self.createReferences())
//        if !references.filter({ $0.kind == .call }).isEmpty {
//            displayAs = .call
//        } else if !references.filter({ $0.kind == .voice }).isEmpty {
//            if self.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
//                if references.filter({ [.voice, .media].contains($0.kind) }).count == 1 {
//                    displayAs = .voice
//                } else {
//                    displayAs = .files
//                }
//            } else {
//                displayAs = .text
//            }
//            
//        } else if !references.filter({ [MimeIconTypes.file,
//                                        MimeIconTypes.archive,
//                                        MimeIconTypes.document,
//                                        MimeIconTypes.pdf,
//                                        MimeIconTypes.presentation,
//                                        MimeIconTypes.video,
//                                        MimeIconTypes.audio]
//            .map { return $0.rawValue}
//            .contains($0.mimeType) })
//            .isEmpty {
//            if self.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
//                displayAs = .files
//            } else {
//                displayAs = .text
//            }
//        } else if !references.filter({ $0.mimeType == MimeIconTypes.image.rawValue }).isEmpty {
//            if references.filter({ $0.kind != .groupchat }).count == 1,
//                (references.filter({ $0.kind != .groupchat }).first?.metadata?["name"] as? String) == "Memoji" {
//                displayAs = .sticker
//            } else {
//                displayAs = .text
//            }
//        } else if !references.filter({ $0.mimeType == MimeIconTypes.file.rawValue }).isEmpty {
//            if references.filter({ $0.kind == .quote }).isEmpty {
//                displayAs = .text
//            }
//        } else if !references.filter({ $0.kind == .quote }).isEmpty {
//            displayAs = .quote
//        } else if !references.filter({ $0.kind == .systemMessage }).isEmpty {
//            displayAs = .system
//        }
    }

    
//    func configureInitialMessage(_ owner: String, opponent: String, conversationType: ClientSynchronizationManager.ConversationType, text: String?, date: Date, isRead: Bool) {
//        self.body = text ?? ""
//        self.owner = owner
//        self.opponent = opponent
//        self.date = date
//        self.isRead = isRead
//        self.outgoing = false
//        self.conversationType = conversationType
//        self.date = Date(timeIntervalSince1970: 0)
//        self.sentDate = date
//        self.messageId = MessageStorageItem.messageIdForInitial(jid: opponent, conversationType: conversationType)
//        self.displayAs = .initial
//        self.updatePrimary()
//    }
    
    func configureSystemMessage(
        _ messageContainer: XMPPMessage,
        owner: String,
        opponent: String,
        date: Date,
        source: GroupSystemMessageSource = .live
    ) {
        self.owner = owner
        self.opponent = opponent
        self.displayAs = .system
        self.messageId = getUniqueMessageId(messageContainer, owner: self.owner)
        self.archivedId = getStanzaId(messageContainer, owner: self.owner)
        self.previousId = getPreviousId(messageContainer)
        self.updatePrimary()
        self.references.append(objectsIn: parseReferences(messageContainer, primary: self.primary, jid: opponent, owner: owner, sourceDate: date))
        self.legacyBody = SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: "jabber:client").first?.stringValue ?? ""
        self.body = self.legacyBody
        self.systemMetadata = parseSystemMessageMetadata(messageContainer, source: source)
        self.date = date
        self.sentDate = date
        self.outgoing = false
        self.conversationType = .group
    }
    
    @discardableResult
    func editMessage(
        _ messageContainer: XMPPMessage,
        editDate: Date
    ) -> [MessageMediaAttachmentStorageItem] {
        let previousKeyboards = Array(references).compactMap { $0.botKeyboard }
        let previousFallback = legacyBody
        let parsedReferences = parseReferences(
            messageContainer,
            primary: self.primary,
            jid: opponent,
            owner: owner,
            sourceDate: date
        )
        let nextKeyboards = parsedReferences.compactMap { $0.botKeyboard }
        let nextFallback = SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: "jabber:client").first?.stringValue ?? ""
        if (!previousKeyboards.isEmpty || !nextKeyboards.isEmpty) &&
            (previousKeyboards != nextKeyboards || previousFallback != nextFallback) {
            // Overflow revokes interactive admission rather than reusing a
            // revision. A later restoration requires explicit reconciliation.
            if botKeyboardRevision < Int64.max && botKeyboardRevision >= 0 {
                botKeyboardRevision += 1
            } else {
                botKeyboardRevision = -1
            }
        }
        let parsedInlineForwards = parseInlineMessages(
            messageContainer,
            parentId: primary,
            jid: opponent,
            owner: owner
        )
        let detachedParsedMessage = MessageStorageItem()
        detachedParsedMessage.primary = primary
        detachedParsedMessage.references.append(objectsIn: parsedReferences)
        detachedParsedMessage.inlineForwards.append(objectsIn: parsedInlineForwards)
        let pendingMediaAttachments =
            detachedParsedMessage.pendingMediaAttachmentsIncludingInlineForwards()

        self.references.removeAll()
        self.references.append(objectsIn: parsedReferences)
        self.groupMentionIntent = GroupMessageMentionsCodec.decode(from: messageContainer)
        self.body = normalizedIncomingTextBody(from: messageContainer, alignReferences: true)
        self.legacyBody = SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: "jabber:client").first?.stringValue ?? ""
        if messageContainer.from == nil {
            messageContainer.addAttribute(withName: "from", stringValue: outgoing ? owner : opponent)
        }
        self.inlineForwards.removeAll()
        self.inlineForwards.append(objectsIn: parsedInlineForwards)
        self.updateDisplayMode()
        self.editDate = editDate
        self.messageError = "Edit"
        if self.archivedId.isEmpty {
            self.archivedId = getStanzaId(messageContainer, owner: self.owner)
        }
        self.originalStanza = messageContainer
        return pendingMediaAttachments
    }
    
    func configureIncomingMessage(_ messageContainer: XMPPMessage, owner: String, opponent: String, outgoing: Bool, isRead: Bool, date: Date, isEncrypted: Bool = false) {
        self.opponent = opponent
        self.owner = owner
        self.messageId = getUniqueMessageId(messageContainer, owner: self.owner)
        self.archivedId = getStanzaId(messageContainer, owner: self.owner)
        self.previousId = getPreviousId(messageContainer)
        updatePrimary()
        let content = !isEncrypted && messageContainer.element(
            forName: "deferred", xmlns: XMPPMessageScheduleManager.namespace
        ) != nil ? ScheduledMessageContent.normalizeWebRanges(messageContainer) : messageContainer
        self.references.append(objectsIn: parseReferences(content, primary: self.primary, jid: opponent, owner: owner, sourceDate: date))
        self.botKeyboardCallbackSourceID = Self.botCallbackSourceID(messageContainer)
        self.botKeyboardRevision = self.references.contains(where: { $0.botKeyboard != nil }) ? 1 : 0
        self.groupMentionIntent = GroupMessageMentionsCodec.decode(from: messageContainer)
        self.body = normalizedIncomingTextBody(from: content, alignReferences: true)
        if messageContainer.from == nil {
            messageContainer.addAttribute(withName: "from", stringValue: outgoing ? owner : opponent)
        }
        if let editDate = SCEReceivePolicy.children(of: messageContainer, named: "replaced", xmlns: "https://xabber.com/protocol/rewrite").first?.attributeStringValue(forName: "stamp")?.xmppDate {
            self.editDate = editDate
            self.messageError = "Edit"
        }
        self.legacyBody = SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: "jabber:client").first?.stringValue ?? ""
        self.outgoing = outgoing
        self.isRead = isRead
        self.date = date
        self.sentDate = date
        self.originalStanza = messageContainer
        
        self.conversationType = conversationTypeByMessage(messageContainer)
//        if isEncrypted {
//            self.conversationType = .omemo
//        }
        
//        if isEncrypted {
//            self.body = "Processing encrypted message..."
//            self.legacyBody = self.body
//            self.conversationType = .omemo
//        }
        
        self.inlineForwards.append(objectsIn: parseInlineMessages(content, parentId: primary, jid: opponent, owner: owner))
        updateDisplayMode()
        self.references.forEach { $0.messageId = self.primary }
//        if self.displayAs == .text && self.createRefBody([:]).string.isEmpty {
//            self.isDeleted = true
//        }
    }

    private static func botCallbackSourceID(_ message: XMPPMessage) -> String? {
        let origins = SCEReceivePolicy.children(of: message, named: "origin-id", xmlns: "urn:xmpp:sid:0")
        // A message returned already replaced may carry a replacement's message
        // ID. Without an original origin-id its callback identity is unknown.
        let replaced = SCEReceivePolicy.children(of: message, named: "replaced", xmlns: "https://xabber.com/protocol/rewrite")
        guard !origins.isEmpty || replaced.isEmpty,
              let id = BotCallbackProtocol.sourceIdentifier(message),
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }
    
    internal var outgoingOperationalDate: Date {
        guard outgoing, let value = systemMetadata?["localOutgoingOperationalReferenceDate"] as? Double,
              value.isFinite else { return sentDate }
        return Date(timeIntervalSinceReferenceDate: value)
    }

    internal func applyOutgoingAuthoredTime(_ time: Omemo2PayloadCodec.AuthoredTime) {
        var metadata = systemMetadata ?? [:]
        // This clock belongs to queue/TTL policy, never displayed chronology.
        if metadata["localOutgoingOperationalReferenceDate"] == nil {
            metadata["localOutgoingOperationalReferenceDate"] = sentDate.timeIntervalSinceReferenceDate
        }
        date = time.date
        sentDate = time.date
        references.forEach { $0.sentDate = time.date }
        metadata["localAuthoredSCETime"] = time.xml
        systemMetadata = metadata
    }

    func configureOutgoingMessage(_ body: String, legacy: String, messageId: String, owner: String, opponent: String, references: [MessageReferenceStorageItem], inlineForwards: [MessageForwardsInlineStorageItem]) {
        self.inlineForwards.append(objectsIn: inlineForwards)
        self.references.append(objectsIn: references)
        self.body = body
        self.legacyBody = legacy
        self.owner = owner
        self.opponent = opponent
        self.outgoing = true
        self.isRead = true
        self.messageId = messageId
        self.state = .notSended
        self.queryIds = "runtime_send"
        
        updatePrimary()
        updateDisplayMode()
        
        try? self.references.forEach {
            $0.messageId = self.primary
            $0.sentDate = Date()
            guard !$0.isUploaded, [.media, .voice].contains($0.kind) else { return }
            let encryptFile = $0.conversationType.isEncrypted ||
                ($0.conversationType == .regular &&
                 ($0.metadata?["file-encryption-required"] as? Bool ?? SettingManager.shared.encryptRegularChatAttachments(for: owner)))
            $0.metadata?["file-encryption-required"] = encryptFile
            guard encryptFile else { return }
            var key = Data(count: 32)

            let randomStatus = key.withUnsafeMutableBytes { bytes in
                SecRandomCopyBytes(kSecRandomDefault, 32, bytes.baseAddress!)
            }
            guard randomStatus == errSecSuccess else {
                $0.metadata?["encryption-key"] = nil
                $0.metadata?["iv"] = nil
                return
            }

            let salt = Array<UInt8>(repeating: 0, count: 32)

            let hkdf = try HKDF(
                password: key.bytes,
                salt: salt,
                info: Array("Files encryption".data(using: .utf8)!),
                keyLength: key.bytes.count,
                variant: .sha256
            ).calculate()

            let encryptionKey: Array<UInt8> = Array(hkdf.prefix(16))
            let iv: Array<UInt8> = Array(hkdf.suffix(16))

            $0.metadata?["encryption-key"] = encryptionKey.toBase64()
            $0.metadata?["iv"] = iv.toBase64()
        }
        
    }
    
    
    func genBody(_ count: Int, name: String, verbose: String) -> String {
        if count == 1 {
            return name
        } else {
            return "\(count) \(verbose)"
        }
    }
    
    func configureAuthRequestMessage(withBody body: String, opponent: String, owner: String) {
        self.body = body
        self.opponent = opponent
        self.owner = owner
        self.isRead = true
        self.date = Date()
        self.conversationType = ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular
        self.messageId = MessageStorageItem.messageIdForAuthRequest(jid: opponent)
        self.displayAs = .system
        self.sentDate = date
        self.outgoing = false
        self.state = .none
        self.systemMetadata = ["auth_message": true]
        self.updatePrimary()
    }
    
    func configureContactMessage(withBody body: String, opponent: String, owner: String) {
        self.body = body
        self.opponent = opponent
        self.owner = owner
        self.isRead = true
        self.conversationType = ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular
        self.date = Date()
        self.messageId = MessageStorageItem.messageIdForContact(owner: owner,
                                                                jid: opponent,
                                                                ts: "\(self.date.timeIntervalSinceReferenceDate)")
        self.displayAs = .system
        self.primary = self.messageId
//        self.archivedId = MessageStorageItem.addContactLocalArchivedId
        self.displayAs = .system
        self.sentDate = date
        self.outgoing = false
        self.state = .none
    }
    
    enum VoIPCallState: String {
        case missed = "missed"
        case noanswer = "noanswer"
        case made = "made"
        case busy = "busy"
        case received = "received"
        case none = "none"
    }
    
    public final func configureVoIPCallMessage(
        opponent: String,
        owner: String,
        date: Date,
        isRead: Bool,
        callId: String,
        archivedId: String?,
        outgoing: Bool,
        duration: TimeInterval,
        callState: VoIPCallState,
        terminationReason: String? = nil
    ) {
        self.opponent = opponent
        self.owner = owner
        self.conversationType = ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular
        self.messageId = MessageStorageItem.messageIdForVoIPCall(
            owner: owner,
            jid: opponent,
            callId: callId
        )
        self.primary = self.messageId
        self.date = date
        self.sentDate = date
        self.state = .none
        self.isRead = isRead
        self.outgoing = outgoing
        self.displayAs = .call
        if let archivedId = archivedId {
            self.archivedId = archivedId
        }
        let reference = MessageReferenceStorageItem()
        reference.messageId = self.messageId
        reference.primary = [owner, callId].prp()
        reference.owner = owner
        reference.kind = .call
        reference.metadata = [
            "duration": duration,
            "outgoing": outgoing,
            "callState": callState.rawValue,
            "date": date.timeIntervalSince1970
        ]
        if let terminationReason {
            reference.metadata?["terminationReason"] = terminationReason
        }
        self.references.removeAll()
        do {
            let realm = try  WRealm.safe()
            if let instance = realm.object(ofType: MessageReferenceStorageItem.self, forPrimaryKey: reference.primary) {
                self.references.append(instance)
            } else {
                self.references.append(reference)
            }
        } catch {
            DDLogDebug("MessageStorageItem: \(#function). \(error.localizedDescription)")
        }
        self.trustedSource = true
    }
    
    func isInStorage() -> Bool {
        do {
            let realm = try  WRealm.safe()
            return realm.object(ofType: MessageStorageItem.self, forPrimaryKey: self.primary) != nil
        } catch {
            DDLogDebug("MessageStorageItem: \(#function). \(error.localizedDescription)")
            return false
        }
    }
    
    struct SaveNotificationPayload {
        let message: String
        let messageId: String
        let username: String?
        let opponent: String
        let owner: String
        let date: Date
        let displayName: String
        let imageUrl: String?
        let conversationType: ClientSynchronizationManager.ConversationType
        let preview: PushNotificationPreview
    }

    struct SaveSideEffects {
        var shouldStoreStanza: Bool
        var notification: SaveNotificationPayload?
    }

    private func dispatch(sideEffects: SaveSideEffects?) {
        guard let notification = sideEffects?.notification else {
            return
        }
        NotifyManager.shared.update(
            withMessage: notification.message,
            messageId: notification.messageId,
            username: notification.username,
            opponent: notification.opponent,
            owner: notification.owner,
            date: notification.date,
            displayName: notification.displayName,
            imageUrl: notification.imageUrl,
            conversationType: notification.conversationType,
            preview: notification.preview
        )
    }

    private func reconcileRegularLastChatProjection(
        from storedMessage: MessageStorageItem,
        in realm: Realm
    ) {
        guard shouldPersistArchiveQueryId,
              storedMessage.conversationType == .regular,
              !ClientSyncRegularConversationDeletionStore.contains(
                owner: storedMessage.owner,
                jid: storedMessage.opponent
              ) else {
            return
        }

        let primary = LastChatsStorageItem.genPrimary(
            jid: storedMessage.opponent,
            owner: storedMessage.owner,
            conversationType: .regular
        )
        if let chat = realm.object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: primary
        ) {
            let currentDate = chat.lastMessage?.date ?? chat.messageDate
            guard !chat.isArchived,
                  currentDate <= storedMessage.date else {
                return
            }
            chat.messageDate = storedMessage.sentDate
            chat.lastMessage = storedMessage
            chat.lastMessageId = storedMessage.messageId
            if chat.rosterItem == nil {
                chat.rosterItem = realm.object(
                    ofType: RosterStorageItem.self,
                    forPrimaryKey: RosterStorageItem.genPrimary(
                        jid: storedMessage.opponent,
                        owner: storedMessage.owner
                    )
                )
            }
            return
        }

        let chat = LastChatsStorageItem()
        chat.jid = storedMessage.opponent
        chat.conversationType = .regular
        chat.setPrimary(withOwner: storedMessage.owner)
        chat.messageDate = storedMessage.sentDate
        chat.lastMessage = storedMessage
        chat.lastMessageId = storedMessage.messageId
        chat.isArchived = false
        chat.isSynced = false
        chat.rosterItem = realm.object(
            ofType: RosterStorageItem.self,
            forPrimaryKey: RosterStorageItem.genPrimary(
                jid: storedMessage.opponent,
                owner: storedMessage.owner
            )
        )
        realm.add(chat, update: .modified)
    }

    @discardableResult
    internal func applyMessagePersistence(in realm: Realm, silentNotifications: Bool = false,
        historyIndexContext: ChatLocalHistoryLinkedIndex.BatchContext? = nil) -> SaveSideEffects? {
        if self.opponent.isEmpty {
            return nil
        }
        if CommonConfigManager.shared.config.auto_delete_messages_interval > 0 {
            if self.date < Date(timeIntervalSince1970: Date().timeIntervalSince1970 - Double(CommonConfigManager.shared.config.auto_delete_messages_interval)) {
                return nil
            }
        }
        self.updatePrimary()

        if let instance = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: self.primary) {
            mergeIncomingSenderTrust(into: instance, in: realm)
            if shouldReconcileMAMArchiveIdentity,
               mamArchiveId.isNotEmpty,
               instance.mamArchiveId != mamArchiveId {
                if instance.mamArchiveId.isNotEmpty {
                    var flags = 0
                    if owner == instance.owner, opponent == instance.opponent,
                       conversationType == instance.conversationType { flags |= 1 }
                    if hasSameIncomingContent(as: instance) { flags |= 2 }
                    if date == instance.date { flags |= 4 }
                    if outgoing == instance.outgoing { flags |= 8 }
                    if messageType == instance.messageType { flags |= 16 }
                    if let incomingXML = originalStanza?.xmlString,
                       let storedXML = realm.object(ofType: MessageStanzaStorageItem.self,
                            forPrimaryKey: instance.primary + "_stanza")?.stanza,
                       storedXML.isNotEmpty,
                       Data(incomingXML.utf8) == Data(storedXML.utf8) { flags |= 32 }
                    ArchiveEngineObservability.event(.persistenceIdentityRebind, value: flags)
                    ChatArchiveDebugTrace.logDiagnostic("archivePersistenceIdentityRebind", [("flags", flags)])
                }
                instance.mamArchiveId = mamArchiveId
            }
            if self.trustedSource && !instance.trustedSource {
                if self.archivedId.isNotEmpty {
                    instance.archivedId = self.archivedId
                }
                instance.trustedSource = true
                instance.previousId = self.previousId
            }
            if shouldPersistArchiveQueryId,
               let newQueryIds = self.queryIds,
               newQueryIds.isNotEmpty {
                if let oldQueryIds = instance.queryIds,
                   oldQueryIds.isNotEmpty {
                    instance.queryIds = [oldQueryIds, newQueryIds].joined(separator: ",")
                } else {
                    instance.queryIds = newQueryIds
                }
            }
            reconcileRegularLastChatProjection(
                from: instance,
                in: realm
            )
            ChatLocalHistoryLinkedIndex.upsert(instance, in: realm, batchContext: historyIndexContext)
            return nil
        }

        if shouldPersistArchiveQueryId,
           conversationType == .regular,
           ClientSyncRegularConversationDeletionStore.contains(
                owner: owner,
                jid: opponent
           ) {
            realm.add(self, update: .modified)
            ChatLocalHistoryLinkedIndex.upsert(self, in: realm, batchContext: historyIndexContext)
            return SaveSideEffects(
                shouldStoreStanza: true,
                notification: nil
            )
        }

        var shouldNotify: Bool = false
        var displayNameForNotification: String?
        let isLiveIngress = self.conversationType == .regular &&
            self.countsAsRuntimeUnread && self.isLiveIncomingForTimeline
        let hasLiveProvenance = isLiveIngress &&
            self.liveIncomingConnectionGeneration != nil &&
            ["direct", "carbon"].contains(self.liveIncomingIngressKind)
        if hasLiveProvenance {
            self.liveUnreadIngressKind_ = self.liveIncomingIngressKind
        }

        if let instance = realm.object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(
                jid: self.opponent,
                owner: self.owner,
                conversationType: self.conversationType
            )
        ) {
            let previousReadBoundaryId = LastChatUnreadCounter.readBoundaryId(from: instance.lastMessage)
            if let timer = self.references.first?.metadata?["ephemeral-timer"] as? Int,
               instance.afterburnIntervalLastUpdate < self.date.timeIntervalSince1970 {
                instance.applyAutoDeleteTimer(Double(timer), updatedAt: self.date.timeIntervalSince1970, updatedBy: self.owner)
            }

            if instance.isFreshNotEmptyEncryptedChat {
                instance.isFreshNotEmptyEncryptedChat = false
            }

            displayNameForNotification = instance.rosterItem?.displayName

            if instance.lastMessage?.date ?? Date(timeIntervalSince1970: 1) > self.date {
                if isLiveIngress {
                    // Neither an older date nor matching raw IDs proves that
                    // this newly received row was part of a sync snapshot.
                    self.liveUnreadMembershipUnknown = true
                } else {
                    self.isRead = true
                }
                if self.outgoing,
                    self.archivedId.isNotEmpty,
                    let timeInterval = TimeInterval(self.archivedId) {
                    if let delivered = instance.deliveredId,
                        let interval = TimeInterval(delivered),
                        interval > timeInterval {
                        self.state = .deliver
                    }
                    if let displayed = instance.displayedId,
                        let interval = TimeInterval(displayed),
                        interval > timeInterval {
                        self.state = .read
                    }
                }

                realm.add(self, update: .modified)

                if let rosterItem = realm.object(ofType: RosterStorageItem.self,
                                                 forPrimaryKey: [self.opponent, owner].prp()) {
                    instance.rosterItem = rosterItem
                }
            } else {
                shouldNotify = true

                if instance.isArchived && !instance.isMuted {
                    instance.isArchived = false
                }

                instance.messageDate = self.sentDate
                if !self.isDeleted {
                    instance.lastMessage = self
                } else {
                    realm.add(instance)
                }
                instance.lastMessageId = self.messageId
                clearSavedVisiblePosition(on: instance)

                if let timer = self.references.first?.metadata?["ephemeral-timer"] as? Int {
                    instance.applyAutoDeleteTimer(Double(timer), updatedAt: self.date.timeIntervalSince1970, updatedBy: self.owner)
                } else if self.afterburnInterval > -1 && instance.afterburnIntervalLastUpdate < self.date.timeIntervalSince1970 {
                    instance.applyAutoDeleteTimer(self.afterburnInterval, updatedAt: self.date.timeIntervalSince1970, updatedBy: self.owner)
                }

                if isInvite && !isRead {
                    if instance.rosterItem?.subscribtion != .both {
                        instance.rosterItem?.ask = .in
                    }
                }

                if self.outgoing {
                    LastChatUnreadCounter.clearAll(
                        to: instance,
                        boundaryId: previousReadBoundaryId ?? LastChatUnreadCounter.readBoundaryId(from: self),
                        realm: realm
                    )
                } else {
                    LastChatUnreadCounter.recordRuntimeUnread(for: self, in: instance)
                }
            }
        } else {
            let instance = LastChatsStorageItem()
            instance.jid = self.opponent
            instance.conversationType = self.conversationType
            instance.setPrimary(withOwner: owner)
            instance.messageDate = self.sentDate
            instance.lastMessage = self
            instance.isSynced = [.omemo, .omemo1, .axolotl].contains(self.conversationType)
            instance.lastMessageId = self.messageId

            if let timer = self.references.first?.metadata?["ephemeral-timer"] as? Int {
                instance.applyAutoDeleteTimer(Double(timer), updatedAt: self.date.timeIntervalSince1970, updatedBy: self.owner)
            } else {
                instance.applyAutoDeleteTimer(self.afterburnInterval, updatedAt: self.date.timeIntervalSince1970, updatedBy: self.owner)
            }

            if instance.isInvalidated {
                return nil
            }

            realm.add(instance, update: .modified)

            if let rosterItem = realm.object(ofType: RosterStorageItem.self,
                                             forPrimaryKey: [self.opponent, owner].prp()) {
                instance.rosterItem = rosterItem
            } else {
                let rosterItem = RosterStorageItem()
                rosterItem.owner = self.owner
                rosterItem.jid = self.opponent
                rosterItem.subscribtion = .undefined
                rosterItem.primary = RosterStorageItem.genPrimary(jid: self.opponent, owner: self.owner)

                if let group = realm.object(ofType: RosterGroupStorageItem.self,
                                            forPrimaryKey: [RosterGroupStorageItem.notInRosterGroupName, self.owner].prp()) {
                    if !group.contacts.contains(rosterItem) {
                        group.contacts.append(rosterItem)
                    }
                } else {
                    let group = RosterGroupStorageItem()
                    group.isSystemGroup = true
                    group.name = RosterGroupStorageItem.notInRosterGroupName
                    group.owner = owner
                    group.primary = RosterGroupStorageItem.genPrimary(name: RosterGroupStorageItem.notInRosterGroupName, owner: owner)
                    group.contacts.append(rosterItem)
                    realm.add(group, update: .modified)
                }

                rosterItem.associatedLastChat = instance
                realm.add(rosterItem, update: .modified)
                instance.rosterItem = rosterItem
            }

            displayNameForNotification = instance.rosterItem?.displayName
            shouldNotify = true

            if self.outgoing {
                LastChatUnreadCounter.clearAll(
                    to: instance,
                    boundaryId: LastChatUnreadCounter.readBoundaryId(from: self),
                    realm: realm
                )
            } else {
                LastChatUnreadCounter.recordRuntimeUnread(for: self, in: instance)
            }
        }

        if let storedMessage = realm.object(
            ofType: MessageStorageItem.self,
            forPrimaryKey: self.primary
        ) {
            ChatLocalHistoryLinkedIndex.upsert(storedMessage, in: realm, batchContext: historyIndexContext)
        }

        let notification: SaveNotificationPayload?
        if !silentNotifications &&
            LocalNotificationAdmissionPolicy.allowsMessage(
                countsAsRuntimeUnread: self.countsAsRuntimeUnread,
                sentAt: self.date
            ) &&
            shouldNotify &&
            !self.isRead &&
            !self.outgoing &&
            self.archivedId.isNotEmpty &&
            self.displayAs != .system {
            let fallbackBody = self.displayedBody()
            let preview = LocalMessageNotificationPreviewFactory.make(
                originalStanzaXML: self.originalStanza?.xmlString,
                owner: self.owner,
                routeJid: self.opponent,
                conversationType: self.conversationType.rawValue,
                archivedId: self.archivedId,
                messageId: self.messageId,
                sentAt: self.date,
                fallbackBody: fallbackBody,
                senderJid: self.conversationType == .group
                    ? MessageStorageItem.groupchatMessageAuthorJid(self.references.toArray())
                    : self.opponent,
                senderNickname: self.conversationType == .group
                    ? self.groupchatAuthorNickname
                    : nil,
                senderUserId: self.conversationType == .group
                    ? self.groupchatAuthorId
                    : nil,
                encryption: incomingEncryption,
                verifiedStanza: incomingEncryption.isAuthenticated ? self.originalStanza : nil
            )
            notification = SaveNotificationPayload(
                message: preview.body,
                messageId: self.archivedId,
                username: self.groupchatAuthorNickname,
                opponent: self.opponent,
                owner: self.owner,
                date: self.date,
                displayName: displayNameForNotification ?? self.opponent,
                imageUrl: nil,
                conversationType: self.conversationType,
                preview: preview
            )
        } else {
            notification = nil
        }

        return SaveSideEffects(shouldStoreStanza: true, notification: notification)
    }

    private func clearSavedVisiblePosition(on chat: LastChatsStorageItem) {
        chat.lastVisibleMessagePrimary = nil
        chat.lastVisibleMessageArchivedId = nil
        chat.lastVisibleMessageId = nil
        chat.lastVisibleMessageDate = nil
    }

    internal func normalizedIncomingTextBody(from messageContainer: XMPPMessage, alignReferences: Bool = false) -> String {
        let strippedBody = SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: "jabber:client")
            .first?.stringValue?.xmlEscaping(reverse: false)
            .excludeFromBody(
                SCEReceivePolicy.children(of: messageContainer, named: "reference", xmlns: "https://xabber.com/protocol/references") +
                    SCEReceivePolicy.children(of: messageContainer, named: "reference", xmlns: "urn:xmpp:reference:0"),
                groupchat: nil
            ) ?? ""

        func aligned(_ body: String, removedPrefix: Int) -> String {
            if alignReferences {
                let length = body.utf16.count
                for ref in references where [.markup, .mention, .quote].contains(ref.kind) {
                    ref.begin = min(length, max(0, ref.begin - removedPrefix))
                    ref.end = min(length, max(0, ref.end - removedPrefix))
                }
            }
            return body
        }
        guard conversationTypeByMessage(messageContainer) == .group else {
            // Trim only whitespace outside code, including separators left by file fallbacks.
            let code = references.filter { $0.kind == .markup && MessageMarkup.isSource(MessageMarkup.fields(in: $0.metadata)) }
            if let first = code.map({ $0.begin }).min(), let last = code.map({ $0.end }).max() {
                let source = strippedBody as NSString
                let visible = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted)
                let tail = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards)
                let start = min(first, visible.location)
                let end = max(last, tail.location == NSNotFound ? 0 : NSMaxRange(tail))
                if start >= 0, start < end, end <= source.length {
                    return aligned(source.substring(with: NSRange(location: start, length: end - start)), removedPrefix: start)
                }
            }
            let text = strippedBody.trimmingCharacters(in: .whitespacesAndNewlines)
            let leading = strippedBody.unicodeScalars.prefix { CharacterSet.whitespacesAndNewlines.contains($0) }
            return aligned(text, removedPrefix: leading.reduce(0) { $0 + $1.utf16.count })
        }

        guard let authorName = resolvedGroupchatAuthorDisplayName(
            userElement: groupchatUserElement(from: messageContainer),
            references: references.toArray()
        ) else {
            return strippedBody
        }

        let prefix = "\(authorName):\n"
        guard strippedBody.hasPrefix(prefix) else {
            return strippedBody
        }

        return aligned(String(strippedBody.dropFirst(prefix.count)), removedPrefix: prefix.utf16.count)
    }

    public final func save(commitTransaction: Bool, silentNotifications: Bool = false) -> Bool {
        do {
            let realm = try  WRealm.safe()
            if !realm.isInWriteTransaction { prepareIncomingReplayFingerprint() }
            var sideEffects: SaveSideEffects?
            let shouldCommitHere = commitTransaction || !realm.isInWriteTransaction
            let pendingMediaAttachments = pendingMediaAttachmentsIncludingInlineForwards()

            if shouldCommitHere {
                try realm.write {
                    sideEffects = self.applyMessagePersistence(in: realm, silentNotifications: silentNotifications)
                    if sideEffects?.shouldStoreStanza == true {
                        self.storeStanza(in: realm)
                    }
                    MessageStorageItem.persistPendingMediaAttachments(
                        pendingMediaAttachments,
                        forMessagePrimary: self.primary,
                        in: realm
                    )
                }
                self.dispatch(sideEffects: sideEffects)
            } else {
                sideEffects = self.applyMessagePersistence(in: realm, silentNotifications: silentNotifications)
                if sideEffects?.shouldStoreStanza == true {
                    self.storeStanza(in: realm)
                }
                MessageStorageItem.persistPendingMediaAttachments(
                    pendingMediaAttachments,
                    forMessagePrimary: self.primary,
                    in: realm
                )
            }

            return sideEffects?.shouldStoreStanza ?? false
        } catch {
            DDLogDebug("MessageStorageItem: \(#function). \(error.localizedDescription)")
        }
        return false
    }
    
    /// Direct media rows stay on screen during an upload. Their local ranges
    /// use UTF-16. Keep the original escaped bounds for a retry after relaunch.
    /// Prepared forwards already have a separate, complete wire stanza.
    func projectAttachmentCaptionForDisplay() {
        guard conversationType == .group,
              references.contains(where: { [.media, .voice].contains($0.kind) }) else { return }
        for reference in references where reference.kind == .mention {
            guard reference.metadata?["captionWireRange"] == nil,
                  let range = ComposerMentionRangeCodec.rawRange(for: reference.range, in: body) else { continue }
            var metadata = reference.metadata ?? [:]
            metadata["captionWireRange"] = [reference.begin, reference.end]
            reference.metadata = metadata
            reference.range = range
        }
    }

    func createReferences() -> [DDXMLElement] {
        var out: [DDXMLElement] = []
        
        references.forEach {
            reference in
            if reference.kind == .forwardContactData {
                if let card = ForwardContactDataCodec.card(from: reference) {
                    out.append(ForwardContactDataCodec.encode(card))
                }
                return
            }
            let referenceElement = DDXMLElement(name: "reference",
                                                xmlns: "https://xabber.com/protocol/references")
            referenceElement.addAttribute(withName: "type", stringValue: reference.xmlType)
            let captionRange = reference.kind == .mention ? reference.metadata?["captionWireRange"] as? [Int] : nil
            referenceElement.addAttribute(withName: "begin", integerValue: captionRange?.first ?? reference.begin)
            referenceElement.addAttribute(withName: "end", integerValue: captionRange?.last ?? reference.end)
            switch reference.kind {
                case .sticker:
                    guard let sticker = ChatStickerWireCodec.stickerElement(for: reference) else { return }
                    referenceElement.addChild(sticker)
                case .media:
                    let fileSharing = DDXMLElement(name: "file-sharing",
                                                   xmlns: "https://xabber.com/protocol/files")
                    if let uri = reference.fileSharingURI {
                        let sources = DDXMLElement(name: "sources")
                        sources.addChild(DDXMLElement(name: "uri", stringValue: uri))
                        fileSharing.addChild(sources)
                    }
                    let file = DDXMLElement(name: "file")
                    reference.metadata?.forEach {
                        switch $0.key {
                            case "thumbnail-uri":
                                if let value = $0.value as? String {
                                    let thumb = DDXMLElement(name: "thumbnail", xmlns: "urn:xmpp:thumbs:1")
                                    thumb.addAttribute(withName: "width", integerValue: (reference.metadata?["thumbnail-width"] as? Int) ?? 24)
                                    thumb.addAttribute(withName: "height", integerValue: (reference.metadata?["thumbnail-height"] as? Int) ?? 24)
                                    thumb.addAttribute(withName: "media-type", stringValue: "image/jpeg")
                                    thumb.addAttribute(withName: "uri", stringValue: value)
                                    file.addChild(thumb)
                                }
                            case "hash" where reference.metadata?.keys.contains("encryption-key") == true || reference.metadata?.keys.contains("iv") == true:
                                if let hash = EncryptedAttachmentHashCodec.element(metadata: reference.metadata) {
                                    file.addChild(hash)
                                }
                            case "media-type", "name", "height", "width", "size", "desc", "duration", "hash", "orientation", "video_duration":
                                if let value = $0.value as? String {
                                    file.addChild(DDXMLElement(name: $0.key, stringValue: value))
                                } else if let value = $0.value as? Int {
                                    file.addChild(DDXMLElement(name: $0.key, stringValue: "\(value)"))
                                }
                            default:
                                break
                        }
                    }
                    if reference.metadata?.keys.contains("iv") == true || reference.metadata?.keys.contains("encryption-key") == true {
                        let iv = reference.metadata?["iv"] as? String ?? ""
                        let encryptionKey = reference.metadata?["encryption-key"] as? String ?? ""
                        let encryptedElement = DDXMLElement(name: "encrypted", xmlns: "urn:xmpp:esfs:0")
                        let keyElement = DDXMLElement(name: "key")
                        keyElement.stringValue = encryptionKey
                        let ivElement = DDXMLElement(name: "iv")
                        ivElement.stringValue = iv
                        encryptedElement.addChild(keyElement)
                        encryptedElement.addChild(ivElement)
                        file.addChild(encryptedElement)
                    }
                    
                    fileSharing.addChild(file)
                    referenceElement.addChild(fileSharing)
                case .geoloc:
                    let geoloc = DDXMLElement(
                        name: "geoloc",
                        xmlns: "http://jabber.org/protocol/geoloc"
                    )
                    func metadataString(for key: String) -> String? {
                        guard let value = reference.metadata?[key] else { return nil }
                        if let value = value as? String, value.isNotEmpty {
                            return value
                        }
                        if let value = value as? Int {
                            return "\(value)"
                        }
                        if let value = value as? Double, value.isFinite {
                            return "\(value)"
                        }
                        return nil
                    }
                    ["lat", "lon", "accuracy", "text", "timestamp", "uri"].forEach { key in
                        guard let value = metadataString(for: key) else { return }
                        geoloc.addChild(DDXMLElement(name: key, stringValue: value))
                    }
                    referenceElement.addChild(geoloc)
                case .contact:
                    func metadataString(for key: String) -> String? {
                        guard let value = reference.metadata?[key] else { return nil }
                        if let value = value as? String, value.isNotEmpty {
                            return value
                        }
                        if let value = value as? Int {
                            return "\(value)"
                        }
                        if let value = value as? Double, value.isFinite {
                            return "\(value)"
                        }
                        return nil
                    }
                    guard let contactJID = metadataString(for: "contact_jid")?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                          contactJID.isNotEmpty,
                          let contactJIDObject = XMPPJID(string: contactJID),
                          contactJIDObject.resource == nil,
                          contactJIDObject.bare == contactJID else {
                        return
                    }
                    let contact = DDXMLElement(
                        name: "contact",
                        xmlns: "https://xabber.com/protocol/contact-sharing"
                    )
                    contact.addAttribute(withName: "jid", stringValue: contactJID)
                    if let entityRaw = metadataString(for: "entity") {
                        guard let entity = MessageContactEntityKind(rawValue: entityRaw) else {
                            return
                        }
                        contact.addAttribute(withName: "entity", stringValue: entity.rawValue)
                    }
                    if let nickname = metadataString(for: "nickname") {
                        contact.addChild(DDXMLElement(name: "nickname", stringValue: nickname))
                    }
                    let name = DDXMLElement(name: "name")
                    if let given = metadataString(for: "given") {
                        name.addChild(DDXMLElement(name: "given", stringValue: given))
                    }
                    if let family = metadataString(for: "family") {
                        name.addChild(DDXMLElement(name: "family", stringValue: family))
                    }
                    if name.children?.isEmpty == false {
                        contact.addChild(name)
                    }
                    let avatarAttributes: [(metadataKey: String, xmlKey: String)] = [
                        ("avatar_id", "id"),
                        ("avatar_type", "type"),
                        ("avatar_bytes", "bytes"),
                        ("avatar_url", "url"),
                        ("avatar_width", "width"),
                        ("avatar_height", "height")
                    ]
                    let avatar = DDXMLElement(name: "avatar")
                    let info = DDXMLElement(name: "info", xmlns: "urn:xmpp:avatar:metadata")
                    var hasAvatarAttribute = false
                    avatarAttributes.forEach { metadataKey, xmlKey in
                        guard let value = metadataString(for: metadataKey) else { return }
                        info.addAttribute(withName: xmlKey, stringValue: value)
                        hasAvatarAttribute = true
                    }
                    if hasAvatarAttribute {
                        avatar.addChild(info)
                        contact.addChild(avatar)
                    }
                    referenceElement.addChild(contact)
                case .systemMessage:
                    let systemMessage = DDXMLElement(
                        name: "system-message",
                        xmlns: "https://xabber.com/protocol/system-message"
                    )
                    if let timer = reference.metadata?["ephemeral-timer"] as? Int {
                        let ephemeralElement = DDXMLElement(name: "ephemeral", xmlns: "urn:xmpp:ephemeral:0")
                        ephemeralElement.addAttribute(withName: "timer", doubleValue: Double(timer))
                        systemMessage.addChild(ephemeralElement)
                    }
                    referenceElement.addChild(systemMessage)
                case .voice:
                    let voiceMessage = DDXMLElement(name: "voice-message",
                                                    xmlns: "https://xabber.com/protocol/voice-messages")
                    let fileSharing = DDXMLElement(name: "file-sharing",
                                                   xmlns: "https://xabber.com/protocol/files")
                    
                    if let uri = reference.fileSharingURI {
                        let sources = DDXMLElement(name: "sources")
                        sources.addChild(DDXMLElement(name: "uri", stringValue: uri))
                        fileSharing.addChild(sources)
                    }
                    let file = DDXMLElement(name: "file")
                    
                    if reference.metadata?.keys.contains("iv") == true || reference.metadata?.keys.contains("encryption-key") == true {
                        let iv = reference.metadata?["iv"] as? String ?? ""
                        let encryptionKey = reference.metadata?["encryption-key"] as? String ?? ""
                        let encryptedElement = DDXMLElement(name: "encrypted", xmlns: "urn:xmpp:esfs:0")
                        let keyElement = DDXMLElement(name: "key")
                        keyElement.stringValue = encryptionKey
                        let ivElement = DDXMLElement(name: "iv")
                        ivElement.stringValue = iv
                        encryptedElement.addChild(keyElement)
                        encryptedElement.addChild(ivElement)
                        file.addChild(encryptedElement)
                    }
                    
                    file.addChild(DDXMLElement(name: "media-type", stringValue: "audio/ogg"))
                    file.addChild(DDXMLElement(name: "name", stringValue: "Voice message"))
                    file.addChild(DDXMLElement(name: "desc", stringValue: "Voice message"))
                    file.addChild(DDXMLElement(name: "duration", stringValue: "\(reference.duration ?? 0)"))
                    
                    if reference.metadata?.keys.contains("encryption-key") == true || reference.metadata?.keys.contains("iv") == true {
                        if let size = reference.metadata?["size"] {
                            file.addChild(DDXMLElement(name: "size", stringValue: "\(size)"))
                        }
                        if let hash = EncryptedAttachmentHashCodec.element(metadata: reference.metadata) {
                            file.addChild(hash)
                        }
                    } else if let url = reference.localFileUrl,
                       let data = try? Data(contentsOf: url) {
                        file.addChild(DDXMLElement(name: "size", stringValue: "\(data.bytes.count)"))
                        let hashed = SHA256.hash(data: data).compactMap { String(format: "%02x", $0) }.joined()
                        let hash = DDXMLElement(name: "hash", stringValue: hashed)
                        hash.setXmlns("urn:xmpp:hashes:2")
                        hash.addAttribute(withName: "algo", stringValue: "sha-256")
                        file.addChild(hash)
                    }
                    
                    file.addChild(DDXMLElement(name: "meters", stringValue: (reference.meteringLevels ?? []).compactMap({String($0)}).joined(separator: " ")))
    //                reference.metadata?.forEach {
    //                    if ["uriEmbded"].contains($0.key) { return }
    //                    if let value = $0.value as? String {
    //                        file.addChild(DDXMLElement(name: $0.key, stringValue: value))
    //                    } else if let value = $0.value as? Int {
    //                        file.addChild(DDXMLElement(name: $0.key, stringValue: "\(value)"))
    //                    }
    //                }
                    
                    fileSharing.addChild(file)
                    voiceMessage.addChild(fileSharing)
                    referenceElement.addChild(voiceMessage)
                    
                case .forward:
                    // The prepared/raw forwarding serializer owns the payload.
                    // A display marker cannot become an empty wire reference.
                    return
                case .forwardContactData:
                    return
                case .ogp, .keyboard:
                    // Incoming previews and keyboards are never re-created by
                    // the ordinary outgoing reference serializer.
                    return
                case .markup:
                    for xml in reference.metadata?["markupLeaves"] as? [String] ?? [] {
                        guard let child = MessageMarkup.outgoingLeaf(xml) else { continue }
                        referenceElement.addChild(child)
                    }
                    for style in reference.metadata?["styles"] as? [String] ?? [] {
                        if ["bold", "underline", "strike", "italic"].contains(style) {
                            referenceElement.addChild(DDXMLElement(name: style, xmlns: "https://xabber.com/protocol/markup"))
                        } else if style == "uri", let uri = reference.metadata?["uri"] as? String ?? reference.url {
                            let link = DDXMLElement(name: "link", xmlns: "https://xabber.com/protocol/markup")
                            link.stringValue = uri
                            referenceElement.addChild(link)
                        }
                    }
                case .mention:
                    if let uri = reference.metadata?["uri"] as? String ?? reference.url {
                        let memberId = GroupMessageMentionsCodec.memberID(from: reference)
                        let isGroupMention = memberId?.isNotEmpty ?? false

                        if isGroupMention {
                            let link = DDXMLElement(name: "link", xmlns: "https://xabber.com/protocol/markup")
                            link.stringValue = uri
                            referenceElement.addChild(link)
                        } else {
                            let mention = DDXMLElement(name: "mention", xmlns: "https://xabber.com/protocol/markup")
                            let node = reference.metadata?["node"] as? String
                            if let node, node.isNotEmpty {
                                mention.addAttribute(withName: "node", stringValue: node)
                            }
                            mention.stringValue = uri
                            referenceElement.addChild(mention)
                        }
                    }
                case .quote:
                    referenceElement.addChild(DDXMLElement(name: "quote", xmlns: "https://xabber.com/protocol/markup"))
                case .groupchat:
                    break
                case .call:
                    break
                case .none:
                    break
            }
            out.append(referenceElement)
        }
        
        return out
    }

    func canSendGroupMention(in realm: Realm) -> Bool {
        GroupMessageMentionsCodec.canSubmit(groupMentionIntent, role: groupMentionSenderRole,
            owner: owner, groupJID: opponent, type: conversationType, in: realm)
    }

    func createMentionsElement() -> DDXMLElement? {
        let intent = groupMentionIntent ?? .members(
            GroupMessageMentionsCodec.memberIDs(from: references)
        )
        return GroupMessageMentionsCodec.encode(
            intent,
            capabilityGranted: groupMentionAllCapabilityGranted,
            senderRole: groupMentionSenderRole
        )
    }
    
    
    struct QuoteBodyItem {
        let body: NSAttributedString
        let isQuote: Bool
    }
    
    public final func createQuoteBody(_ attrs: [NSAttributedString.Key: Any]) -> [QuoteBodyItem] {
        let quoteRanges: [NSRange] = self.references
            .filter{ $0.kind == .quote }
            .compactMap { return $0.range }
            .sorted(by: { $0.lowerBound < $1.lowerBound })
        
        if quoteRanges.isEmpty {
            return []
        }
        
        let refBody = createRefBody(attrs)
        var ranges = quoteRanges
        if let first = quoteRanges.first?.lowerBound,
            first > 1 {
            ranges.append(NSRange(0..<first-1))
        }
        if let last = quoteRanges.last?.upperBound,
            last+1 < refBody.string.count {
            if refBody.string[String.Index(utf16Offset: last, in: refBody.string)] == "\n" {
                ranges.append(NSRange(last+1..<refBody.string.count))
            } else {
                ranges.append(NSRange(last..<refBody.string.count))
            }
        }
        
        if quoteRanges.count > 1 {
            quoteRanges.enumerated().forEach { (offset, element) in
                if offset >= quoteRanges.count - 1 { return }
                if quoteRanges[offset + 1].lowerBound != element.upperBound + 1,
                    element.upperBound+1 < quoteRanges[offset + 1].lowerBound-1 {
                    ranges.append(NSRange((element.upperBound+1)..<quoteRanges[offset + 1].lowerBound-1))
                }
            }
        }
        ranges = ranges.sorted(by: { $0.lowerBound < $1.lowerBound })
        return ranges.compactMap { (range) -> QuoteBodyItem? in
            let bodyCopy = NSMutableAttributedString(attributedString: refBody)
            if range.lowerBound != 0 {
                bodyCopy.deleteCharacters(in: NSRange(0..<range.lowerBound))
            }
            if (range.upperBound+1) != bodyCopy.string.count {
                bodyCopy.deleteCharacters(in: NSRange((range.length)..<(bodyCopy.string.count)))
            }
            return QuoteBodyItem(body: bodyCopy, isQuote: quoteRanges.contains(range))
        }
    }
    
    public final func createRefBody(_ attrs: [NSAttributedString.Key: Any], searchedText: String? = nil, searchedTextColor: UIColor? = nil) -> NSAttributedString {
        if let placeholder = localReportPlaceholderText {
            let string = NSMutableAttributedString(string: placeholder)
            string.addAttributes(attrs, range: NSRange(location: 0, length: string.length))
            string.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: NSRange(location: 0, length: string.length))
            string.addAttribute(.font, value: UIFont.preferredFont(forTextStyle: .body).italic(), range: NSRange(location: 0, length: string.length))
            return string
        }
        let mentionColor = AccountColorManager.shared.palette(for: owner).tint700
        let formattedReferences = (Array(references) + storedDisplayMarkup(spoilersOnly: true)).compactMap { reference -> ChatAttributedBodyReference? in
            guard !reference.isLocallyHiddenByReport,
                  [.markup, .mention, .quote].contains(reference.kind) else {
                return nil
            }
            return ChatAttributedBodyReference(
                storageReference: reference,
                mentionColor: mentionColor
            )
        }
        return ChatAttributedBodyFormatter.format(
            body: body,
            references: formattedReferences,
            attributes: attrs,
            searchedText: searchedText,
            searchedTextColor: searchedTextColor
        )
    }
    
    open func createLegacyBody() {
        var out: String = legacyBody//.xmlEscaping(reverse: false)
//        print(legacyBody)
        references.forEach {
            reference in
            
            reference.owner = self.owner
            reference.jid = self.opponent
            reference.messageId = self.primary
            
            let fallback: String?
            switch reference.kind {
            case .media, .voice:
                guard let source = reference.fileSharingURI else { return }
                let uri = conversationType == .regular && reference.conversationType == .regular
                    ? ChatAttachmentWebLink.make(metadata: reference.metadata, source: source) ?? source
                    : source
                fallback = reference.kind == .media ? uri :
                    "Voice message (duration \(TimeInterval(reference.metadata?["duration"] as? Double ?? 0).minuteFormatedString) sec)\n\(uri)"
            default:
                return
            }
            guard let fallback, fallback.isNotEmpty else { return }

            let scalars = Array(out.xmlEscaping(reverse: false).unicodeScalars)
            if reference.begin >= 0, reference.end > reference.begin, reference.end <= scalars.count,
               String(String.UnicodeScalarView(scalars[reference.begin..<reference.end])) == fallback.xmlEscaping(reverse: false) {
                return
            }

            if out.isNotEmpty, !out.hasSuffix("\n") {
                out.append("\n")
            }
            reference.begin = out.xmlEscaping(reverse: false).unicodeScalars.count
            out += fallback
            reference.end = out.xmlEscaping(reverse: false).unicodeScalars.count
        }
//        out = [out, body].joined()
        references.forEach {
            reference in
            switch reference.kind {
            case .quote:
                // A prepared forwarding carrier already contains the exact
                // authored wire body; rebuilding from elided display text
                // would remove donated originals and existing file fallbacks.
                guard systemMetadata?["forwardPreparedVersion"] as? Int != 1 else { return }
                out = body
                    .xmlEscaping(reverse: false)
                    .replacingOccurrences(of: "\n",
                                          with: "\n>".xmlEscaping(reverse: false),
                                          options: [],
                                          range: Range<String.Index>(NSRange(location: reference.begin,
                                                                             length: reference.end),
                                                                     in: body.xmlEscaping(reverse: false)))
            default: break
            }
        }
        legacyBody = out
    }
    
    
    public static func getGroupchatAuthorNickname(_ references: [MessageReferenceStorageItem]) -> String? {
        let groupchatMetadata = references.first(where: { $0.kind == .groupchat })?.metadata
        return nonEmptyGroupAuthorValue(groupchatMetadata?["nickname"])
            ?? nonEmptyGroupAuthorValue(groupchatMetadata?["jid"])
    }
    
    public static func groupchatMessageAuthorJid(_ references: [MessageReferenceStorageItem]) -> String? {
        let groupchatMetadata = references.first(where: { $0.kind == .groupchat })?.metadata
        return nonEmptyGroupAuthorValue(groupchatMetadata?["jid"])
    }
    
    public static func groupchatMessageAuthorId(_ references: [MessageReferenceStorageItem]) -> String? {
        let groupchatMetadata = references.first(where: { $0.kind == .groupchat })?.metadata
        return nonEmptyGroupAuthorValue(groupchatMetadata?["id"])
    }
}

/// Original plaintext source with only the exact server-generated MAM prefix
/// removed. Cached display content and the row's mutable MAM ID are not proof.
struct ArchivePlaintextMAMSource {
    let fingerprint: Data
    let authoredPayloadFingerprint: Data
    let transportTransparentFingerprint: Data?
    let bareAuthor: Data?
    let bareRecipient: Data?
    let archiveID: ArchiveCursor
    let date: Date
    private let rootMessageIDDigest: Data?
    private let fullFromDigest: Data?
    private let fullToDigest: Data?
    private let nontransportChildrenFingerprint: Data
    private let transportChildrenFingerprint: Data
    private let hasRewrite: Bool

    /// Numeric diagnostics only. Child classification never removes those
    /// children from the transparent proof used for duplicate admission.
    func duplicateProbe(comparedTo other: ArchivePlaintextMAMSource,
        sameQuery: Bool, canonicalFork: Bool) -> Int {
        var flags = sameQuery ? 2 : 0
        if let proof = transportTransparentFingerprint,
           let otherProof = other.transportTransparentFingerprint, proof == otherProof { flags |= 1 }
        if rootMessageIDDigest != other.rootMessageIDDigest { flags |= 4 }
        if bareAuthor != nil, bareAuthor == other.bareAuthor, fullFromDigest != other.fullFromDigest { flags |= 8 }
        if bareRecipient != nil, bareRecipient == other.bareRecipient, fullToDigest != other.fullToDigest { flags |= 16 }
        if nontransportChildrenFingerprint != other.nontransportChildrenFingerprint { flags |= 32 }
        if transportChildrenFingerprint != other.transportChildrenFingerprint { flags |= 64 }
        if hasRewrite || other.hasRewrite { flags |= 128 }
        if canonicalFork { flags |= 256 }
        return flags
    }

    func hasDistinctAuthoredContent(from other: ArchivePlaintextMAMSource) -> Bool {
        if authoredPayloadFingerprint != other.authoredPayloadFingerprint { return true }
        guard let bareAuthor, let otherAuthor = other.bareAuthor else { return false }
        return bareAuthor != otherAuthor
    }

    /// Full original wire source for duplicate-UID conflict detection. Unlike
    /// archive identity comparison, this includes every child and attribute.
    static func originalWireFingerprint(message: XMPPMessage) -> Data? {
        guard message.xmlString.utf8.count <= 1_048_576,
              SCEReceivePolicy.matches(message, name: "message", namespace: "jabber:client") else { return nil }
        var data = Data(), remainingNodes = 4096
        guard encode(message, into: &data, remainingNodes: &remainingNodes, depth: 1) else { return nil }
        return Data(CryptoKit.SHA256.hash(data: data))
    }

    static func make(
        message: XMPPMessage, archiveOwner: String,
        expectedArchiveID: String?, expectedDate: Date?
    ) -> ArchivePlaintextMAMSource? {
        guard message.xmlString.utf8.count <= 1_048_576,
              SCEReceivePolicy.matches(message, name: "message", namespace: "jabber:client"),
              archiveOwner.isNotEmpty else { return nil }
        let elements = message.children?.compactMap { $0 as? DDXMLElement } ?? []
        guard elements.count >= 3 else { return nil }
        let archived = elements[0], stanzaID = elements[1], time = elements[2]
        guard SCEReceivePolicy.matches(archived, name: "archived", namespace: "urn:xmpp:mam:tmp"),
              SCEReceivePolicy.matches(stanzaID, name: "stanza-id", namespace: "urn:xmpp:sid:0"),
              SCEReceivePolicy.matches(time, name: "time", namespace: "https://xabber.com/protocol/delivery"),
              exactAttributeNames(archived, are: ["by", "id"]),
              exactAttributeNames(stanzaID, are: ["by", "id"]),
              exactAttributeNames(time, are: ["by", "stamp"]),
              isEmptyMetadata(archived), isEmptyMetadata(stanzaID), isEmptyMetadata(time),
              exact(archived.attributeStringValue(forName: "by"), archiveOwner),
              exact(stanzaID.attributeStringValue(forName: "by"), archiveOwner),
              exact(time.attributeStringValue(forName: "by"), archiveOwner),
              let rawID = archived.attributeStringValue(forName: "id"),
              let archiveID = ArchiveCursor(rawValue: rawID),
              exact(stanzaID.attributeStringValue(forName: "id"), rawID),
              expectedArchiveID.map({ exact(rawID, $0) }) ?? true,
              let date = time.attributeStringValue(forName: "stamp")?.xmppDate,
              expectedDate.map({ abs(date.timeIntervalSince($0)) < 0.000001 }) ?? true else { return nil }
        var data = Data(), remainingNodes = 4096
        guard encode(message, into: &data, remainingNodes: &remainingNodes, depth: 0) else { return nil }
        let from = message.attributeStringValue(forName: "from"), to = message.attributeStringValue(forName: "to")
        let bareFrom = message.from?.bare, bareTo = message.to?.bare
        var transparentFingerprint: Data?
        if let from, let to, let bareFrom, let bareTo, bareFrom.isNotEmpty, bareTo.isNotEmpty,
           exact(from.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init), bareFrom),
           exact(to.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init), bareTo) {
            var transparent = Data(), remainingTransparentNodes = 4096
            guard encode(message, into: &transparent, remainingNodes: &remainingTransparentNodes,
                depth: 0, transparentAddresses: (bareFrom, bareTo)) else { return nil }
            transparentFingerprint = Data(CryptoKit.SHA256.hash(data: transparent))
        }
        var nontransportChildren = Data(), transportChildren = Data(), remainingProbeNodes = 4096
        var omittedPrefix = 3
        for node in message.children ?? [] {
            if let child = node as? DDXMLElement {
                if omittedPrefix > 0 { omittedPrefix -= 1; continue }
                if isTransportChild(child) {
                    guard encode(child, into: &transportChildren, remainingNodes: &remainingProbeNodes, depth: 1) else { return nil }
                } else {
                    guard encode(child, into: &nontransportChildren, remainingNodes: &remainingProbeNodes, depth: 1) else { return nil }
                }
            } else if node.kind == XMLTextKind,
                      !(node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard append("text", to: &nontransportChildren),
                      append(node.stringValue ?? "", to: &nontransportChildren) else { return nil }
            }
        }
        var authored = Data(), remainingAuthoredNodes = 4096
        let admittedReferences = admittedMessageContentReferenceIndices(in: message)
        var referenceIndex = 0
        for element in elements.dropFirst(3) {
            let isBody = SCEReceivePolicy.matches(element, name: "body", namespace: "jabber:client")
            let isReference = SCEReceivePolicy.matches(element, name: "reference", namespace: "https://xabber.com/protocol/references")
            let isKnownReference = isReference && admittedReferences.contains(referenceIndex) && isAuthoredReference(element)
            if isReference { referenceIndex += 1 }
            guard isBody || isKnownReference else { continue }
            guard encode(element, into: &authored, remainingNodes: &remainingAuthoredNodes,
                depth: 1) else { return nil }
        }
        return ArchivePlaintextMAMSource(
            fingerprint: Data(CryptoKit.SHA256.hash(data: data)),
            authoredPayloadFingerprint: Data(CryptoKit.SHA256.hash(data: authored)),
            transportTransparentFingerprint: transparentFingerprint,
            bareAuthor: bareFrom.map { Data($0.utf8) }, bareRecipient: bareTo.map { Data($0.utf8) },
            archiveID: archiveID, date: date,
            rootMessageIDDigest: message.attributeStringValue(forName: "id").map { Data(CryptoKit.SHA256.hash(data: Data($0.utf8))) },
            fullFromDigest: from.map { Data(CryptoKit.SHA256.hash(data: Data($0.utf8))) },
            fullToDigest: to.map { Data(CryptoKit.SHA256.hash(data: Data($0.utf8))) },
            nontransportChildrenFingerprint: Data(CryptoKit.SHA256.hash(data: nontransportChildren)),
            transportChildrenFingerprint: Data(CryptoKit.SHA256.hash(data: transportChildren)),
            hasRewrite: elements.dropFirst(3).contains { ["https://xabber.com/protocol/rewrite",
                "urn:xmpp:message-correct:0", "urn:xmpp:message-retract:0", "urn:xmpp:message-retract:1"].contains($0.uri ?? "") })
    }

    private static func isTransportChild(_ element: DDXMLElement) -> Bool {
        SCEReceivePolicy.matches(element, name: "archived", namespace: "urn:xmpp:mam:tmp")
            || SCEReceivePolicy.matches(element, name: "stanza-id", namespace: "urn:xmpp:sid:0")
            || SCEReceivePolicy.matches(element, name: "origin-id", namespace: "urn:xmpp:sid:0")
            || SCEReceivePolicy.matches(element, name: "time", namespace: "https://xabber.com/protocol/delivery")
    }

    private static func exact(_ lhs: String?, _ rhs: String) -> Bool {
        lhs.map { Data($0.utf8) == Data(rhs.utf8) } ?? false
    }

    private static func isAuthoredReference(_ element: DDXMLElement) -> Bool {
        guard SCEReceivePolicy.matches(element, name: "reference", namespace: "https://xabber.com/protocol/references"),
              let kind = getReferenceType(element) else { return false }
        let markup = "https://xabber.com/protocol/markup"
        if kind == "markup" {
            return (["bold", "underline", "strike", "italic", "link"] + MessageMarkup.structural).contains {
                !SCEReceivePolicy.children(of: element, named: $0, xmlns: markup).isEmpty }
        }
        if kind == "mention" {
            let uri = SCEReceivePolicy.children(of: element, named: "mention", xmlns: markup).first?.stringValue
                ?? SCEReceivePolicy.children(of: element, named: "link", xmlns: markup).first?.stringValue
            return uri?.hasPrefix("xmpp:") == true
        }
        return true
    }

    private static func exactAttributeNames(_ element: DDXMLElement, are expected: Set<String>) -> Bool {
        let attributes = element.attributes ?? []
        return attributes.count == expected.count && attributes.allSatisfy {
            ($0.uri ?? "").isEmpty && expected.contains($0.localName ?? "")
        }
    }

    private static func isEmptyMetadata(_ element: DDXMLElement) -> Bool {
        (element.children ?? []).allSatisfy {
            $0.kind == XMLTextKind && ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Attribute order/prefix spelling are serialization details; root
    /// indentation is not message content. All other text/payload is retained.
    private static func encode(_ element: DDXMLElement, into data: inout Data,
        remainingNodes: inout Int, depth: Int, transparentAddresses: (String, String)? = nil) -> Bool {
        guard depth <= 32, remainingNodes > 0 else { return false }
        remainingNodes -= 1
        guard append("element", to: &data), append(element.uri ?? "", to: &data),
              append(element.localName ?? "", to: &data) else { return false }
        let sourceAttributes = element.attributes ?? []
        guard sourceAttributes.count <= 128, remainingNodes >= sourceAttributes.count else { return false }
        remainingNodes -= sourceAttributes.count
        let attributes = sourceAttributes.filter {
            !(depth == 0 && transparentAddresses != nil && ($0.uri ?? "").isEmpty && $0.localName == "id")
        }.sorted {
            Data((($0.uri ?? "") + "\u{0}" + ($0.localName ?? "")).utf8)
                .lexicographicallyPrecedes(Data((($1.uri ?? "") + "\u{0}" + ($1.localName ?? "")).utf8))
        }
        for attribute in attributes {
            var value = attribute.stringValue ?? ""
            if depth == 0, (attribute.uri ?? "").isEmpty, let addresses = transparentAddresses {
                if attribute.localName == "from" { value = addresses.0 }
                if attribute.localName == "to" { value = addresses.1 }
            }
            guard append("attribute", to: &data), append(attribute.uri ?? "", to: &data),
                  append(attribute.localName ?? "", to: &data),
                  append(value, to: &data) else { return false }
        }
        guard append("children", to: &data) else { return false }
        var omittedPrefix = depth == 0 ? 3 : 0
        for node in element.children ?? [] {
            if let child = node as? DDXMLElement {
                if omittedPrefix > 0 { omittedPrefix -= 1; continue }
                guard encode(child, into: &data, remainingNodes: &remainingNodes, depth: depth + 1) else { return false }
            } else if node.kind == XMLTextKind {
                let text = node.stringValue ?? ""
                if depth == 0, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard remainingNodes > 0 else { return false }
                remainingNodes -= 1
                guard append("text", to: &data), append(text, to: &data) else { return false }
            } else { return false }
        }
        return append("end", to: &data)
    }

    private static func append(_ value: String, to data: inout Data) -> Bool {
        guard data.count <= 1_048_576 - 8,
              value.utf8.count <= 1_048_576 - 8 - data.count else { return false }
        var length = UInt64(value.utf8.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(contentsOf: value.utf8)
        return true
    }
}

enum ChatLocalHistoryLinkedIndex {
    /// One caller-owned Realm write attempt only; never reuse after rollback.
    final class BatchContext {
        fileprivate let onRangeQueries: ((Int) -> Void)?
        private var lastPrimaryByScope: [Data: String] = [:]

        init(onRangeQueries: ((Int) -> Void)? = nil) {
            self.onRangeQueries = onRangeQueries
        }

        fileprivate func primary(for message: MessageStorageItem) -> String? {
            lastPrimaryByScope[scopeKey(for: message)]
        }

        fileprivate func remember(_ message: MessageStorageItem) {
            guard !message.isInvalidated, message.realm != nil, !message.isDeleted,
                  message.primary.isNotEmpty, message.owner.isNotEmpty, message.opponent.isNotEmpty,
                  message.historyLinkedIndexVersion == ChatLocalHistoryIndexStorageItem.currentVersion else { return }
            lastPrimaryByScope[scopeKey(for: message)] = message.primary
        }

        private func scopeKey(for message: MessageStorageItem) -> Data {
            Data(ChatLocalHistoryIndexStorageItem.genPrimary(owner: message.owner, jid: message.opponent,
                conversationType: message.conversationType).utf8)
        }
    }

    static func state(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        in realm: Realm
    ) -> ChatLocalHistoryIndexStorageItem? {
        realm.object(
            ofType: ChatLocalHistoryIndexStorageItem.self,
            forPrimaryKey: ChatLocalHistoryIndexStorageItem.genPrimary(
                owner: owner,
                jid: jid,
                conversationType: conversationType
            )
        )
    }

    static func upsert(
        _ message: MessageStorageItem,
        in realm: Realm,
        neighborMaterializationObserver: ((Int) -> Void)? = nil,
        batchContext: BatchContext? = nil
    ) {
        precondition(realm.isInWriteTransaction, "History index updates must share the message write transaction")
        // Counts range-query candidates materialized by this upsert, excluding
        // exact primary-key lookups and the explicit legacy rebuild path.
        var materializedNeighborCount = 0
        var rangeQueryCount = 0
        // Endpoint replays inherit old links; only a proved interior bracket can seed reuse.
        var establishedNeighbors = false
        defer {
            batchContext?.onRangeQueries?(rangeQueryCount)
            if establishedNeighbors { batchContext?.remember(message) }
            neighborMaterializationObserver?(materializedNeighborCount)
        }
        guard message.primary.isNotEmpty,
              message.owner.isNotEmpty,
              message.opponent.isNotEmpty else {
            return
        }

        if state(
            owner: message.owner,
            jid: message.opponent,
            conversationType: message.conversationType,
            in: realm
        ) == nil,
        scopedMessages(for: message, in: realm).first != nil {
            try? rebuildConversation(
                owner: message.owner,
                jid: message.opponent,
                conversationType: message.conversationType,
                in: realm
            )
            return
        }

        let state = ensureState(for: message, in: realm)
        if message.historyLinkedIndexVersion == ChatLocalHistoryIndexStorageItem.currentVersion {
            detach(message, state: state, in: realm)
        }
        guard !message.isDeleted else { return }

        guard let newestPrimary = state.newestMessagePrimary,
              let newest = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: newestPrimary) else {
            linkOnly(message, state: state)
            return
        }

        let messageOrder = MessageHistoryOrderKey(message: message)
        if !(messageOrder < MessageHistoryOrderKey(message: newest)) {
            newest.historyNextMessagePrimary = message.primary
            message.historyPreviousMessagePrimary = newest.primary
            message.historyNextMessagePrimary = nil
            message.historyLinkedIndexVersion = ChatLocalHistoryIndexStorageItem.currentVersion
            state.newestMessagePrimary = message.primary
            state.indexedVisibleCount += 1
            return
        }

        if let oldestPrimary = state.oldestMessagePrimary,
           let oldest = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: oldestPrimary),
           !(MessageHistoryOrderKey(message: oldest) < messageOrder) {
            oldest.historyPreviousMessagePrimary = message.primary
            message.historyPreviousMessagePrimary = nil
            message.historyNextMessagePrimary = oldest.primary
            message.historyLinkedIndexVersion = ChatLocalHistoryIndexStorageItem.currentVersion
            state.oldestMessagePrimary = message.primary
            state.indexedVisibleCount += 1
            return
        }

        let previous: MessageStorageItem?
        let next: MessageStorageItem?
        if let hint = batchContext?.primary(for: message),
           let neighbors = adjacentNeighbors(of: message, order: messageOrder, around: hint, state: state, in: realm) {
            previous = neighbors.0
            next = neighbors.1
        } else {
            let candidates = scopedMessages(for: message, in: realm)
            rangeQueryCount = 2
            previous = neighbor(of: message, before: true, candidates: candidates)
            next = neighbor(of: message, before: false, candidates: candidates)
            materializedNeighborCount = (previous == nil ? 0 : 1) + (next == nil ? 0 : 1)
        }

        message.historyPreviousMessagePrimary = previous?.primary
        message.historyNextMessagePrimary = next?.primary
        message.historyLinkedIndexVersion = ChatLocalHistoryIndexStorageItem.currentVersion
        previous?.historyNextMessagePrimary = message.primary
        next?.historyPreviousMessagePrimary = message.primary
        state.indexedVisibleCount += 1
        establishedNeighbors = true
    }

    private static func adjacentNeighbors(
        of message: MessageStorageItem, order: MessageHistoryOrderKey, around primary: String,
        state: ChatLocalHistoryIndexStorageItem, in realm: Realm
    ) -> (MessageStorageItem, MessageStorageItem)? {
        func valid(_ candidate: MessageStorageItem) -> Bool {
            candidate.primary != message.primary && !candidate.isDeleted &&
                candidate.historyLinkedIndexVersion == ChatLocalHistoryIndexStorageItem.currentVersion &&
                candidate.owner == message.owner && candidate.opponent == message.opponent &&
                candidate.conversationType_ == message.conversationType_
        }
        guard state.version == ChatLocalHistoryIndexStorageItem.currentVersion,
              state.owner == message.owner, state.jid == message.opponent,
              state.conversationType_ == message.conversationType_,
              let hint = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary), valid(hint) else { return nil }
        let hintOrder = MessageHistoryOrderKey(message: hint)
        if hintOrder < order {
            guard let nextPrimary = hint.historyNextMessagePrimary,
                  let next = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: nextPrimary), valid(next),
                  next.historyPreviousMessagePrimary == hint.primary,
                  order < MessageHistoryOrderKey(message: next) else { return nil }
            return (hint, next)
        }
        guard order < hintOrder, let previousPrimary = hint.historyPreviousMessagePrimary,
              let previous = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: previousPrimary), valid(previous),
              previous.historyNextMessagePrimary == hint.primary,
              MessageHistoryOrderKey(message: previous) < order else { return nil }
        return (previous, hint)
    }

    private static func neighbor(
        of message: MessageStorageItem,
        before: Bool,
        candidates: Results<MessageStorageItem>
    ) -> MessageStorageItem? {
        let position = MessageHistoryPositionComponents.make(
            primary: message.primary,
            archivedId: nil,
            messageId: message.messageId,
            date: message.date
        )
        let fields: [(String, NSNumber)] = [
            ("historyPositionOrdinal", NSNumber(value: position.ordinal)),
            ("historyPositionKind", NSNumber(value: position.kind)),
            ("historyPositionHigh", NSNumber(value: position.high)),
            ("historyPositionLow", NSNumber(value: position.low)),
            ("historyPositionDiscriminator", NSNumber(value: position.discriminator))
        ]
        var equalPrefix: [NSPredicate] = []
        var branches: [NSPredicate] = []
        let comparison = before ? "<" : ">"
        for (key, value) in fields {
            branches.append(NSCompoundPredicate(andPredicateWithSubpredicates:
                equalPrefix + [NSPredicate(format: "%K \(comparison) %@", key, value)]
            ))
            equalPrefix.append(NSPredicate(format: "%K == %@", key, value))
        }
        // Keep the complete local tuple used by the reader's keyset queries.
        // Realm selects the nearest result without hydrating/sorting history
        // in Swift; an opaque MAM cursor never supplies the ordering.
        return candidates
            .filter(NSCompoundPredicate(orPredicateWithSubpredicates: branches))
            .sorted(by: fields.map {
                RealmSwift.SortDescriptor(keyPath: $0.0, ascending: !before)
            })
            .first
    }

    static func rebuildConversation(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        in realm: Realm
    ) throws {
        let all = realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@",
            owner,
            jid,
            conversationType.rawValue
        )
        let orderedVisible = all
            .filter("isDeleted == false")
            .sorted {
                MessageHistoryOrderKey(message: $0) < MessageHistoryOrderKey(message: $1)
            }
        let update = {
            for message in all {
                message.historyPreviousMessagePrimary = nil
                message.historyNextMessagePrimary = nil
                message.historyLinkedIndexVersion = 0
            }

            let state = ensureState(
                owner: owner,
                jid: jid,
                conversationType: conversationType,
                in: realm
            )
            for (index, message) in orderedVisible.enumerated() {
                message.historyPreviousMessagePrimary = index > 0 ? orderedVisible[index - 1].primary : nil
                message.historyNextMessagePrimary = index + 1 < orderedVisible.count ? orderedVisible[index + 1].primary : nil
                message.historyLinkedIndexVersion = ChatLocalHistoryIndexStorageItem.currentVersion
            }
            state.oldestMessagePrimary = orderedVisible.first?.primary
            state.newestMessagePrimary = orderedVisible.last?.primary
            state.indexedVisibleCount = orderedVisible.count
            state.version = ChatLocalHistoryIndexStorageItem.currentVersion
        }

        if realm.isInWriteTransaction {
            update()
        } else {
            try realm.write(update)
        }
    }

    private static func ensureState(
        for message: MessageStorageItem,
        in realm: Realm
    ) -> ChatLocalHistoryIndexStorageItem {
        ensureState(
            owner: message.owner,
            jid: message.opponent,
            conversationType: message.conversationType,
            in: realm
        )
    }

    private static func ensureState(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        in realm: Realm
    ) -> ChatLocalHistoryIndexStorageItem {
        let primary = ChatLocalHistoryIndexStorageItem.genPrimary(
            owner: owner,
            jid: jid,
            conversationType: conversationType
        )
        if let state = realm.object(ofType: ChatLocalHistoryIndexStorageItem.self, forPrimaryKey: primary) {
            state.version = ChatLocalHistoryIndexStorageItem.currentVersion
            return state
        }
        let state = ChatLocalHistoryIndexStorageItem()
        state.primary = primary
        state.owner = owner
        state.jid = jid
        state.conversationType_ = conversationType.rawValue
        state.version = ChatLocalHistoryIndexStorageItem.currentVersion
        realm.add(state, update: .modified)
        return state
    }

    private static func linkOnly(
        _ message: MessageStorageItem,
        state: ChatLocalHistoryIndexStorageItem
    ) {
        message.historyPreviousMessagePrimary = nil
        message.historyNextMessagePrimary = nil
        message.historyLinkedIndexVersion = ChatLocalHistoryIndexStorageItem.currentVersion
        state.oldestMessagePrimary = message.primary
        state.newestMessagePrimary = message.primary
        state.indexedVisibleCount = 1
    }

    private static func detach(
        _ message: MessageStorageItem,
        state: ChatLocalHistoryIndexStorageItem,
        in realm: Realm
    ) {
        let previous = message.historyPreviousMessagePrimary.flatMap {
            realm.object(ofType: MessageStorageItem.self, forPrimaryKey: $0)
        }
        let next = message.historyNextMessagePrimary.flatMap {
            realm.object(ofType: MessageStorageItem.self, forPrimaryKey: $0)
        }
        previous?.historyNextMessagePrimary = next?.primary
        next?.historyPreviousMessagePrimary = previous?.primary
        if state.oldestMessagePrimary == message.primary {
            state.oldestMessagePrimary = next?.primary
        }
        if state.newestMessagePrimary == message.primary {
            state.newestMessagePrimary = previous?.primary
        }
        state.indexedVisibleCount = max(0, state.indexedVisibleCount - 1)
        message.historyPreviousMessagePrimary = nil
        message.historyNextMessagePrimary = nil
        message.historyLinkedIndexVersion = 0
    }

    private static func scopedMessages(
        for message: MessageStorageItem,
        in realm: Realm
    ) -> Results<MessageStorageItem> {
        realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND isDeleted == false AND primary != %@",
            message.owner,
            message.opponent,
            message.conversationType.rawValue,
            message.primary
        )
    }
}

extension UIFont {
    
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits...) -> UIFont {
        let descriptor = self.fontDescriptor
            .withSymbolicTraits(UIFontDescriptor.SymbolicTraits(traits))
        return UIFont(descriptor: descriptor!, size: 0)
    }
    
    func boldItalic() -> UIFont {
        return withTraits(.traitBold, .traitItalic)
    }
    
    func bold() -> UIFont {
        return withTraits(.traitBold)
    }
    
    func italic() -> UIFont {
        return withTraits(.traitItalic)
    }
    
}
