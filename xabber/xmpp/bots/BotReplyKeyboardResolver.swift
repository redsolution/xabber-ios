import Foundation

/// Projects the active reply keyboard from a complete, scoped history snapshot.
/// Callers retain removal boundaries even after the source message disappears.
enum BotReplyKeyboardResolver {
    struct Scope: Equatable {
        let owner: String
        let peer: String
    }

    struct Source: Equatable {
        enum State: Equatable {
            case ordinary
            case inline
            case reply(dismissed: Bool)
            case removed
        }

        let scope: Scope
        let id: String
        let position: MessageHistoryOrderKey
        let revision: UInt64
        let state: State
    }

    enum Result: Equatable {
        case unknown
        case none
        case active(id: String, revision: UInt64)
    }

    static func resolve(scope: Scope, historyComplete: Bool, sources: [Source]) -> Result {
        guard historyComplete else { return .unknown }
        let scoped = sources.filter { $0.scope == scope }
        let grouped = Dictionary(grouping: scoped, by: \.id)
        var current: [Source] = []
        for (id, versions) in grouped {
            guard !id.isEmpty, let revision = versions.map(\.revision).max() else { return .unknown }
            let latest = versions.filter { $0.revision == revision }
            guard let candidate = latest.first,
                  latest.allSatisfy({ $0 == candidate }),
                  versions.allSatisfy({ $0.position == candidate.position }) else { return .unknown }
            current.append(candidate)
        }

        let controlling = current.filter { $0.state != .ordinary }
        guard let latest = controlling.max(by: { $0.position < $1.position }) else { return .none }
        guard controlling.filter({ $0.position == latest.position }).count == 1 else { return .unknown }
        if case .reply(dismissed: false) = latest.state {
            return .active(id: latest.id, revision: latest.revision)
        }
        return .none
    }
}
