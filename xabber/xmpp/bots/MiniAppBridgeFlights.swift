import Foundation

/// Tracks request IDs in a document generation. Callers own timers and must
/// deliver timeout or cancellation results for keys returned by this registry.
final class MiniAppBridgeFlights {
    enum Direction: Hashable {
        case pageToHost
        case hostToPage
    }

    struct Key: Hashable {
        let session: String
        let generation: Int
        let direction: Direction
        let id: String
    }

    private enum State {
        case pending(deadline: TimeInterval)
        case completed(until: TimeInterval)
    }

    private let lock = NSLock()
    private let timeout: TimeInterval
    private let quarantine: TimeInterval
    private let limit: Int
    private var entries: [Key: State] = [:]

    init(timeout: TimeInterval, quarantine: TimeInterval, limit: Int) {
        precondition(timeout > 0 && quarantine > 0 && limit > 0)
        self.timeout = timeout
        self.quarantine = quarantine
        self.limit = limit
    }

    func begin(_ key: Key, now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        removeExpiredCompleted(now: now)
        guard !key.session.isEmpty, !key.id.isEmpty, entries[key] == nil,
              entries.keys.filter({ $0.session == key.session }).count < limit else { return false }
        entries[key] = .pending(deadline: now + timeout)
        return true
    }

    @discardableResult
    func finish(_ key: Key, now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case let .pending(deadline) = entries[key], now < deadline else { return false }
        entries[key] = .completed(until: now + quarantine)
        return true
    }

    /// Returns each expired pending request once, for the caller to reject it.
    func expire(now: TimeInterval) -> Set<Key> {
        lock.lock()
        defer { lock.unlock() }
        removeExpiredCompleted(now: now)
        var expired = Set<Key>()
        for (key, state) in entries {
            guard case let .pending(deadline) = state, deadline <= now else { continue }
            expired.insert(key)
            entries[key] = .completed(until: now + quarantine)
        }
        return expired
    }

    /// Cancels a document's outstanding calls and prevents duplicates from
    /// restarting while their prior terminal result can still arrive.
    func invalidate(session: String, generation: Int, now: TimeInterval) -> Set<Key> {
        lock.lock()
        defer { lock.unlock() }
        removeExpiredCompleted(now: now)
        var cancelled = Set<Key>()
        for (key, state) in entries where key.session == session && key.generation == generation {
            guard case .pending = state else { continue }
            cancelled.insert(key)
            entries[key] = .completed(until: now + quarantine)
        }
        return cancelled
    }

    private func removeExpiredCompleted(now: TimeInterval) {
        entries = entries.filter { _, state in
            if case let .completed(until) = state { return until > now }
            return true
        }
    }
}
