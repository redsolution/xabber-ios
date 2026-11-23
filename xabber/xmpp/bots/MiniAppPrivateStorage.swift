import Foundation
import XMPPFramework

enum MiniAppPrivateStorage {
    private static let privateNamespace = "jabber:iq:private"

    struct Scope {
        let bot: String
        let appID: String

        init?(bot: String, appID: String) {
            guard let jid = XMPPJID(string: bot), jid.user != nil,
                  !appID.isEmpty, appID.utf8.count <= 64,
                  appID.unicodeScalars.allSatisfy(Self.isSafeComponent) else { return nil }
            self.bot = jid.bare
            self.appID = appID
        }

        func namespace(key: String) -> String? {
            let normalized = key.lowercased()
            guard !normalized.isEmpty, normalized.utf8.count <= 64,
                  normalized.unicodeScalars.allSatisfy(Self.isSafeComponent) else { return nil }
            return "urn:xabber:app:\(bot):\(appID):\(normalized)"
        }

        private static func isSafeComponent(_ value: Unicode.Scalar) -> Bool {
            let n = value.value
            return (0x61...0x7a).contains(n) || (0x41...0x5a).contains(n) ||
                (0x30...0x39).contains(n) || n == 0x5f || n == 0x2d
        }
    }

    enum Operation {
        case get
        case set(String)
        case remove
    }

    /// Wrap this query in an IQ addressed to the connected account's private
    /// storage. A successful send is not a successful storage operation.
    static func query(namespace: String, operation: Operation) -> DDXMLElement? {
        guard namespace.hasPrefix("urn:xabber:app:"),
              !namespace.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        let query = DDXMLElement(name: "query", xmlns: privateNamespace)
        let data = DDXMLElement(name: "data", xmlns: namespace)
        if case let .set(value) = operation {
            guard value.utf8.count <= 65536,
                  let bytes = value.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: bytes, options: .fragmentsAllowed)) != nil else {
                return nil
            }
            data.stringValue = value
        }
        query.addChild(data)
        return query
    }
}

/// A service instance belongs to one authenticated account and one document.
/// Its owner must route only IQs received on that account's current stream.
final class MiniAppPrivateStorageService {
    enum Result {
        case value(Any)
        case success
        case failure
    }

    private struct Pending {
        let namespace: String
        let isRead: Bool
        let deadline: TimeInterval
        let iq: XMPPIQ
        let completion: (Result) -> Void
    }

    private let scope: MiniAppPrivateStorage.Scope
    private let isActive: () -> Bool
    private let send: (XMPPIQ) -> Bool
    private var pending: [String: Pending] = [:]
    private var inFlight = Set<String>()
    private var waiting: [String] = []
    private var consumedIDs = Set<String>()
    private var invalidated = false

    init(scope: MiniAppPrivateStorage.Scope, isActive: @escaping () -> Bool,
         send: @escaping (XMPPIQ) -> Bool) {
        self.scope = scope
        self.isActive = isActive
        self.send = send
    }

    /// Call on a single serial queue. SDK IDs remain consumed for this
    /// document lifetime, including after timeout and transport failures.
    func begin(id: String, key: String, operation: MiniAppPrivateStorage.Operation,
               now: TimeInterval, completion: @escaping (Result) -> Void) -> Bool {
        guard !invalidated, isActive(), !id.isEmpty, id.utf8.count <= 256,
              consumedIDs.count < 1024, !consumedIDs.contains(id),
              let namespace = scope.namespace(key: key),
              let query = MiniAppPrivateStorage.query(namespace: namespace, operation: operation) else {
            return false
        }
        let iqID = UUID().uuidString
        let isRead: Bool
        let iqType: XMPPIQ.IQType
        switch operation {
        case .get:
            isRead = true
            iqType = .get
        case .set, .remove:
            isRead = false
            iqType = .set
        }
        consumedIDs.insert(id)
        // The shipped SDK rejects requests after 15 seconds. Leave time for
        // the timer and WebKit reply to deliver our terminal result first.
        let iq = XMPPIQ(iqType: iqType, elementID: iqID, child: query)
        pending[iqID] = Pending(namespace: namespace, isRead: isRead,
                                deadline: now + 12, iq: iq, completion: completion)
        if inFlight.contains(namespace) {
            waiting.append(iqID)
        } else {
            transmit(iqID, now: now)
        }
        return true
    }

    @discardableResult
    func receive(_ iq: XMPPIQ, now: TimeInterval) -> Bool {
        guard !invalidated, iq.type == "result" || iq.type == "error",
              let id = iq.elementID, !waiting.contains(id),
              let request = pending.removeValue(forKey: id) else { return false }
        if !isActive() || now >= request.deadline {
            inFlight.remove(request.namespace)
            cancelWaiting(namespace: request.namespace)
            request.completion(.failure)
            return true
        }
        defer {
            inFlight.remove(request.namespace)
            transmitNext(namespace: request.namespace, now: now)
        }
        guard iq.type == "result" else {
            request.completion(.failure)
            return true
        }
        guard request.isRead else {
            request.completion(.success)
            return true
        }
        let queries = SCEReceivePolicy.children(of: iq, named: "query", xmlns: "jabber:iq:private")
        let values = queries.flatMap { SCEReceivePolicy.children(of: $0, named: "data", xmlns: request.namespace) }
        guard queries.count == 1, values.count <= 1 else {
            request.completion(.failure)
            return true
        }
        let text = values.first?.stringValue ?? ""
        if text.isEmpty {
            request.completion(.value(NSNull()))
        } else if let data = text.data(using: .utf8),
                  data.count <= 65536,
                  let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) {
            request.completion(.value(value))
        } else {
            request.completion(.failure)
        }
        return true
    }

    func expire(now: TimeInterval) {
        let ids = pending.compactMap { $0.value.deadline <= now ? $0.key : nil }
        var expired: [Pending] = []
        var timedOutNamespaces = Set<String>()
        for id in ids {
            guard let request = pending.removeValue(forKey: id) else { continue }
            if let index = waiting.firstIndex(of: id) {
                waiting.remove(at: index)
            } else {
                inFlight.remove(request.namespace)
                timedOutNamespaces.insert(request.namespace)
            }
            expired.append(request)
        }
        // An unanswered write may still take effect on the server. Do not send
        // queued operations whose ordering relative to it is now unknown.
        let cancelled = waiting.filter { id in
            pending[id].map { timedOutNamespaces.contains($0.namespace) } ?? false
        }
        for id in cancelled {
            waiting.removeAll { $0 == id }
            if let request = pending.removeValue(forKey: id) { expired.append(request) }
        }
        expired.forEach { $0.completion(.failure) }
    }

    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        let requests = Array(pending.values)
        pending.removeAll()
        waiting.removeAll()
        inFlight.removeAll()
        requests.forEach { $0.completion(.failure) }
    }

    private func transmit(_ id: String, now: TimeInterval) {
        guard let request = pending[id] else { return }
        inFlight.insert(request.namespace)
        guard !invalidated, now < request.deadline, isActive(), send(request.iq) else {
            pending.removeValue(forKey: id)
            inFlight.remove(request.namespace)
            transmitNext(namespace: request.namespace, now: now)
            request.completion(.failure)
            return
        }
    }

    private func transmitNext(namespace: String, now: TimeInterval) {
        guard !invalidated, !inFlight.contains(namespace),
              let index = waiting.firstIndex(where: { pending[$0]?.namespace == namespace }) else { return }
        let next = waiting.remove(at: index)
        transmit(next, now: now)
    }

    private func cancelWaiting(namespace: String) {
        let ids = waiting.filter { pending[$0]?.namespace == namespace }
        waiting.removeAll { ids.contains($0) }
        let requests = ids.compactMap { pending.removeValue(forKey: $0) }
        requests.forEach { $0.completion(.failure) }
    }
}
