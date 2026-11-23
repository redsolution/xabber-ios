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
