import Foundation
import XMPPFramework

/// A launcher tap still sends the BOTCMD slash body the bot expects, but it
/// is a transient stream message rather than an item in the local outbox.
enum BotWebAppTransientCommand {
    static let idPrefix = "bot-webapp-launch-"

    static func make(peer: String, node: String, id: String) -> XMPPMessage? {
        guard peer.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let jid = XMPPJID(string: peer), jid.user != nil,
              !jid.bare.isEmpty,
              !id.isEmpty, !node.isEmpty, !node.hasPrefix("/"), node.utf8.count <= 256,
              node.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        let element = DDXMLElement(name: "message", xmlns: SCEReceivePolicy.client)
        element.addAttribute(withName: "type", stringValue: "chat")
        element.addAttribute(withName: "to", stringValue: jid.bare)
        element.addAttribute(withName: "id", stringValue: idPrefix + id)
        let bodyElement = DDXMLElement(name: "body", xmlns: SCEReceivePolicy.client)
        bodyElement.stringValue = "/" + node
        element.addChild(bodyElement)
        element.addChild(DDXMLElement(name: "private", xmlns: "urn:xmpp:carbons:2"))
        element.addChild(DDXMLElement(name: "no-store", xmlns: "urn:xmpp:hints"))
        element.addChild(DDXMLElement(name: "no-permanent-store", xmlns: "urn:xmpp:hints"))
        return XMPPMessage(from: element)
    }

    static func isReserved(_ message: XMPPMessage) -> Bool {
        message.elementID?.hasPrefix(idPrefix) == true
    }

    static func command(_ message: XMPPMessage) -> String? {
        guard isReserved(message), message.type == "chat", message.to?.resource == nil,
              let body = message.element(forName: "body")?.stringValue,
              body.hasPrefix("/"), body.count > 1,
              SCEReceivePolicy.children(of: message, named: "body", xmlns: SCEReceivePolicy.client).count == 1,
              SCEReceivePolicy.children(of: message, named: "private", xmlns: "urn:xmpp:carbons:2").count == 1,
              SCEReceivePolicy.children(of: message, named: "no-store", xmlns: "urn:xmpp:hints").count == 1,
              SCEReceivePolicy.children(of: message, named: "no-permanent-store", xmlns: "urn:xmpp:hints").count == 1,
              (message.children?.compactMap { $0 as? DDXMLElement }.count ?? 0) == 4 else { return nil }
        return body
    }
}

/// One-use authorization retained until the stream reports success/failure.
/// No message body or permit survives disconnect, restart, or retry.
final class BotWebAppSendPermits {
    private struct Permit {
        let generation: UInt64
        let destination: String
        let command: String
        let deadline: TimeInterval
        let isCurrent: () -> Bool
        let onFailure: (Bool) -> Void
        var authorized: Bool
    }
    private let lock = NSLock()
    private let clock: () -> TimeInterval
    private var entries: [String: Permit] = [:]

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    func reserve(_ message: XMPPMessage, generation: UInt64, isCurrent: @escaping () -> Bool,
                 onFailure: @escaping (Bool) -> Void) -> Bool {
        guard let id = message.elementID, let peer = message.to?.bare,
              let command = BotWebAppTransientCommand.command(message) else { return false }
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { $0.value.deadline > clock() }
        guard entries[id] == nil, entries.count < 128 else { return false }
        entries[id] = Permit(generation: generation, destination: peer, command: command,
                             deadline: clock() + 15, isCurrent: isCurrent,
                             onFailure: onFailure, authorized: false)
        return true
    }

    func authorize(_ message: XMPPMessage, generation: UInt64?) -> Bool {
        guard let id = message.elementID else { return false }
        lock.lock()
        guard var permit = entries[id], !permit.authorized else { lock.unlock(); return false }
        let valid = permit.deadline > clock() && generation == permit.generation &&
            message.to?.full == permit.destination && BotWebAppTransientCommand.command(message) == permit.command &&
            permit.isCurrent()
        if valid {
            permit.authorized = true
            entries[id] = permit
        } else {
            entries.removeValue(forKey: id)
        }
        lock.unlock()
        if !valid { permit.onFailure(false) }
        return valid
    }

    func finish(_ id: String?, sent: Bool) {
        guard let id else { return }
        lock.lock()
        let entry = entries.removeValue(forKey: id)
        lock.unlock()
        if !sent, let entry { entry.onFailure(entry.authorized) }
    }

    func clear() {
        lock.lock()
        let pending = Array(entries.values)
        entries.removeAll()
        lock.unlock()
        pending.forEach { $0.onFailure($0.authorized) }
    }
}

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
        let appID: String?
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

    func begin(scope: Scope, stream: UInt64, scene: String, appID: String? = nil, now: TimeInterval) -> Token? {
        lock.lock()
        defer { lock.unlock() }
        expire(now: now)
        let knownScopes = Set(pending.keys).union(uncertain).filter { $0.owner == scope.owner }
        guard knownScopes.contains(scope) || knownScopes.count < 64 else { return nil }
        guard pending[scope] == nil, !scope.owner.isEmpty, !scope.bot.isEmpty, !scene.isEmpty else { return nil }
        let token = Token(id: UUID(), scope: scope, stream: stream, scene: scene, appID: appID,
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

    func cancelUncertain(_ token: Token) {
        lock.lock()
        defer { lock.unlock() }
        guard pending[token.scope]?.token == token else { return }
        pending.removeValue(forKey: token.scope)
        uncertain.insert(token.scope)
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
    enum Failure: Equatable {
        case timeout
        case invalidResponse
    }

    private struct Pending {
        let token: BotWebAppLaunchFlights.Token
        let deadline: TimeInterval
        let isCurrent: () -> Bool
        let deliver: (Value, Bool) -> Void
        let onFailure: (Failure) -> Void
        let timeoutWork: DispatchWorkItem
    }

    private let lock = NSLock()
    private let clock: () -> TimeInterval
    private let schedule: (@escaping () -> Void) -> Void
    private let scheduleTimeout: (TimeInterval, @escaping () -> Void) -> Void
    private let flights = BotWebAppLaunchFlights(timeout: 15)
    private var pending: [BotWebAppLaunchFlights.Scope: Pending] = [:]
    private var deliveries: [UUID: Pending] = [:]

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         scheduleTimeout: @escaping (TimeInterval, @escaping () -> Void) -> Void = {
             delay, action in DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: action)
         }) {
        self.clock = clock
        self.schedule = schedule
        self.scheduleTimeout = scheduleTimeout
    }

    func begin(scope: BotWebAppLaunchFlights.Scope, stream: UInt64, scene: String, appID: String? = nil,
               isCurrent: @escaping () -> Bool,
               onFailure: @escaping (Failure) -> Void = { _ in },
               deliver: @escaping (Value, Bool) -> Void) -> BotWebAppLaunchFlights.Token? {
        lock.lock()
        let expired = pending[scope].flatMap { $0.deadline <= clock() ? $0.token : nil }
        lock.unlock()
        if let expired { expire(expired) }
        lock.lock()
        let now = clock()
        guard let token = flights.begin(scope: scope, stream: stream, scene: scene, appID: appID, now: now) else {
            lock.unlock()
            return nil
        }
        let work = DispatchWorkItem { [weak self] in self?.expire(token) }
        pending[scope] = Pending(token: token, deadline: now + 15, isCurrent: isCurrent,
                                 deliver: deliver, onFailure: onFailure, timeoutWork: work)
        lock.unlock()
        scheduleTimeout(15) { work.perform() }
        return token
    }

    @discardableResult
    func cancelUnsent(_ token: BotWebAppLaunchFlights.Token) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let item = pending[token.scope], item.token == token else { return false }
        item.timeoutWork.cancel()
        pending.removeValue(forKey: token.scope)
        flights.cancelUnsent(token)
        return true
    }

    @discardableResult
    func cancelUncertain(_ token: BotWebAppLaunchFlights.Token) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let item = pending[token.scope], item.token == token else { return false }
        item.timeoutWork.cancel()
        pending.removeValue(forKey: token.scope)
        flights.cancelUncertain(token)
        return true
    }

    func hasPending(scope: BotWebAppLaunchFlights.Scope) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending[scope].map { $0.deadline > clock() } ?? false
    }

    func clear(owner: String) {
        lock.lock()
        defer { lock.unlock() }
        for (scope, item) in pending where scope.owner == owner {
            item.timeoutWork.cancel()
            pending.removeValue(forKey: scope)
        }
        deliveries = deliveries.filter { $0.value.token.scope.owner != owner }
        flights.clear(owner: owner)
    }

    @discardableResult
    func receive(scope: BotWebAppLaunchFlights.Scope, stream: UInt64, value: Value,
                 transform: (BotWebAppLaunchFlights.Token, Value) -> Value? = { _, value in value }) -> Bool {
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
        entry.timeoutWork.cancel()
        let deliveryID = UUID()
        deliveries[deliveryID] = entry
        guard let transformed = transform(entry.token, value) else {
            lock.unlock()
            scheduleFailure(id: deliveryID, reason: .invalidResponse)
            return true
        }
        lock.unlock()
        schedule { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let delivery = self.deliveries.removeValue(forKey: deliveryID)
            self.lock.unlock()
            guard let delivery, delivery.isCurrent() else { return }
            delivery.deliver(transformed, delivery.token.isAmbiguous)
        }
        return true
    }

    @discardableResult
    func receiveFailure(scope: BotWebAppLaunchFlights.Scope, stream: UInt64, reason: Failure) -> Bool {
        lock.lock()
        let now = clock()
        guard let entry = pending[scope], entry.deadline > now else { lock.unlock(); return false }
        let token = flights.receive(scope: scope, stream: stream, now: now)
            ?? flights.receiveForUserReview(scope: scope, stream: stream, now: now)
        guard entry.token == token else { lock.unlock(); return false }
        pending.removeValue(forKey: scope)
        entry.timeoutWork.cancel()
        let id = UUID()
        deliveries[id] = entry
        lock.unlock()
        scheduleFailure(id: id, reason: reason)
        return true
    }

    private func expire(_ token: BotWebAppLaunchFlights.Token) {
        lock.lock()
        guard let item = pending[token.scope], item.token == token,
              item.deadline <= clock() else { lock.unlock(); return }
        _ = flights.receive(scope: token.scope, stream: token.stream, now: clock())
        pending.removeValue(forKey: token.scope)
        let id = UUID()
        deliveries[id] = item
        lock.unlock()
        scheduleFailure(id: id, reason: .timeout)
    }

    private func scheduleFailure(id: UUID, reason: Failure) {
        schedule { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let item = self.deliveries.removeValue(forKey: id)
            self.lock.unlock()
            guard let item, item.isCurrent() else { return }
            item.onFailure(reason)
        }
    }
}

/// Keeps an uncorrelated second command from being sent while an earlier
/// command to the same bot is awaiting its launch response.
enum BotWebAppComposerAdmission {
    static func perform<Value>(scope: BotWebAppLaunchFlights.Scope,
                               attempt: BotWebAppLaunchFlights.Token?,
                               coordinator: BotWebAppLaunchCoordinator<Value>,
                               send: () -> Void, blocked: () -> Void) {
        guard attempt != nil || !coordinator.hasPending(scope: scope) else {
            blocked()
            return
        }
        send()
    }
}
