import Foundation
import XMPPFramework

/// The caller validates the WebKit source before handing a message to this
/// document-scoped router and invalidates it when that document goes away.
final class MiniAppBridgeRouter {
    typealias SendData = (String, Any, Bool) -> MiniAppSendDataService.Result?
    typealias Storage = (String, String, String, Any?, @escaping (MiniAppPrivateStorageService.Result) -> Void) -> Void
    private let bot: String
    private let capabilities: [String]
    private let send: ([String: Any]) -> Void
    private let close: () -> Void
    private let sendData: SendData?
    private let storage: Storage?
    private let sendWithCompletion: ([String: Any], @escaping (Bool) -> Void) -> Void
    private let owner: String?
    private let navigate: ((String, Bool) -> Void)?
    private var theme: [String: String]
    private var ready = false
    private var active = true

    init(bot: String, capabilities: [String], theme: [String: String],
         send: @escaping ([String: Any]) -> Void, close: @escaping () -> Void,
         sendData: SendData? = nil, storage: Storage? = nil,
         sendWithCompletion: (([String: Any], @escaping (Bool) -> Void) -> Void)? = nil,
         owner: String? = nil, navigate: ((String, Bool) -> Void)? = nil) {
        self.bot = bot
        // Only advertise operations implemented by this router.
        self.capabilities = capabilities.filter {
            $0 == "theme" || $0 == "close" || ($0 == "sendData" && sendData != nil) ||
                ($0 == "storage" && storage != nil) || ($0 == "navigate" && owner != nil && navigate != nil)
        }
        self.theme = theme
        self.send = send
        self.close = close
        self.sendData = sendData
        self.storage = storage
        self.sendWithCompletion = sendWithCompletion ?? { payload, completion in
            send(payload)
            completion(true)
        }
        self.owner = owner
        self.navigate = navigate
    }

    func handle(_ message: MiniAppBridgeMessage) {
        guard active else { return }
        switch message.type {
        case "xabber:ready", "xabber-ready":
            ready = true
            send(["type": "xabber:init", "platform": "ios", "version": "1.0",
                  "bot": bot, "theme": theme, "capabilities": capabilities])
        case "xabber:close", "xabber-close":
            guard capabilities.contains("close") else { return }
            active = false
            close()
        case "xabber:send-data":
            guard let id = message.fields["id"] as? String, !id.isEmpty else { return }
            guard let sendData, capabilities.contains("sendData") else {
                send(["type": "xabber:send-data:result", "id": id, "error": "unsupported"])
                return
            }
            guard let data = message.fields["data"], !(data is NSNull) else {
                send(["type": "xabber:send-data:result", "id": id, "error": "invalid"])
                return
            }
            let closeAfterSend = message.fields["close"] as? Bool ?? false
            guard let result = sendData(id, data, closeAfterSend) else { return }
            switch result {
            case let .accepted(closeAfterSuccess):
                if closeAfterSuccess {
                    sendWithCompletion(["type": "xabber:send-data:result", "id": id, "ok": true]) { [weak self] delivered in
                        guard let self, self.active, delivered else { return }
                        self.active = false
                        self.close()
                    }
                } else {
                    send(["type": "xabber:send-data:result", "id": id, "ok": true])
                }
            case .invalid:
                send(["type": "xabber:send-data:result", "id": id, "error": "invalid"])
            case .unavailable:
                send(["type": "xabber:send-data:result", "id": id, "error": "io"])
            }
        case "xabber:storage:get", "xabber:storage:set", "xabber:storage:remove":
            guard let id = message.fields["id"] as? String, !id.isEmpty else { return }
            guard let storage, capabilities.contains("storage") else {
                send(["type": "xabber:storage:result", "id": id, "error": "unsupported"])
                return
            }
            guard let key = message.fields["key"] as? String,
                  message.type != "xabber:storage:set" || message.fields["value"] != nil else {
                send(["type": "xabber:storage:result", "id": id, "error": "invalid"])
                return
            }
            storage(message.type, id, key, message.fields["value"]) { [weak self] result in
                guard let self, self.active else { return }
                var response: [String: Any] = ["type": "xabber:storage:result", "id": id]
                switch result {
                case let .value(value): response["value"] = value
                case .success: break
                case .failure: response["error"] = "io"
                }
                self.send(response)
            }
        case "xabber:navigate", "xabber-navigate":
            guard capabilities.contains("navigate"), let owner, let navigate,
                  let target = Self.navigationTarget(message.fields, owner: owner) else { return }
            navigate(target.jid, target.group)
        default:
            break
        }
    }

    func updateTheme(_ theme: [String: String]) {
        guard active, self.theme != theme else { return }
        self.theme = theme
        guard ready, capabilities.contains("theme") else { return }
        send(["type": "xabber:theme", "theme": theme])
    }

    func invalidate() {
        active = false
    }

    private static func navigationTarget(_ fields: [String: Any], owner: String) -> (jid: String, group: Bool)? {
        let action = fields["action"] as? String
        guard action == nil || action == "open-chat" || action == "open-group" else { return nil }
        var value = (fields["jid"] as? String) ?? (fields["link"] as? String) ?? (fields["uri"] as? String) ?? ""
        if value.lowercased().hasPrefix("xmpp:") { value.removeFirst(5) }
        guard !value.contains("?"), !value.contains("#"), !value.contains("/"),
              !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              let jid = XMPPJID(string: value), jid.user != nil,
              jid.resource == nil, jid.bare != owner else { return nil }
        return (jid.bare, action == "open-group")
    }
}
