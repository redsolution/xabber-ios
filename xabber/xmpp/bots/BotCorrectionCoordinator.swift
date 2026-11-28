import Foundation
import RealmSwift

/// Serializes correction admission for a single archive. Both stream owners
/// must use the same coordinator instance. This is not wired to runtime yet.
final class BotCorrectionCoordinator {
    struct Token: Equatable {
        fileprivate let instance: UUID
        fileprivate let generation: Int64
        fileprivate let stream: String
    }

    enum Admission: Equatable {
        case inserted
        case duplicate
        case stale
        case unknown
        case invalidScope
    }

    enum Failure: Error {
        case invalidStream
        case transactionAlreadyOpen
        case invalidStoredEvent
    }

    private let instance = UUID()
    private let scope: BotCorrectionCheckpointStore.Scope
    private let lock = NSRecursiveLock()
    private var leader: Token?

    init(owner: String, archive: String) {
        scope = .init(owner: owner, archive: archive)
    }

    /// A reconnect or leader change has an unproven gap. Pending records are
    /// preserved, but no cursor advances until authoritative reconciliation.
    func activate(stream: String, in realm: Realm) throws -> Token {
        guard !stream.isEmpty, stream.utf8.count <= 1024 else { throw Failure.invalidStream }
        guard !realm.isInWriteTransaction else { throw Failure.transactionAlreadyOpen }
        lock.lock()
        defer { lock.unlock() }
        var generation: Int64 = 0
        try realm.write {
            let previous = BotCorrectionCheckpointStore.snapshot(scope: scope, in: realm)
            generation = try BotCorrectionCheckpointStore.begin(scope: scope, in: realm)
            if previous != nil {
                _ = try BotCorrectionCheckpointStore.markUnknown(scope: scope, generation: generation, in: realm)
            }
        }
        let token = Token(instance: instance, generation: generation, stream: stream)
        leader = token
        return token
    }

    func passive(stream: String) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = leader, !stream.isEmpty, stream != current.stream, stream.utf8.count <= 1024 else { return nil }
        return Token(instance: instance, generation: current.generation, stream: stream)
    }

    /// Input must already have passed LegacyCorrectionParser for this stream.
    /// Replace payload retains the original stanza, so non-identical envelopes
    /// can conservatively cause unknown even when they describe one event.
    func ingest(_ event: LegacyCorrectionEvent, token: Token, in realm: Realm) throws -> Admission {
        guard !realm.isInWriteTransaction else { throw Failure.transactionAlreadyOpen }
        lock.lock()
        defer { lock.unlock() }
        guard let current = leader, token.instance == instance,
              token.generation == current.generation else { return .stale }
        guard event.owner == scope.owner, event.archive == scope.archive else { return .invalidScope }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(event)
        var result: BotCorrectionCheckpointStore.EnqueueResult = .unknown
        try realm.write {
            if token.stream == current.stream {
                result = try BotCorrectionCheckpointStore.enqueue(
                    scope: scope, generation: token.generation, version: event.version, payload: data, in: realm
                )
            } else {
                result = try BotCorrectionCheckpointStore.observePassive(
                    scope: scope, generation: token.generation, version: event.version, payload: data, in: realm
                )
            }
        }
        switch result {
        case .inserted: return .inserted
        case .duplicate: return .duplicate
        case .stale: return .stale
        case .unknown: return .unknown
        }
    }

    /// The closure mutates only this Realm. A throw rolls back the mutation and
    /// cursor, while the already committed event stays pending for retry.
    @discardableResult
    func applyNext(token: Token, in realm: Realm,
                   mutate: (LegacyCorrectionEvent, Realm) throws -> Void) throws -> String? {
        guard !realm.isInWriteTransaction else { throw Failure.transactionAlreadyOpen }
        lock.lock()
        defer { lock.unlock() }
        guard let current = leader, token == current else { return nil }
        do {
            var applied: String?
            try realm.write {
                applied = try BotCorrectionCheckpointStore.applyNext(
                    scope: scope, generation: token.generation, in: realm
                ) { version, payload in
                    guard let event = try? JSONDecoder().decode(LegacyCorrectionEvent.self, from: payload),
                          event.owner == scope.owner, event.archive == scope.archive,
                          event.version == version else { throw Failure.invalidStoredEvent }
                    try mutate(event, realm)
                }
            }
            return applied
        } catch Failure.invalidStoredEvent {
            try realm.write {
                _ = try BotCorrectionCheckpointStore.markUnknown(scope: scope, generation: token.generation, in: realm)
            }
            throw Failure.invalidStoredEvent
        }
    }
}
