import Foundation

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
    private var theme: [String: String]
    private var ready = false
    private var active = true

    init(bot: String, capabilities: [String], theme: [String: String],
         send: @escaping ([String: Any]) -> Void, close: @escaping () -> Void,
         sendData: SendData? = nil, storage: Storage? = nil) {
        self.bot = bot
        // Only advertise operations implemented by this router.
        self.capabilities = capabilities.filter {
            $0 == "theme" || $0 == "close" || ($0 == "sendData" && sendData != nil) ||
                ($0 == "storage" && storage != nil)
        }
        self.theme = theme
        self.send = send
        self.close = close
        self.sendData = sendData
        self.storage = storage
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
            guard let sendData, capabilities.contains("sendData"),
                  let id = message.fields["id"] as? String, !id.isEmpty,
                  let data = message.fields["data"] else { return }
            let closeAfterSend = message.fields["close"] as? Bool ?? false
            guard let result = sendData(id, data, closeAfterSend) else { return }
            switch result {
            case let .accepted(closeAfterSuccess):
                send(["type": "xabber:send-data:result", "id": id, "ok": true])
                if closeAfterSuccess {
                    active = false
                    close()
                }
            case .invalid:
                send(["type": "xabber:send-data:result", "id": id, "error": "invalid"])
            case .unavailable:
                send(["type": "xabber:send-data:result", "id": id, "error": "io"])
            }
        case "xabber:storage:get", "xabber:storage:set", "xabber:storage:remove":
            guard let storage, capabilities.contains("storage"),
                  let id = message.fields["id"] as? String, !id.isEmpty,
                  let key = message.fields["key"] as? String else { return }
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
}
