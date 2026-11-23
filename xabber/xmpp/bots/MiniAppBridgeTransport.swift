import Foundation
import WebKit

struct MiniAppBridgeSourcePolicy {
    struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int

        init?(url: URL) {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.scheme?.lowercased() == "https",
                  let host = components.host?.lowercased(), !host.isEmpty,
                  components.user == nil, components.password == nil else { return nil }
            let port = components.port ?? 443
            guard (1...65535).contains(port) else { return nil }
            self.scheme = "https"
            self.host = host
            self.port = port
        }
    }

    let origin: Origin

    func accepts(scheme: String, host: String, port: Int, isMainFrame: Bool) -> Bool {
        isMainFrame && scheme.lowercased() == origin.scheme &&
            host.lowercased() == origin.host && (port == 0 ? 443 : port) == origin.port
    }
}

struct MiniAppBridgeMessage {
    let type: String
    let fields: [String: Any]

    private static let types: Set<String> = [
        "xabber:ready", "xabber-ready", "xabber:close", "xabber-close",
        "xabber:storage:get", "xabber:storage:set", "xabber:storage:remove",
        "xabber:navigate", "xabber-navigate", "xabber:send-data"
    ]

    static func parse(_ body: Any) -> MiniAppBridgeMessage? {
        let fields: [String: Any]
        if let type = body as? String {
            fields = ["type": type]
        } else if let object = body as? [String: Any] {
            fields = object
        } else {
            return nil
        }
        guard let type = fields["type"] as? String, types.contains(type),
              JSONSerialization.isValidJSONObject(fields),
              let data = try? JSONSerialization.data(withJSONObject: fields),
              data.count <= 128 * 1024 else { return nil }
        return MiniAppBridgeMessage(type: type, fields: fields)
    }
}

/// One instance is bound to one WebView and one document. Invalidate it before
/// a new document can commit, and create a fresh WebView for the next document.
final class MiniAppBridgeTransport: NSObject, WKScriptMessageHandler {
    private weak var webView: WKWebView?
    private let controller: WKUserContentController
    private let policy: MiniAppBridgeSourcePolicy
    private var receive: ((MiniAppBridgeMessage) -> Void)?
    private var isActive = false
    private var pendingReady: MiniAppBridgeMessage?

    init?(webView: WKWebView, origin: URL, receive: @escaping (MiniAppBridgeMessage) -> Void) {
        guard let origin = MiniAppBridgeSourcePolicy.Origin(url: origin) else { return nil }
        self.webView = webView
        self.controller = webView.configuration.userContentController
        self.policy = MiniAppBridgeSourcePolicy(origin: origin)
        self.receive = receive
        super.init()
        controller.add(MiniAppBridgeWeakHandler(target: self), name: "xabber")
    }

    deinit {
        controller.removeScriptMessageHandler(forName: "xabber")
    }

    /// Call only after the allowed main-frame document has committed.
    func activate() {
        guard receive != nil else { return }
        isActive = true
        if let pendingReady {
            self.pendingReady = nil
            receive?(pendingReady)
        }
    }

    func invalidate() {
        isActive = false
        pendingReady = nil
        receive = nil
        controller.removeScriptMessageHandler(forName: "xabber")
    }

    /// Send structured data to the current page without interpolating JS.
    func send(_ payload: [String: Any], completion: @escaping (Bool) -> Void) {
        guard isActive, let webView, JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              data.count <= 128 * 1024 else {
            completion(false)
            return
        }
        webView.callAsyncJavaScript(
            "if (typeof window.__xabberReceive !== 'function') throw new Error('SDK unavailable'); window.__xabberReceive(payload);",
            arguments: ["payload": payload], in: nil, in: .page,
            completionHandler: { [weak self, weak webView] result in
            guard let self, self.isActive, self.webView === webView else {
                completion(false)
                return
            }
            if case .success = result {
                completion(true)
            } else {
                completion(false)
            }
        })
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard receive != nil, let webView, message.name == "xabber", message.webView === webView,
              userContentController === controller else { return }
        let frame = message.frameInfo
        let origin = frame.securityOrigin
        guard policy.accepts(scheme: origin.protocol, host: origin.host, port: origin.port,
                             isMainFrame: frame.isMainFrame),
              let parsed = MiniAppBridgeMessage.parse(message.body) else { return }
        if isActive {
            receive?(parsed)
        } else if parsed.type == "xabber:ready" || parsed.type == "xabber-ready" {
            pendingReady = parsed
        }
    }
}

private final class MiniAppBridgeWeakHandler: NSObject, WKScriptMessageHandler {
    private weak var target: MiniAppBridgeTransport?

    init(target: MiniAppBridgeTransport) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
