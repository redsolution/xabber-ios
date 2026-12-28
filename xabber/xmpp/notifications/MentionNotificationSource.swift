import Foundation
import RealmSwift
import UIKit
import XMPPFramework

/// Transient display data. Only the compact MentionNotificationPreview is
/// serialized. Managed objects and raw XML stay on the parsing queue.
struct MentionNotificationCopy {
    let owner: String
    let service: String
    let group: String
    let stanza: String?
    let origin: String?
    let author: String?
    let receiptID: String?
    let fingerprint: String?
    let expires: Double
    let body: String
    let runs: [MentionNotificationPreview.Run]
    let targets: [(Int, String)]
    let markup: MentionMarkup
    let attachments: [MentionAttachment]
    let forwards: [MentionForwardBlock]
    let cost: Int

    init?(_ parsed: XMPPNotificationsManager.ParsedPayload, owner: String) {
        guard parsed.category == .mention, parsed.shouldShow,
              let metadata = parsed.metadata, let preview = metadata["mentionPreview"] as? [String: Any],
              let service = metadata["xenService"] as? String,
              let group = metadata["sourceChatJid"] as? String,
              let element = parsed.forwardedMessage else { return nil }
        // The envelope and pointer have already been validated. Limit the
        // whole graph in addition to the compact parser's text/ref bounds.
        let bytes = element.xmlString.utf8.count
        guard bytes <= 192 * 1024 else { return nil }
        let message = XMPPMessage(from: element)
        guard message.from?.bare == group, message.to == nil || message.to?.bare == owner,
              !SCEReceivePolicy.hasOMEMO2(message) else { return nil }
        let references = SCEReceivePolicy.children(of: message, named: "reference",
                                                  xmlns: "https://xabber.com/protocol/references")
        let bodies = SCEReceivePolicy.children(of: message, named: "body", xmlns: SCEReceivePolicy.client)
        guard bodies.count <= 1, references.count <= 96 else { return nil }
        let display = chatListDisplayBody(bodies.first?.stringValue ?? "", references: references, includeMentions: true)
        let temporaryID = UUID().uuidString
        let refs = parseReferences(message, primary: temporaryID, jid: group, owner: owner, sourceDate: parsed.date)
        self.owner = owner
        self.service = service
        self.group = group
        self.stanza = metadata["sourceArchivedId"] as? String
        self.origin = metadata["sourceMessageId"] as? String
        self.author = metadata["sourceSenderId"] as? String
        receiptID = metadata[NotificationRetraction.metadataKey] as? String
        fingerprint = metadata["sourceBodyFingerprint"] as? String
        self.expires = metadata["mentionExpiresAt"] as? Double ?? .infinity
        self.body = display.text
        let length = display.text.utf16.count
        self.runs = display.runs.compactMap { MentionNotificationPreview.Run($0, length: length) }
        self.targets = MentionCardTint.memberTargets(refs, owner: owner, groupID: group)
        markup = MentionMarkup(body: display.text, references: refs, owner: owner)
        attachments = MentionAttachment.items(refs, owner: owner, message: temporaryID, fromCopy: true)
        // Reuse the chat's admitted forwards and the M26 redaction policy.
        // This scratch container is unmanaged and never added to Realm.
        if preview["hasForward"] as? Bool == true {
            let scratch = MessageStorageItem()
            scratch.owner = owner
            scratch.opponent = group
            let forwards = parseInlineMessages(message, parentId: temporaryID, jid: group, owner: owner)
            scratch.inlineForwards.append(objectsIn: forwards.prefix(16))
            self.forwards = MentionForwardBlock.blocks(in: scratch, fromCopy: true, total: forwards.count)
        } else {
            self.forwards = []
        }
        cost = bytes + length * 2 + references.count * 256
    }

    func matches(_ row: NotificationStorageItem, service current: String?) -> Bool {
        guard current == service, owner == row.owner, row.shouldShow, row.isMentionNotification,
              expires > Date().timeIntervalSince1970, let metadata = row.metadata,
              metadata["sourceChatJid"] as? String == group, metadata["sourceSenderId"] as? String == author,
              metadata["sourceArchivedId"] as? String == stanza, metadata["sourceMessageId"] as? String == origin,
              metadata["linkStatus_"] as? String == NotificationStorageItem.MentionLinkStatus.pending.rawValue,
              metadata["xenService"] as? String == service,
              metadata["mentionLocalSource"] == nil, metadata["mentionPreview"] != nil,
              (metadata["mentionExpiresAt"] as? Double ?? .infinity) == expires else { return false }
        return metadata[NotificationRetraction.metadataKey] as? String == receiptID &&
            metadata["sourceBodyFingerprint"] as? String == fingerprint
    }
}

/// Staged copies count against the same budget as published ones. A failed
/// transaction cannot expose a copy. A stale eviction cannot clear a newer row.
final class MentionNotificationCopies {
    static let shared = MentionNotificationCopies()
    static let changed = Notification.Name("xabber.mentionCopyChanged")

    private func notify(_ primary: String) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.changed, object: primary)
        }
    }
    private struct Entry {
        let copy: MentionNotificationCopy
        var primary: String?
    }

    private let lock = NSLock()
    private var entries = [UUID: Entry]()
    private var order = [UUID]()
    private var published = [String: UUID]()
    private var cost = 0
    private let budget: Int
    private var warning: NSObjectProtocol?

    init(budget: Int = 4 * 1024 * 1024) {
        self.budget = budget
        warning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: nil) { [weak self] _ in self?.removeAll() }
    }

    deinit {
        if let warning { NotificationCenter.default.removeObserver(warning) }
    }

    @discardableResult
    func stage(_ copy: MentionNotificationCopy) -> UUID? {
        guard copy.cost <= budget, copy.expires > Date().timeIntervalSince1970 else { return nil }
        let id = UUID()
        lock.lock()
        defer { lock.unlock() }
        while let oldest = order.first, cost + copy.cost > budget || order.count >= 64 {
            evict(oldest)
        }
        entries[id] = Entry(copy: copy)
        cost += copy.cost
        order.append(id)
        // The receipt's existing expiry job invalidates the published copy.
        // Do not schedule independent work for every staged redelivery.
        return id
    }

    func publish(_ id: UUID, row: NotificationStorageItem, in realm: Realm) {
        let service = NotificationSelectionKey.service(owner: row.owner, in: realm)
        let primary = row.primary
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[id], entry.copy.matches(row, service: service) else {
            evict(id)
            return
        }
        if let old = published[primary], old != id { evict(old) }
        entries[id]?.primary = primary
        published[primary] = id
        notify(primary)
    }

    func value(for source: MentionCardSource, in realm: Realm) -> (UUID, MentionNotificationCopy)? {
        guard let row = source.visibleReceipt(in: realm) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let id = published[source.key.primary], let entry = entries[id],
              entry.copy.matches(row, service: source.key.service) else { return nil }
        return (id, entry.copy)
    }

    func contains(_ id: UUID, primary: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return published[primary] == id
    }

    func remove(primary: String) {
        lock.lock()
        defer { lock.unlock() }
        if let id = published[primary] { evict(id) }
    }

    func removeAll(owner: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        for id in order where owner == nil || entries[id]?.copy.owner == owner { evict(id) }
    }

    func discard(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        evict(id)
    }

    private func evict(_ id: UUID) {
        guard let item = entries.removeValue(forKey: id) else { return }
        cost -= item.copy.cost
        if let primary = item.primary, published[primary] == id {
            published[primary] = nil
            notify(primary)
        }
        order.removeAll { $0 == id }
    }
}

extension MentionCardSource {
    /// Only a trusted, unresolved group stanza can trigger a lookup. No
    /// request is made by list rendering, scrolling, expansion or search.
    func canLoadOriginal(in realm: Realm) -> Bool {
        guard permitsLookup, visibleReceipt(in: realm) != nil,
              realm.object(ofType: AccountStorageItem.self, forPrimaryKey: key.owner)?.enabled == true,
              matches(in: realm).isEmpty,
              MentionNotificationCopies.shared.value(for: self, in: realm) == nil else { return false }
        return true
    }

    /// The account engine coalesces the scoped lookup and validates the
    /// returned cursor. The cursor on its own is not a displayable message.
    func loadOriginal(request: (String, ArchiveConversationKey) async throws -> Void = { reference, chat in
        guard let account = AccountManager.shared.find(for: chat.owner),
              account.sendReadiness.snapshot.canFlushApplicationStanzas else {
            throw ArchiveTransportError.disconnected
        }
        _ = try await account.archiveEngine.resolveStanzaReference(reference, conversation: chat)
    }) async -> Bool {
        guard !Task.isCancelled, (try? canLoadOriginal(in: WRealm.safe())) == true else { return false }
        do {
            try await request(id, ArchiveConversationKey(owner: key.owner, jid: group, conversationType: .group))
            guard !Task.isCancelled, let realm = try? WRealm.safe() else { return false }
            realm.refresh()
            return loadedOriginal(in: realm)
        } catch {
            return false
        }
    }
}
