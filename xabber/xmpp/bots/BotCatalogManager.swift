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
            let row = realm.object(ofType: BotCatalogStorageItem.self, forPrimaryKey: key)
                ?? BotCatalogStorageItem()
            row.primary = key
            row.owner = owner
            row.jid = bare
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
