import Foundation
import XMPPFramework

/// Validates an interaction against a freshly loaded message snapshot.
/// Re-evaluate after asynchronous work and before executing any side effect.
enum BotKeyboardActionPolicy {
    struct Scope: Equatable {
        let owner: String
        let peer: String
        let sceneID: String
    }

    struct Handle {
        let scope: Scope
        let accountGeneration: UInt64
        let streamGeneration: UInt64?
        let sourceID: String
        let revision: UInt64
        let referenceIndex: Int
        let buttonIndex: Int
        let surface: BotKeyboard.Kind
    }

    struct ActiveReply: Equatable {
        let sourceID: String
        let revision: UInt64
    }

    struct Context {
        var scope: Scope
        var accountGeneration: UInt64
        var streamGeneration: UInt64?
        var sourceID: String
        var revision: UInt64
        var isRegularChat: Bool
        var isEligible: Bool
        var isBot: Bool
        var isBlocked: Bool
        var isIncoming: Bool
        var isDeleted: Bool
        var isCurrentScene: Bool
        var connectionReady: Bool
        var activeReply: ActiveReply?
        var keyboards: [BotKeyboard]
    }

    enum Result: Equatable {
        case admitted(BotKeyboard.Action)
        case stale
        case forbidden
        case offline
    }

    static func evaluate(_ handle: Handle, context: Context) -> Result {
        guard handle.scope == context.scope,
              handle.accountGeneration == context.accountGeneration,
              !handle.sourceID.isEmpty, handle.sourceID == context.sourceID,
              handle.revision == context.revision, !context.isDeleted else { return .stale }
        guard !context.scope.sceneID.isEmpty,
              let owner = XMPPJID(string: context.scope.owner), owner.bare == context.scope.owner,
              let peer = XMPPJID(string: context.scope.peer), peer.bare == context.scope.peer,
              !owner.isServer, !peer.isServer, owner.bare != peer.bare,
              context.isRegularChat, context.isEligible, context.isBot,
              !context.isBlocked, context.isIncoming, context.isCurrentScene else { return .forbidden }
        guard context.keyboards.indices.contains(handle.referenceIndex) else { return .stale }
        let keyboard = context.keyboards[handle.referenceIndex]
        guard keyboard.kind == handle.surface else { return .stale }
        if keyboard.kind == .reply {
            guard context.activeReply == ActiveReply(sourceID: handle.sourceID, revision: handle.revision) else {
                return .stale
            }
        }
        let matches = keyboard.rows.flatMap { $0 }.filter { $0.documentIndex == handle.buttonIndex }
        guard matches.count == 1, let action = matches.first?.action else { return .stale }
        if keyboard.kind == .reply {
            guard case .send = action else { return .forbidden }
        }
        if case .callback = action {
            guard context.connectionReady else { return .offline }
            guard let generation = handle.streamGeneration, generation == context.streamGeneration else { return .stale }
        }
        return .admitted(action)
    }
}
