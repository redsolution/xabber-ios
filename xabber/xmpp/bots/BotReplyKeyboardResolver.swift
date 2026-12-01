import Foundation
import RealmSwift

/// The same chat-scoped history rule used by the web client: the newest
/// surviving keyboard controls the reply panel. Plain messages do not clear it.
enum BotReplyChatProjection {
    struct Snapshot: Equatable {
        let sourcePrimary: String
        let revision: Int64
        let keyboard: BotKeyboard
    }

    static func candidates(in realm: Realm, owner: String, peer: String) -> Results<MessageStorageItem> {
        realm.objects(MessageStorageItem.self)
            .filter("owner == %@ AND opponent == %@ AND conversationType_ == %@ AND outgoing == false AND isDeleted == false AND ANY references.kind_ == %@",
                    owner, peer, ClientSynchronizationManager.ConversationType.regular.rawValue,
                    MessageReferenceStorageItem.Kind.keyboard.rawValue)
            .sorted(by: [
                SortDescriptor(keyPath: "historyPositionOrdinal", ascending: false),
                SortDescriptor(keyPath: "historyPositionKind", ascending: false),
                SortDescriptor(keyPath: "historyPositionHigh", ascending: false),
                SortDescriptor(keyPath: "historyPositionLow", ascending: false),
                SortDescriptor(keyPath: "historyPositionDiscriminator", ascending: false)
            ])
    }

    static func current(in realm: Realm, owner: String, peer: String) -> Snapshot? {
        guard !owner.isEmpty, !peer.isEmpty, owner != peer else { return nil }
        let now = Date().timeIntervalSince1970
        for message in candidates(in: realm, owner: owner, peer: peer) {
            guard !message.isLocallyHiddenByReport, message.deleteState == .visible,
                  message.effectiveAutoDeleteExpiresAt <= 0 || message.effectiveAutoDeleteExpiresAt > now else { continue }
            guard let references = BotKeyboardReferenceAdmission.verifiedReferences(for: message, in: realm),
                  references.count == 1, let keyboard = references.first?.botKeyboard,
                  message.botKeyboardRevision > 0 else { return nil }
            guard keyboard.kind == .reply else { return nil }
            if keyboard.oneTime {
                let key = BotKeyboardReplyReceipt.key(owner: owner, peer: peer,
                    source: message.primary, revision: message.botKeyboardRevision)
                if let receipt = realm.object(ofType: BotKeyboardReplyReceipt.self, forPrimaryKey: key),
                   !receipt.messageID.isEmpty { return nil }
            }
            return Snapshot(sourcePrimary: message.primary, revision: message.botKeyboardRevision,
                            keyboard: keyboard)
        }
        return nil
    }
}

/// Projects the active reply keyboard from a complete, scoped history snapshot.
/// Callers retain removal boundaries even after the source message disappears.
enum BotReplyKeyboardResolver {
    struct Scope: Equatable {
        let owner: String
        let peer: String
    }

    struct Source: Equatable {
        enum State: Equatable {
            case ordinary
            case inline
            case reply(dismissed: Bool)
            case removed
        }

        let scope: Scope
        let id: String
        let position: MessageHistoryOrderKey
        let revision: UInt64
        let state: State
    }

    enum Result: Equatable {
        case unknown
        case none
        case active(id: String, revision: UInt64)
    }

    static func resolve(scope: Scope, historyComplete: Bool, sources: [Source]) -> Result {
        guard historyComplete else { return .unknown }
        let scoped = sources.filter { $0.scope == scope }
        let grouped = Dictionary(grouping: scoped, by: \.id)
        var current: [Source] = []
        for (id, versions) in grouped {
            guard !id.isEmpty, let revision = versions.map(\.revision).max() else { return .unknown }
            let latest = versions.filter { $0.revision == revision }
            guard let candidate = latest.first,
                  latest.allSatisfy({ $0 == candidate }),
                  versions.allSatisfy({ $0.position == candidate.position }) else { return .unknown }
            current.append(candidate)
        }

        let controlling = current.filter { $0.state != .ordinary }
        guard let latest = controlling.max(by: { $0.position < $1.position }) else { return .none }
        guard controlling.filter({ $0.position == latest.position }).count == 1 else { return .unknown }
        if case .reply(dismissed: false) = latest.state {
            return .active(id: latest.id, revision: latest.revision)
        }
        return .none
    }
}

/// A removed controlling source must remain visible to the resolver after its
/// message has left Realm. This row does not prove completeness of the tail.
final class BotReplyKeyboardBoundary: Object {
    @objc dynamic var primary = ""
    @objc dynamic var owner = ""
    @objc dynamic var jid = ""
    @objc dynamic var sourceID = ""
    @objc dynamic var positionPrimary = ""
    @objc dynamic var positionMessageID = ""
    @objc dynamic var date = Date(timeIntervalSince1970: 0)
    @objc dynamic var revision: Int64 = 0

    override class func primaryKey() -> String? { "primary" }
}

enum BotReplyKeyboardBoundaryStore {
    enum ReadResult: Equatable {
        case absent
        case invalid
        case boundary(BotReplyKeyboardResolver.Source)
    }

    private static func key(_ scope: BotReplyKeyboardResolver.Scope) -> String {
        [scope.owner, scope.peer].map { "\($0.utf8.count):\($0)" }.joined()
    }

    static func read(scope: BotReplyKeyboardResolver.Scope, in realm: Realm) -> ReadResult {
        guard let row = realm.object(ofType: BotReplyKeyboardBoundary.self, forPrimaryKey: key(scope)) else {
            return .absent
        }
        guard !scope.owner.isEmpty, !scope.peer.isEmpty, row.owner == scope.owner, row.jid == scope.peer,
              !row.sourceID.isEmpty, !row.positionPrimary.isEmpty, row.revision > 0 else { return .invalid }
        let position = MessageHistoryOrderKey(primary: row.positionPrimary, archivedId: nil,
                                               messageId: row.positionMessageID, date: row.date)
        return .boundary(.init(scope: scope, id: row.sourceID, position: position,
                               revision: UInt64(row.revision), state: .removed))
    }

    static func load(scope: BotReplyKeyboardResolver.Scope, in realm: Realm) -> BotReplyKeyboardResolver.Source? {
        guard case .boundary(let value) = read(scope: scope, in: realm) else { return nil }
        return value
    }

    /// Marks history as requiring authoritative reconciliation. A later
    /// advance cannot clear this marker without explicit reconciliation.
    @discardableResult
    static func markUnknown(scope: BotReplyKeyboardResolver.Scope, in realm: Realm) -> Bool {
        guard realm.isInWriteTransaction, !scope.owner.isEmpty, !scope.peer.isEmpty else { return false }
        let primary = key(scope)
        let row: BotReplyKeyboardBoundary
        if let existing = realm.object(ofType: BotReplyKeyboardBoundary.self, forPrimaryKey: primary) {
            row = existing
        } else {
            row = BotReplyKeyboardBoundary()
            row.primary = primary
        }
        row.owner = scope.owner
        row.jid = scope.peer
        row.sourceID = ""
        row.positionPrimary = ""
        row.positionMessageID = ""
        row.revision = 0
        realm.add(row, update: .modified)
        return true
    }

    /// Must be called in the same write transaction that removes the source.
    /// False means that no boundary was advanced.
    @discardableResult
    static func advance(_ source: BotReplyKeyboardResolver.Source, in realm: Realm) -> Bool {
        guard realm.isInWriteTransaction, source.state == .removed,
              !source.scope.owner.isEmpty, !source.scope.peer.isEmpty,
              !source.id.isEmpty, !source.position.primary.isEmpty,
              source.revision > 0, source.revision <= UInt64(Int64.max) else { return false }
        switch read(scope: source.scope, in: realm) {
        case .invalid:
            return false
        case .boundary(let old):
            if source.position < old.position { return false }
            if source.position == old.position {
                guard source.id == old.id, source.revision > old.revision else { return false }
            }
        case .absent:
            break
        }
        let row: BotReplyKeyboardBoundary
        if let existing = realm.object(ofType: BotReplyKeyboardBoundary.self, forPrimaryKey: key(source.scope)) {
            row = existing
        } else {
            row = BotReplyKeyboardBoundary()
            row.primary = key(source.scope)
        }
        row.owner = source.scope.owner
        row.jid = source.scope.peer
        row.sourceID = source.id
        row.positionPrimary = source.position.primary
        row.positionMessageID = source.position.messageId
        row.date = source.position.date
        row.revision = Int64(source.revision)
        realm.add(row, update: .modified)
        return true
    }

    static func remove(scope: BotReplyKeyboardResolver.Scope, in realm: Realm) {
        guard realm.isInWriteTransaction,
              let row = realm.object(ofType: BotReplyKeyboardBoundary.self, forPrimaryKey: key(scope)) else { return }
        realm.delete(row)
    }
}
