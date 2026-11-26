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

/// The send closure reports local stream acceptance, not bot processing.
/// The caller must bind the closures to the same active account and document.
final class MiniAppSendDataService {
    enum Result: Equatable {
        case accepted(close: Bool)
        case invalid
        case unavailable
    }

    private let session: String
    private let generation: Int
    private let bot: String
    private let appID: String
    private let isActive: () -> Bool
    private let send: (DDXMLElement) -> Bool
    private let flights = MiniAppBridgeFlights(timeout: 30, quarantine: 120, limit: 128)

    init(session: String, generation: Int, bot: String, appID: String,
         isActive: @escaping () -> Bool, send: @escaping (DDXMLElement) -> Bool) {
        self.session = session
        self.generation = generation
        self.bot = bot
        self.appID = appID
        self.isActive = isActive
        self.send = send
    }

    /// A duplicate returns nil so it cannot cause a second effect or response.
    func submit(id: String, data: Any, close: Bool, now: TimeInterval) -> Result? {
        let key = MiniAppBridgeFlights.Key(session: session, generation: generation,
                                           direction: .pageToHost, id: id)
        guard flights.begin(key, now: now) else { return nil }
        defer { _ = flights.finish(key, now: now) }
        guard isActive() else { return .unavailable }
        let payload: String
        if let text = data as? String {
            payload = text
        } else {
            guard !(data is NSNull),
                  let encoded = try? JSONSerialization.data(withJSONObject: data, options: [.fragmentsAllowed, .sortedKeys]),
                  let json = String(data: encoded, encoding: .utf8) else { return .invalid }
            payload = json
        }
        guard let message = MiniAppSendData.message(bot: bot, appID: appID, payload: payload) else {
            return .invalid
        }
        guard isActive(), send(message) else { return .unavailable }
        return .accepted(close: close)
    }
}
