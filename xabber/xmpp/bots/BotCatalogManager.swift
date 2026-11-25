import Foundation
import RealmSwift
import XMPPFramework

/// A single account's current bot identity and command snapshot.
final class BotCatalogStorageItem: Object {
    @objc dynamic var primary = ""
    @objc dynamic var owner = ""
    @objc dynamic var jid = ""
    @objc dynamic var isBot = false
    @objc dynamic var itemID: String?
    @objc dynamic var data: Data?
    @objc dynamic var accessDenied = false

    override static func primaryKey() -> String? { "primary" }
}

struct BotCatalogSnapshot {
    let isBot: Bool
    let itemID: String?
    let data: Data?
    let accessDenied: Bool
}

/// The published order defines the primary mini app, as in the web client.
enum BotMiniAppCommandSelection {
    static func localizedName(in snapshot: BotCatalogSnapshot?, appID: String?, languageTag: String) -> String? {
        guard let snapshot, snapshot.isBot, !snapshot.accessDenied,
              let appID, !appID.isEmpty, appID.utf8.count <= 256,
              !appID.hasPrefix("/"),
              appID.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let data = snapshot.data,
              let commands = try? JSONDecoder().decode([BotCommand].self, from: data) else { return nil }
        let matches = commands.filter { $0.node == appID && $0.kind == "webapp" }
        guard matches.count == 1, let command = matches.first else { return nil }
        let name = command.localizedName(languageTag: languageTag)
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
    }

    static func firstNode(in snapshot: BotCatalogSnapshot?) -> String? {
        guard let snapshot, snapshot.isBot, !snapshot.accessDenied,
              let data = snapshot.data,
              let commands = try? JSONDecoder().decode([BotCommand].self, from: data),
              let command = commands.first(where: { $0.kind == "webapp" }),
              !command.node.isEmpty, command.node.utf8.count <= 256,
              !command.node.hasPrefix("/"),
              command.node.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { return nil }
        return command.node
    }
}

/// Callers supply a Realm from their current thread. Each mutation replaces a
/// complete snapshot within one transaction.
struct BotCatalogStore {
    let owner: String

    private func normalized(_ jid: String) -> String? {
        guard let bare = XMPPJID(string: jid)?.bare, bare != owner else { return nil }
        return bare
    }

    func snapshot(jid: String, realm: Realm) -> BotCatalogSnapshot? {
        guard let bare = normalized(jid),
              let row = realm.object(ofType: BotCatalogStorageItem.self,
                                     forPrimaryKey: [bare, owner].prp()) else { return nil }
        return BotCatalogSnapshot(isBot: row.isBot, itemID: row.itemID,
                                  data: row.accessDenied ? nil : row.data,
                                  accessDenied: row.accessDenied)
    }

    private func write(jid: String, realm: Realm,
                       update: @escaping (BotCatalogStorageItem) -> Void) throws {
        guard let bare = normalized(jid) else { return }
        let mutate = {
            let key = [bare, owner].prp()
            let row: BotCatalogStorageItem
            if let existing = realm.object(ofType: BotCatalogStorageItem.self, forPrimaryKey: key) {
                row = existing
            } else {
                row = BotCatalogStorageItem()
                row.primary = key
                row.owner = owner
                row.jid = bare
            }
            update(row)
            realm.add(row, update: .modified)
        }
        if realm.isInWriteTransaction { mutate() } else { try realm.write(mutate) }
    }

    func confirmBot(jid: String, realm: Realm) throws {
        try write(jid: jid, realm: realm) { $0.isBot = true }
    }

    func replace(jid: String, itemID: String, data: Data, realm: Realm) throws {
        try write(jid: jid, realm: realm) {
            $0.isBot = true
            $0.itemID = itemID
            $0.data = data
            $0.accessDenied = false
        }
    }

    func deny(jid: String, realm: Realm) throws {
        try write(jid: jid, realm: realm) { $0.accessDenied = true }
    }

    func clear(jid: String, realm: Realm) throws {
        try write(jid: jid, realm: realm) {
            $0.itemID = nil
            $0.data = nil
        }
    }
}

extension Notification.Name {
    static let botCatalogDidChange = Notification.Name("botCatalogDidChange")
}

/// Correlates full PEP snapshots to an account, peer and authenticated stream.
final class BotCatalogManager {
    static let notificationFeature = "https://xabber.com/protocol/bot-commands+notify"
    private struct Request {
        let peer: String
        let stream: XMPPStream
        let revision: UInt64
        let generation: UInt64
    }

    private static let pubsubNamespace = "http://jabber.org/protocol/pubsub"
    private static let eventNamespace = "http://jabber.org/protocol/pubsub#event"
    private let owner: String
    private let isCurrent: () -> Bool
    private let onDiscoveryNeeded: (String, XMPPStream) -> Void
    private let lock = NSLock()
    private var pending: [String: Request] = [:]
    private var revisions: [String: UInt64] = [:]
    private var scheduledRefreshes: Set<String> = []
    private var generation: UInt64 = 0
    var beforePersistForTesting: (() -> Void)?
    var afterValidationForTesting: (() -> Void)?

    init(owner: String, isCurrent: @escaping () -> Bool,
         onDiscoveryNeeded: @escaping (String, XMPPStream) -> Void = { _, _ in }) {
        self.owner = owner
        self.isCurrent = isCurrent
        self.onDiscoveryNeeded = onDiscoveryNeeded
    }

    func fetch(jid: String, on stream: XMPPStream) {
        guard stream.isAuthenticated, isCurrent(),
              let peer = XMPPJID(string: jid)?.bare, peer != owner else { return }
        let id = stream.generateUUID
        lock.lock()
        guard !pending.values.contains(where: { $0.peer == peer }) else {
            lock.unlock()
            return
        }
        pending[id] = Request(peer: peer, stream: stream, revision: revisions[peer, default: 0],
                              generation: generation)
        lock.unlock()

        let pubsub = DDXMLElement(name: "pubsub", xmlns: Self.pubsubNamespace)
        let items = DDXMLElement(name: "items")
        items.addAttribute(withName: "node", stringValue: BotCommandsParser.namespace)
        pubsub.addChild(items)
        stream.send(XMPPIQ(iqType: .get, to: XMPPJID(string: peer), elementID: id, child: pubsub))
        onDiscoveryNeeded(peer, stream)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.pending.removeValue(forKey: id)
            self.lock.unlock()
        }
    }

    func reset() {
        lock.lock()
        pending.removeAll()
        revisions.removeAll()
        scheduledRefreshes.removeAll()
        generation &+= 1
        lock.unlock()
    }

    @discardableResult
    func receive(iq: XMPPIQ, from stream: XMPPStream) -> Bool {
        guard stream.isAuthenticated, iq.iqType == .result || iq.iqType == .error,
              let id = iq.elementID, let sender = iq.from?.bare else { return false }
        if let to = iq.to, to.bare != owner || (to.resource != nil && to.full != stream.myJID?.full) {
            return false
        }
        lock.lock()
        guard let request = pending[id], request.stream === stream, request.peer == sender else {
            lock.unlock()
            return false
        }
        pending.removeValue(forKey: id)
        lock.unlock()
        guard isCurrent() else { return true }
        if iq.iqType == .error {
            if let error = iq.element(forName: "error"),
               ["forbidden", "not-authorized", "subscription-required", "item-not-found", "feature-not-implemented"]
                .contains(where: { error.element(forName: $0, xmlns: "urn:ietf:params:xml:ns:xmpp-stanzas") != nil }) {
                persist(peer: request.peer, revision: request.revision, generation: request.generation) { store, realm in
                    try store.deny(jid: request.peer, realm: realm)
                }
            }
            return true
        }
        guard iq.iqType == .result,
              let pubsub = iq.element(forName: "pubsub", xmlns: Self.pubsubNamespace),
              let items = pubsub.element(forName: "items"),
              items.uri == Self.pubsubNamespace,
              items.attributeStringValue(forName: "node") == BotCommandsParser.namespace,
              let (itemID, data) = Self.snapshot(from: items) else { return true }
        persist(peer: request.peer, revision: request.revision, generation: request.generation) { store, realm in
            try store.replace(jid: request.peer, itemID: itemID, data: data, realm: realm)
        }
        return true
    }

    /// Returns true only when a pure BOTCMD service event was consumed.
    @discardableResult
    func receive(message: XMPPMessage, from stream: XMPPStream, delayed: Bool = false) -> Bool {
        guard stream.isAuthenticated, isCurrent(),
              ["normal", "chat", "headline"].contains(message.type ?? "normal"),
              let sender = message.from?.bare, sender != owner,
              let event = message.element(forName: "event", xmlns: Self.eventNamespace) else { return false }
        if let to = message.to, to.bare != owner || (to.resource != nil && to.full != stream.myJID?.full) {
            return false
        }
        let items = event.element(forName: "items")
        let purge = event.element(forName: "purge") ?? event.element(forName: "delete")
        guard (items ?? purge)?.uri == Self.eventNamespace,
              (items ?? purge)?.attributeStringValue(forName: "node") == BotCommandsParser.namespace else {
            return false
        }

        let realm = try? WRealm.safe()
        let existing = realm.flatMap { BotCatalogStore(owner: owner).snapshot(jid: sender, realm: $0) }
        let retracts = items?.elements(forName: "retract") ?? []
        let retractsCurrent = retracts.contains {
            $0.uri == Self.eventNamespace && existing?.itemID != nil &&
                $0.attributeStringValue(forName: "id") == existing?.itemID
        }
        let isDelayed = delayed || message.element(forName: "delay", xmlns: "urn:xmpp:delay") != nil ||
            message.element(forName: "x", xmlns: "jabber:x:delay") != nil
        if !isDelayed, purge == nil, items?.elements(forName: "item").isEmpty != false,
           !retracts.isEmpty, !retractsCurrent {
            // A retract of a different item does not supersede an in-flight fetch.
            return message.element(forName: "body") == nil
        }
        lock.lock()
        revisions[sender, default: 0] &+= 1
        let revision = revisions[sender, default: 0]
        let eventGeneration = generation
        lock.unlock()

        if isDelayed {
            // PEP events have no authoritative revision; a delayed event may
            // describe an older snapshot than the one already persisted.
            scheduleRefresh(peer: sender, stream: stream)
            return message.element(forName: "body") == nil
        }
        if let items, let (itemID, data) = Self.snapshot(from: items) {
            if existing?.accessDenied == true ||
                (itemID != "current" && existing?.itemID != nil && existing?.itemID != itemID) {
                // A fresh read, rather than an unversioned event, restores access.
                scheduleRefresh(peer: sender, stream: stream)
            } else {
                persist(peer: sender, revision: revision, generation: eventGeneration) { store, realm in
                    try store.replace(jid: sender, itemID: itemID, data: data, realm: realm)
                }
            }
        } else if purge != nil || retractsCurrent {
            persist(peer: sender, revision: revision, generation: eventGeneration) { store, realm in
                try store.clear(jid: sender, realm: realm)
            }
        } else if items?.elements(forName: "retract").isEmpty != false {
            scheduleRefresh(peer: sender, stream: stream)
        }
        return message.element(forName: "body") == nil
    }

    private static func snapshot(from items: DDXMLElement) -> (String, Data)? {
        let allItems = items.elements(forName: "item").filter { $0.uri == items.uri }
        let current = allItems.filter { $0.attributeStringValue(forName: "id") == "current" }
        let selected: DDXMLElement
        if current.count == 1 { selected = current[0] }
        else if current.isEmpty && allItems.count == 1 { selected = allItems[0] }
        else { return nil }
        guard let id = selected.attributeStringValue(forName: "id"), !id.isEmpty,
              let commands = selected.element(forName: "commands", xmlns: BotCommandsParser.namespace),
              let parsed = BotCommandsParser.parse(commands),
              let encoded = try? JSONEncoder().encode(parsed) else { return nil }
        return (id, encoded)
    }

    private func scheduleRefresh(peer: String, stream: XMPPStream) {
        lock.lock()
        guard scheduledRefreshes.insert(peer).inserted else { lock.unlock(); return }
        let currentGeneration = generation
        pending = pending.filter { $0.value.peer != peer }
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self, weak stream] in
            guard let self, let stream else { return }
            self.lock.lock()
            let valid = self.generation == currentGeneration
            if valid { self.scheduledRefreshes.remove(peer) }
            self.lock.unlock()
            if valid { self.fetch(jid: peer, on: stream) }
        }
    }

    private func persist(peer: String, revision: UInt64, generation expectedGeneration: UInt64,
                         mutation: (BotCatalogStore, Realm) throws -> Void) {
        do {
            let realm = try WRealm.safe()
            var committed = false
            var lockHeld = false
            defer { if lockHeld { lock.unlock() } }
            beforePersistForTesting?()
            try realm.write {
                lock.lock()
                lockHeld = true
                let valid = generation == expectedGeneration && revisions[peer, default: 0] == revision
                guard valid && isCurrent() else { return }
                afterValidationForTesting?()
                try mutation(BotCatalogStore(owner: owner), realm)
                committed = true
            }
            lock.unlock()
            lockHeld = false
            if committed {
                NotificationCenter.default.post(name: .botCatalogDidChange, object: nil,
                                                userInfo: ["owner": owner, "jid": peer])
            }
        } catch {
            // Preserve the last complete snapshot when storage is unavailable.
        }
    }
}
