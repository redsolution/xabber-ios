import Foundation
import KissXML

/// The client does not support MUC; only actual MUC-qualified elements mark it.
/// A nested message is independent forwarded content, not the enclosing message.
enum MUCMessagePolicy {
    private static let namespace = "http://jabber.org/protocol/muc"

    static func shouldIgnore(_ message: DDXMLElement) -> Bool {
        guard message.localName == "message" else { return false }
        var pending: [DDXMLElement] = [message]
        while let element = pending.popLast() {
            if element !== message, element.localName == "message" { continue }
            if let uri = element.uri,
               uri == namespace || uri.hasPrefix(namespace + "#") || uri.hasPrefix(namespace + "/") {
                return true
            }
            pending.append(contentsOf: (element.children ?? []).compactMap { $0 as? DDXMLElement })
        }
        return false
    }
}
