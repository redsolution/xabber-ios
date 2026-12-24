import Foundation
import XMPPFramework

/// Wire representation of XEP-REWRITE 0.3 and XEP-GROUPREWRITE 0.1.
/// Decoding establishes structure only. Callers verify the archive, account,
/// receiving connection and content provenance before making storage changes.
enum RewriteV3 {
    static let namespace = "https://xabber.com/protocol/rewrite"
    private static let sidNamespace = "urn:xmpp:sid:0"
    private static let groupType = "https://xabber.com/protocol/groups"
    private static let syncNamespace = "https://xabber.com/protocol/synchronization"

    enum Kind: String {
        case replace
        case retractMessage = "retract-message"
        case retractAll = "retract-all"
        case retractArchive = "retract-archive"
        case invalidate
    }

    struct Target: Hashable {
        let id: String
        let by: String

        static func == (lhs: Target, rhs: Target) -> Bool {
            lhs.by == rhs.by && lhs.id.utf8.elementsEqual(rhs.id.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(by)
            hasher.combine(Data(id.utf8))
        }
    }

    struct Event {
        let kind: Kind
        let conversation: String?
        let conversationType: String?
        let sender: String?
        let version: String
        let target: Target?
        let replacement: DDXMLElement?
    }

    static func isControl(_ element: DDXMLElement) -> Bool {
        guard element.uri == namespace, let name = element.localName else { return false }
        return Kind(rawValue: name) != nil || name == "query"
    }

    static func decodeHeadline(_ message: DDXMLElement) -> Event? {
        guard SCEReceivePolicy.matches(message, name: "message", namespace: SCEReceivePolicy.client),
              attribute("type", in: message) == "headline" else { return nil }
        let controls = elements(in: message).filter(isControl)
        guard controls.count == 1, let operation = controls.first,
              let name = operation.localName, let kind = Kind(rawValue: name),
              let version = value("version", in: operation) else { return nil }

        if kind == .retractArchive {
            guard hasOnlyAttributes(operation, ["version"]), isEmpty(operation) else { return nil }
            return Event(kind: kind, conversation: nil, conversationType: nil, sender: nil,
                         version: version, target: nil, replacement: nil)
        }

        guard let conversation = bareJID("conversation", in: operation) else { return nil }
        let type = value("type", in: operation)
        let sender = value("sender", in: operation)
        if attribute("type", in: operation) != nil, type == nil { return nil }
        if attribute("sender", in: operation) != nil, sender == nil { return nil }

        switch kind {
        case .retractMessage:
            guard hasOnlyAttributes(operation, ["conversation", "version"]),
                  let target = notificationTarget(in: operation, hasReplacement: false) else { return nil }
            return Event(kind: kind, conversation: conversation, conversationType: nil, sender: nil,
                         version: version, target: target, replacement: nil)
        case .replace:
            // GROUPREWRITE §9 emits the group type in its headline example.
            // The stream consumer still verifies that the archive is that group.
            guard hasOnlyAttributes(operation, ["conversation", "version", "type"]),
                  type == nil || type == groupType,
                  let target = notificationTarget(in: operation, hasReplacement: true),
                  let replacement = replacementMessages(in: operation).first else { return nil }
            let ownIDs = issuedIDs(in: replacement, by: target.by)
            guard ownIDs.isEmpty || (ownIDs.count == 1 && readTarget(ownIDs[0]) == target) else { return nil }
            return Event(kind: kind, conversation: conversation, conversationType: type, sender: nil,
                         version: version, target: target, replacement: replacement)
        case .retractAll:
            guard hasOnlyAttributes(operation, ["conversation", "version", "type", "sender"]),
                  isEmpty(operation) else { return nil }
            return Event(kind: kind, conversation: conversation, conversationType: type, sender: sender,
                         version: version, target: nil, replacement: nil)
        case .invalidate:
            guard hasOnlyAttributes(operation, ["conversation", "version", "type"]),
                  isEmpty(operation) else { return nil }
            return Event(kind: kind, conversation: conversation, conversationType: type, sender: nil,
                         version: version, target: nil, replacement: nil)
        case .retractArchive:
            return nil
        }
    }

    /// An ID from a peer or the outer MAM result does not identify a row in
    /// this archive. Only a unique, explicit issuer match is usable here.
    static func target(in message: DDXMLElement, by: String) -> Target? {
        let ids = issuedIDs(in: message, by: by)
        guard ids.count == 1 else { return nil }
        return readTarget(ids[0])
    }

    static func origin(in message: DDXMLElement) -> String? {
        let ids = SCEReceivePolicy.children(of: message, named: "origin-id", xmlns: sidNamespace)
        guard ids.count == 1, hasOnlyAttributes(ids[0], ["id"]), isEmpty(ids[0]) else { return nil }
        return value("id", in: ids[0])
    }

    static func replacementStamp(in message: DDXMLElement) -> Date? {
        let markers = SCEReceivePolicy.children(of: message, named: "replaced", xmlns: namespace)
        guard markers.count == 1, hasOnlyAttributes(markers[0], ["stamp"]), isEmpty(markers[0]) else { return nil }
        return value("stamp", in: markers[0])?.xmppDate
    }

    static func hasSameArchiveTarget(_ lhs: DDXMLElement, _ rhs: DDXMLElement, archive: String) -> Bool {
        guard let target = target(in: lhs, by: archive), target == self.target(in: rhs, by: archive)
        else { return false }
        return origin(in: lhs) == origin(in: rhs)
    }

    static func replacementMessages(in operation: DDXMLElement) -> [DDXMLElement] {
        guard SCEReceivePolicy.matches(operation, name: "replace", namespace: namespace) else { return [] }
        let wrappers = SCEReceivePolicy.children(of: operation, named: "replacement", xmlns: namespace)
        guard wrappers.count == 1, hasOnlyAttributes(wrappers[0], []),
              !hasText(wrappers[0]),
              !elements(in: operation).contains(where: { $0.localName == "message" }) else { return [] }
        let payload = elements(in: wrappers[0])
        guard payload.count == 1,
              SCEReceivePolicy.matches(payload[0], name: "message", namespace: SCEReceivePolicy.client)
        else { return [] }
        return payload
    }

    static func syncVersion(in conversation: DDXMLElement) -> String? {
        guard SCEReceivePolicy.matches(conversation, name: "conversation", namespace: syncNamespace) else { return nil }
        let metadata = SCEReceivePolicy.children(of: conversation, named: "metadata", xmlns: syncNamespace)
            .filter { attribute("node", in: $0) == namespace }
        guard metadata.count == 1, !hasText(metadata[0]) else { return nil }
        let children = elements(in: metadata[0])
        guard children.count == 1 else { return nil }
        return version(in: children[0])
    }

    static func version(in query: DDXMLElement) -> String? {
        guard SCEReceivePolicy.matches(query, name: "query", namespace: namespace),
              isEmpty(query) else { return nil }
        return value("version", in: query)
    }

    static func retractMessage(conversation: String, target: Target, origin: String?,
                               symmetric: Bool) -> DDXMLElement {
        let operation = request(.retractMessage, conversation: conversation)
        operation.addAttribute(withName: "symmetric", stringValue: symmetric ? "true" : "false")
        addTarget(target, origin: origin, to: operation)
        return operation
    }

    /// `message` is the complete, detached jabber:client payload prepared
    /// by the sender. The archive-issued target stays outside that payload.
    static func replace(conversation: String, target: Target, origin: String?,
                        message: DDXMLElement) -> DDXMLElement {
        let operation = request(.replace, conversation: conversation)
        addTarget(target, origin: origin, to: operation)
        let replacement = DDXMLElement(name: "replacement", xmlns: namespace)
        // Archived stanzas can carry an unbound default:lang from older clients.
        // Normalize the detached payload before it reaches the live XML stream.
        let payload = SCEReceivePolicy.canonicalElementCopy(message)
        ForwardStanzaCompatibility.normalizeUnboundLanguage(in: payload)
        replacement.addChild(payload)
        operation.addChild(replacement)
        return operation
    }

    static func retractAll(conversation: String, conversationType: String?, sender: String?,
                           symmetric: Bool) -> DDXMLElement {
        let operation = request(.retractAll, conversation: conversation)
        operation.addAttribute(withName: "symmetric", stringValue: symmetric ? "true" : "false")
        if let conversationType { operation.addAttribute(withName: "type", stringValue: conversationType) }
        if let sender { operation.addAttribute(withName: "sender", stringValue: sender) }
        return operation
    }

    static func retractArchive() -> DDXMLElement {
        DDXMLElement(name: Kind.retractArchive.rawValue, xmlns: namespace)
    }

    static func query(version: String?, max: Int?) -> DDXMLElement {
        let result = DDXMLElement(name: "query", xmlns: namespace)
        if let version, !version.isEmpty { result.addAttribute(withName: "version", stringValue: version) }
        if let max, max > 0 { result.addAttribute(withName: "max", stringValue: String(max)) }
        return result
    }

    private static func request(_ kind: Kind, conversation: String) -> DDXMLElement {
        let operation = DDXMLElement(name: kind.rawValue, xmlns: namespace)
        operation.addAttribute(withName: "conversation", stringValue: conversation)
        return operation
    }

    private static func addTarget(_ target: Target, origin: String?, to operation: DDXMLElement) {
        let stanzaID = DDXMLElement(name: "stanza-id", xmlns: sidNamespace)
        stanzaID.addAttribute(withName: "by", stringValue: target.by)
        stanzaID.addAttribute(withName: "id", stringValue: target.id)
        operation.addChild(stanzaID)
        if let origin, !origin.isEmpty {
            let originID = DDXMLElement(name: "origin-id", xmlns: sidNamespace)
            originID.addAttribute(withName: "id", stringValue: origin)
            operation.addChild(originID)
        }
    }

    private static func notificationTarget(in operation: DDXMLElement, hasReplacement: Bool) -> Target? {
        let children = elements(in: operation)
        guard !hasText(operation), children.count == (hasReplacement ? 2 : 1) else { return nil }
        return readTarget(children[0])
    }

    private static func issuedIDs(in message: DDXMLElement, by issuer: String) -> [DDXMLElement] {
        SCEReceivePolicy.children(of: message, named: "stanza-id", xmlns: sidNamespace)
            .filter { bareJID("by", in: $0) == issuer }
    }

    private static func readTarget(_ element: DDXMLElement) -> Target? {
        guard SCEReceivePolicy.matches(element, name: "stanza-id", namespace: sidNamespace),
              hasOnlyAttributes(element, ["by", "id"]), isEmpty(element),
              let id = value("id", in: element), let by = bareJID("by", in: element)
        else { return nil }
        return Target(id: id, by: by)
    }

    private static func bareJID(_ name: String, in element: DDXMLElement) -> String? {
        guard let source = value(name, in: element, limit: 3071),
              let jid = XMPPJID(string: source), jid.resource == nil else { return nil }
        return jid.bare
    }

    private static func value(_ name: String, in element: DDXMLElement, limit: Int = 1024) -> String? {
        guard let value = attribute(name, in: element), value.utf8.count <= limit,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func attribute(_ name: String, in element: DDXMLElement) -> String? {
        element.attributes?.first(where: { $0.name == name && ($0.uri?.isEmpty ?? true) })?.stringValue
    }

    private static func hasOnlyAttributes(_ element: DDXMLElement, _ names: Set<String>) -> Bool {
        (element.attributes ?? []).allSatisfy { attribute in
            guard let name = attribute.name, attribute.uri?.isEmpty ?? true else { return false }
            return names.contains(name)
        }
    }

    private static func elements(in element: DDXMLElement) -> [DDXMLElement] {
        element.children?.compactMap { $0 as? DDXMLElement } ?? []
    }

    private static func isEmpty(_ element: DDXMLElement) -> Bool {
        elements(in: element).isEmpty && !hasText(element)
    }

    private static func hasText(_ element: DDXMLElement) -> Bool {
        (element.children ?? []).contains { node in
            node.kind == UInt(XMLTextKind) && !(node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
