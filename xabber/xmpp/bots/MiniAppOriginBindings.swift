import Foundation

/// Remembers an origin only after the caller has obtained user approval.
/// A changed origin never silently inherits an application's private storage.
final class MiniAppOriginBindings {
    private static let lock = NSLock()
    private static let defaultsKey = "miniApp.approvedOrigins.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func matches(_ identity: BotMiniAppSession.Identity) -> Bool {
        guard let appID = identity.appID,
              let scope = Self.scope(bot: identity.bot, appID: appID) else { return false }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let bindings = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String: String]] ?? [:]
        return bindings[identity.owner]?[scope] == Self.origin(identity.origin)
    }

    /// Returns false for a changed origin and leaves the old binding intact.
    func acceptFirstOrigin(_ identity: BotMiniAppSession.Identity) -> Bool {
        guard let appID = identity.appID,
              let scope = Self.scope(bot: identity.bot, appID: appID) else { return false }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var bindings = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String: String]] ?? [:]
        var accountBindings = bindings[identity.owner] ?? [:]
        let origin = Self.origin(identity.origin)
        if let previous = accountBindings[scope] { return previous == origin }
        accountBindings[scope] = origin
        bindings[identity.owner] = accountBindings
        defaults.set(bindings, forKey: Self.defaultsKey)
        return true
    }

    func removeAccount(_ owner: String) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var bindings = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String: String]] ?? [:]
        bindings.removeValue(forKey: owner)
        defaults.set(bindings, forKey: Self.defaultsKey)
    }

    private static func scope(bot: String, appID: String) -> String? {
        guard let data = try? JSONEncoder().encode([bot, appID]) else { return nil }
        return data.base64EncodedString()
    }

    private static func origin(_ origin: BotMiniAppSession.Origin) -> String {
        "\(origin.host):\(origin.port)"
    }
}
