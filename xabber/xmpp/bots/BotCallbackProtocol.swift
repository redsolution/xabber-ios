import Foundation
import XMPPFramework

struct BotCallbackAnswer: Equatable {
    let sourceID: String
    let text: String
    let alert: Bool
}

enum BotCallbackProtocol {
    static let namespace = "https://xabber.com/protocol/bot-ui"
    private static let carbonsNamespace = "urn:xmpp:carbons:2"
    private static let hintsNamespace = "urn:xmpp:hints"

    /// Call this on the authenticated, original inner message before any
    /// archive or rewrite normalization can substitute its identifiers.
    static func sourceIdentifier(_ message: DDXMLElement) -> String? {
        let origins = SCEReceivePolicy.children(of: message, named: "origin-id", xmlns: "urn:xmpp:sid:0")
        guard origins.count <= 1 else { return nil }
        if let origin = origins.first {
            guard let value = origin.attributeStringValue(forName: "id"), !value.isEmpty else { return nil }
            return value
        }
        guard let value = message.attributeStringValue(forName: "id"), !value.isEmpty else { return nil }
        return value
    }

    static func makeCallback(peer: String, stanzaID: String, sourceID: String,
                             buttonID: String?, data: String) -> DDXMLElement? {
        guard let recipient = XMPPJID(string: peer)?.bare, !recipient.isEmpty,
              !stanzaID.isEmpty, !sourceID.isEmpty, !data.isEmpty else { return nil }
        let stanza = DDXMLElement(name: "message")
        stanza.addAttribute(withName: "type", stringValue: "headline")
        stanza.addAttribute(withName: "to", stringValue: recipient)
        stanza.addAttribute(withName: "id", stringValue: stanzaID)
        stanza.addChild(DDXMLElement(name: "private", xmlns: carbonsNamespace))
        stanza.addChild(DDXMLElement(name: "no-store", xmlns: hintsNamespace))
        let callback = DDXMLElement(name: "callback", xmlns: namespace)
        callback.addAttribute(withName: "data", stringValue: data)
        callback.addAttribute(withName: "message", stringValue: sourceID)
        if let buttonID, !buttonID.isEmpty {
            callback.addAttribute(withName: "button", stringValue: buttonID)
        }
        stanza.addChild(callback)
        return stanza
    }

    /// Identifies the service envelope only. This does not authorize or
    /// display an answer and deliberately ignores nested ordinary content.
    static func isControl(_ stanza: DDXMLElement) -> Bool {
        guard stanza.localName == "message",
              stanza.attributeStringValue(forName: "type") == "headline" else { return false }
        return !SCEReceivePolicy.children(of: stanza, named: "callback", xmlns: namespace).isEmpty ||
            !SCEReceivePolicy.children(of: stanza, named: "callback-answer", xmlns: namespace).isEmpty
    }

    static func isScopedControl(_ stanza: DDXMLElement, owner: String) -> Bool {
        guard isControl(stanza),
              let from = stanza.attributeStringValue(forName: "from").flatMap({ XMPPJID(string: $0)?.bare }),
              let to = stanza.attributeStringValue(forName: "to").flatMap({ XMPPJID(string: $0)?.bare })
        else { return false }
        return from == owner || to == owner
    }

    static func parseAnswer(_ stanza: DDXMLElement) -> BotCallbackAnswer? {
        guard stanza.attributeStringValue(forName: "type") == "headline",
              SCEReceivePolicy.children(of: stanza, named: "private", xmlns: carbonsNamespace).count == 1,
              SCEReceivePolicy.children(of: stanza, named: "no-store", xmlns: hintsNamespace).count == 1 else { return nil }
        let answers = SCEReceivePolicy.children(of: stanza, named: "callback-answer", xmlns: namespace)
        guard answers.count == 1,
              let answer = answers.first,
              let source = answer.attributeStringValue(forName: "message"), !source.isEmpty,
              let message = answer.attributeStringValue(forName: "text"), !message.isEmpty,
              message.utf8.count <= 4096 else { return nil }
        let alert = answer.attributeStringValue(forName: "alert")
        guard alert == nil || alert == "true" || alert == "false" else { return nil }
        return BotCallbackAnswer(sourceID: source, text: message, alert: alert == "true")
    }
}

/// In-memory reservations are scoped to an account and a source message.
/// Callers supply a monotonic clock and clear reservations on session teardown.
final class BotCallbackFlights {
    struct Key: Hashable {
        let owner: String
        let peer: String
        let sourceID: String
    }

    private struct Entry {
        var deadline: TimeInterval
        var isPending: Bool
    }

    private let lock = NSLock()
    private let timeout: TimeInterval
    private let quarantine: TimeInterval
    private let limit: Int
    private var entries: [Key: Entry] = [:]

    init(timeout: TimeInterval, quarantine: TimeInterval, limit: Int) {
        self.timeout = timeout
        self.quarantine = quarantine
        self.limit = limit
    }

    func begin(_ key: Key, now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        expire(now: now)
        guard entries[key] == nil,
              entries.keys.filter({ $0.owner == key.owner }).count < limit else { return false }
        entries[key] = Entry(deadline: now + timeout, isPending: true)
        return true
    }

    @discardableResult
    func finish(_ key: Key, now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        expire(now: now)
        guard var entry = entries[key], entry.isPending else { return false }
        entry.isPending = false
        entry.deadline = now + quarantine
        entries[key] = entry
        return true
    }

    func clear(owner: String) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { $0.key.owner != owner }
    }

    private func expire(now: TimeInterval) {
        for (key, entry) in entries where entry.deadline <= now {
            if entry.isPending, entry.deadline + quarantine > now {
                entries[key] = Entry(deadline: entry.deadline + quarantine, isPending: false)
            } else {
                entries.removeValue(forKey: key)
            }
        }
    }
}

/// One-use, in-memory authorization for a locally submitted callback.
/// The caller's source check must not re-enter this coordinator.
final class BotCallbackSendPermits {
    private struct Permit {
        let generation: UInt64
        let destination: String
        let payload: String
        let deadline: TimeInterval
        let isCurrent: () -> Bool
    }

    private let lock = NSLock()
    private var permits: [String: Permit] = [:]
    private let clock: () -> TimeInterval

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    func reserve(_ message: XMPPMessage, generation: UInt64, isCurrent: @escaping () -> Bool) -> Bool {
        guard let id = message.elementID, !id.isEmpty,
              let to = message.to?.bare, !to.isEmpty,
              let payload = Self.payload(message) else { return false }
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        permits = permits.filter { $0.value.deadline > now }
        guard permits[id] == nil, permits.count < 128 else { return false }
        permits[id] = Permit(generation: generation, destination: to, payload: payload,
                             deadline: now + 15, isCurrent: isCurrent)
        return true
    }

    func authorize(_ message: XMPPMessage, generation: UInt64?) -> Bool {
        guard let id = message.elementID else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let permit = permits.removeValue(forKey: id) else { return false }
        return permit.deadline > clock() && generation == permit.generation && message.to?.bare == permit.destination &&
            Self.payload(message) == permit.payload && permit.isCurrent()
    }

    func cancel(_ id: String?) {
        guard let id else { return }
        lock.lock()
        permits.removeValue(forKey: id)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        permits.removeAll()
        lock.unlock()
    }

    private static func payload(_ message: XMPPMessage) -> String? {
        guard message.type == "headline",
              message.element(forName: "body") == nil,
              SCEReceivePolicy.children(of: message, named: "private", xmlns: "urn:xmpp:carbons:2").count == 1,
              SCEReceivePolicy.children(of: message, named: "no-store", xmlns: "urn:xmpp:hints").count == 1 else { return nil }
        let callbacks = SCEReceivePolicy.children(of: message, named: "callback", xmlns: BotCallbackProtocol.namespace)
        guard callbacks.count == 1, let callback = callbacks.first else { return nil }
        return callback.xmlString
    }
}
