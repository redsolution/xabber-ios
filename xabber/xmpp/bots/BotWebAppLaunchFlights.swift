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

/// Keeps UI callbacks in memory and rechecks them after dispatch to the main
/// queue. The caller validates the stanza and its authenticated stream first.
final class BotWebAppLaunchCoordinator<Value> {
    private struct Pending {
        let token: BotWebAppLaunchFlights.Token
        let deadline: TimeInterval
        let isCurrent: () -> Bool
        let deliver: (Value, Bool) -> Void
    }

    private let lock = NSLock()
    private let clock: () -> TimeInterval
    private let schedule: (@escaping () -> Void) -> Void
    private let flights = BotWebAppLaunchFlights(timeout: 15)
    private var pending: [BotWebAppLaunchFlights.Scope: Pending] = [:]
    private var deliveries: [UUID: Pending] = [:]

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
        self.clock = clock
        self.schedule = schedule
    }

    func begin(scope: BotWebAppLaunchFlights.Scope, stream: UInt64, scene: String,
               isCurrent: @escaping () -> Bool,
               deliver: @escaping (Value, Bool) -> Void) -> BotWebAppLaunchFlights.Token? {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        pending = pending.filter { $0.value.deadline > now }
        guard let token = flights.begin(scope: scope, stream: stream, scene: scene, now: now) else { return nil }
        pending[scope] = Pending(token: token, deadline: now + 15, isCurrent: isCurrent, deliver: deliver)
        return token
    }

    func cancelUnsent(_ token: BotWebAppLaunchFlights.Token) {
        lock.lock()
        defer { lock.unlock() }
        if pending[token.scope]?.token == token { pending.removeValue(forKey: token.scope) }
        flights.cancelUnsent(token)
    }

    func clear(owner: String) {
        lock.lock()
        defer { lock.unlock() }
        pending = pending.filter { $0.key.owner != owner }
        deliveries = deliveries.filter { $0.value.token.scope.owner != owner }
        flights.clear(owner: owner)
    }

    @discardableResult
    func receive(scope: BotWebAppLaunchFlights.Scope, stream: UInt64, value: Value) -> Bool {
        lock.lock()
        let now = clock()
        guard let entry = pending[scope], entry.deadline > now else {
            lock.unlock()
            return false
        }
        let token = flights.receive(scope: scope, stream: stream, now: now)
            ?? flights.receiveForUserReview(scope: scope, stream: stream, now: now)
        guard entry.token == token else { lock.unlock(); return false }
        pending.removeValue(forKey: scope)
        let deliveryID = UUID()
        deliveries[deliveryID] = entry
        lock.unlock()
        schedule { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let delivery = self.deliveries.removeValue(forKey: deliveryID)
            self.lock.unlock()
            guard let delivery, delivery.isCurrent() else { return }
            delivery.deliver(value, delivery.token.isAmbiguous)
        }
        return true
    }
}
