import Foundation
import XMPPFramework

/// Own this adapter for one document and invalidate it before disconnect,
/// account replacement, navigation, or closing the mini-app.
final class MiniAppAccountBinding: NSObject, XMPPStreamDelegate {
    private weak var account: Account?
    private weak var stream: XMPPStream?
    private let session: BotMiniAppSession
    private let generation: UInt64
    private let currentDocument: () -> Bool
    private let storageAllowed: Bool
    private var active = true
    private var timer: Timer?

    private lazy var submission = MiniAppSendDataService(
        session: session.id.uuidString, generation: 1, bot: session.identity.bot,
        appID: session.identity.appID ?? "", isActive: { [weak self] in self?.isCurrent == true },
        send: { [weak self] element in
            guard let self else { return false }
            return self.submit(XMPPMessage(from: element))
        })
    private lazy var privateStorage: MiniAppPrivateStorageService? = {
        guard storageAllowed, let appID = session.identity.appID,
              let scope = MiniAppPrivateStorage.Scope(bot: session.identity.bot, appID: appID) else { return nil }
        return MiniAppPrivateStorageService(scope: scope,
            isActive: { [weak self] in self?.isCurrent == true },
            send: { [weak self] iq in self?.submit(iq) == true })
    }()

    static func matches(identity: BotMiniAppSession.Identity, accountOwner: String,
                        accountCurrent: Bool, streamCurrent: Bool) -> Bool {
        identity.owner == accountOwner && identity.appID != nil &&
            identity.bot != identity.owner && accountCurrent && streamCurrent
    }

    static func shouldInvalidate(state: BotMiniAppSession.State, accountCurrent: Bool,
                                 documentCurrent: Bool) -> Bool {
        guard accountCurrent else { return true }
        switch state {
        case .awaitingDocument, .loading: return false
        case .displayed: return !documentCurrent
        case .suspended, .closed: return true
        }
    }

    init?(account: Account, session: BotMiniAppSession, storageAllowed: Bool,
          currentDocument: @escaping () -> Bool) {
        let stream = account.xmppStream
        guard Self.matches(identity: session.identity, accountOwner: account.jid,
                           accountCurrent: AccountManager.shared.find(for: account.jid) === account,
                           streamCurrent: stream.isAuthenticated),
              let generation = account.archiveEngineConnectionGeneration(for: stream) else { return nil }
        self.account = account
        self.stream = stream
        self.session = session
        self.generation = generation
        self.currentDocument = currentDocument
        self.storageAllowed = storageAllowed
        super.init()
        stream.addDelegate(self, delegateQueue: .main)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if Self.shouldInvalidate(state: self.session.state, accountCurrent: self.accountIsCurrent,
                                     documentCurrent: self.currentDocument()) {
                self.invalidate()
                return
            }
            self.privateStorage?.expire(now: ProcessInfo.processInfo.systemUptime)
        }
    }

    private var accountIsCurrent: Bool {
        guard active, let account, let stream else { return false }
        return Self.matches(identity: session.identity, accountOwner: account.jid,
                            accountCurrent: AccountManager.shared.find(for: account.jid) === account,
                            streamCurrent: account.xmppStream === stream && stream.isAuthenticated &&
                                account.archiveEngineConnectionGeneration(for: stream) == generation)
    }

    var isCurrent: Bool {
        accountIsCurrent && currentDocument()
    }

    func sendData(id: String, value: Any, close: Bool) -> MiniAppSendDataService.Result? {
        submission.submit(id: id, data: value, close: close, now: ProcessInfo.processInfo.systemUptime)
    }

    func storage(type: String, id: String, key: String, value: Any?,
                 completion: @escaping (MiniAppPrivateStorageService.Result) -> Void) {
        guard let service = privateStorage else { completion(.failure); return }
        let operation: MiniAppPrivateStorage.Operation
        switch type {
        case "xabber:storage:get": operation = .get
        case "xabber:storage:remove": operation = .remove
        case "xabber:storage:set":
            guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]),
                  let json = String(data: data, encoding: .utf8) else { completion(.failure); return }
            operation = .set(json)
        default: completion(.failure); return
        }
        if !service.begin(id: id, key: key, operation: operation,
                          now: ProcessInfo.processInfo.systemUptime, completion: completion) {
            completion(.failure)
        }
    }

    private func submit(_ stanza: XMPPElement) -> Bool {
        guard isCurrent, let account, let stream,
              account.preparePrimaryStreamStanzaForSend(stanza, replayPolicy: .notReplayable,
                                                        allowStartupDeferral: false),
              isCurrent else { return false }
        stream.send(stanza)
        return true
    }

    func xmppStream(_ sender: XMPPStream, didReceive iq: XMPPIQ) -> Bool {
        guard sender === stream, isCurrent, let account else { return false }
        if let from = iq.from {
            guard from.bare == account.jid || from.bare == XMPPJID(string: account.jid)?.domain else { return false }
        }
        return privateStorage?.receive(iq, now: ProcessInfo.processInfo.systemUptime) == true
    }

    func invalidate() {
        guard active else { return }
        active = false
        timer?.invalidate()
        timer = nil
        privateStorage?.invalidate()
        stream?.removeDelegate(self)
    }

    deinit {
        timer?.invalidate()
        stream?.removeDelegate(self)
    }
}
