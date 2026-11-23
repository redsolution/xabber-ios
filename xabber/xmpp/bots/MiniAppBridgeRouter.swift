import Foundation

/// The caller validates the WebKit source before handing a message to this
/// document-scoped router and invalidates it when that document goes away.
final class MiniAppBridgeRouter {
    private let bot: String
    private let capabilities: [String]
    private let send: ([String: Any]) -> Void
    private let close: () -> Void
    private var theme: [String: String]
    private var ready = false
    private var active = true

    init(bot: String, capabilities: [String], theme: [String: String],
         send: @escaping ([String: Any]) -> Void, close: @escaping () -> Void) {
        self.bot = bot
        // Only advertise operations implemented by this router.
        self.capabilities = capabilities.filter { $0 == "theme" || $0 == "close" }
        self.theme = theme
        self.send = send
        self.close = close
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
