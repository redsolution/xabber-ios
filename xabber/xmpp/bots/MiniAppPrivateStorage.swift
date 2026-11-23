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
        let completion: (Result) -> Void
    }

    private let scope: MiniAppPrivateStorage.Scope
    private let isActive: () -> Bool
    private let send: (XMPPIQ) -> Bool
    private var pending: [String: Pending] = [:]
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
              !pending.values.contains(where: { $0.namespace == namespace }),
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
        pending[iqID] = Pending(namespace: namespace, isRead: isRead,
                                deadline: now + 12, completion: completion)
        let iq = XMPPIQ(iqType: iqType, elementID: iqID, child: query)
        guard isActive(), send(iq) else {
            pending.removeValue(forKey: iqID)
            completion(.failure)
            return true
        }
        return true
    }

    @discardableResult
    func receive(_ iq: XMPPIQ, now: TimeInterval) -> Bool {
        guard !invalidated, let id = iq.elementID,
              let request = pending.removeValue(forKey: id) else { return false }
        guard isActive(), now < request.deadline, iq.type == "result" else {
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
        for id in ids {
            pending.removeValue(forKey: id)?.completion(.failure)
        }
    }

    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        let requests = Array(pending.values)
        pending.removeAll()
        requests.forEach { $0.completion(.failure) }
    }
}
