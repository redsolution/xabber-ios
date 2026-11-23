import Foundation
import XMPPFramework

/// Parsed wire facts only. Authentication and encrypted content verification
/// are separate responsibilities of the stream and receive pipelines.
struct LegacyCorrectionEvent: Equatable, Codable {
    enum Kind: Equatable, Codable {
        /// XML is the original outer stanza, retained to preserve all namespace
        /// declarations and language attributes. It may contain private text.
        case replace(id: String, originalStanzaXML: String)
        case retractMessage(id: String)
        case retractAll
        case retractUser(id: String)
        case invalidate
    }

    let owner: String
    let archive: String
    let conversation: String
    let conversationType: String
    let version: String
    let kind: Kind
}

enum LegacyCorrectionParser {
    enum Archive {
        case personal
        case group(String)
    }

    private static let namespace = "https://xabber.com/protocol/rewrite#notify"
    private static let names: Set<String> = ["replace", "retract-message", "retract-all", "retract-user", "invalidate"]

    /// The boolean is supplied only by the connection that delivered this
    /// stanza. It is not inferred from sender-supplied XML.
    static func parse(_ message: DDXMLElement, owner: String, archive: Archive,
                      streamAuthenticated: Bool) -> LegacyCorrectionEvent? {
        guard streamAuthenticated, message.localName == "message",
              message.uri == SCEReceivePolicy.client,
              message.attributeStringValue(forName: "type") == "headline",
              let ownerJID = XMPPJID(string: owner), ownerJID.bare == owner, ownerJID.user != nil,
              let fromText = message.attributeStringValue(forName: "from"),
              let from = XMPPJID(string: fromText),
              let toText = message.attributeStringValue(forName: "to"),
              let to = XMPPJID(string: toText), to.bare == owner else { return nil }

        let archiveID: String
        switch archive {
        case .personal:
            guard from.full == owner || from.full == ownerJID.domain else { return nil }
            archiveID = owner
        case .group(let group):
            guard let groupJID = XMPPJID(string: group), groupJID.bare == group,
                  groupJID.user != nil, from.full == group else { return nil }
            archiveID = group
        }

        let children = message.children?.compactMap { $0 as? DDXMLElement } ?? []
        let events = children.filter { $0.uri == namespace }
        guard events.count == 1, let event = events.first,
              let name = event.localName, names.contains(name),
              let conversation = value(event, "conversation"),
              let peer = XMPPJID(string: conversation), peer.bare == conversation, peer.user != nil,
              let rawType = value(event, "type"),
              let conversationType = rawType == "regular" ? ClientSynchronizationManager.ConversationType.regular
                : ClientSynchronizationManager.ConversationType(rawValue: rawType),
              let version = value(event, "version") else { return nil }
        if case .group(let group) = archive, conversation != group { return nil }

        let kind: LegacyCorrectionEvent.Kind
        switch name {
        case "replace":
            guard let id = value(event, "id") else { return nil }
            let elements = event.children?.compactMap { $0 as? DDXMLElement } ?? []
            let inner = SCEReceivePolicy.rewriteMessages(in: event)
            guard elements.count == 1, inner.count == 1,
                  validReplacementRouting(inner[0], owner: owner, peer: conversation, targetID: id) else { return nil }
            let xml = message.xmlString
            guard xml.utf8.count <= 65_536 else { return nil }
            kind = .replace(id: id, originalStanzaXML: xml)
        case "retract-message":
            guard let id = value(event, "id"), noElementChildren(event) else { return nil }
            kind = .retractMessage(id: id)
        case "retract-all":
            guard noElementChildren(event) else { return nil }
            kind = .retractAll
        case "retract-user":
            guard case .group = archive, let id = value(event, "id"), noElementChildren(event) else { return nil }
            kind = .retractUser(id: id)
        case "invalidate":
            guard noElementChildren(event) else { return nil }
            kind = .invalidate
        default:
            return nil
        }
        return LegacyCorrectionEvent(owner: owner, archive: archiveID, conversation: conversation,
                                     conversationType: conversationType.rawValue, version: version, kind: kind)
    }

    private static func value(_ element: DDXMLElement, _ attribute: String) -> String? {
        guard let value = element.attributeStringValue(forName: attribute),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= 1024,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func noElementChildren(_ element: DDXMLElement) -> Bool {
        !(element.children ?? []).contains { $0 is DDXMLElement }
    }

    private static func validReplacementRouting(_ message: DDXMLElement, owner: String, peer: String,
                                                targetID: String) -> Bool {
        guard let fromText = message.attributeStringValue(forName: "from"),
              let toText = message.attributeStringValue(forName: "to"),
              let from = XMPPJID(string: fromText), let to = XMPPJID(string: toText) else { return false }
        guard (from.bare == owner && to.bare == peer) || (from.bare == peer && to.bare == owner) else {
            return false
        }
        let ids = SCEReceivePolicy.children(of: message, named: "stanza-id", xmlns: "urn:xmpp:sid:0")
            .filter { $0.attributeStringValue(forName: "by") == owner }
        guard ids.count <= 1 else { return false }
        if let ownID = ids.first, ownID.attributeStringValue(forName: "id") != targetID { return false }
        return true
    }
}
