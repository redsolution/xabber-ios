import Foundation

/// Tracks user-initiated launch attempts without treating an XMPP stanza ID
/// as a response correlation ID. Callers must still validate the sender,
/// recipient, active scene and bot permissions before presenting the result.
final class BotWebAppLaunchFlights {
    struct Scope: Hashable {
        let owner: String
        let bot: String
    }

    struct Token: Equatable {
        let id: UUID
        let scope: Scope
        let stream: UInt64
        let scene: String
        let isAmbiguous: Bool
    }

    private struct Entry {
        let token: Token
        let deadline: TimeInterval
    }

    private let lock = NSLock()
    private let timeout: TimeInterval
    private var pending: [Scope: Entry] = [:]
    private var uncertain: Set<Scope> = []

    init(timeout: TimeInterval) {
        precondition(timeout > 0)
        self.timeout = timeout
    }

    func begin(scope: Scope, stream: UInt64, scene: String, now: TimeInterval) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        expire(now: now)
        guard pending[scope] == nil, !scope.owner.isEmpty, !scope.bot.isEmpty, !scene.isEmpty else { return nil }
        let token = Token(id: UUID(), scope: scope, stream: stream, scene: scene,
                          isAmbiguous: uncertain.contains(scope))
        pending[scope] = Entry(token: token, deadline: now + timeout)
        return token
    }

    func receive(scope: Scope, stream: UInt64, now: TimeInterval) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        expire(now: now)
        guard let entry = pending[scope], entry.token.stream == stream,
              !entry.token.isAmbiguous else { return nil }
        pending.removeValue(forKey: scope)
        // A duplicate response cannot be distinguished from a response to a
        // later attempt without a protocol correlation identifier.
        uncertain.insert(scope)
        return entry.token
    }

    /// Returns an uncorrelated result only for explicit user review. The
    /// caller must not automatically open it or inherit prior app grants.
    func receiveForUserReview(scope: Scope, stream: UInt64, now: TimeInterval) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        expire(now: now)
        guard let entry = pending[scope], entry.token.stream == stream,
              entry.token.isAmbiguous else { return nil }
        pending.removeValue(forKey: scope)
        return entry.token
    }

    func cancelUnsent(_ token: Token) {
        lock.lock()
        defer { lock.unlock() }
        guard pending[token.scope]?.token == token else { return }
        pending.removeValue(forKey: token.scope)
    }

    func clear(owner: String) {
        lock.lock()
        defer { lock.unlock() }
        for (scope, _) in pending where scope.owner == owner {
            uncertain.insert(scope)
            pending.removeValue(forKey: scope)
        }
    }

    private func expire(now: TimeInterval) {
        for (scope, entry) in pending where entry.deadline <= now {
            uncertain.insert(scope)
            pending.removeValue(forKey: scope)
        }
    }
}
