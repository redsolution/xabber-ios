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
import XMPPFramework

private struct DisplayedMarkerIdentityBinding: Codable {
    let primary: String
    let owner: String
    let jid: String
    let conversationType: String
    let archiveID: String
    let rootID: String
}

struct DeferredDisplayedAcknowledgedMarker {
    enum Source: String, Codable { case normal, deferred }
    let primary: String
    let owner: String
    let jid: String
    let conversationType: String
    let archiveID: String
    let rootID: String
    let stanzaID: String
    let source: Source
}

private struct AcknowledgedMarkerBinding: Codable {
    let identity: DisplayedMarkerIdentityBinding
    let source: DeferredDisplayedAcknowledgedMarker.Source
    let stanzaID: String
}

/// Durable intent created atomically with an exact visible read. The message
/// itself owns the intent, so deleting the message/account also deletes it.
enum DeferredDisplayedMarkerStore {
    /// Transport validation alone is not enough: every cursor must resolve to
    /// exactly one persisted row in the same owner/peer/type scope, and only
    /// an exact visible-read intent can prove an incoming row was seen.
    static func planBackgroundPage(_ page: ValidatedArchiveTransportPage,
        conversation: ArchiveConversationKey, generation: UInt64, targetPrimary: String,
        frontier: ArchiveCursor?, in realm: Realm) -> DeferredDisplayedMarkerProofDecision {
        guard conversation.conversationType == .regular, generation > 0,
              let segment = page.segment, segment.isVerified, segment.reachesLiveEdge,
              segment.fingerprint == "session:\(generation)",
              page.intentionallyConsumedResultCount == 0,
              page.messagePrimaryIDs.count == segment.orderedArchiveIDs.count,
              Set(page.messagePrimaryIDs.map { Data($0.utf8) }).count == page.messagePrimaryIDs.count else { return .wait }
        let unresolved = realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND outgoing == false AND isRead == false AND liveUnreadMembershipUnknown == true",
            conversation.owner, conversation.jid, conversation.conversationTypeRaw)
        for row in unresolved {
            guard let cursor = ArchiveCursor(rawValue: row.mamArchiveId), segment.contains(cursor) else { return .wait }
        }
        let cursorIDs = segment.orderedArchiveIDs.map(\.rawValue)
        let rows = Array(realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND mamArchiveId IN %@",
            conversation.owner, conversation.jid, conversation.conversationTypeRaw, cursorIDs
        ))
        guard rows.count == cursorIDs.count,
              Set(rows.map { Data($0.primary.utf8) }) == Set(page.messagePrimaryIDs.map { Data($0.utf8) }) else { return .wait }
        var evidence: [ArchiveCursor: DeferredDisplayedMarkerRowEvidence] = [:]
        var target: ArchiveCursor?
        for row in rows {
            guard let cursor = ArchiveCursor(rawValue: row.mamArchiveId),
                  segment.contains(cursor), evidence[cursor] == nil,
                  !row.isDeleted, !row.isLocallyHiddenByReport else { return .wait }
            evidence[cursor] = row.outgoing ? .outgoing :
                (row.isRead && row.pendingDeferredDisplayed ? .incomingRead : .incomingUnread)
            if row.primary.utf8.elementsEqual(targetPrimary.utf8) {
                guard !row.outgoing, row.isRead, row.pendingDeferredDisplayed,
                      identityBinding(for: row, in: realm) != nil else { return .wait }
                target = cursor
            }
        }
        return DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:\(generation)", frontier: frontier, target: target, rows: evidence)
    }

    static func allowsNormalDisplayed(owner: String, jid: String,
        conversationType: ClientSynchronizationManager.ConversationType, in realm: Realm) -> Bool {
        guard conversationType == .regular else { return true }
        guard owner.isNotEmpty, jid.isNotEmpty else { return false }
        return realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND outgoing == false AND liveUnreadMembershipUnknown == true",
            owner, jid, conversationType.rawValue
        ).isEmpty
    }

    /// Rechecked at the stream delegate because a normal read can enqueue a
    /// marker before a late unknown ingress is committed.
    static func allowsNormalDisplayedAtWillSend(_ message: XMPPMessage, owner: String, in realm: Realm) -> Bool {
        guard let id = message.elementID, id.hasPrefix("ChatMarkers: "),
              message.element(forName: "displayed", xmlns: "urn:xmpp:chat-markers:0") != nil else { return true }
        guard let jid = message.to?.bare else { return false }
        let type = message.element(forName: "conversation", xmlns: "https://xabber.com/protocol/synchronization")?
            .attributeStringValue(forName: "type")
            .flatMap(ClientSynchronizationManager.ConversationType.init(rawValue:)) ?? .regular
        return allowsNormalDisplayed(owner: owner, jid: jid, conversationType: type, in: realm)
    }

    private static func identityBinding(for row: MessageStorageItem, in realm: Realm) -> DisplayedMarkerIdentityBinding? {
        guard !row.isInvalidated, row.conversationType == .regular, !row.outgoing,
              !row.isDeleted, !row.isLocallyHiddenByReport, !row.mamArchiveId.isEmpty,
              let stored = realm.object(ofType: MessageStanzaStorageItem.self,
                  forPrimaryKey: "\(row.primary)_stanza"), stored.owner == row.owner,
              let root = try? DDXMLDocument(xmlString: stored.stanza, options: 0).rootElement(),
              root.name == "message", let rootID = root.attributeStringValue(forName: "id"), !rootID.isEmpty,
              let from = root.attributeStringValue(forName: "from").flatMap(XMPPJID.init(string:)),
              let to = root.attributeStringValue(forName: "to").flatMap(XMPPJID.init(string:)),
              from.bare == row.opponent, to.bare == row.owner else { return nil }
        return DisplayedMarkerIdentityBinding(primary: row.primary, owner: row.owner,
            jid: row.opponent, conversationType: row.conversationType.rawValue,
            archiveID: row.mamArchiveId, rootID: rootID)
    }

    private static func encodedBinding(_ binding: DisplayedMarkerIdentityBinding) -> String? {
        guard let data = try? JSONEncoder().encode(binding) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func bindingMatches(_ json: String, row: MessageStorageItem, realm: Realm) -> Bool {
        guard let data = json.data(using: .utf8),
              let saved = try? JSONDecoder().decode(DisplayedMarkerIdentityBinding.self, from: data) else { return false }
        return bindingMatches(saved, row: row, realm: realm)
    }

    private static func bindingMatches(_ saved: DisplayedMarkerIdentityBinding, row: MessageStorageItem, realm: Realm) -> Bool {
        guard let current = identityBinding(for: row, in: realm) else { return false }
        return zip([saved.primary, saved.owner, saved.jid, saved.conversationType, saved.archiveID, saved.rootID],
                   [current.primary, current.owner, current.jid, current.conversationType, current.archiveID, current.rootID])
            .allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    static func acknowledgedFrontier(in segment: ArchiveCoverageSegment,
        conversation: ArchiveConversationKey, realm: Realm) -> ArchiveCursor? {
        for cursor in segment.orderedArchiveIDs.reversed() {
            let rows = realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND mamArchiveId == %@",
                conversation.owner, conversation.jid, conversation.conversationTypeRaw, cursor.rawValue)
            guard rows.count == 1, let row = rows.first else { continue }
            if row.displayedMarkerAcked,
               let data = row.displayedMarkerAcknowledgedBinding.data(using: .utf8),
               let saved = try? JSONDecoder().decode(AcknowledgedMarkerBinding.self, from: data),
               bindingMatches(saved.identity, row: row, realm: realm) {
                return cursor
            }
        }
        return nil
    }

    static func matchesAcknowledgedMarker(_ witness: DeferredDisplayedAcknowledgedMarker, in realm: Realm) -> Bool {
        guard let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: witness.primary),
              row.displayedMarkerAcked,
              let data = row.displayedMarkerAcknowledgedBinding.data(using: .utf8),
              let saved = try? JSONDecoder().decode(AcknowledgedMarkerBinding.self, from: data),
              saved.source == witness.source, saved.stanzaID.utf8.elementsEqual(witness.stanzaID.utf8),
              bindingMatches(saved.identity, row: row, realm: realm) else { return false }
        let binding = saved.identity
        return zip([binding.primary, binding.owner, binding.jid, binding.conversationType, binding.archiveID, binding.rootID],
                   [witness.primary, witness.owner, witness.jid, witness.conversationType, witness.archiveID, witness.rootID])
            .allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }

    static func acknowledgedMarkersNeedingResolution(owner: String, in realm: Realm,
        limit: Int = 100) -> [DeferredDisplayedAcknowledgedMarker] {
        guard owner.isNotEmpty, limit > 0 else { return [] }
        // Prefer recent candidates so old ACKs cannot consume the retry budget
        // ahead of a newer marker. Date is only a scheduling priority; the
        // resolver still requires verified archive coverage for ordering proof.
        let rows = realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND conversationType_ == %@ AND outgoing == false AND isRead == true AND displayedMarkerAcked == true",
            owner, ClientSynchronizationManager.ConversationType.regular.rawValue)
            .sorted(by: [SortDescriptor(keyPath: "date", ascending: false),
                         SortDescriptor(keyPath: "primary", ascending: false)])
        var result: [DeferredDisplayedAcknowledgedMarker] = []
        for row in rows {
            guard let data = row.displayedMarkerAcknowledgedBinding.data(using: .utf8),
                  let saved = try? JSONDecoder().decode(AcknowledgedMarkerBinding.self, from: data),
                  saved.source == .deferred, bindingMatches(saved.identity, row: row, realm: realm),
                  !realm.objects(MessageStorageItem.self).filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND outgoing == false AND isRead == true AND liveUnreadMembershipUnknown == true",
                    owner, row.opponent, row.conversationType.rawValue).isEmpty else { continue }
            let binding = saved.identity
            result.append(DeferredDisplayedAcknowledgedMarker(primary: binding.primary, owner: binding.owner,
                jid: binding.jid, conversationType: binding.conversationType, archiveID: binding.archiveID,
                rootID: binding.rootID, stanzaID: saved.stanzaID, source: .deferred))
            if result.count == limit { break }
        }
        return result
    }

    static func makeDeferredMarker(_ row: MessageStorageItem, in realm: Realm) -> XMPPMessage? {
        guard let binding = identityBinding(for: row, in: realm),
              row.pendingDeferredDisplayed, row.deferredDisplayedStanzaID.isNotEmpty,
              let jid = XMPPJID(string: binding.jid) else { return nil }
        let displayed = DDXMLElement(name: "displayed", xmlns: "urn:xmpp:chat-markers:0")
        displayed.addAttribute(withName: "id", stringValue: binding.rootID)
        // Xabber sync uses the owner-qualified stanza ID to bind this marker
        // to the recipient's authoritative archive. Do not manufacture one
        // from an unrelated MAM cursor or accept a foreign issuer.
        guard let stored = realm.object(ofType: MessageStanzaStorageItem.self,
                forPrimaryKey: "\(row.primary)_stanza"),
              let root = try? DDXMLDocument(xmlString: stored.stanza, options: 0).rootElement() else { return nil }
        let ownerIDs = root.elements(forName: "stanza-id").filter {
            $0.xmlns() == "urn:xmpp:sid:0" && $0.attributeStringValue(forName: "by") == binding.owner
        }
        guard ownerIDs.count == 1,
              let ownerID = ownerIDs[0].attributeStringValue(forName: "id"),
              ownerID.utf8.elementsEqual(binding.archiveID.utf8),
              let ownerStanzaID = ownerIDs[0].copy() as? DDXMLElement else { return nil }
        displayed.addChild(ownerStanzaID)
        let result = XMPPMessage(messageType: .chat, to: jid,
            elementID: row.deferredDisplayedStanzaID, child: displayed)
        let conversation = DDXMLElement(name: "conversation", xmlns: "https://xabber.com/protocol/synchronization")
        conversation.addAttribute(withName: "type", stringValue: row.conversationType.rawValue)
        conversation.addAttribute(withName: "jid", stringValue: binding.jid)
        result.addChild(conversation)
        return result
    }

    static func matchesDeferredAttempt(_ message: XMPPMessage, primary: String,
        generation: UInt64, in realm: Realm) -> Bool {
        guard let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
              row.pendingDeferredDisplayed, row.deferredDisplayedAttemptGeneration == String(generation),
              let id = message.elementID, id.utf8.elementsEqual(row.deferredDisplayedStanzaID.utf8),
              bindingMatches(row.deferredDisplayedAttemptBinding, row: row, realm: realm),
              let binding = identityBinding(for: row, in: realm), message.to?.bare == binding.jid,
              let displayed = message.element(forName: "displayed", xmlns: "urn:xmpp:chat-markers:0"),
              let target = displayed.attributeStringValue(forName: "id"),
              target.utf8.elementsEqual(binding.rootID.utf8),
              ownerStanzaIDMatches(displayed, owner: binding.owner, archiveID: binding.archiveID),
              let scope = message.element(forName: "conversation", xmlns: "https://xabber.com/protocol/synchronization"),
              scope.attributeStringValue(forName: "type") == binding.conversationType,
              scope.attributeStringValue(forName: "jid") == binding.jid else { return false }
        return true
    }

    private static func ownerStanzaIDMatches(_ element: DDXMLElement, owner: String, archiveID: String) -> Bool {
        let ids = element.elements(forName: "stanza-id").filter {
            $0.xmlns() == "urn:xmpp:sid:0" && $0.attributeStringValue(forName: "by") == owner
        }
        guard ids.count == 1, let id = ids[0].attributeStringValue(forName: "id") else { return false }
        return id.utf8.elementsEqual(archiveID.utf8)
    }

    /// Called before transmitting a normal marker. A server ACK can establish
    /// a frontier only when the marker targets this exact incoming stanza.
    @discardableResult
    static func prepareNormalMarker(primary: String, markerTargetID: String, stanzaID: String,
        owner: String, in realm: Realm) -> Bool {
        guard realm.isInWriteTransaction, !primary.isEmpty, !markerTargetID.isEmpty,
              !stanzaID.isEmpty, !owner.isEmpty,
              let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
              row.owner == owner, row.conversationType == .regular, !row.outgoing,
              !row.isDeleted, !row.isLocallyHiddenByReport,
              let binding = identityBinding(for: row, in: realm),
              binding.rootID.utf8.elementsEqual(markerTargetID.utf8),
              let encoded = encodedBinding(binding) else { return false }
        row.normalDisplayedStanzaID = stanzaID
        row.normalDisplayedAttemptBinding = encoded
        return true
    }

    @discardableResult
    static func enqueueVisibleRead(_ message: MessageStorageItem, in realm: Realm) -> Bool {
        guard realm.isInWriteTransaction, !message.isInvalidated,
              message.primary.isNotEmpty,
              let stored = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: message.primary),
              stored.isSameObject(as: message), stored.owner.isNotEmpty, stored.opponent.isNotEmpty,
              stored.conversationType == .regular, !stored.outgoing, stored.isRead,
              !stored.isDeleted, !stored.isLocallyHiddenByReport, stored.messageId.isNotEmpty else {
            return false
        }
        if !stored.pendingDeferredDisplayed || stored.deferredDisplayedStanzaID.isEmpty {
            stored.deferredDisplayedStanzaID = "deferred-displayed-\(UUID().uuidString)"
            stored.deferredDisplayedAttemptGeneration = ""
        }
        stored.pendingDeferredDisplayed = true
        return true
    }

    /// Record an attempt in the same transaction that authorizes the send.
    /// The caller must already have current scoped ledger proof.
    @discardableResult
    static func markAttempting(_ message: MessageStorageItem, connectionGeneration: UInt64,
        in realm: Realm) -> Bool {
        guard realm.isInWriteTransaction, connectionGeneration > 0, !message.isInvalidated,
              let stored = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: message.primary),
              stored.isSameObject(as: message), stored.pendingDeferredDisplayed,
              stored.deferredDisplayedStanzaID.isNotEmpty,
              let binding = identityBinding(for: stored, in: realm),
              let encoded = encodedBinding(binding) else { return false }
        stored.deferredDisplayedAttemptGeneration = String(connectionGeneration)
        stored.deferredDisplayedAttemptBinding = encoded
        return true
    }

    /// A witness can only be created by the primary tracker after both send
    /// and stream-management acknowledgement have been observed.
    @discardableResult
    static func acknowledgeTrackedMarkers(_ evidence: [PrimaryStreamAcknowledgedTransmission],
        owner: String, in realm: Realm) -> Int {
        acknowledgeTrackedMarkersAndCollect(evidence, owner: owner, in: realm).count
    }

    @discardableResult
    static func acknowledgeTrackedMarkersAndCollect(_ evidence: [PrimaryStreamAcknowledgedTransmission],
        owner: String, in realm: Realm) -> [DeferredDisplayedAcknowledgedMarker] {
        guard realm.isInWriteTransaction, owner.isNotEmpty else { return [] }
        let ids = Array(Set(evidence.map(\.stanza.stanzaId).filter { $0.isNotEmpty }))
        guard !ids.isEmpty else { return [] }
        let rows = Array(realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND (normalDisplayedStanzaID IN %@ OR deferredDisplayedStanzaID IN %@)",
            owner, ids, ids
        ))
        var acknowledged: [DeferredDisplayedAcknowledgedMarker] = []
        for row in rows {
            let normalMatches = row.normalDisplayedStanzaID.isNotEmpty && ids.contains(row.normalDisplayedStanzaID) &&
                bindingMatches(row.normalDisplayedAttemptBinding, row: row, realm: realm)
            let deferredMatches = row.pendingDeferredDisplayed && row.deferredDisplayedAttemptGeneration.isNotEmpty &&
                ids.contains(row.deferredDisplayedStanzaID) &&
                bindingMatches(row.deferredDisplayedAttemptBinding, row: row, realm: realm)
            guard normalMatches || deferredMatches else { continue }
            let source: DeferredDisplayedAcknowledgedMarker.Source = deferredMatches ? .deferred : .normal
            let attempt = deferredMatches ? row.deferredDisplayedAttemptBinding : row.normalDisplayedAttemptBinding
            let stanzaID = deferredMatches ? row.deferredDisplayedStanzaID : row.normalDisplayedStanzaID
            guard let data = attempt.data(using: .utf8),
                  let binding = try? JSONDecoder().decode(DisplayedMarkerIdentityBinding.self, from: data),
                  let encoded = try? JSONEncoder().encode(AcknowledgedMarkerBinding(identity: binding, source: source, stanzaID: stanzaID)),
                  let saved = String(data: encoded, encoding: .utf8) else { continue }
            row.displayedMarkerAcknowledgedBinding = saved
            if normalMatches {
                row.normalDisplayedStanzaID = ""
                row.normalDisplayedAttemptBinding = ""
            }
            if deferredMatches {
                row.pendingDeferredDisplayed = false
                row.deferredDisplayedStanzaID = ""
                row.deferredDisplayedAttemptGeneration = ""
                row.deferredDisplayedAttemptBinding = ""
            }
            row.displayedMarkerAcked = true
            acknowledged.append(DeferredDisplayedAcknowledgedMarker(primary: binding.primary,
                owner: binding.owner, jid: binding.jid, conversationType: binding.conversationType,
                archiveID: binding.archiveID, rootID: binding.rootID, stanzaID: stanzaID, source: source))
        }
        return acknowledged
    }

    static func pendingPrimaries(owner: String, jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        in realm: Realm, limit: Int = 100) -> [String] {
        guard owner.isNotEmpty, jid.isNotEmpty, conversationType == .regular, limit > 0 else { return [] }
        return realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND pendingDeferredDisplayed == true",
            owner, jid, conversationType.rawValue
        ).prefix(limit).map(\.primary)
    }
}

enum DeferredDisplayedMarkerRowEvidence: Equatable {
    case incomingRead
    case incomingUnread
    case outgoing
}

enum DeferredDisplayedMarkerProofDecision: Equatable {
    case wait
    case covered
    case send
}

/// A local timestamp or opaque archive UID spelling is never order proof.
/// The caller must bind this ledger and each unique row to the current scoped
/// account/conversation and to the prior displayed-marker frontier.
enum DeferredDisplayedMarkerProof {
    static func evaluate(segment: ArchiveCoverageSegment?, freshnessFingerprint: String,
        frontier: ArchiveCursor?, target: ArchiveCursor?,
        rows: [ArchiveCursor: DeferredDisplayedMarkerRowEvidence]) -> DeferredDisplayedMarkerProofDecision {
        guard let segment, segment.isVerified,
              segment.fingerprint == freshnessFingerprint,
              let target,
              let targetIndex = segment.index(of: target),
              rows[target] == .incomingRead else { return .wait }
        guard let frontier else {
            guard segment.reachesArchiveStart, targetIndex < 600 else { return .wait }
            for cursor in segment.orderedArchiveIDs[...targetIndex] {
                guard let row = rows[cursor], row != .incomingUnread else { return .wait }
            }
            return .send
        }
        guard let frontierIndex = segment.index(of: frontier) else { return .wait }
        guard targetIndex > frontierIndex else { return .covered }
        // Never convert a partial page into proof that an unseen gap is read.
        // Restrict per-evaluation work even for a very large retained ledger.
        guard targetIndex - frontierIndex <= 600 else { return .wait }
        for cursor in segment.orderedArchiveIDs[(frontierIndex + 1)...targetIndex] {
            guard let row = rows[cursor], row != .incomingUnread else { return .wait }
        }
        return .send
    }
}

/// Coordinates a visible-read intent without changing the open chat's target.
/// A permit is scoped to one session, one page and one exact marker stanza.
final class DeferredDisplayedMarkerCoordinator {
    static let shared = DeferredDisplayedMarkerCoordinator()

    private struct FrontierKey: Hashable {
        let owner: Data
        let jid: Data
        let type: Data
        let generation: UInt64
    }
    private struct Permit {
        let owner: String
        let conversation: ArchiveConversationKey
        let generation: UInt64
        let page: ValidatedArchiveTransportPage
        let targetPrimary: String
        let frontier: ArchiveCursor?
    }
    private let lock = NSLock()
    private var permits: [String: Permit] = [:]
    private var xabberFrontiers: [FrontierKey: ArchiveCursor] = [:]
    private var bootstrapAttempts: [FrontierKey: Int] = [:]

    /// Only the authenticated Xabber sync integration may publish this after
    /// validating server provenance, scope and current connection generation.
    func noteProvenXabberReadFrontier(owner: String, jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        generation: UInt64, cursor: ArchiveCursor) {
        guard owner.isNotEmpty, jid.isNotEmpty, conversationType == .regular, generation > 0 else { return }
        let key = FrontierKey(owner: Data(owner.utf8), jid: Data(jid.utf8),
            type: Data(conversationType.rawValue.utf8), generation: generation)
        lock.lock()
        xabberFrontiers = xabberFrontiers.filter {
            !($0.key.owner == key.owner && $0.key.jid == key.jid && $0.key.type == key.type && $0.key.generation != generation)
        }
        xabberFrontiers[key] = cursor
        lock.unlock()
        kick(owner: owner, jid: jid, conversationType: conversationType)
    }

    @discardableResult
    func consumeProvenXabberReadFrontier(owner: String, jid: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        generation: UInt64, expected: ArchiveCursor) -> Bool {
        let key = FrontierKey(owner: Data(owner.utf8), jid: Data(jid.utf8),
            type: Data(conversationType.rawValue.utf8), generation: generation)
        lock.lock(); defer { lock.unlock() }
        guard xabberFrontiers[key] == expected else { return false }
        xabberFrontiers.removeValue(forKey: key)
        return true
    }

    /// Bounded reconnect/ACK wake-up; each chat is deduplicated before a
    /// background page request and the engine coalesces matching requests.
    func kickPending(owner: String) {
        guard owner.isNotEmpty, let account = AccountManager.shared.find(for: owner) else { return }
        account.action { [weak self] account, stream in
            guard let self, AccountManager.shared.find(for: owner) === account,
                  let realm = try? WRealm.safe() else { return }
            let rows = realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND conversationType_ == %@ AND pendingDeferredDisplayed == true",
                owner, ClientSynchronizationManager.ConversationType.regular.rawValue)
            var seen = Set<Data>()
            for row in rows.prefix(100) where row.opponent.isNotEmpty {
                if seen.insert(Data(row.opponent.utf8)).inserted {
                    self.kick(owner: owner, jid: row.opponent, conversationType: .regular)
                }
            }
            let normal = realm.objects(MessageStorageItem.self).filter(
                "owner == %@ AND conversationType_ == %@ AND normalDisplayedStanzaID != ''",
                owner, ClientSynchronizationManager.ConversationType.regular.rawValue)
            let readyPrimaries = normal.prefix(100).compactMap { row -> String? in
                guard !row.outgoing, !row.isDeleted,
                      account.primaryStreamStanzaTracker.trackedStanza(stanzaId: row.normalDisplayedStanzaID) == nil else { return nil }
                return row.primary
            }
            for primary in readyPrimaries {
                account.chatMarkers.displayed(stream, message: primary)
            }
        }
    }

    func noteReadFrontierAttemptFailed(owner: String, jid: String,
        conversationType: ClientSynchronizationManager.ConversationType, generation: UInt64) {
        let key = FrontierKey(owner: Data(owner.utf8), jid: Data(jid.utf8),
            type: Data(conversationType.rawValue.utf8), generation: generation)
        lock.lock(); let canRetry = (bootstrapAttempts[key] ?? 0) < 2; lock.unlock()
        guard canRetry else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.kick(owner: owner, jid: jid, conversationType: conversationType)
        }
    }

    func kick(owner: String, jid: String, conversationType: ClientSynchronizationManager.ConversationType) {
        guard conversationType == .regular, owner.isNotEmpty, jid.isNotEmpty,
              let account = AccountManager.shared.find(for: owner) else { return }
        let key = ArchiveConversationKey(owner: owner, jid: jid, conversationType: conversationType)
        account.action { [weak self] account, stream in
            guard let self, AccountManager.shared.find(for: owner) === account,
                  let generation = account.archiveEngineConnectionGeneration(for: stream),
                  let realm = try? WRealm.safe(),
                  !DeferredDisplayedMarkerStore.pendingPrimaries(owner: owner, jid: jid,
                    conversationType: conversationType, in: realm).isEmpty else { return }
            Task {
                guard let page = try? await account.archiveEngine.reconcileLatestInBackground(
                    for: key, expectedGeneration: generation) else { return }
                account.action { [weak self] account, stream in
                    guard let self, AccountManager.shared.find(for: owner) === account,
                          account.archiveEngineConnectionGeneration(for: stream) == generation,
                          let segment = page.segment, let realm = try? WRealm.safe() else { return }
                    var needsBootstrap = false
                    let frontierKey = FrontierKey(owner: Data(owner.utf8), jid: Data(jid.utf8),
                        type: Data(conversationType.rawValue.utf8), generation: generation)
                    do {
                        try realm.write {
                            let acknowledged = DeferredDisplayedMarkerStore.acknowledgedFrontier(
                                in: segment, conversation: key, realm: realm)
                            self.lock.lock(); let synced = self.xabberFrontiers[frontierKey]; self.lock.unlock()
                            let frontiers = [acknowledged, synced].compactMap { $0 }
                                .filter { segment.index(of: $0) != nil }
                            let frontier = frontiers.max {
                                (segment.index(of: $0) ?? -1) < (segment.index(of: $1) ?? -1)
                            }
                            if frontier == nil && !segment.reachesArchiveStart {
                                needsBootstrap = true
                                return
                            }
                            for primary in page.messagePrimaryIDs.reversed() {
                                guard let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
                                      row.pendingDeferredDisplayed,
                                      account.primaryStreamStanzaTracker.trackedStanza(stanzaId: row.deferredDisplayedStanzaID) == nil else { continue }
                                let decision = DeferredDisplayedMarkerStore.planBackgroundPage(page, conversation: key,
                                    generation: generation, targetPrimary: primary, frontier: frontier, in: realm)
                                guard decision == .send || decision == .covered else { continue }
                                guard
                                      DeferredDisplayedMarkerStore.markAttempting(row, connectionGeneration: generation, in: realm),
                                      let marker = DeferredDisplayedMarkerStore.makeDeferredMarker(row, in: realm),
                                      let stanzaID = marker.elementID else { continue }
                                self.lock.lock()
                                self.permits[stanzaID] = Permit(owner: owner, conversation: key, generation: generation,
                                    page: page, targetPrimary: primary, frontier: frontier)
                                self.lock.unlock()
                                let result = account.sendPrimaryDisplayedWithoutQueue(marker)
                                guard let result, case .sent = result else {
                                    self.lock.lock(); self.permits.removeValue(forKey: stanzaID); self.lock.unlock()
                                    row.deferredDisplayedAttemptGeneration = ""
                                    row.deferredDisplayedAttemptBinding = ""
                                    continue
                                }
                                if let synced, synced == frontier {
                                    _ = self.consumeProvenXabberReadFrontier(owner: owner, jid: jid,
                                        conversationType: conversationType, generation: generation, expected: synced)
                                }
                                break
                            }
                        }
                    } catch {
                        DDLogDebug("Deferred displayed reconciliation failed")
                    }
                    if needsBootstrap {
                        self.lock.lock()
                        let attempts = self.bootstrapAttempts[frontierKey] ?? 0
                        let shouldRequest = attempts < 2
                        if shouldRequest { self.bootstrapAttempts[frontierKey] = attempts + 1 }
                        self.lock.unlock()
                        if shouldRequest {
                            let scheduled = account.syncManager.requestDeferredReadFrontier(
                                jid: jid, conversationType: conversationType, generation: generation)
                            if scheduled {
                                // The request correlation expires after 30 seconds. One
                                // bounded wake-up handles a missing response or nil mapping.
                                Task { [weak self] in
                                    try? await Task.sleep(nanoseconds: 31_000_000_000)
                                    self?.kick(owner: owner, jid: jid, conversationType: conversationType)
                                }
                            } else {
                                self.lock.lock(); self.bootstrapAttempts[frontierKey] = attempts; self.lock.unlock()
                            }
                        }
                    }
                }
            }
        }
    }

    /// The delegate consumes a permit once; a delayed or stale stanza is
    /// filtered rather than being sent or requeued without current proof.
    func allowsDeferredAtWillSend(_ message: XMPPMessage, owner: String,
        generation: UInt64?, in realm: Realm) -> Bool {
        guard let id = message.elementID, id.hasPrefix("deferred-displayed-") else { return true }
        lock.lock(); let permit = permits.removeValue(forKey: id); lock.unlock()
        guard let permit, permit.owner.utf8.elementsEqual(owner.utf8), generation == permit.generation,
              message.to?.bare == permit.conversation.jid else { return false }
        guard DeferredDisplayedMarkerStore.matchesDeferredAttempt(message, primary: permit.targetPrimary,
            generation: permit.generation, in: realm) else { return false }
        let decision = DeferredDisplayedMarkerStore.planBackgroundPage(permit.page, conversation: permit.conversation,
            generation: permit.generation, targetPrimary: permit.targetPrimary,
            frontier: permit.frontier, in: realm)
        return decision == .send || decision == .covered
    }

    #if DEBUG || CHAT_PERFORMANCE_LAB
    func installPermitForTests(id: String, conversation: ArchiveConversationKey,
        generation: UInt64, page: ValidatedArchiveTransportPage,
        targetPrimary: String, frontier: ArchiveCursor?) {
        lock.lock()
        permits[id] = Permit(owner: conversation.owner, conversation: conversation,
            generation: generation, page: page, targetPrimary: targetPrimary, frontier: frontier)
        lock.unlock()
    }
    #endif
}

enum GroupDisplayedMarkerCodec {
    static let markerNamespace = "urn:xmpp:chat-markers:0"
    static let stanzaIDNamespace = "urn:xmpp:sid:0"

    static func make(
        originID: String,
        groupStanzaID: String,
        groupJID rawGroupJID: String
    ) -> DDXMLElement? {
        let originID = originID.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupStanzaID = groupStanzaID.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupJID = GroupStorageKey.bareJID(rawGroupJID)
        guard !originID.isEmpty, !groupStanzaID.isEmpty, !groupJID.isEmpty else {
            return nil
        }
        let displayed = DDXMLElement(name: "displayed", xmlns: markerNamespace)
        displayed.addAttribute(withName: "id", stringValue: originID)
        let stanzaID = DDXMLElement(name: "stanza-id", xmlns: stanzaIDNamespace)
        stanzaID.addAttribute(withName: "by", stringValue: groupJID)
        stanzaID.addAttribute(withName: "id", stringValue: groupStanzaID)
        displayed.addChild(stanzaID)
        return displayed
    }
}

class ChatMarkersManager: AbstractXMPPManager {
    
    enum BurnMessagesTimerValues: Int {
        case off = 0
        case s5 = 5
        case s10 = 10
        case s15 = 15
        case s30 = 30
        case m1 = 60
        case m5 = 300
        case m10 = 600
        case m15 = 900
        
        static func verbose(_ value: BurnMessagesTimerValues) -> String {
            switch value {
                case .off:
                    return L10n.text(
                        "chat__self_destruct_timer__off",
                        fallback: "Off"
                    )
                case .s5, .s10, .s15, .s30:
                    return L10n.plural(
                        "chat__self_destruct_timer__seconds_count",
                        count: value.rawValue,
                        fallback: "%lld seconds"
                    )
                case .m1, .m5, .m10, .m15:
                    return L10n.plural(
                        "chat__self_destruct_timer__minutes_count",
                        count: value.rawValue / 60,
                        fallback: "%lld minutes"
                    )
            }
        }
        
        static func values() -> [BurnMessagesTimerValues] {
            return [.off, .s5, .s10, .s15, .s30, .m1, .m5, .m10, .m15]
        }
        
        static func allVerboseValues() -> [String] {
            return BurnMessagesTimerValues
                .values()
                .compactMap { return BurnMessagesTimerValues.verbose($0) }
        }
    }
    
    var checkMarkersAvailabilityCallback: ((String) -> Bool)?
    
    private func isAvailable(for jid: String) -> Bool {
        return true
    }
    
    override func namespaces() -> [String] {
        return ["urn:xmpp:chat-markers:0"]
    }
    
    override func getPrimaryNamespace() -> String {
        return namespaces().first!
    }
    
    var child: DDXMLElement {
        get {
            return DDXMLElement(name: "markable", xmlns: "urn:xmpp:chat-markers:0")
        }
    }
    
    private lazy var afterburnCleanupQueue = DispatchQueue(
        label: "xabber.chatmarkers.afterburn.\(self.owner)"
    )
    private let cleanupStateLock = NSLock()
    private var afterburnTimer: DispatchSourceTimer?
    private var isCleanupRunning = false
    private var needsAnotherPass = false

    internal var afterburnCleanupInterval: DispatchTimeInterval { .seconds(1) }
    internal var afterburnCleanupLeeway: DispatchTimeInterval { .milliseconds(250) }
    internal var afterburnCleanupIntervalSeconds: TimeInterval { 1.0 }
    internal var afterburnCleanupLeewayMilliseconds: Int { 250 }
    
    override init(withOwner owner: String) {
        super.init(withOwner: owner)
        updateDeleteEphemeralMessagesTimer()
    }
    
    init(withOwner owner: String, withoutAfterburnTimer: Bool) {
        super.init(withOwner: owner)
    }

    deinit {
        self.invalidateAfterburnTimer()
    }
    
    public func updateDeleteEphemeralMessagesTimer() {
        self.deleteEphemeralMessages()
        self.afterburnCleanupQueue.async { [weak self] in
            guard let self else { return }
            self.invalidateAfterburnTimer()
            guard CommonConfigManager.shared.config.afterburn_at_default else {
                return
            }

            let timer = DispatchSource.makeTimerSource(queue: self.afterburnCleanupQueue)
            timer.schedule(
                deadline: .now() + self.afterburnCleanupInterval,
                repeating: self.afterburnCleanupInterval,
                leeway: self.afterburnCleanupLeeway
            )
            timer.setEventHandler { [weak self] in
                self?.deleteEphemeralMessages()
            }
            self.afterburnTimer = timer
            timer.resume()
        }
    }
    
    public func deleteEphemeralMessages() {
        self.cleanupStateLock.lock()
        if self.isCleanupRunning {
            self.needsAnotherPass = true
            self.cleanupStateLock.unlock()
            return
        }
        self.isCleanupRunning = true
        self.needsAnotherPass = false
        self.cleanupStateLock.unlock()

        self.afterburnCleanupQueue.async { [weak self] in
            self?.runEphemeralCleanupLoop()
        }
    }

    internal func hasAfterburnTimerForTests() -> Bool {
        self.afterburnCleanupQueue.sync {
            self.afterburnTimer != nil
        }
    }

    internal func afterburnTimerDebugIdentifierForTests() -> ObjectIdentifier? {
        self.afterburnCleanupQueue.sync {
            self.afterburnTimer.map { ObjectIdentifier($0 as AnyObject) }
        }
    }

    internal func stopAfterburnTimerForTests() {
        self.afterburnCleanupQueue.sync {
            self.invalidateAfterburnTimer()
        }
    }

    private func runEphemeralCleanupLoop() {
        while true {
            autoreleasepool {
                self.runEphemeralCleanup()
            }
            self.cleanupStateLock.lock()
            if self.needsAnotherPass {
                self.needsAnotherPass = false
                self.cleanupStateLock.unlock()
                continue
            }
            self.isCleanupRunning = false
            self.cleanupStateLock.unlock()
            return
        }
    }

    private func invalidateAfterburnTimer() {
        guard let timer = self.afterburnTimer else {
            return
        }
        timer.setEventHandler {}
        timer.cancel()
        self.afterburnTimer = nil
    }

    internal func runEphemeralCleanup() {
        do {
            let realm = try WRealm.safe()
            let now = Date().timeIntervalSince1970
            let collection = realm
                .objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND isDeleted == false AND ((autoDeleteExpiresAt > 0 AND autoDeleteExpiresAt < %@) OR (autoDeleteExpiresAt <= 0 AND afterburnInterval > 0 AND isRead == true AND burnDate < %@ AND burnDate > 0))",
                    self.owner,
                    now,
                    now
                )
            
            guard collection.first != nil else {
                return
            }
            let jids = Set(collection.compactMap { return $0.opponent })
            let expiredGroups = Set(collection.compactMap { $0.conversationType == .group ? $0.opponent : nil })
            let archivedIds = Set(collection.compactMap { $0.archivedId.isNotEmpty ? $0.archivedId : nil })
            let messageIds = Set(collection.compactMap { $0.messageId.isNotEmpty ? $0.messageId : nil })
            
            
            
            
            let chats = realm.objects(LastChatsStorageItem.self).filter("owner == %@ AND jid IN %@", self.owner, Array(jids))
            
            try realm.write {
                collection.forEach {
                    $0.markAutoDeleted()
                }

                // XEN wrapper IDs and IDs from other groups are unrelated to
                // this expiry. Resolve each mention against its own source.
                if !expiredGroups.isEmpty {
                    _ = MentionNotificationSync.reconcileMentionNotifications(
                        for: self.owner, chats: expiredGroups, in: realm
                    )
                }
                if archivedIds.isNotEmpty || messageIds.isNotEmpty {
                    realm
                        .objects(NotificationStorageItem.self)
                        .filter("owner == %@ AND category_ != %@", self.owner, XMPPNotificationsManager.Category.mention.rawValue)
                        .forEach {
                            if archivedIds.contains($0.stanzaId)
                                || archivedIds.contains($0.sourceArchivedId ?? "")
                                || messageIds.contains($0.messageId)
                                || messageIds.contains($0.sourceMessageId ?? "") {
                                $0.text = nil
                                $0.fallbackText = nil
                                $0.shouldShow = false
                                $0.isRead = true
                                $0.mentionLinkStatus = .missing
                            }
                        }
                }
                
                chats.forEach {
                    let lastMessage = realm
                        .objects(MessageStorageItem.self)
                        .filter("owner == %@ AND opponent == %@ AND isDeleted == false AND conversationType_ == %@", self.owner, $0.jid, $0.conversationType_)
                        .sorted(byKeyPath: "date", ascending: false)
                        .first
                    $0.lastMessage = lastMessage
//                    $0.lastMessageId = lastMessage?.messageId ?? ""
                }
            }
        } catch {
            DDLogDebug("ChatMarkersManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    private func setReceived(_ message: XMPPMessage) -> Bool {
        guard message.element(forName: "markable", xmlns: getPrimaryNamespace()) != nil,
              let toJid = message.from?.bareJID,
              let messageId = message.elementID ?? message.originId else {
            return false
        }
        
        let elementId = "ChatMarkers: \(NanoID.new(8))"
        let received = DDXMLElement(name: "received", xmlns: getPrimaryNamespace())
        received.addAttribute(withName: "id", stringValue: messageId)
        let response = XMPPMessage(messageType: .chat, to: toJid, elementID: elementId, child: received)
        let conversationType = conversationTypeByMessage(message)
        let conversation = DDXMLElement(name: "conversation", xmlns: "https://xabber.com/protocol/synchronization")
        conversation.addAttribute(withName: "type", stringValue: conversationType.rawValue)
        conversation.addAttribute(withName: "jid", stringValue: toJid.bare)
        response.addChild(conversation)
        
        AccountManager.shared.find(for: self.owner)?.unsafeAction({ _, stream in
            stream.send(response)
        })
        
        return false
    }
    
    private func onReceived(_ message: XMPPMessage) -> Bool {
        guard let received = message.element(forName: "received", xmlns: getPrimaryNamespace()),
              let jid = message.from?.bare,
              let messageId = received.attributeStringValue(forName: "id") else {
            return false
        }
        
        do {
            let realm = try WRealm.safe()
            if let instance = realm
                .objects(MessageStorageItem.self)
                .filter("owner == %@ AND opponent == %@ AND messageId == %@ AND state_ < %@",
                        self.owner,
                        jid,
                        messageId,
                        MessageStorageItem.MessageSendingState.deliver.rawValue).first {
                try realm.write {
                    if instance.isInvalidated { return }
                    instance.state = .deliver
                }
            }
        } catch {
            DDLogDebug("ChatMarkersManager: \(#function). \(error.localizedDescription)")
        }
        
        return true
    }
    
    
    private func onDisplayed(_ message: XMPPMessage, date archivedDate: Date? = nil, delayed: Bool = false) -> Bool {
        guard let displayed = message.element(forName: "displayed", xmlns: getPrimaryNamespace()),
              let jid = message.from?.bare == self.owner ? message.to?.bare : message.from?.bare,
              let messageId = displayed.attributeStringValue(forName: "id") else {
            return false
        }
        var date: Date? = archivedDate
        
        if date == nil {
            date = getDelayedDate(message)
        }
        if date == nil {
            date = getDeliveryDate(message)
        }
        if date == nil {
            date = Date()
        }
        let stanzaId = displayed
            .elements(forName: "stanza-id")
            .first(where: { $0.attributeStringValue(forName: "by") == self.owner })?
            .attributeStringValue(forName: "id") ?? "no-stanza-id"
        
        if !delayed {
            AccountManager.shared.find(for: self.owner)?.messages.updateReadDate(for: messageId, stanzaId: stanzaId, jid: jid, date: date ?? Date())
        }
        do {
            let realm = try WRealm.safe()
            if let instance = realm
                .objects(MessageStorageItem.self)
                .filter("owner == %@ AND opponent == %@ AND messageId == %@",
                        self.owner,
                        jid,
                        messageId).first {
                let collection = realm
                    .objects(MessageStorageItem.self)
                    .filter("owner == %@ AND opponent == %@ AND date <= %@ AND burnDate < 1 AND state_ != %@",
                            self.owner,
                            jid,
                            instance.date,
                            MessageStorageItem.MessageSendingState.error.rawValue)
                
                try realm.write {
                    if instance.isInvalidated { return }
                    if let chatInstance = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: self.owner, conversationType: instance.conversationType)) {
                        LastChatUnreadCounter.markRead(
                            through: instance,
                            in: chatInstance,
                            clearWholeDialog: chatInstance.lastMessage?.primary == instance.primary,
                            realm: realm
                        )
//                        chatInstance.updateTS = Date().timeIntervalSince1970
                    }
                    
//                    if instance.readDate <= 1 && instance.burnDate <= 1 {
//                        if instance.afterburnInterval > 0 {
//                            instance.readDate = (date ?? Date()).timeIntervalSince1970
//                            instance.burnDate = (date ?? Date()).timeIntervalSince1970 + instance.afterburnInterval
//                        }
//                    }
//                    instance.state = .read
//                    instance.isRead = true
                    if instance.readDate < 1 {
                        instance.readDate = (date ?? Date()).timeIntervalSince1970
                    }
                    if instance.afterburnInterval > 0 && instance.autoDeleteExpiresAt <= 0 {
                        if instance.burnDate < 1 {
                            instance.burnDate = (date ?? Date()).timeIntervalSince1970 + instance.afterburnInterval
                        }
                    }
                    instance.state = .read
                    instance.isRead = true
                    collection.forEach {
                        if $0.readDate < 1 {
                            $0.readDate = (date ?? Date()).timeIntervalSince1970
                        }
                        if $0.afterburnInterval > 0 && $0.autoDeleteExpiresAt <= 0 {
                            if $0.burnDate < 1 {
                                $0.burnDate = (date ?? Date()).timeIntervalSince1970 + $0.afterburnInterval
                            }
                        }
                        $0.state = .read
                        $0.isRead = true
                    }
                }
            }
            if !delayed {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    _ = self.onDisplayed(message, date: archivedDate, delayed: true)
                }
            }
        } catch {
            DDLogDebug("ChatMarkersManager: \(#function). \(error.localizedDescription)")
        }
        self.deleteEphemeralMessages()
        
        return true
    }
    
    private func onCarbonsSentDisplayed(_ message: XMPPMessage) -> Bool {
        guard isCarbonCopy(message),
              let bareMessage = getCarbonCopyMessageContainer(message) else {
            return false
        }
        let date = message.delayedDeliveryDate as Date?// getDelayedDate(message)
        return self.onDisplayed(bareMessage, date: date)
    }
    
    
    private func onCarbonsForwardedDisplayed(_ message: XMPPMessage) -> Bool {
        guard isCarbonForwarded(message),
              let bareMessage = getCarbonForwardedMessageContainer(message) else {
            return false
        }
        let date = getDelayedDate(message)
        return self.onDisplayed(bareMessage, date: date)
    }
    
    private func onArchivedDisplayed(_ message: XMPPMessage) -> Bool {
        guard isArchivedMessage(message),
              let bareMessage = getArchivedMessageContainer(message),
              let date = getDelayedDate(message) else {
                  return false
              }
        
        return self.onDisplayed(bareMessage, date: date)
    }
    
    private func onCarbonsSentReceived(_ message: XMPPMessage) -> Bool {
        guard isCarbonCopy(message),
              let bareMessage = getCarbonCopyMessageContainer(message) else {
            return false
        }
        return self.onReceived(bareMessage)
    }
    
    
    private func onCarbonsForwardedReceived(_ message: XMPPMessage) -> Bool {
        guard isCarbonForwarded(message),
              let bareMessage = getCarbonForwardedMessageContainer(message) else {
            return false
        }
        return self.onReceived(bareMessage)
    }
    
    private func onArchivedReceived(_ message: XMPPMessage) -> Bool {
        guard isArchivedMessage(message),
              let bareMessage = getArchivedMessageContainer(message) else {
                  return false
              }
        
        return self.onReceived(bareMessage)
    }
    
    public func read(withMessage message: XMPPMessage) -> Bool {
        switch true {
            case self.onCarbonsSentDisplayed(message): return true
            case self.onCarbonsForwardedDisplayed(message): return true
            case self.onArchivedDisplayed(message): return true
            case self.onCarbonsSentReceived(message): return true
            case self.onCarbonsForwardedReceived(message): return true
            case self.onArchivedReceived(message): return true
            case self.onReceived(message): return true
            case self.onDisplayed(message): return true
            case self.onArchivedDisplayed(message): return true
            case self.setReceived(message): return true
            default: return false
        }
    }
    
    func displayedById(_ xmppStream: XMPPStream, jid: String, messageId: String,
                       conversationType: ClientSynchronizationManager.ConversationType) {
        guard let realm = try? WRealm.safe(),
              DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: owner, jid: jid,
                  conversationType: conversationType, in: realm) else { return }
        let displayed = DDXMLElement(name: "displayed", xmlns: getPrimaryNamespace())
        displayed.addAttribute(withName: "id", stringValue: messageId)
        let message = XMPPMessage(messageType: .chat, to: XMPPJID(string: jid), elementID: "ChatMarkers: \(NanoID.new(8))", child: displayed)
        let conversation = DDXMLElement(name: "conversation", xmlns: "https://xabber.com/protocol/synchronization")
        conversation.addAttribute(withName: "type", stringValue: conversationType.rawValue)
        conversation.addAttribute(withName: "jid", stringValue: jid)
        message.addChild(conversation)
        xmppStream.send(message)
    }
    
    @discardableResult
    func displayed(_ xmppStream: XMPPStream, message primaryKey: String,
        requireConnected: Bool = false, acceptUnresolvedForVisibleLast: Bool = false) -> Bool {
        var sent = false
        do {
            let realm = try WRealm.safe()
            if let instance = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primaryKey) {
                if instance.outgoing {
                    return false
                }
                guard acceptUnresolvedForVisibleLast ||
                    DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: self.owner, jid: instance.opponent,
                        conversationType: instance.conversationType, in: realm) else { return false }
                let elementId = acceptUnresolvedForVisibleLast
                    ? "VisibleRead: \(NanoID.new(8))" : "ChatMarkers: \(NanoID.new(8))"
                let displayed: DDXMLElement
                if instance.conversationType == .group {
                    guard let groupDisplayed = GroupDisplayedMarkerCodec.make(
                        originID: instance.messageId,
                        groupStanzaID: instance.archivedId,
                        groupJID: instance.opponent
                    ) else {
                        return false
                    }
                    displayed = groupDisplayed
                } else {
                    displayed = DDXMLElement(name: "displayed", xmlns: getPrimaryNamespace())
                    displayed.addAttribute(withName: "id", stringValue: instance.messageId)
                    if let stanzaInstance = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: [primaryKey, "stanza"].prp()) {
                        let document = try DDXMLDocument(xmlString: stanzaInstance.stanza, options: 0)
                        if let message = document.rootElement() {
                            message
                                .elements(forName: "stanza-id")
                                .forEach { displayed.addChild($0.copy() as! DDXMLElement) }
                        }
                    }
                }
                let response = XMPPMessage(messageType: .chat, to: XMPPJID(string: instance.opponent), elementID: elementId, child: displayed)
                let conversationType = instance.conversationType
                if conversationType.isEncrypted {
                    response.addStorageHint(.store)
                }
                let conversation = DDXMLElement(name: "conversation", xmlns: "https://xabber.com/protocol/synchronization")
                conversation.addAttribute(withName: "type", stringValue: conversationType.rawValue)
                conversation.addAttribute(withName: "jid", stringValue: instance.opponent)
                response.addChild(conversation)
                if acceptUnresolvedForVisibleLast {
                    guard let account = AccountManager.shared.find(for: self.owner),
                          account.xmppStream === xmppStream,
                          xmppStream.isConnected,
                          case .sent? = account.sendPrimaryDisplayedWithoutQueue(response) else { return false }
                    sent = true
                } else if conversationType == .regular,
                   let account = AccountManager.shared.find(for: self.owner),
                   account.xmppStream === xmppStream {
                    var prepared = false
                    var allowed = false
                    let prepare = {
                        guard DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: self.owner,
                            jid: instance.opponent, conversationType: conversationType, in: realm) else { return }
                        allowed = true
                        prepared = DeferredDisplayedMarkerStore.prepareNormalMarker(primary: primaryKey,
                            markerTargetID: instance.messageId, stanzaID: elementId, owner: self.owner, in: realm)
                    }
                    if realm.isInWriteTransaction { prepare() } else { try realm.write(prepare) }
                    guard allowed else { return false }
                    if prepared {
                        if case .sent? = account.sendPrimaryDisplayedWithoutQueue(response) {
                            sent = true
                        }
                    } else {
                        if requireConnected && (!xmppStream.isConnected || !xmppStream.isAuthenticated) { return false }
                        xmppStream.send(response)
                        sent = true
                    }
                } else {
                    if requireConnected && (!xmppStream.isConnected || !xmppStream.isAuthenticated) { return false }
                    xmppStream.send(response)
                    sent = true
                }
                if requireConnected && !sent { return false }
                let collection = realm
                    .objects(MessageStorageItem.self)
                    .filter("owner == %@ AND opponent == %@ AND conversationType_ == %@ AND date < %@ AND burnDate < 0",
                            self.owner,
                            instance.opponent,
                            instance.conversationType.rawValue,
                            instance.date)
                try realm.write {
                    if instance.isInvalidated { return }
                    if instance.readDate <= 1 && instance.burnDate <= 1 {
                        if instance.afterburnInterval > 0 && instance.autoDeleteExpiresAt <= 0 {
                            instance.readDate = Date().timeIntervalSince1970
                            instance.burnDate = Date().timeIntervalSince1970 + instance.afterburnInterval
                        }
                    }
                    collection.forEach {
                        if $0.readDate <= 1 && $0.burnDate <= 1 {
                            if $0.afterburnInterval > 0 && $0.autoDeleteExpiresAt <= 0 {
                                $0.readDate = Date().timeIntervalSince1970
                                $0.burnDate = Date().timeIntervalSince1970 + $0.afterburnInterval
                            }
                        }
                    }
                }
                
            }
        } catch {
            DDLogDebug("ChatMarkersManager: \(#function). \(error.localizedDescription)")
        }
        return sent
    }
}
