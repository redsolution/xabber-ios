import Foundation
import XMPPFramework

/// Serializes a user submission to the bot bound to a mini-app session. The
/// caller supplies trusted session identities and handles delivery semantics.
enum MiniAppSendData {
    static let namespace = "https://xabber.com/protocol/webapp#data"
    static let maximumPayloadBytes = 4096

    static func message(bot: String, appID: String, payload: String) -> DDXMLElement? {
        guard let jid = XMPPJID(string: bot), jid.user != nil,
              !appID.isEmpty, appID.utf8.count <= 256,
              payload.utf8.count <= maximumPayloadBytes,
              validXML(appID), validXML(payload) else { return nil }
        let stanza = DDXMLElement(name: "message")
        stanza.addAttribute(withName: "type", stringValue: "chat")
        stanza.addAttribute(withName: "to", stringValue: jid.bare)
        let data = DDXMLElement(name: "webapp-data", xmlns: namespace)
        data.addAttribute(withName: "node", stringValue: appID)
        data.stringValue = payload
        stanza.addChild(data)
        return stanza
    }

    private static func validXML(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy {
            let scalar = $0.value
            return scalar == 0x9 || scalar == 0xA || scalar == 0xD ||
                (0x20...0xD7FF).contains(scalar) ||
                (0xE000...0xFFFD).contains(scalar) ||
                (0x10000...0x10FFFF).contains(scalar)
        }
    }
}
