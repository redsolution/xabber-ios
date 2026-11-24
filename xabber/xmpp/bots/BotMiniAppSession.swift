import Foundation

enum BotMiniAppMinimizePolicy {
    static func canResumeComposer(identity: BotMiniAppSession.Identity, appID: String,
                                  owner: String, bot: String, scene: String?, foreground: Bool,
                                  accountCurrent: Bool) -> Bool {
        !appID.isEmpty && identity.appID == appID &&
            canResume(identity: identity, owner: owner, bot: bot, scene: scene,
                      foreground: foreground, accountCurrent: accountCurrent)
    }

    static func canResume(identity: BotMiniAppSession.Identity, owner: String, bot: String,
                          scene: String?, foreground: Bool, accountCurrent: Bool) -> Bool {
        identity.owner == owner && identity.bot == bot && identity.sceneID == scene &&
            foreground && accountCurrent
    }
}

/// Owned by the presenting scene. Call its methods from the same serial context.
final class BotMiniAppSession {
    struct Origin: Hashable {
        let host: String
        let port: Int

        init?(url: URL) {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme?.lowercased() == "https",
                  let host = parts.host?.lowercased(), !host.isEmpty,
                  parts.user == nil, parts.password == nil,
                  (1...65535).contains(parts.port ?? 443) else { return nil }
            self.host = host
            self.port = parts.port ?? 443
        }
    }

    struct PersistentKey: Hashable {
        let owner: String
        let bot: String
        let appID: String
        let origin: Origin
    }

    struct Identity: Hashable {
        let owner: String
        let bot: String
        let appID: String?
        let origin: Origin
        let sceneID: String

        init?(owner: String, bot: String, appID: String?, url: URL, sceneID: String) {
            guard !owner.isEmpty, !bot.isEmpty, !sceneID.isEmpty,
                  !owner.contains("/"), !bot.contains("/"),
                  let origin = Origin(url: url) else { return nil }
            self.owner = owner
            self.bot = bot
            self.appID = appID.flatMap { $0.isEmpty ? nil : $0 }
            self.origin = origin
            self.sceneID = sceneID
        }

        var persistentKey: PersistentKey? {
            guard let appID = appID else { return nil }
            return PersistentKey(owner: owner, bot: bot, appID: appID, origin: origin)
        }
    }

    enum State: Equatable {
        case awaitingDocument
        case loading
        case displayed
        case suspended
        case closed
    }

    let id = UUID()
    let identity: Identity
    private(set) var state: State = .awaitingDocument
    private(set) var bridgeReady = false
    private var document: UUID?

    init(identity: Identity) {
        self.identity = identity
    }

    @discardableResult
    func beginDocument() -> UUID? {
        guard state != .closed, state != .suspended else { return nil }
        let next = UUID()
        document = next
        bridgeReady = false
        state = .loading
        return next
    }

    @discardableResult
    func didFinishDocument(_ token: UUID) -> Bool {
        guard state == .loading, document == token else { return false }
        state = .displayed
        return true
    }

    @discardableResult
    func markBridgeReady(_ token: UUID) -> Bool {
        guard state == .displayed, document == token else { return false }
        bridgeReady = true
        return true
    }

    func allowsBridgeCall(_ token: UUID) -> Bool {
        state == .displayed && bridgeReady && document == token
    }

    func suspend() {
        guard state != .closed else { return }
        bridgeReady = false
        document = nil
        state = .suspended
    }

    func close() {
        guard state != .closed else { return }
        bridgeReady = false
        document = nil
        state = .closed
    }
}
