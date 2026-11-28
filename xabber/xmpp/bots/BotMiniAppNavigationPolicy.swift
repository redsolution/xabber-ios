import Foundation

/// Policy for subsequent navigations. It does not enforce HTTP redirect handling;
/// callers must independently ensure that WebKit never forwards a POST body.
struct BotMiniAppNavigationPolicy {
    enum Decision: Equatable {
        case allow
        case confirmExternal
        case cancel
    }

    private let origin: BotMiniAppSession.Origin

    init?(initialURL: URL) {
        guard let origin = BotMiniAppSession.Origin(url: initialURL) else { return nil }
        self.origin = origin
    }

    func decide(url: URL?, isMainFrame: Bool, isUserInitiated: Bool, postInFlight: Bool) -> Decision {
        guard !postInFlight, let url = url, let destination = BotMiniAppSession.Origin(url: url) else {
            return .cancel
        }
        if destination == origin {
            return .allow
        }
        if isMainFrame && isUserInitiated {
            return .confirmExternal
        }
        return .cancel
    }
}
