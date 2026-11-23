import Foundation
import RealmSwift

/// A durable cursor and its session fence for one owner's archive.
final class BotCorrectionCheckpoint: Object {
    @objc dynamic var primary = ""
    @objc dynamic var owner = ""
    @objc dynamic var archive = ""
    @objc dynamic var generation: Int64 = 0
    @objc dynamic var nextOrdinal: Int64 = 0
    @objc dynamic var appliedOrdinal: Int64 = 0
    @objc dynamic var cursor: String? = nil
    @objc dynamic var unknown = false

    override class func primaryKey() -> String? { "primary" }
}

/// Events remain recorded after application so a replay cannot rewind the
/// cursor. A bounded journal enters unknown state when its limit is reached.
final class BotCorrectionEvent: Object {
    @objc dynamic var primary = ""
    @objc dynamic var owner = ""
    @objc dynamic var checkpoint = ""
    @objc dynamic var version = ""
    @objc dynamic var ordinal: Int64 = 0
    @objc dynamic var payload = Data()
    @objc dynamic var applied = false

    override class func primaryKey() -> String? { "primary" }
}

enum BotCorrectionCheckpointStore {
    struct Scope {
        let owner: String
        let archive: String
    }

    struct Snapshot {
        let generation: Int64
        let cursor: String?
        let unknown: Bool
        let pendingCount: Int
    }

    enum EnqueueResult: Equatable {
        case inserted
        case duplicate
        case stale
        case unknown
    }

    enum Failure: Error {
        case transactionRequired
        case invalidScope
        case generationExhausted
    }

    private static let maxEvents = 1024
    private static let maxPayloadBytes = 65_536

    private static func encoded(_ components: [String]) -> String {
        components.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private static func key(_ scope: Scope) -> String {
        encoded([scope.owner, scope.archive])
    }

    /// The caller serializes access across streams and calls this on session
    /// change. Old generation tokens can no longer mutate the archive.
    static func begin(scope: Scope, in realm: Realm) throws -> Int64 {
        guard realm.isInWriteTransaction else { throw Failure.transactionRequired }
        guard !scope.owner.isEmpty, !scope.archive.isEmpty,
              scope.owner.utf8.count <= 3071, scope.archive.utf8.count <= 3071
        else { throw Failure.invalidScope }
        let primary = key(scope)
        let row: BotCorrectionCheckpoint
        if let existing = realm.object(ofType: BotCorrectionCheckpoint.self, forPrimaryKey: primary) {
            guard existing.owner == scope.owner, existing.archive == scope.archive else { throw Failure.invalidScope }
            row = existing
        } else {
            row = BotCorrectionCheckpoint()
            row.primary = primary
            row.owner = scope.owner
            row.archive = scope.archive
            realm.add(row)
        }
        guard row.generation >= 0, row.generation < Int64.max else {
            throw Failure.generationExhausted
        }
        row.generation += 1
        return row.generation
    }

    static func snapshot(scope: Scope, in realm: Realm) -> Snapshot? {
        guard let row = realm.object(ofType: BotCorrectionCheckpoint.self, forPrimaryKey: key(scope)),
              row.owner == scope.owner, row.archive == scope.archive else { return nil }
        let pending = realm.objects(BotCorrectionEvent.self)
            .filter("checkpoint == %@ AND applied == false", row.primary).count
        return Snapshot(generation: row.generation, cursor: row.cursor, unknown: row.unknown, pendingCount: pending)
    }

    @discardableResult
    static func markUnknown(scope: Scope, generation: Int64, in realm: Realm) throws -> Bool {
        guard realm.isInWriteTransaction else { throw Failure.transactionRequired }
        guard let row = realm.object(ofType: BotCorrectionCheckpoint.self, forPrimaryKey: key(scope)),
              row.owner == scope.owner, row.archive == scope.archive else { throw Failure.invalidScope }
        guard generation == row.generation, generation > 0 else { return false }
        row.unknown = true
        return true
    }

    /// A second stream has no independently provable ordering relative to the
    /// leader. Only an exact already-recorded duplicate is safe to ignore.
    static func observePassive(scope: Scope, generation: Int64, version: String,
                               payload: Data, in realm: Realm) throws -> EnqueueResult {
        guard realm.isInWriteTransaction else { throw Failure.transactionRequired }
        guard let row = realm.object(ofType: BotCorrectionCheckpoint.self, forPrimaryKey: key(scope)),
              row.owner == scope.owner, row.archive == scope.archive else { throw Failure.invalidScope }
        guard generation == row.generation, generation > 0 else { return .stale }
        guard !row.unknown else { return .unknown }
        guard !version.isEmpty, version.utf8.count <= 1024,
              !payload.isEmpty, payload.count <= maxPayloadBytes else {
            row.unknown = true
            return .unknown
        }
        let eventKey = encoded([row.primary, version])
        guard let event = realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: eventKey),
              event.owner == scope.owner, event.checkpoint == row.primary,
              event.version == version, event.payload == payload else {
            row.unknown = true
            return .unknown
        }
        return .duplicate
    }

    /// Payload must be a bounded, canonical, already-authorized representation.
    /// Versions are opaque and are compared only for equality.
    static func enqueue(scope: Scope, generation: Int64, version: String, payload: Data,
                        in realm: Realm) throws -> EnqueueResult {
        guard realm.isInWriteTransaction else { throw Failure.transactionRequired }
        guard let row = realm.object(ofType: BotCorrectionCheckpoint.self, forPrimaryKey: key(scope)),
              row.owner == scope.owner, row.archive == scope.archive else { throw Failure.invalidScope }
        guard generation == row.generation, generation > 0 else { return .stale }
        guard !row.unknown else { return .unknown }
        guard !version.isEmpty, version.utf8.count <= 1024,
              !payload.isEmpty, payload.count <= maxPayloadBytes else {
            row.unknown = true
            return .unknown
        }
        let eventKey = encoded([row.primary, version])
        if let event = realm.object(ofType: BotCorrectionEvent.self, forPrimaryKey: eventKey) {
            guard event.owner == scope.owner, event.checkpoint == row.primary,
                  event.version == version, event.payload == payload else {
                row.unknown = true
                return .unknown
            }
            return .duplicate
        }
        let events = realm.objects(BotCorrectionEvent.self).filter("checkpoint == %@", row.primary)
        guard events.count < maxEvents, row.nextOrdinal >= 0, row.nextOrdinal < Int64.max,
              row.cursor != version else {
            row.unknown = true
            return .unknown
        }
        row.nextOrdinal += 1
        let event = BotCorrectionEvent()
        event.primary = eventKey
        event.owner = scope.owner
        event.checkpoint = row.primary
        event.version = version
        event.ordinal = row.nextOrdinal
        event.payload = payload
        realm.add(event)
        return .inserted
    }

    /// The mutation closure must modify only this Realm and may throw. Callers
    /// must allow any error to escape realm.write so both mutation and cursor
    /// roll back together.
    @discardableResult
    static func applyNext(scope: Scope, generation: Int64, in realm: Realm,
                          mutate: (String, Data) throws -> Void) throws -> String? {
        guard realm.isInWriteTransaction else { throw Failure.transactionRequired }
        guard let row = realm.object(ofType: BotCorrectionCheckpoint.self, forPrimaryKey: key(scope)),
              row.owner == scope.owner, row.archive == scope.archive else { throw Failure.invalidScope }
        guard generation == row.generation, generation > 0, !row.unknown else { return nil }
        guard row.appliedOrdinal >= 0, row.appliedOrdinal <= row.nextOrdinal else {
            row.unknown = true
            return nil
        }
        guard let event = realm.objects(BotCorrectionEvent.self)
            .filter("checkpoint == %@ AND applied == false", row.primary)
            .sorted(byKeyPath: "ordinal", ascending: true).first else {
            if row.appliedOrdinal != row.nextOrdinal { row.unknown = true }
            return nil
        }
        guard event.owner == scope.owner, !event.version.isEmpty, event.ordinal > 0,
              row.appliedOrdinal < Int64.max, event.ordinal == row.appliedOrdinal + 1,
              event.ordinal <= row.nextOrdinal, !event.payload.isEmpty else {
            row.unknown = true
            return nil
        }
        try mutate(event.version, event.payload)
        event.applied = true
        row.appliedOrdinal = event.ordinal
        row.cursor = event.version
        return event.version
    }
}
