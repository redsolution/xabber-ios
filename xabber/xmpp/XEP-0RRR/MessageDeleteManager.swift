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
import CryptoSwift

class MessageDeleteManager: AbstractXMPPManager {
    internal var omemo2OptOutStorage: XabberOMEMO2Storage?
    internal func outgoingIQWasBlocked(_ iq: XMPPIQ) {
        guard let id = iq.elementID,
              !SCEReceivePolicy.children(of: iq, named: "replace", xmlns: Self.namespace).isEmpty else { return }
        failPendingRewriteIQ(id: id, reason: Self.rewriteUnavailable)
    }
    

    internal var queuedMessageManagerResolver: (String) -> MessageManager? = {
        AccountManager.shared.find(for: $0)?.messages
    }

    fileprivate typealias ConversationType = ClientSynchronizationManager.ConversationType
    private let correctionLock = NSRecursiveLock()
    private struct Replay {
        let id: String
        let stream: ObjectIdentifier
        let requestedVersion: String?
        let provisionalSeed: Bool
        let hints: [String: String]
        var lastEventVersion: String?
        var discoveriesOnOtherStreams = Set<String>()
        var failed = false
    }

    private var replays: [String: Replay] = [:]
    private var observedHints: [String: [String: String]] = [:]
    private var reconciledHints: [String: [String: String]] = [:]
    private var refillKeys = Set<ArchiveConversationKey>()
    private var refillTask: Task<Void, Never>?
    private var refillRun = UUID()
    private var replayRetryTasks: [String: DispatchWorkItem] = [:]
    private var replayRetryCounts: [String: Int] = [:]
    private var isEnabled = false

    static let archiveSearchHistoryDidChange = Notification.Name("xabber.archiveSearchHistoryDidChange")
    static let namespace = "https://xabber.com/protocol/rewrite"

    override func namespaces() -> [String] { [Self.namespace] }
    override func getPrimaryNamespace() -> String { Self.namespace }

    static func availability(_ owner: String) -> Bool {
        SettingManager.shared.getKey(for: owner, scope: .messageDeleteRewrite, key: "node") == namespace
    }

    var isAvailable: Bool = false
    func checkAvailability() { isAvailable = Self.availability(owner) }

    override init(withOwner owner: String) {
        super.init(withOwner: owner)
        checkAvailability()
    }

    var version: String {
        guard let realm = try? WRealm.safe() else { return "" }
        return checkpoint(for: owner, in: realm)?.cursor ?? ""
    }

    private static func correctionKey(_ values: [String]) -> String {
        let bytes = Data(values.flatMap { Array("\($0.utf8.count):\($0)".utf8) })
        return bytes.sha256().toHexString()
    }

    private func checkpoint(for archive: String, in realm: Realm) -> BotCorrectionCheckpoint? {
        realm.object(ofType: BotCorrectionCheckpoint.self,
                     forPrimaryKey: "rewrite-v3:" + Self.correctionKey([owner, archive]))
    }

    private func ensureCheckpoint(for archive: String, in realm: Realm) -> BotCorrectionCheckpoint {
        if let existing = checkpoint(for: archive, in: realm) { return existing }
        let row = BotCorrectionCheckpoint()
        row.primary = "rewrite-v3:" + Self.correctionKey([owner, archive])
        row.owner = owner
        row.archive = archive
        realm.add(row)
        return row
    }

    private static func tombstoneKey(owner: String, conversation: String, target: RewriteV3.Target) -> String {
        "rewrite-v3-delete:" + correctionKey([owner, conversation, target.by, target.id])
    }

    static func isRetractedGroupMessage(owner: String, group: String, stanzaID: String, in realm: Realm) -> Bool {
        let target = RewriteV3.Target(id: stanzaID, by: group)
        return realm.object(ofType: BotCorrectionEvent.self,
            forPrimaryKey: tombstoneKey(owner: owner, conversation: group, target: target)) != nil
    }

    static func hasRetraction(conversation: String, target: RewriteV3.Target, in realm: Realm) -> Bool {
        realm.object(ofType: BotCorrectionEvent.self,
                     forPrimaryKey: tombstoneKey(owner: target.by, conversation: conversation, target: target)) != nil
    }

    static func isHiddenByCorrection(owner: String, conversation: String, message: DDXMLElement,
                                     archive: String, in realm: Realm) -> Bool {
        guard let target = RewriteV3.target(in: message, by: archive) else { return false }
        return realm.object(ofType: BotCorrectionEvent.self,
            forPrimaryKey: tombstoneKey(owner: owner, conversation: conversation, target: target)) != nil
    }

    private func recordRetraction(_ target: RewriteV3.Target, conversation: String,
                                  version: String, in realm: Realm) {
        let row = BotCorrectionEvent()
        row.primary = Self.tombstoneKey(owner: owner, conversation: conversation, target: target)
        row.owner = owner
        row.checkpoint = ensureCheckpoint(for: target.by, in: realm).primary
        row.version = version
        row.applied = true
        realm.add(row, update: .modified)
    }

    private func currentArchive(of message: XMPPMessage, in realm: Realm) -> String? {
        guard let local = XMPPJID(string: owner), let from = message.from,
              from.resource == nil, message.to?.bare == local.bare else { return nil }
        if from.full == local.bare || (from.user == nil && from.full == local.domain) {
            return local.bare
        }
        // Group origins have an explicit, local group binding.
        guard from.user != nil,
              !realm.objects(GroupSnapshotStorageItem.self)
                .filter("owner == %@ AND groupJID == %@", owner, from.bare).isEmpty else { return nil }
        return from.bare
    }

    func read(headline message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext,
              authenticatedSender: OMEMOAuthenticatedSender? = nil, sourceStream: XMPPStream? = nil) -> Bool {
        guard message.type == "headline", SCEReceivePolicy.hasRewriteControl(message) else { return false }
        if let sourceStream {
            guard sourceStream.isAuthenticated, sourceStream.myJID?.bare == owner,
                  message.to?.resource == nil || message.to?.full == sourceStream.myJID?.full else { return true }
        }
        correctionLock.lock()
        defer { correctionLock.unlock() }
        do {
            let realm = try WRealm.safe()
            guard let archive = currentArchive(of: message, in: realm) else { return true }
            guard let event = RewriteV3.decodeHeadline(message),
                  event.target?.by == nil || event.target?.by == archive else {
                replays[archive]?.failed = true
                return true
            }
            let group = archive != owner
            if group {
                guard event.conversation == nil || event.conversation == archive,
                      event.conversationType == nil || event.conversationType == ConversationType.group.rawValue else { return true }
            } else if event.conversationType == ConversationType.group.rawValue ||
                        event.conversationType == ConversationType.channel.rawValue {
                return true
            }
            let type = event.conversationType.flatMap(ConversationType.init(rawValue:))
            guard event.conversationType == nil || type != nil else {
                replays[archive]?.failed = true
                return true
            }

            let eventKey = "rewrite-v3-event:" + Self.correctionKey([
                owner, archive, event.version, String(describing: event.kind), event.conversation ?? "",
                event.conversationType ?? "", event.sender ?? "", event.target?.id ?? ""
            ])
            if let replay = replays[archive], let sourceStream,
               replay.stream != ObjectIdentifier(sourceStream) {
                if realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: eventKey) == nil {
                    replays[archive]?.discoveriesOnOtherStreams.insert(eventKey)
                }
                return true
            }
            if replays[archive] == nil, let sourceStream,
               let primary = AccountManager.shared.find(for: owner)?.xmppStream,
               primary !== sourceStream, primary.isAuthenticated {
                if realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: eventKey) == nil {
                    _ = startReplay(for: archive, on: primary, maxItems: nil)
                    replays[archive]?.discoveriesOnOtherStreams.insert(eventKey)
                }
                return true
            }
            replays[archive]?.discoveriesOnOtherStreams.remove(eventKey)
            if realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: eventKey) != nil {
                replays[archive]?.lastEventVersion = event.version
                return true
            }

            var refill = Set<ArchiveConversationKey>()
            var affected = Set<ArchiveConversationKey>()
            var removedNotifications: [ArchiveConversationKey: Set<String>] = [:]
            var notificationRemoval: NotificationRetraction?
            var applied = false
            try realm.write {
                switch event.kind {
                case .replace, .retractMessage:
                    guard let target = event.target, let peer = event.conversation else { return }
                    if !group, event.kind == .retractMessage,
                       NotificationSelectionKey.service(owner: owner, in: realm) == peer {
                        let removal = NotificationRetraction(service: peer, target: target)
                        recordRetraction(target, conversation: peer, version: event.version, in: realm)
                        removal.apply(in: realm)
                        notificationRemoval = removal
                        affected.insert(ArchiveConversationKey(owner: owner, jid: peer, conversationType: .notifications))
                        applied = true
                        break
                    }
                    var keys = archiveKeys(archive, peer: peer, type: type, in: realm)
                    if keys.isEmpty {
                        let fallback: ConversationType = event.replacement.map(SCEReceivePolicy.hasOMEMO2) == true
                            ? .omemo : .regular
                        keys.insert(ArchiveConversationKey(owner: owner, jid: peer, conversationType: fallback))
                    }
                    let candidates = realm.objects(MessageStorageItem.self)
                        .filter("owner == %@ AND opponent == %@ AND archivedId == %@", owner, peer, target.id)
                        .filter { row in
                            keys.contains(ArchiveConversationKey(owner: self.owner, jid: row.opponent,
                                                                 conversationType: row.conversationType)) &&
                            self.storedRewriteSource(for: row, in: realm)
                                .flatMap { RewriteV3.target(in: $0, by: archive) }?.id == target.id
                        }
                    // Ambiguous targets are not an archive invalidation.
                    // Do not advance this replay until the event is resolved.
                    guard candidates.count <= 1 else { return }
                    if event.kind == .retractMessage {
                        recordRetraction(target, conversation: peer, version: event.version, in: realm)
                        if group {
                            // The XEN row may have arrived before its source was ever paged in.
                            _ = MentionNotificationSync.reconcileMentionNotifications(for: owner, chats: [peer], in: realm)
                        }
                    }
                    guard let row = candidates.first else {
                        // A missing local target needs no archive reset. A
                        // retraction still records its tombstone above.
                        applied = true
                        break
                    }
                    let key = ArchiveConversationKey(owner: owner, jid: peer, conversationType: row.conversationType)
                    if event.kind == .replace {
                        guard let replacement = event.replacement,
                              Self.applyReplacement(replacement, to: row,
                                               source: archive, encryption: encryption,
                                               authenticatedSender: authenticatedSender, in: realm) else { return }
                    } else {
                        if row.references.contains(where: { $0.kind == .keyboard }), row.conversationType == .regular {
                            _ = BotReplyKeyboardBoundaryStore.markUnknown(scope: .init(owner: owner, peer: peer), in: realm)
                        }
                        removedNotifications[key] = [target.id]
                        removeCachedRows([row], from: key, in: realm)
                    }
                    affected.insert(key)
                    applied = true
                case .retractArchive:
                    // This event alone is not permission to clear or reset
                    // local history; await an explicit invalidate/retract-all.
                    applied = true
                case .invalidate, .retractAll:
                    if group && event.kind == .retractAll && (type != .group || event.sender == nil) {
                        return
                    }
                    let keys = archiveKeys(archive, peer: event.conversation, type: type, in: realm)
                    let filterBySender = event.kind == .retractAll &&
                        !(event.conversationType == nil && replays[archive] != nil)
                    for key in keys {
                        let rows = storedMessages(for: key, in: realm)
                        let restrictSender = filterBySender && event.sender != nil
                        let selected = rows.filter { row in
                            guard !row.isDeleted, !row.archivedId.isEmpty || !row.mamArchiveId.isEmpty else { return false }
                            if restrictSender {
                                let sender = group ? row.groupchatMetadata?["id"] as? String
                                    : (row.outgoing ? self.owner : key.jid)
                                return sender != nil && sender == event.sender
                            }
                            return true
                        }
                        if key.conversationType == .regular,
                           event.kind == .retractAll && event.sender == nil {
                            reconcileBotStartAfterRetractAll(message, conversation: key.jid,
                                rawType: key.conversationType.rawValue, version: event.version, messages: rows,
                                chat: chat(for: key, in: realm), in: realm)
                        }
                        let cachedRows = Array(selected)
                        removedNotifications[key] = Set(cachedRows.map(\.archivedId).filter { !$0.isEmpty })
                        removeCachedRows(cachedRows, from: key, in: realm)
                    }
                    invalidateCoverage(keys, in: realm)
                    refill = keys
                    affected.formUnion(keys)
                    applied = true
                }

                guard applied else { return }
                let checkpoint = ensureCheckpoint(for: archive, in: realm)
                checkpoint.nextOrdinal += 1
                let receipt = BotCorrectionEvent()
                receipt.primary = eventKey
                receipt.owner = owner
                receipt.checkpoint = checkpoint.primary
                receipt.version = event.version
                receipt.ordinal = checkpoint.nextOrdinal
                receipt.applied = true
                realm.add(receipt)
                let obsolete = realm.objects(BotCorrectionEvent.self)
                    .filter("checkpoint == %@ AND ordinal > 0 AND ordinal <= %@",
                            checkpoint.primary, max(0, checkpoint.nextOrdinal - 1024))
                realm.delete(obsolete)
                if replays[archive] == nil { checkpoint.cursor = event.version }
            }
            if applied {
                if let notificationRemoval {
                    NotificationRetractionRequests.shared.committed(notificationRemoval)
                }
                replays[archive]?.lastEventVersion = event.version
                invalidatePreviews(for: affected.union(refill))
                publishHistoryChange(affected: affected.union(refill), invalidated: refill)
                for (key, ids) in removedNotifications {
                    NotifyManager.shared.clearExactMessageNotifications(owner: owner, jid: key.jid,
                                                                        conversationType: key.conversationTypeRaw, stanzaIds: ids)
                }
                scheduleRefill(refill)
            } else {
                replays[archive]?.failed = true
            }
        } catch {
            if let archive = message.from?.bare {
                replays[archive]?.failed = true
                if archive == XMPPJID(string: owner)?.domain { replays[owner]?.failed = true }
            }
            DDLogDebug("REWRITE V3: failed to apply incoming correction")
        }
        return true
    }

    internal func readRetractAllNotify(_ message: XMPPMessage) -> Bool {
        guard RewriteV3.decodeHeadline(message)?.kind == .retractAll else { return false }
        return read(headline: message)
    }

    internal func readRetractMessageNotify(_ message: XMPPMessage) -> Bool {
        guard RewriteV3.decodeHeadline(message)?.kind == .retractMessage else { return false }
        return read(headline: message)
    }

    internal func readRewriteNotify(_ message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext,
                                    authenticatedSender: OMEMOAuthenticatedSender? = nil) -> Bool {
        guard RewriteV3.decodeHeadline(message)?.kind == .replace else { return false }
        return read(headline: message, encryption: encryption, authenticatedSender: authenticatedSender)
    }

    private func storedRewriteSource(for row: MessageStorageItem, in realm: Realm) -> XMPPMessage? {
        Self.originalForRewrite(row, in: realm).map { XMPPMessage(from: $0) }
    }

    static func applyReplacement(_ source: DDXMLElement, to row: MessageStorageItem,
                                  source archive: String, encryption: MessageEncryptionProvenance,
                                  authenticatedSender: OMEMOAuthenticatedSender?, in realm: Realm,
                                  replayFingerprint: Data? = nil) -> Bool {
        let owner = row.owner
        let elements = (source.children ?? []).compactMap { $0 as? DDXMLElement }
        guard !elements.contains(where: { $0.localName == "body" && $0.uri != SCEReceivePolicy.client })
            else { return false }
        guard let editDate = RewriteV3.replacementStamp(in: source),
              let original = originalForRewrite(row, in: realm) else { return false }
        if row.conversationType.isEncrypted || SCEReceivePolicy.hasOMEMO2(source) {
            guard row.conversationType.isEncrypted, encryption.isAuthenticated else { return false }
        }
        let group = archive != owner
        let expectedFrom = group ? archive : (row.outgoing ? owner : row.opponent)
        let expectedTo = group ? owner : (row.outgoing ? row.opponent : owner)
        if let from = source.attributeStringValue(forName: "from"),
           XMPPJID(string: from)?.bare != expectedFrom { return false }
        if let to = source.attributeStringValue(forName: "to"),
           XMPPJID(string: to)?.bare != expectedTo { return false }
        if !group, let authenticatedSender, authenticatedSender.jid != expectedFrom { return false }
        if let previous = row.editDate, previous > editDate { return true }

        let normalized = SCEReceivePolicy.canonicalElementCopy(source)
        for name in ["from", "to", "id", "type"] {
            if let actual = original.attributeStringValue(forName: name) {
                normalized.removeAttribute(forName: name)
                normalized.addAttribute(withName: name, stringValue: actual)
            }
        }
        for (name, namespace) in [("stanza-id", "urn:xmpp:sid:0"), ("origin-id", "urn:xmpp:sid:0"),
                                  ("thread", "jabber:client"), ("delay", "urn:xmpp:delay:0"),
                                  ("delay", "urn:xmpp:delay")] {
            SCEReceivePolicy.children(of: normalized, named: name, xmlns: namespace).forEach { $0.detach() }
            for element in SCEReceivePolicy.children(of: original, named: name, xmlns: namespace) {
                normalized.addChild(SCEReceivePolicy.canonicalElementCopy(element))
            }
        }
        let hadKeyboard = row.references.contains { $0.kind == .keyboard }
        let oldMediaKeys = row.durableMediaAttachmentPrimaryKeys()
        let attachments = row.editMessage(XMPPMessage(from: normalized), editDate: editDate)
        if row.conversationType == .regular,
           hadKeyboard || row.references.contains(where: { $0.kind == .keyboard }) {
            _ = BotReplyKeyboardBoundaryStore.markUnknown(scope: .init(owner: owner, peer: row.opponent), in: realm)
        }
        let retiredMediaKeys = oldMediaKeys.subtracting(row.durableMediaAttachmentPrimaryKeys())
        if !retiredMediaKeys.isEmpty {
            realm.delete(realm.objects(MessageMediaAttachmentStorageItem.self)
                .filter("primary IN %@", Array(retiredMediaKeys)))
        }
        row.incomingEncryption = encryption
        row.incomingReplayFingerprint = replayFingerprint
        row.applyIncomingSenderTrust(authenticatedSender, encryption: encryption)
        row.storeStanza(in: realm)
        MessageStorageItem.persistPendingMediaAttachments(attachments, forMessagePrimary: row.primary, in: realm)
        if row.conversationType == .group {
            _ = MentionNotificationSync.reconcileMentionNotifications(for: owner, chats: [row.opponent], in: realm)
        }
        return true
    }

    private func chat(for key: ArchiveConversationKey, in realm: Realm) -> LastChatsStorageItem? {
        realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(
            jid: key.jid, owner: key.owner, conversationType: key.conversationType))
    }

    private func storedMessages(for key: ArchiveConversationKey, in realm: Realm) -> Results<MessageStorageItem> {
        realm.objects(MessageStorageItem.self).filter("owner == %@ AND opponent == %@ AND conversationType_ == %@",
                                                     key.owner, key.jid, key.conversationType.rawValue)
    }

    private func archiveKeys(_ archive: String, peer: String?, type: ConversationType?, in realm: Realm) -> Set<ArchiveConversationKey> {
        if archive != owner { return [ArchiveConversationKey(owner: owner, jid: archive, conversationType: .group)] }
        let personalTypes: [ConversationType] = [.regular, .omemo, .omemo1, .axolotl]
        if let type {
            guard let peer, personalTypes.contains(type) else { return [] }
            return [ArchiveConversationKey(owner: owner, jid: peer, conversationType: type)]
        }
        let chats = realm.objects(LastChatsStorageItem.self)
            .filter("owner == %@ AND conversationType_ IN %@", owner, personalTypes.map(\.rawValue))
        let messages = realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND conversationType_ IN %@", owner, personalTypes.map(\.rawValue))
        let scopedChats = peer.map { chats.filter("jid == %@", $0) } ?? chats
        let scopedMessages = (peer.map { messages.filter("opponent == %@", $0) } ?? messages)
            .distinct(by: ["opponent", "conversationType_"])
        var keys = Set(scopedChats.map { ArchiveConversationKey(owner: self.owner, jid: $0.jid, conversationType: $0.conversationType) })
        // Include historical rows whose recent-chat item is missing.
        for row in scopedMessages {
            keys.insert(ArchiveConversationKey(owner: owner, jid: row.opponent, conversationType: row.conversationType))
        }
        return keys
    }

    private func removeCachedRows(_ rows: [MessageStorageItem], from key: ArchiveConversationKey, in realm: Realm) {
        guard !rows.isEmpty else { return }
        let chat = chat(for: key, in: realm)
        let primaries = Set(rows.map(\.primary))
        let identities = Set(rows.flatMap { [$0.messageId, $0.archivedId, $0.mamArchiveId] }.filter { !$0.isEmpty })
        let references = rows.flatMap { $0.referencesIncludingInlineForwards().map(\.reference) }
        let media = Set(rows.flatMap { Array($0.durableMediaAttachmentPrimaryKeys()) })
        if rows.count > 1,
           let index = ChatLocalHistoryLinkedIndex.state(owner: key.owner, jid: key.jid,
                                                         conversationType: key.conversationType, in: realm) {
            realm.delete(index)
        }
        for row in rows {
            if let chat { LastChatUnreadCounter.removeUnreadContribution(for: row, from: chat) }
            if rows.count == 1 { row.markDeleted() }
            else { row.isDeleted = true }
        }
        if let chat {
            if identities.contains(chat.lastMessageId) { chat.lastMessageId = "" }
            if let head = chat.syncSnapshotLastArchiveId, identities.contains(head) { chat.syncSnapshotLastArchiveId = nil }
            if chat.lastMessage == nil || chat.lastMessage.map({ primaries.contains($0.primary) }) == true {
                let latest = storedMessages(for: key, in: realm)
                    .filter("isDeleted == false").sorted(byKeyPath: "date", ascending: false).first
                chat.lastMessage = latest
                if let latest {
                    chat.messageDate = latest.date
                } else if chat.lastMessageId.isEmpty {
                    chat.messageDate = Date(timeIntervalSince1970: 0)
                }
            }
        }
        realm.delete(references.filter { !$0.isInvalidated })
        if !media.isEmpty {
            realm.delete(realm.objects(MessageMediaAttachmentStorageItem.self).filter("primary IN %@", Array(media)))
        }
        let stanzaKeys = primaries.map { $0 + "_stanza" }
        realm.delete(realm.objects(MessageStanzaStorageItem.self).filter("primary IN %@", stanzaKeys))
        realm.delete(rows)
    }

    private func invalidateCoverage(_ keys: Set<ArchiveConversationKey>, in realm: Realm) {
        for key in keys {
            rememberRefill(key, in: realm)
            RewriteArchiveFence.invalidate(key)
            let coverage = ConversationArchiveCoverageStorageItem.ensure(key: key, in: realm)
            coverage.segments = []
            coverage.archiveFreshnessFingerprint = nil
            coverage.coverageGeneration += 1
            coverage.updatedAt = Date()
            let cursors = realm.objects(RegularChatArchiveSyncStateStorageItem.self)
                .filter("owner == %@ AND jid == %@", key.owner, key.jid)
                .filter("primary == %@", coverage.primary)
            realm.delete(cursors)
            if let chat = chat(for: key, in: realm) {
                chat.isSynced = false
                chat.isInitialArchiveLoaded = false
                chat.fullArchiveLoaded = false
                chat.lastLoadedMessageHistoryId = nil
                if var head = chat.archiveSyncHead {
                    head = ChatArchiveSyncHead(stanzaID: head.stanzaID, messageID: head.messageID, awaitsFirstPage: true)
                    chat.archiveSyncHead = head
                }
            }
            if key.conversationType == .regular {
                _ = BotReplyKeyboardBoundaryStore.markUnknown(scope: .init(owner: owner, peer: key.jid), in: realm)
            }
        }
    }

    private func invalidatePreviews(for keys: Set<ArchiveConversationKey>) {
        guard !keys.isEmpty else { return }
        let store = LastChatListSyncPreviewStore.shared
        store.invalidatePreparations(for: owner)
        store.apply(keys.map { .remove(conversationPrimary: LastChatsStorageItem.genPrimary(
            jid: $0.jid, owner: $0.owner, conversationType: $0.conversationType)) }, for: owner)
    }

    private func publishHistoryChange(affected: Set<ArchiveConversationKey>, invalidated: Set<ArchiveConversationKey>) {
        let changed = affected.union(invalidated)
        guard !changed.isEmpty else { return }
        let account = AccountManager.shared.find(for: owner)
        Task {
            await account?.archiveEngine.rewriteHistoryDidChange(affected: affected, invalidated: invalidated)
            await MainActor.run {
                NotificationCenter.default.post(name: Self.archiveSearchHistoryDidChange, object: nil,
                    userInfo: ["conversations": changed])
            }
        }

    }

    private static func refillRecordID(_ key: ArchiveConversationKey) -> String {
        "rewrite-v3-refill:" + correctionKey([key.owner, key.jid, key.conversationType.rawValue])
    }

    private func rememberRefill(_ key: ArchiveConversationKey, in realm: Realm) {
        let row = BotCorrectionEvent()
        row.primary = Self.refillRecordID(key)
        row.owner = key.owner
        row.checkpoint = "rewrite-v3-refill"
        row.version = UUID().uuidString
        row.payload = (try? JSONEncoder().encode([key.jid, key.conversationType.rawValue])) ?? Data()
        realm.add(row, update: .modified)
    }

    private func restoreRefillKeys() {
        guard let realm = try? WRealm.safe() else { return }
        let pending = realm.objects(BotCorrectionEvent.self).filter("owner == %@ AND checkpoint == %@", owner, "rewrite-v3-refill")
        for row in pending {
            guard let values = try? JSONDecoder().decode([String].self, from: row.payload),
                  values.count == 2, let type = ConversationType(rawValue: values[1]) else { continue }
            refillKeys.insert(ArchiveConversationKey(owner: owner, jid: values[0], conversationType: type))
        }
    }

    func archiveConnectionReady() {
        correctionLock.lock()
        defer { correctionLock.unlock() }
        restoreRefillKeys()
        scheduleRefill([])
    }

    private func scheduleRefill(_ keys: Set<ArchiveConversationKey>) {
        refillKeys.formUnion(keys)
        guard !refillKeys.isEmpty, refillTask == nil,
              let account = AccountManager.shared.find(for: owner),
              let generation = account.archiveEngineConnectionGeneration(for: account.xmppStream) else { return }
        let run = refillRun
        refillTask = Task { [weak self, weak account] in
            guard let self, let account else { return }
            while !Task.isCancelled, let key = self.takeRefill(run: run) {
                let revision = self.pendingRefillRevision(key)
                do {
                    _ = try await account.archiveEngine.reconcileLatestInBackground(for: key, expectedGeneration: generation)
                    self.finishRefill(key, revision: revision)
                } catch {
                    // The durable row remains for the next connection.
                    DDLogDebug("REWRITE V3: history reconciliation did not finish")
                }
            }
        }
    }

    private func pendingRefillRevision(_ key: ArchiveConversationKey) -> String? {
        guard let realm = try? WRealm.safe() else { return nil }
        return realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: Self.refillRecordID(key))?.version
    }

    private func finishRefill(_ key: ArchiveConversationKey, revision: String?) {
        guard let revision, let realm = try? WRealm.safe() else { return }
        try? realm.write {
            if let row = realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: Self.refillRecordID(key)),
               row.version == revision {
                realm.delete(row)
            }
        }
    }

    private func takeRefill(run: UUID) -> ArchiveConversationKey? {
        correctionLock.lock()
        defer { correctionLock.unlock() }
        guard refillRun == run else { return nil }
        if let next = refillKeys.popFirst() { return next }
        refillTask = nil
        return nil
    }

    override func read(withIQ iq: XMPPIQ) -> Bool {
        read(withIQ: iq, sourceStream: nil)
    }

    func read(withIQ iq: XMPPIQ, sourceStream: XMPPStream?) -> Bool {
        if readReplayResult(iq, sourceStream: sourceStream) { return true }
        return readError(iq, sourceStream: sourceStream) || readSuccess(iq, sourceStream: sourceStream)
    }

    /// Release the START admission only when a trusted full-history retract
    /// actually removes the acknowledged message to which the receipt refers.
    /// A missing row or a still-queued send cannot establish that it is safe
    /// to admit another START.
    private func reconcileBotStartAfterRetractAll(
        _ message: XMPPMessage,
        conversation: String,
        rawType: String,
        version: String,
        messages: Results<MessageStorageItem>,
        chat: LastChatsStorageItem?,
        in realm: Realm
    ) {
        guard realm.isInWriteTransaction,
              rawType == "regular" || rawType == ClientSynchronizationManager.ConversationType.regular.rawValue,
              !version.isEmpty,
              message.type == "headline",
              let ownerJID = XMPPJID(string: owner), ownerJID.bare == owner,
              let from = message.from, let to = message.to,
              (from.full == ownerJID.bare || from.full == ownerJID.domain),
              to.bare == ownerJID.bare,
              XMPPJID(string: conversation)?.bare == conversation,
              let receipt = realm.object(ofType: BotStartReceipt.self, forPrimaryKey: [conversation, owner].prp()),
              receipt.owner == owner, receipt.jid == conversation, !receipt.messageID.isEmpty,
              let start = messages.first(where: {
                  $0.messageId == receipt.messageID && $0.outgoing && $0.body == BotStartReceipt.commandText &&
                  $0.references.isEmpty && $0.inlineForwards.isEmpty && $0.displayAs == .text
              }),
              !start.archivedId.isEmpty,
              [.sended, .deliver, .read].contains(start.state),
              realm.objects(OutgoingMessageQueueItem.self).filter(
                  "owner == %@ AND conversationJid == %@ AND conversationType_ == %@ AND (originId == %@ OR messagePrimary == %@)",
                  owner, conversation, ClientSynchronizationManager.ConversationType.regular.rawValue,
                  receipt.messageID, start.primary
              ).isEmpty else { return }

        if let chat, !chat.isInvalidated {
            let lastMessageID = chat.lastMessageId
            if !lastMessageID.isEmpty && messages.contains(where: {
                $0.messageId == lastMessageID || $0.archivedId == lastMessageID || $0.mamArchiveId == lastMessageID
            }) {
                chat.lastMessageId = ""
            }
            if let lastArchiveID = chat.syncSnapshotLastArchiveId, !lastArchiveID.isEmpty,
               messages.contains(where: { $0.archivedId == lastArchiveID || $0.mamArchiveId == lastArchiveID }) {
                chat.syncSnapshotLastArchiveId = nil
            }
        }
        // Preserve the durable subscription request and its session.
        receipt.messageID = ""
    }
    
    private struct PendingMutation {
        let stream: ObjectIdentifier
        let boundJID: String?
        let archive: String
        let primary: String?
        let callback: ((String?, Bool) -> Void)?
    }

    private let mutationLock = NSLock()
    private var pendingMutations: [String: PendingMutation] = [:]

    static var rewriteUnavailable: String {
        "unexpected error".localizeString(id: "unexpected_error", arguments: [])
    }

    internal func readError(_ iq: XMPPIQ, sourceStream: XMPPStream? = nil) -> Bool {
        guard iq.iqType == .error, let id = iq.elementID,
              let pending = takeMutation(for: iq, sourceStream: sourceStream) else { return false }
        let stanzaNamespace = "urn:ietf:params:xml:ns:xmpp-stanzas"
        let error = iq.element(forName: "error")
        let condition = (error?.children?.compactMap { $0 as? DDXMLElement } ?? [])
            .first { $0.uri == stanzaNamespace && $0.localName != "text" }?.localName
        let response: String
        switch condition {
        case "not-allowed":
            response = "not allowed".localizeString(id: "not_allowed_error", arguments: [])
        case "not-acceptable":
            response = "not acceptable".localizeString(id: "not_acceptable_error", arguments: [])
        case "item-not-found":
            response = "message not found".localizeString(id: "message_not_found_error", arguments: [])
        case "remote-server-timeout":
            response = "Remote server timeout".localizeString(id: "message_manager_error_server_timeout", arguments: [])
        default:
            response = Self.rewriteUnavailable
        }
        if let by = error?.attributeStringValue(forName: "by").flatMap({ XMPPJID(string: $0) })?.bare {
            DDLogDebug("Rewrite rejected: id=\(id), by=\(by), condition=\(condition ?? "other")")
        }
        // A rejection keeps the local visibility choice. Transient failures
        // keep the single-SID intent until reconciliation on reconnect.
        if let primary = pending.primary,
           !["remote-server-timeout", "internal-server-error", "resource-constraint"].contains(condition ?? "") {
            finishLocalDeletion(primary)
        }
        pending.callback?(response, false)
        return true
    }

    internal func readSuccess(_ iq: XMPPIQ, sourceStream: XMPPStream? = nil) -> Bool {
        guard iq.iqType == .result, let pending = takeMutation(for: iq, sourceStream: sourceStream) else { return false }
        if let primary = pending.primary { finishLocalDeletion(primary) }
        pending.callback?(nil, true)
        return true
    }

    private func takeMutation(for iq: XMPPIQ, sourceStream: XMPPStream?) -> PendingMutation? {
        guard let id = iq.elementID else { return nil }
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard let pending = pendingMutations[id] else { return nil }
        if let sourceStream {
            guard pending.stream == ObjectIdentifier(sourceStream),
                  sourceStream.isAuthenticated, sourceStream.myJID?.bare == owner else { return nil }
        }
        if iq.attribute(forName: "to") != nil {
            guard let recipient = iq.to, recipient.bare == owner,
                  recipient.resource == nil || recipient.full == pending.boundJID else { return nil }
        }
        if iq.attribute(forName: "from") != nil, iq.from == nil { return nil }
        // Account-local IQ replies can omit from or use the account server.
        // A shared archive must reply from the exact bare archive JID.
        let actual = iq.from?.full
        if pending.archive == owner {
            guard actual == nil || actual == owner || actual == XMPPJID(string: owner)?.domain else { return nil }
        } else {
            guard actual == pending.archive else { return nil }
        }
        return pendingMutations.removeValue(forKey: id)
    }

    internal func failPendingRewriteIQ(id: String, reason: String) {
        mutationLock.lock()
        let pending = pendingMutations.removeValue(forKey: id)
        mutationLock.unlock()
        pending?.callback?(reason, false)
    }

    internal func failAllPendingRewriteIQs() {
        mutationLock.lock()
        let abandoned = Array(pendingMutations.values)
        pendingMutations.removeAll()
        mutationLock.unlock()
        abandoned.forEach { $0.callback?(Self.rewriteUnavailable, false) }
    }

    func retractNotification(_ operation: NotificationRetraction, stream: XMPPStream,
                             completion: @escaping (Bool) -> Void) {
        guard operation.target.by == owner, isAvailable else { completion(false); return }
        sendMutation(operation.payload, to: owner, stream: stream) { [weak self, weak stream] _, accepted in
            completion(accepted)
            guard accepted, let self, let stream else { return }
            self.correctionLock.lock()
            defer { self.correctionLock.unlock() }
            guard let realm = try? WRealm.safe(),
                  !Self.hasRetraction(conversation: operation.service, target: operation.target, in: realm) else { return }
            _ = self.startReplay(for: self.owner, on: stream, maxItems: nil)
        }
    }

    private func sendMutation(_ payload: DDXMLElement, to archive: String, stream: XMPPStream,
                              primary: String? = nil, regularEditPeer: String? = nil,
                              callback: ((String?, Bool) -> Void)?) {
        guard stream.isAuthenticated, let boundJID = stream.myJID, boundJID.bare == owner,
              let jid = XMPPJID(string: archive), jid.bare == archive else {
            callback?(Self.rewriteUnavailable, false)
            return
        }
        let elementID = "RRR: \(UUID().uuidString)"
        let iq = XMPPIQ(iqType: .set, to: jid, elementID: elementID, child: payload)
        iq.addAttribute(withName: "from", stringValue: boundJID.full)
        if let regularEditPeer {
            OMEMO2OptOutPolicy.bindRegularRoute(to: iq, owner: owner, peer: regularEditPeer)
        }
        guard OMEMO2OptOutPolicy.allowsOutgoing(iq, owner: owner, storage: omemo2OptOutStorage) else {
            callback?(Self.rewriteUnavailable, false)
            return
        }
        mutationLock.lock()
        if let primary, pendingMutations.values.contains(where: { $0.primary == primary }) {
            mutationLock.unlock()
            callback?(Self.rewriteUnavailable, false)
            return
        }
        pendingMutations[elementID] = PendingMutation(stream: ObjectIdentifier(stream), boundJID: boundJID.full,
                                                      archive: archive, primary: primary, callback: callback)
        mutationLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.failPendingRewriteIQ(id: elementID, reason: Self.rewriteUnavailable)
        }
        stream.send(iq)
    }

    private static let pendingDeletionKey = "rewriteV3PendingRetract"

    static func hasPendingLocalDeletion(_ row: MessageStorageItem) -> Bool {
        row.isDeleted && row.systemMetadata?[pendingDeletionKey] is Bool
    }

    /// The archive kind is derived from the persisted conversation. A caller
    /// cannot downgrade a group or encrypted message to a personal action.
    static func archiveJID(for message: MessageStorageItem) -> String? {
        guard let owner = XMPPJID(string: message.owner), owner.bare == message.owner,
              let peer = XMPPJID(string: message.opponent), peer.bare == message.opponent,
              let type = ClientSynchronizationManager.ConversationType(rawValue: message.conversationType_) else { return nil }
        switch type {
        case .group: return peer.bare
        case .channel, .saved, .notifications: return nil
        case .regular, .omemo, .omemo1, .axolotl: return owner.bare
        }
    }

    /// A locally queued stanza predates the archive-issued ID. Only a verified
    /// replay of that exact outgoing record may supply the missing target.
    static func restoreOutgoingTarget(for row: MessageStorageItem, from replay: MessageStorageItem,
                                      archive: String, cursor: String, in realm: Realm) {
        func matches(_ message: DDXMLElement) -> Bool {
            guard let from = message.attributeStringValue(forName: "from"),
                  let to = message.attributeStringValue(forName: "to") else { return false }
            return message.attributeStringValue(forName: "type") == "chat" &&
                message.attributeStringValue(forName: "id") == row.messageId &&
                XMPPJID(string: from)?.bare == archive && XMPPJID(string: to)?.bare == row.opponent
        }
        guard row.outgoing, row.owner == archive, replay.incomingEncryption == .plaintext,
              row.conversationType == .regular, row.editDate == nil, !row.isDeleted,
              row.archivedId == cursor, row.messageId == replay.messageId,
              let source = replay.originalStanza, !SCEReceivePolicy.containsOMEMO2(source),
              RewriteV3.target(in: source, by: archive)?.id == cursor,
              let origin = RewriteV3.origin(in: source), origin == row.messageId,
              let stored = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza"),
              stored.messageId == row.messageId,
              let local = originalForRewrite(row, in: realm),
              SCEReceivePolicy.children(of: local, named: "stanza-id", xmlns: "urn:xmpp:sid:0").isEmpty,
              !SCEReceivePolicy.containsOMEMO2(local), RewriteV3.origin(in: local) == origin,
              matches(local), matches(source),
              let issued = SCEReceivePolicy.children(of: source, named: "stanza-id", xmlns: "urn:xmpp:sid:0")
                .first(where: { $0.attributeStringValue(forName: "by") == archive }) else { return }
        local.addChild(SCEReceivePolicy.canonicalElementCopy(issued))
        stored.stanza = local.xmlString
    }

    static func originalForRewrite(_ row: MessageStorageItem, in realm: Realm) -> DDXMLElement? {
        let source: DDXMLElement
        if let stored = realm.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza") {
            guard stored.owner == row.owner, let parsed = try? ForwardStanzaCompatibility.detachedElement(xml: stored.stanza) else { return nil }
            source = parsed
        } else if let original = row.originalStanza {
            source = original
        } else {
            return nil
        }
        guard source.localName == "message" else { return nil }
        if source.uri == SCEReceivePolicy.client { return source }
        guard (source.uri ?? "").isEmpty else { return nil }
        // Archived message XML can omit the outer stream's implicit client
        // namespace. Restore that context in a detached copy for comparison.
        let detached = source.copy() as! DDXMLElement
        detached.addNamespace(DDXMLNode.namespace(withName: "", stringValue: SCEReceivePolicy.client) as! DDXMLNode)
        return try? ForwardStanzaCompatibility.detachedElement(xml: detached.xmlString)
    }

    /// Use existing message visibility storage. It is shared by timeline and
    /// local search and survives relaunch without a Realm schema change.
    @discardableResult
    static func hideLocally(primaries: Set<String>, owner: String, in realm: Realm,
                            symmetric: Bool? = nil) throws -> Set<String> {
        guard !primaries.isEmpty else { return [] }
        let selection = realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND primary IN %@", owner, Array(primaries))
        return try hideLocally(selection, owner: owner, in: realm, symmetric: symmetric)
    }

    static func hideConversation(owner: String, jid: String,
                                 type: ClientSynchronizationManager.ConversationType,
                                 through boundary: Date, in realm: Realm) throws {
        try hideConversations(owner: owner, scope: [.init(owner: owner, jid: jid, conversationType: type)],
                              through: boundary, in: realm)
    }

    private static func archivedRows(for key: ArchiveConversationKey, in realm: Realm) -> Results<MessageStorageItem> {
        realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND opponent == %@ AND conversationType_ == %@ AND (archivedId != '' OR mamArchiveId != '')",
                    key.owner, key.jid, key.conversationTypeRaw)
    }

    private static func localClearID(_ key: ArchiveConversationKey) -> String {
        "rewrite-v3-local-clear:" + correctionKey([key.owner, key.jid, key.conversationTypeRaw])
    }

    static func isHiddenByLocalClear(_ key: ArchiveConversationKey, archivedAt: Date, in realm: Realm) -> Bool {
        guard let marker = realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: localClearID(key)),
              let cutoff = try? JSONDecoder().decode(Date.self, from: marker.payload) else { return false }
        return archivedAt <= cutoff
    }

    private static func recordLocalClear(_ key: ArchiveConversationKey, through boundary: Date, in realm: Realm) throws {
        guard !isHiddenByLocalClear(key, archivedAt: boundary, in: realm) else { return }
        let row = BotCorrectionEvent()
        row.primary = localClearID(key)
        row.owner = key.owner
        row.checkpoint = "rewrite-v3-local-clear"
        row.payload = try JSONEncoder().encode(boundary)
        row.applied = true
        realm.add(row, update: .modified)
    }

    private static func hideConversations(owner: String, scope: [ArchiveConversationKey],
                                          through boundary: Date, in realm: Realm) throws {
        var previews: [LastChatListSyncPreviewMutation] = []
        try realm.write {
            for key in scope {
                try recordLocalClear(key, through: boundary, in: realm)
                let rows = archivedRows(for: key, in: realm)
                    .filter("date <= %@ AND isDeleted == false", boundary)
                let chatPrimary = LastChatsStorageItem.genPrimary(jid: key.jid, owner: owner,
                                                                  conversationType: key.conversationType)
                let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: chatPrimary)
                let runtime = rows.filter("unreadCounterBucket_ == %@", MessageStorageItem.UnreadCounterBucket.runtime.rawValue).count
                rows.setValue(MessageStorageItem.UnreadCounterBucket.none.rawValue, forKey: "unreadCounterBucket_")
                rows.setValue(true, forKey: "isDeleted")
                if key.conversationType == .group {
                    _ = MentionNotificationSync.reconcileMentionNotifications(
                        for: owner, chats: [key.jid], in: realm
                    )
                }
                if let state = ChatLocalHistoryLinkedIndex.state(owner: owner, jid: key.jid,
                                                                  conversationType: key.conversationType, in: realm) {
                    // Readers fall back to their scoped visible-row query. The
                    // linked list is rebuilt on its next normal insertion.
                    realm.delete(state)
                }
                if let chat {
                    LastChatUnreadCounter.setRuntimeUnreadCount(max(0, chat.runtimeUnreadCount - runtime), for: chat)
                    Self.updateLocalRecent(chat, in: realm)
                }
                if key.conversationType == .regular {
                    _ = BotReplyKeyboardBoundaryStore.markUnknown(scope: .init(owner: owner, peer: key.jid), in: realm)
                }
                previews.append(.remove(conversationPrimary: chatPrimary))
            }
        }
        if !previews.isEmpty {
            LastChatListSyncPreviewStore.shared.invalidatePreparations(for: owner)
            LastChatListSyncPreviewStore.shared.apply(previews, for: owner)
        }
    }

    private static func updateLocalRecent(_ chat: LastChatsStorageItem, in realm: Realm) {
        let latest = realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND opponent == %@ AND conversationType_ == %@ AND isDeleted == false AND isLocallyHiddenByReport == false",
                    chat.owner, chat.jid, chat.conversationType_)
            .sorted(byKeyPath: "date", ascending: false).first
        chat.lastMessage = latest
        chat.lastMessageId = latest?.messageId ?? ""
        if let latest { chat.messageDate = latest.date }
    }

    private static func hideLocally(_ selection: Results<MessageStorageItem>, owner: String, in realm: Realm,
                                    symmetric: Bool?) throws -> Set<String> {
        var hidden = Set<String>()
        var changedChats = Set<String>()
        var affectedGroups = Set<String>()
        var delivered: [ArchiveConversationKey: Set<String>] = [:]
        try realm.write {
            for row in selection where !row.isDeleted {
                let chatPrimary = LastChatsStorageItem.genPrimary(jid: row.opponent, owner: owner,
                                                                  conversationType: row.conversationType)
                if let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: chatPrimary) {
                    LastChatUnreadCounter.removeUnreadContribution(for: row, from: chat)
                    if chat.lastMessageId == row.messageId || chat.lastMessage?.primary == row.primary ||
                        chat.archiveSyncHead?.matches(row) == true {
                        changedChats.insert(chatPrimary)
                    }
                }
                if row.conversationType == .regular && row.references.contains(where: { $0.botKeyboard != nil }) {
                    _ = BotReplyKeyboardBoundaryStore.markUnknown(scope: .init(owner: owner, peer: row.opponent), in: realm)
                }
                if let symmetric {
                    var metadata = row.systemMetadata ?? [:]
                    metadata[pendingDeletionKey] = symmetric
                    row.systemMetadata = metadata
                }
                row.markDeleted()
                if row.conversationType == .group { affectedGroups.insert(row.opponent) }
                hidden.insert(row.primary)
                if !row.archivedId.isEmpty {
                    let scope = ArchiveConversationKey(owner: owner, jid: row.opponent,
                                                       conversationType: row.conversationType)
                    delivered[scope, default: []].insert(row.archivedId)
                }
            }
            if !affectedGroups.isEmpty {
                _ = MentionNotificationSync.reconcileMentionNotifications(for: owner, chats: affectedGroups, in: realm)
            }
            for primary in changedChats {
                guard let chat = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: primary) else { continue }
                Self.updateLocalRecent(chat, in: realm)
            }
        }
        if !changedChats.isEmpty {
            LastChatListSyncPreviewStore.shared.invalidatePreparations(for: owner)
            LastChatListSyncPreviewStore.shared.apply(changedChats.map { .remove(conversationPrimary: $0) }, for: owner)
        }
        for (key, ids) in delivered {
            NotifyManager.shared.clearExactMessageNotifications(owner: owner, jid: key.jid,
                                                                 conversationType: key.conversationTypeRaw, stanzaIds: ids)
        }
        return hidden
    }

    private func finishLocalDeletion(_ primary: String) {
        do {
            let realm = try WRealm.safe()
            guard let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
                  row.owner == owner, var metadata = row.systemMetadata,
                  metadata.removeValue(forKey: Self.pendingDeletionKey) != nil else { return }
            try realm.write { row.systemMetadata = metadata.isEmpty ? nil : metadata }
        } catch {
            DDLogDebug("Rewrite could not clear a completed local deletion")
        }
    }

    /// Single-message retransmission is scoped to an immutable SID. Wide
    /// operations are deliberately excluded from this reconnect path.
    func drainPendingLocalDeletes(_ stream: XMPPStream) {
        guard stream.isAuthenticated, Self.availability(owner), let realm = try? WRealm.safe() else { return }
        let rows = realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND isDeleted == true AND systemMetadata_ CONTAINS %@", owner, Self.pendingDeletionKey)
        let queued = rows.compactMap { row -> (String, Bool)? in
            (row.systemMetadata?[Self.pendingDeletionKey] as? Bool).map { (row.primary, $0) }
        }
        for (primary, symmetric) in queued {
            deleteMessage(stream, primary: primary, symmetric: symmetric, callback: nil)
        }
    }

    open func deleteMessage(_ xmppStream: XMPPStream, primary: String, symmetric: Bool, callback: ((String?, Bool) -> Void)?) {
        do {
            let realm = try WRealm.safe()
            guard let row = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary), row.owner == owner else {
                callback?(Self.rewriteUnavailable, false)
                return
            }
            try Self.hideLocally(primaries: [primary], owner: owner, in: realm, symmetric: symmetric)
            guard let archive = Self.archiveJID(for: row),
                  let conversation = XMPPJID(string: row.opponent)?.bare else {
                finishLocalDeletion(primary)
                callback?(Self.rewriteUnavailable, false)
                return
            }
            guard let original = Self.originalForRewrite(row, in: realm),
                  let target = RewriteV3.target(in: original, by: archive) else {
                let key = ArchiveConversationKey(owner: owner, jid: conversation, conversationType: row.conversationType)
                correctionLock.lock()
                defer { correctionLock.unlock() }
                if realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: Self.refillRecordID(key)) == nil {
                    try realm.write { rememberRefill(key, in: realm) }
                    scheduleRefill([key])
                }
                callback?(Self.rewriteUnavailable, false)
                return
            }
            let payload = RewriteV3.retractMessage(conversation: conversation, target: target,
                                                   origin: RewriteV3.origin(in: original),
                                                   symmetric: row.conversationType == .group || symmetric)
            sendMutation(payload, to: archive, stream: xmppStream, primary: primary, callback: callback)
        } catch {
            callback?(Self.rewriteUnavailable, false)
        }
    }

    private func submitWideDeletion(_ payload: DDXMLElement, to destination: String, stream: XMPPStream,
                                    scope: [ArchiveConversationKey], through boundary: Date,
                                    callback: ((String?, Bool) -> Void)?) {
        do {
            let realm = try WRealm.safe()
            try Self.hideConversations(owner: owner, scope: scope, through: boundary, in: realm)
            guard !scope.contains(where: {
                !Self.archivedRows(for: $0, in: realm).filter("date > %@", boundary).isEmpty
            }) else {
                // V3 has no archive cutoff parameter. New arrivals need a
                // fresh confirmation instead of expanding the confirmed set.
                callback?(Self.rewriteUnavailable, false)
                return
            }
            sendMutation(payload, to: destination, stream: stream, callback: callback)
        } catch {
            callback?(Self.rewriteUnavailable, false)
        }
    }

    open func deleteAllMessages(_ xmppStream: XMPPStream, jid: String,
                                conversationType: ClientSynchronizationManager.ConversationType,
                                confirmedThrough boundary: Date = Date(),
                                callback: ((String?, Bool) -> Void)?) {
        // Removing a chat from Recents never requests moderation of its shared
        // archive. Those commands have separate explicit confirmations.
        guard ![.group, .channel, .saved, .notifications].contains(conversationType),
              let peer = XMPPJID(string: jid), peer.bare == jid else {
            callback?(Self.rewriteUnavailable, false)
            return
        }
        submitWideDeletion(RewriteV3.retractAll(conversation: jid, conversationType: conversationType.rawValue,
                                                 sender: nil, symmetric: false),
                           to: owner, stream: xmppStream,
                           scope: [.init(owner: owner, jid: jid, conversationType: conversationType)],
                           through: boundary, callback: callback)
    }

    open func deleteMessageGroupchat(_ xmppStream: XMPPStream, chat: String, userId: String,
                                     callback: ((String?, Bool) -> Void)?) {
        guard !userId.isEmpty, let jid = XMPPJID(string: chat), jid.bare == chat, chat != owner else {
            callback?(Self.rewriteUnavailable, false)
            return
        }
        do {
            let realm = try WRealm.safe()
            let scope = ArchiveConversationKey(owner: owner, jid: chat, conversationType: .group)
            let matching = Self.archivedRows(for: scope, in: realm).filter("isDeleted == false")
                .filter { $0.groupchatAuthorId == userId }
            try Self.hideLocally(primaries: Set(matching.map(\.primary)), owner: owner, in: realm)
            sendMutation(RewriteV3.retractAll(conversation: chat, conversationType: scope.conversationTypeRaw,
                                              sender: userId, symmetric: true),
                         to: chat, stream: xmppStream, callback: callback)
        } catch {
            callback?(Self.rewriteUnavailable, false)
        }
    }

    open func deleteMessageGroupchat(_ xmppStream: XMPPStream, chat: String,
                                    confirmedThrough boundary: Date = Date(), callback: ((String?, Bool) -> Void)?) {
        guard let jid = XMPPJID(string: chat), jid.bare == chat, chat != owner else {
            callback?(Self.rewriteUnavailable, false)
            return
        }
        submitWideDeletion(RewriteV3.retractArchive(), to: chat, stream: xmppStream,
                           scope: [.init(owner: owner, jid: chat, conversationType: .group)],
                           through: boundary, callback: callback)
    }

    func deletePersonalArchive(_ stream: XMPPStream, callback: ((String?, Bool) -> Void)?) {
        let boundary = Date()
        guard let realm = try? WRealm.safe() else {
            callback?(Self.rewriteUnavailable, false)
            return
        }
        let scope = realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND conversationType_ IN %@", owner,
                    [ConversationType.regular, .omemo, .omemo1, .axolotl].map(\.rawValue))
            .distinct(by: ["opponent", "conversationType_"])
            .map { ArchiveConversationKey(owner: self.owner, jid: $0.opponent, conversationType: $0.conversationType) }
        submitWideDeletion(RewriteV3.retractArchive(), to: owner, stream: stream,
                           scope: Array(scope), through: boundary, callback: callback)
    }

    open func editMessage(_ xmppStream: XMPPStream, primary: String, editedMessage: XMPPMessage,
                          conversationType: ClientSynchronizationManager.ConversationType,
                          callback: ((String?, Bool) -> Void)? = nil) {
        do {
            let realm = try WRealm.safe()
            guard let instance = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary),
                  instance.owner == owner, instance.outgoing, !instance.isDeleted,
                  instance.conversationType_ == conversationType.rawValue,
                  let archive = Self.archiveJID(for: instance),
                  let original = Self.originalForRewrite(instance, in: realm),
                  let target = RewriteV3.target(in: original, by: archive),
                  let peer = XMPPJID(string: instance.opponent)?.bare,
                  OMEMO2OptOutPolicy.allowsMessage(owner: owner, jid: peer, conversationType: conversationType,
                                                   storage: omemo2OptOutStorage),
                  Self.hasSameRewriteIdentity(editedMessage, original: original) else {
                callback?(Self.rewriteUnavailable, false)
                return
            }
            let draft = editedMessage.copy() as! XMPPMessage
            for (name, namespace) in [("stanza-id", "urn:xmpp:sid:0"), ("delay", "urn:xmpp:delay"),
                                      ("time", "https://xabber.com/protocol/delivery"), ("replaced", Self.namespace)] {
                SCEReceivePolicy.children(of: draft, named: name, xmlns: namespace).forEach { $0.detach() }
            }
            let replacement = try prepareEditedMessage(draft, for: instance)
            let payload = RewriteV3.replace(conversation: peer, target: target, origin: RewriteV3.origin(in: original),
                                             message: replacement)
            sendMutation(payload, to: archive, stream: xmppStream,
                         regularEditPeer: conversationType == .regular ? peer : nil, callback: callback)
        } catch {
            callback?(Self.rewriteUnavailable, false)
            DDLogDebug("Rewrite failed to prepare edited payload: \(error.localizedDescription)")
        }
    }

    private static func hasSameRewriteIdentity(_ draft: DDXMLElement, original: DDXMLElement) -> Bool {
        guard SCEReceivePolicy.matches(draft, name: "message", namespace: SCEReceivePolicy.client),
              ["id", "type", "from", "to"].allSatisfy({ draft.attributeStringValue(forName: $0) == original.attributeStringValue(forName: $0) }),
              RewriteV3.origin(in: draft) == RewriteV3.origin(in: original) else { return false }
        let draftThreads = SCEReceivePolicy.children(of: draft, named: "thread", xmlns: SCEReceivePolicy.client)
        let originalThreads = SCEReceivePolicy.children(of: original, named: "thread", xmlns: SCEReceivePolicy.client)
        return draftThreads.count <= 1 && originalThreads.count <= 1 &&
            draftThreads.map { $0.stringValue } == originalThreads.map { $0.stringValue }
    }

    private func prepareEditedMessage(_ draft: XMPPMessage, for instance: MessageStorageItem) throws -> XMPPMessage {
        let message = draft.copy() as! XMPPMessage
        guard instance.conversationType.isEncrypted else { return message }
        guard let omemo = AccountManager.shared.find(for: owner)?.omemo else {
            throw OmemoManagerError.encryptionFailed
        }
        let bodies = SCEReceivePolicy.children(of: message, named: "body", xmlns: SCEReceivePolicy.client)
        guard bodies.count == 1 else { throw OmemoManagerError.invalidEncryptedPayload }
        let children = message.children?.compactMap { $0 as? DDXMLElement } ?? []
        let protectedChildren = children.filter {
            !SCEReceivePolicy.matches($0, name: "body", namespace: SCEReceivePolicy.client) &&
            !SCEReceivePolicy.isServerProcessed($0) && !Self.isPlaintextEditMarker($0)
        }
        guard let payload = omemo.prepareStanzaContent(
            message: bodies[0].stringValue ?? "",
            date: Date(),
            jid: instance.opponent,
            additionalContent: protectedChildren.map { SCEReceivePolicy.canonicalElementCopy($0) },
            ignoreTimeSignature: instance.displayAs == .system
        ), let encrypted = try omemo.encryptMessage(message: payload, to: instance.opponent) else {
            throw OmemoManagerError.encryptionFailed
        }
        for child in children where !SCEReceivePolicy.isServerProcessed(child) && !Self.isPlaintextEditMarker(child) {
            if !SCEReceivePolicy.matches(child, name: "origin-id", namespace: "urn:xmpp:sid:0") &&
                !SCEReceivePolicy.matches(child, name: "thread", namespace: SCEReceivePolicy.client) { child.detach() }
        }
        message.addChild(encrypted)
        let fallback = DDXMLElement(name: "body", xmlns: SCEReceivePolicy.client)
        fallback.stringValue = "Message was encrypted by OMEMO".localizeString(id: "message_omemo_encryption", arguments: [])
        message.addChild(fallback)
        OmemoManager.synchronizeOutgoingEncryptionMetadata(message)
        return message
    }

    private static func isPlaintextEditMarker(_ element: DDXMLElement) -> Bool {
        switch element.uri {
        case "urn:xmpp:chat-markers:0":
            return ["markable", "received", "displayed", "acknowledged"].contains(element.localName ?? "")
        case "urn:xmpp:receipts":
            return ["request", "received"].contains(element.localName ?? "")
        default: return false
        }
    }


    func enable(_ xmppStream: XMPPStream, maxItems: Int? = nil) {
        correctionLock.lock()
        defer { correctionLock.unlock() }
        guard xmppStream.isAuthenticated else { return }
        if !isEnabled {
            isEnabled = startReplay(for: owner, on: xmppStream, maxItems: maxItems)
        }
        for (archive, hints) in observedHints where archive != owner && reconciledHints[archive] != hints {
            _ = startReplay(for: archive, on: xmppStream, maxItems: maxItems)
        }
        restoreRefillKeys()
        scheduleRefill([])
        drainPendingLocalDeletes(xmppStream)
    }

    func enableForGroupchat(_ xmppStream: XMPPStream, jid: String, maxItems: Int? = nil, currentVersion: String? = nil) {
        guard let group = XMPPJID(string: jid), group.user != nil, group.resource == nil, group.bare != owner else { return }
        correctionLock.lock()
        defer { correctionLock.unlock() }
        if let currentVersion { observedHints[group.bare, default: [:]][group.bare] = currentVersion }
        if let realm = try? WRealm.safe(), let checkpoint = checkpoint(for: group.bare, in: realm),
           let currentVersion, checkpoint.cursor == currentVersion, !checkpoint.unknown { return }
        _ = startReplay(for: group.bare, on: xmppStream, maxItems: maxItems)
    }

    func observeSyncRewriteVersion(conversation: DDXMLElement, stream: XMPPStream) {
        guard let version = RewriteV3.syncVersion(in: conversation),
              let jid = conversation.attributeStringValue(forName: "jid"),
              let peer = XMPPJID(string: jid), peer.user != nil, peer.resource == nil,
              let type = conversation.attributeStringValue(forName: "type").flatMap(ConversationType.init(rawValue:)),
              ![.channel, .notifications].contains(type) else { return }
        let archive = type == .group ? peer.bare : owner
        let key = LastChatsStorageItem.genPrimary(jid: peer.bare, owner: owner, conversationType: type)
        correctionLock.lock()
        defer { correctionLock.unlock() }
        guard observedHints[archive]?[key] != version || reconciledHints[archive]?[key] != version else { return }
        observedHints[archive, default: [:]][key] = version
        if let realm = try? WRealm.safe(), let checkpoint = checkpoint(for: archive, in: realm),
           checkpoint.cursor == version, !checkpoint.unknown {
            reconciledHints[archive, default: [:]][key] = version
            return
        }
        _ = startReplay(for: archive, on: stream, maxItems: nil)
    }

    @discardableResult
    private func startReplay(for archive: String, on stream: XMPPStream, maxItems: Int?) -> Bool {
        guard stream.isAuthenticated, stream.myJID?.bare == owner,
              replays[archive] == nil, let jid = XMPPJID(string: archive),
              let realm = try? WRealm.safe() else { return false }
        let checkpoint = checkpoint(for: archive, in: realm)
        let requestedVersion = checkpoint?.cursor
        let id = stream.generateUUID
        let replay = Replay(id: id, stream: ObjectIdentifier(stream), requestedVersion: requestedVersion,
                            provisionalSeed: checkpoint?.unknown == true, hints: observedHints[archive] ?? [:])
        replays[archive] = replay
        let expiry = DispatchWorkItem { [weak self, weak stream] in
            guard let self, let stream else { return }
            self.correctionLock.lock()
            defer { self.correctionLock.unlock() }
            guard self.replays[archive]?.id == id else { return }
            self.replays.removeValue(forKey: archive)
            self.retryReplay(archive: archive, on: stream)
        }
        replayRetryTasks.removeValue(forKey: archive)?.cancel()
        replayRetryTasks[archive] = expiry
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: expiry)
        stream.send(XMPPIQ(iqType: .get, to: jid, elementID: id,
                            child: RewriteV3.query(version: requestedVersion, max: maxItems ?? 50)))
        return true
    }

    private func retryReplay(archive: String, on stream: XMPPStream) {
        let failures = replayRetryCounts[archive, default: 0]
        guard failures < 4, stream.isAuthenticated else {
            if archive == owner { isEnabled = false }
            return
        }
        replayRetryCounts[archive] = failures + 1
        let retry = DispatchWorkItem { [weak self, weak stream] in
            guard let self, let stream else { return }
            self.correctionLock.lock()
            defer { self.correctionLock.unlock() }
            _ = self.startReplay(for: archive, on: stream, maxItems: nil)
        }
        replayRetryTasks[archive] = retry
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Double(1 << failures), execute: retry)
    }

    private func readReplayResult(_ iq: XMPPIQ, sourceStream: XMPPStream?) -> Bool {
        guard let id = iq.elementID else { return false }
        correctionLock.lock()
        defer { correctionLock.unlock() }
        guard let entry = replays.first(where: { $0.value.id == id }) else { return false }
        let (archive, replay) = entry
        guard let stream = sourceStream, ObjectIdentifier(stream) == replay.stream, stream.isAuthenticated,
              iq.iqType == .result || iq.iqType == .error,
              iq.to == nil || iq.to?.bare == owner else { return true }
        if archive == owner {
            guard iq.from == nil || iq.from?.full == owner || iq.from?.full == XMPPJID(string: owner)?.domain
            else { return true }
        } else {
            guard iq.from?.full == archive else { return true }
        }
        replays.removeValue(forKey: archive)
        replayRetryTasks.removeValue(forKey: archive)?.cancel()
        guard iq.iqType == .result else {
            let error = iq.element(forName: "error")
            let transient = ["remote-server-timeout", "resource-constraint", "service-unavailable"]
                .contains { name in error?.element(forName: name, xmlns: "urn:ietf:params:xml:ns:xmpp-stanzas") != nil }
            if transient { retryReplay(archive: archive, on: stream) }
            return true
        }
        guard !replay.failed, replay.discoveriesOnOtherStreams.isEmpty else {
            retryReplay(archive: archive, on: stream)
            return true
        }
        let children = (iq.children ?? []).compactMap { $0 as? DDXMLElement }
        let seed = children.count == 1 ? RewriteV3.version(in: children[0]) : nil
        guard children.isEmpty || seed != nil,
              seed != nil || replay.requestedVersion != nil else {
            retryReplay(archive: archive, on: stream)
            return true
        }

        do {
            let realm = try WRealm.safe()
            var verifySeed = false
            try realm.write {
                let checkpoint = ensureCheckpoint(for: archive, in: realm)
                let keys = archiveKeys(archive, peer: nil, type: nil, in: realm)
                let hasV3Evidence = !replay.hints.isEmpty || replay.lastEventVersion != nil
                let hasCachedArchive = keys.contains { key in
                    !storedMessages(for: key, in: realm)
                        .filter("isDeleted == false AND (archivedId != '' OR mamArchiveId != '')").isEmpty
                }
                if let seed, hasCachedArchive, !hasV3Evidence,
                   replay.requestedVersion == nil || replay.provisionalSeed {
                    // Both wire generations return a seed; keep it
                    // provisional until a V3 replay barrier confirms it.
                    checkpoint.cursor = seed
                    checkpoint.unknown = true
                    verifySeed = replay.requestedVersion == nil
                    return
                }
                // A version response is not an invalidate event. It may
                // advance the checkpoint but cannot reset cached history,
                // coverage, previews, or schedule archive refill on its own.
                checkpoint.cursor = seed ?? replay.lastEventVersion ?? replay.requestedVersion
                checkpoint.unknown = false
            }
            replayRetryCounts.removeValue(forKey: archive)
            reconciledHints[archive] = replay.hints
            if verifySeed || (seed != nil && replay.lastEventVersion != nil)
                || observedHints[archive, default: [:]] != replay.hints {
                _ = startReplay(for: archive, on: stream, maxItems: nil)
            }
        } catch {
            retryReplay(archive: archive, on: stream)
        }
        return true
    }

    override func clearSession() {
        correctionLock.lock()
        isEnabled = false
        replays.removeAll()
        replayRetryTasks.values.forEach { $0.cancel() }
        replayRetryTasks.removeAll()
        replayRetryCounts.removeAll()
        observedHints.removeAll()
        reconciledHints.removeAll()
        refillRun = UUID()
        refillTask?.cancel()
        refillTask = nil
        refillKeys.removeAll()
        correctionLock.unlock()
        failAllPendingRewriteIQs()
    }

    static func remove(for owner: String, commitTransaction: Bool) {
        SettingManager.shared.saveItem(for: owner, scope: .messageDeleteRewrite, key: "node", value: "")
        guard let realm = try? WRealm.safe() else { return }
        let remove = {
            realm.delete(realm.objects(BotCorrectionEvent.self).filter("owner == %@", owner))
            realm.delete(realm.objects(BotCorrectionCheckpoint.self).filter("owner == %@", owner))
        }
        if realm.isInWriteTransaction { remove() }
        else if commitTransaction { try? realm.write(remove) }
    }
}
