import Foundation
import XMPPFramework

/// Parses a launch envelope only. The caller must authenticate the sender,
/// recipient and current user interaction before loading the resulting request.
enum BotWebAppLaunch {
    static let namespace = "https://xabber.com/protocol/webapp"
    /// Compile-time rollout switch. A change takes effect after reconnect in a new build.
    static let runtimeEnabled = true
    private static let maximumURLBytes = 8192
    private static let maximumBodyBytes = 65536
    private static let maximumFields = 128
    private static let maximumDisplayNameBytes = 512

    struct Descriptor: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
        let fallback: String
        let request: URLRequest
        let node: String?
        let trustedAppID: String?
        let displayName: String?

        init(fallback: String, request: URLRequest, node: String? = nil, trustedAppID: String? = nil,
             displayName: String? = nil) {
            self.fallback = fallback
            self.request = request
            self.node = node
            self.trustedAppID = trustedAppID
            self.displayName = displayName
        }

        var description: String { "BotWebAppLaunch.Descriptor(redacted)" }
        var debugDescription: String { description }
    }

    enum Result: Equatable {
        case notLaunch
        case invalid
        case launch(Descriptor)
    }

    /// Recognition protects history even when the envelope is malformed.
    /// It is not authorization to present or execute the launch.
    static func isScopedControl(_ message: DDXMLElement, owner: String) -> Bool {
        guard message.localName == "message",
              !SCEReceivePolicy.children(of: message, named: "webapp-launch", xmlns: namespace).isEmpty,
              let from = message.attributeStringValue(forName: "from").flatMap({ XMPPJID(string: $0)?.bare }),
              let to = message.attributeStringValue(forName: "to").flatMap({ XMPPJID(string: $0)?.bare })
        else { return false }
        return from == owner || to == owner
    }

    @discardableResult
    static func receiveLive(_ message: DDXMLElement,
                            coordinator: BotWebAppLaunchCoordinator<Descriptor>,
                            owner: String, localJID: String, stream: UInt64,
                            authenticatedSender: String? = nil) -> Bool {
        guard let local = XMPPJID(string: localJID), local.bare == owner,
              let from = message.attributeStringValue(forName: "from").flatMap({ XMPPJID(string: $0) }),
              let to = message.attributeStringValue(forName: "to").flatMap({ XMPPJID(string: $0) }),
              to.bare == owner, to.resource == nil || to.full == local.full,
              authenticatedSender.map({ XMPPJID(string: $0)?.bare == from.bare }) ?? true,
              SCEReceivePolicy.children(of: message, named: "delay", xmlns: "urn:xmpp:delay").isEmpty
        else { return false }
        let scope = BotWebAppLaunchFlights.Scope(owner: owner, bot: from.bare)
        switch parse(message) {
        case .notLaunch:
            return false
        case .invalid:
            return coordinator.receiveFailure(scope: scope, stream: stream, reason: .invalidResponse)
        case let .launch(descriptor):
            return coordinator.receive(scope: scope, stream: stream, value: descriptor) { token, value in
                if let expected = token.appID, let received = value.node, expected != received { return nil }
                return Descriptor(fallback: value.fallback, request: value.request,
                                  node: value.node, trustedAppID: token.isAmbiguous ? nil : token.appID,
                                  displayName: value.displayName)
            }
        }
    }

    static func parse(_ message: DDXMLElement, preferredLanguages: [String] = Locale.preferredLanguages) -> Result {
        guard message.localName == "message" else { return .notLaunch }
        let launches = SCEReceivePolicy.children(of: message, named: "webapp-launch", xmlns: namespace)
        guard !launches.isEmpty else { return .notLaunch }
        guard launches.count == 1,
              message.attributeStringValue(forName: "type") == "headline",
              SCEReceivePolicy.children(of: message, named: "private", xmlns: "urn:xmpp:carbons:2").count == 1,
              SCEReceivePolicy.children(of: message, named: "no-store", xmlns: "urn:xmpp:hints").count == 1,
              let fallback = fallbackText(message, preferredLanguages: preferredLanguages),
              let launch = launches.first else { return .invalid }
        let node = launch.attributeStringValue(forName: "node")
        if let node, (node.isEmpty || node.hasPrefix("/") || node.utf8.count > 256 ||
            node.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) != nil) {
            return .invalid
        }
        let urls = SCEReceivePolicy.children(of: launch, named: "url", xmlns: namespace)
        guard urls.count == 1, let element = urls.first,
              let href = element.attributeStringValue(forName: "href"),
              let url = validURL(href) else { return .invalid }
        let method = element.attributeStringValue(forName: "method") ?? "get"
        let fields = SCEReceivePolicy.children(of: element, named: "field", xmlns: namespace)
        guard fields.count <= maximumFields else { return .invalid }
        var request = URLRequest(url: url)
        switch method {
        case "get":
            guard fields.isEmpty else { return .invalid }
            request.httpMethod = "GET"
        case "post":
            guard !fields.isEmpty else { return .invalid }
            var pairs: [String] = []
            var total = 0
            for field in fields {
                guard let name = field.attributeStringValue(forName: "name"),
                      (field.children ?? []).allSatisfy({ !($0 is DDXMLElement) }) else { return .invalid }
                let value = field.stringValue ?? ""
                guard name.utf8.count <= maximumBodyBytes,
                      value.utf8.count <= maximumBodyBytes else { return .invalid }
                let pair = formEncode(name) + "=" + formEncode(value)
                total += pair.utf8.count + (pairs.isEmpty ? 0 : 1)
                guard total <= maximumBodyBytes else { return .invalid }
                pairs.append(pair)
            }
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(pairs.joined(separator: "&").utf8)
        default:
            return .invalid
        }
        return .launch(Descriptor(fallback: fallback, request: request, node: node,
                                  displayName: displayName(launch)))
    }

    /// Optional display metadata never changes whether the launch is valid.
    private static func displayName(_ launch: DDXMLElement) -> String? {
        let names = SCEReceivePolicy.children(of: launch, named: "name", xmlns: namespace)
        guard names.count == 1, let element = names.first,
              (element.children ?? []).allSatisfy({ !($0 is DDXMLElement) }),
              let raw = element.stringValue, raw.utf8.count <= maximumDisplayNameBytes else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func fallbackText(_ message: DDXMLElement, preferredLanguages: [String]) -> String? {
        let messageNamespace = message.uri ?? ""
        let bodies = (message.children ?? []).compactMap { $0 as? DDXMLElement }.filter {
            $0.localName == "body" && ($0.uri ?? "") == messageNamespace
        }
        guard !bodies.isEmpty, bodies.count <= maximumFields else { return nil }
        let inheritedLanguage = message.attributeStringValue(forName: "xml:lang") ?? ""
        var values: [(language: String, text: String)] = []
        var languages = Set<String>()
        var totalBytes = 0
        for body in bodies {
            guard (body.children ?? []).allSatisfy({ !($0 is DDXMLElement) }) else { return nil }
            let language = (body.attributeStringValue(forName: "xml:lang") ?? inheritedLanguage).lowercased()
            guard languages.insert(language).inserted else { return nil }
            let text = body.stringValue ?? ""
            totalBytes += text.utf8.count
            guard totalBytes <= maximumBodyBytes else { return nil }
            values.append((language, text))
        }
        for preferred in preferredLanguages {
            var candidate = preferred.lowercased()
            while !candidate.isEmpty {
                if let value = values.first(where: { $0.language == candidate }) { return value.text }
                guard let separator = candidate.lastIndex(of: "-") else { break }
                candidate = String(candidate[..<separator])
            }
        }
        return values.first(where: { $0.language.isEmpty })?.text ?? values.first?.text
    }

    private static func validURL(_ href: String) -> URL? {
        guard href.utf8.count <= maximumURLBytes,
              !href.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: href),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url, url.absoluteString == href else { return nil }
        return url
    }

    private static func formEncode(_ value: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var result = [UInt8]()
        for byte in value.utf8 {
            switch byte {
            case 65...90, 97...122, 48...57, 42, 45, 46, 95:
                result.append(byte)
            case 32:
                result.append(43)
            default:
                result.append(37)
                result.append(hex[Int(byte >> 4)])
                result.append(hex[Int(byte & 15)])
            }
        }
        return String(decoding: result, as: UTF8.self)
    }
}
