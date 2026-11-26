//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import Foundation
import UIKit
import RealmSwift
import CocoaLumberjack
import YubiKit
import XMPPFramework

/// Serializes leaving the list against admission of a transient launch send.
final class BotMiniAppListLaunchTracker {
    private struct Entry {
        var sendStarted: Bool
        let cancel: (Bool) -> Void
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    func register(_ id: UUID, cancel: @escaping (Bool) -> Void) {
        lock.lock()
        entries[id] = Entry(sendStarted: false, cancel: cancel)
        lock.unlock()
    }

    func beginSend(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard entries[id] != nil else { return false }
        entries[id]?.sendStarted = true
        return true
    }

    func finish(_ id: UUID) {
        lock.lock()
        entries.removeValue(forKey: id)
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        let pending = Array(entries.values)
        entries.removeAll()
        lock.unlock()
        pending.forEach { $0.cancel($0.sendStarted) }
    }

    deinit {
        cancelAll()
    }
}

extension LastChatsViewController {

    /// Opens the bot's published mini app without creating a chat message.
    func openBotMiniApp(owner: String, jid: String, displayName: String? = nil) {
        guard Thread.isMainThread, isAppeared,
              let peer = XMPPJID(string: jid)?.bare, peer == jid, peer != owner,
              XMPPJID(string: peer)?.isServer == false,
              let account = AccountManager.shared.find(for: owner),
              let scene = viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive,
              let realm = try? WRealm.safe(),
              realm.object(ofType: BlockStorageItem.self, forPrimaryKey: [peer, owner].prp()) == nil,
              let node = BotCommandsProjection.firstWebAppNode(
                snapshot: BotCatalogStore(owner: owner).snapshot(jid: peer, realm: realm)) else { return }

        let sceneID = scene.session.persistentIdentifier
        if let coordinator = (scene.delegate as? SceneDelegate)?.rootCoordinator,
           coordinator.minimizedBotApp?.resumeForComposer(appID: node, owner: owner, bot: peer,
                                                          sceneID: sceneID) == true {
            return
        }

        let lease = botMiniAppScopeLease
        let leaseToken = lease.watch(scene)
        let uiIsCurrent: () -> Bool = { [weak self, weak account, weak scene] in
            guard let self, let account, let scene, Thread.isMainThread,
                  lease.isCurrent(leaseToken), self.isAppeared,
                  self.viewIfLoaded?.window?.windowScene === scene,
                  scene.activationState == .foregroundActive,
                  AccountManager.shared.find(for: owner) === account,
                  let realm = try? WRealm.safe(),
                  realm.object(ofType: BlockStorageItem.self, forPrimaryKey: [peer, owner].prp()) == nil else {
                return false
            }
            return BotCommandsProjection.firstWebAppNode(
                snapshot: BotCatalogStore(owner: owner).snapshot(jid: peer, realm: realm)) == node
        }

        let stream = account.xmppStream
        guard BotWebAppLaunch.runtimeEnabled, stream.isAuthenticated,
              account.sendReadiness.snapshot.canFlushApplicationStanzas,
              let generation = account.archiveEngineConnectionGeneration(for: stream) else {
            showBotMiniAppLaunchFailure()
            return
        }
        let scope = BotWebAppLaunchFlights.Scope(owner: owner, bot: peer)
        guard !account.botWebAppLaunches.hasPending(scope: scope) else {
            showBotMiniAppLaunchFailure()
            return
        }
        let tracker = botMiniAppLaunchTracker
        var attemptID: UUID?
        guard let attempt = account.botWebAppLaunches.begin(
            scope: scope, stream: generation, scene: sceneID, appID: node,
            isCurrent: { [weak account, weak stream] in
                guard let account, let stream, account.xmppStream === stream,
                      stream.isAuthenticated, account.sendReadiness.snapshot.canFlushApplicationStanzas,
                      account.archiveEngineConnectionGeneration(for: stream) == generation else { return false }
                return uiIsCurrent()
            },
            onFailure: { [weak self] _ in
                if let attemptID { tracker.finish(attemptID) }
                self?.showBotMiniAppLaunchFailure()
            },
            deliver: { [weak self, weak account] descriptor, requiresConfirmation in
                if let attemptID { tracker.finish(attemptID) }
                guard let self, let account else { return }
                BotMiniAppPresenter.present(descriptor, from: self as UIViewController, account: account,
                    owner: owner, bot: peer, sceneID: sceneID, appID: descriptor.trustedAppID,
                    requiresConfirmation: requiresConfirmation, displayName: displayName,
                    isCurrent: uiIsCurrent) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .presented:
                            break
                        case .unavailable:
                            guard uiIsCurrent() else { return }
                            self.showBotMiniAppLaunchFailure()
                        case .unsupportedMethod:
                            guard uiIsCurrent(), self.presentedViewController == nil else { return }
                            let alert = UIAlertController(title: nil, message: descriptor.fallback, preferredStyle: .alert)
                            alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
                            self.present(alert, animated: true)
                        }
                    }
            }) else {
            showBotMiniAppLaunchFailure()
            return
        }
        attemptID = attempt.id
        tracker.register(attempt.id) { [weak account] uncertain in
            guard let account else { return }
            if uncertain {
                account.botWebAppLaunches.cancelUncertain(attempt)
            } else {
                account.botWebAppLaunches.cancelUnsent(attempt)
            }
        }
        account.action { [weak account] user, stream in
            guard tracker.beginSend(attempt.id) else { return }
            let senderIsCurrent: () -> Bool = { [weak account, weak stream] in
                guard let account, let stream, user === account,
                      lease.isCurrent(leaseToken), AccountManager.shared.find(for: owner) === account,
                      user.presences.canPersistBotCatalog, let realm = try? WRealm.safe() else { return false }
                realm.refresh()
                guard realm.object(ofType: BlockStorageItem.self, forPrimaryKey: [peer, owner].prp()) == nil,
                      BotCommandsProjection.firstWebAppNode(
                        snapshot: BotCatalogStore(owner: owner).snapshot(jid: peer, realm: realm)) == node else { return false }
                return BotStartConnectionPolicy.isCurrent(expected: attempt.stream,
                    actual: user.archiveEngineConnectionGeneration(for: stream),
                    sameStream: stream === user.xmppStream, authenticated: stream.isAuthenticated) &&
                    user.sendReadiness.snapshot.canFlushApplicationStanzas
            }
            let failed: (Bool) -> Void = { [weak self, weak account] uncertain in
                tracker.finish(attempt.id)
                guard let account else { return }
                let canceled = uncertain ? account.botWebAppLaunches.cancelUncertain(attempt)
                                         : account.botWebAppLaunches.cancelUnsent(attempt)
                guard canceled else { return }
                DispatchQueue.main.async {
                    guard let self, uiIsCurrent() else { return }
                    self.showBotMiniAppLaunchFailure()
                }
            }
            guard user.sendBotWebAppWithoutQueue(peer: peer, node: node,
                                                 isCurrent: senderIsCurrent, onFailure: failed) != nil else {
                failed(false)
                return
            }
        }
    }

    private func showBotMiniAppLaunchFailure() {
        let message = L10n.text("chat_attachment_status_send_failed_title", fallback: "Send failed")
        view.makeToast(message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }


    internal final func showRegisterYubikeyDialog() {
        if SignatureManager.shared.certificate != nil {
            let vc = YubikeySetupViewController()
            vc.isFromOnboarding = false
            vc.isModal = true
            vc.owner = AccountManager.shared.users.first?.jid ?? ""
            self.navigationController?.pushViewController(vc, animated: true)
        } else {
            SignatureManager.shared.delegate = self
            FeedbackManager.shared.tap()
            if #available(iOS 13.0, *) {
                if YubiKitDeviceCapabilities.supportsISO7816NFCTags {
                    YubiKitExternalLocalization.nfcScanAlertMessage = L10n.text("last_calls__nfc_scan_alert_message__register_yubikey_for_account", fallback: "Register Yubikey for account")
                    YubiKitManager.shared.startNFCConnection()
                    YubiKitManager.shared.delegate = SignatureManager.shared
                    SignatureManager.shared.currentAction = .certificate
                }
            }
        }
    }

    @objc
    internal func onRegisterYubikey() {
        showRegisterYubikeyDialog()
    }

    @objc
    internal func onReadAllMessages(_ sender: UIButton) {
        do {
            let realm = try  WRealm.safe()
            let collection = realm
                .objects(LastChatsStorageItem.self)
                .filter("isArchived == false AND unread > 0 AND owner IN %@", Array(self.enabledAccounts.value))
                .sorted(byKeyPath: "messageDate", ascending: false)

            let unreadLastChatsArray = collection.toArray()
            self.enabledAccounts.value.forEach {
                AccountManager.shared.find(for: $0)?.unsafeAction({ user, stream in
                    user.messages.readAllMessages()
                })
            }
            self.canUpdateDataset = true
            self.runDatasetUpdateTask()
        } catch {
            DDLogDebug("LastChatsViewController: \(#function). \(error.localizedDescription)")
        }
        self.filter.accept(.chats)
//        DispatchQueue.main.async {
//
//            getAppTabBar()?.tabBar.items?.first?.image = imageLiteral( "chat-outline")
//            getAppTabBar()?.tabBar.items?.first?.selectedImage = imageLiteral( "chat-outline")
//            getAppTabBar()?.tabBar.items?.first?.title = "Chats".localizeString(id: "toolbar__menu_item__chats", arguments: [])
//        }
    }

    internal final func pinChat(jid: String, owner: String, conversationType: ClientSynchronizationManager.ConversationType) {

        func fallback() {
            DispatchQueue.main.async {
                self.view.makeToast(L10n.format(
                    "server_doesnt_support_pinned_chats",
                    fallback: "Your server doesn`t support pinned chats. Please use %1$@ server.",
                    arguments: [CommonConfigManager.shared.config.app_name]
                ))
            }
        }
//        XMPPUIActionManager.shared.performRequest(owner: owner) { stream, session in
//            if !(session.sync?.pinChat(stream, jid: jid, conversationType: conversationType) ?? false) {
//                fallback()
//            }
//        } fail: {
            AccountManager.shared.find(for: owner)?.action({ user, stream in
                if !user.syncManager.pinChat(stream, jid: jid, conversationType: conversationType) {
                    fallback()
                }
            })
//        }
    }

    internal func onCall(jid: String, owner: String) {
        VoIPManager.shared.startCall(owner: owner, jid: jid)
    }

    internal func onBlock(jid: String, owner: String, displayName: String) {
        YesNoPresenter().present(
            in: self,
            style: .actionSheet,
            title: "Block contact".localizeString(id: "contact_block", arguments: []),
            message: "Do you really want to block contact \(displayName)?"
                .localizeString(id: "contact_block_confirmation", arguments: [displayName]),
            yesText: "Block".localizeString(id: "block", arguments: []),
            dangerYes: true,
            noText: "Cancel".localizeString(id: "cancel", arguments: []),
            animated: true) { value in
                guard value else { return }
                AccountManager.shared.find(for: owner)?.action { user, stream in
                    user.blocked.blockContact(stream, jid: jid)
                }
            }
    }

    internal func onGroupchatInfo(_ jid: String, owner: String) {
        XMPPUIActionManager.shared.open(owner: owner)
        let vc = GroupchatInfoViewController()
        vc.owner = owner
        vc.jid = jid
        self.navigationController?.pushViewController(vc, animated: true)
    }

    internal func onContactInfo(_ jid: String, owner: String) {
        XMPPUIActionManager.shared.open(owner: owner)
        let vc = ContactInfoViewController()
        vc.owner = owner
        vc.jid = jid
        self.navigationController?.pushViewController(vc, animated: true)
    }

    internal func onArchive(_ jid: String, owner: String, conversationType: ClientSynchronizationManager.ConversationType, reverse: Bool) {
        do {
            let realm = try  WRealm.safe()
            guard let instance = realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: jid,
                        owner: owner,
                        conversationType: conversationType)
            ) else {
                return
            }
            let value = instance.isArchived
            try realm.write {
                instance.isArchived = !reverse
            }
            let conversationType = instance.conversationType
            self.canUpdateDataset = true
            self.runDatasetUpdateTask()
//            XMPPUIActionManager.shared.open(owner: owner)
//            XMPPUIActionManager.shared.performRequest(owner: owner) { stream, session in
//                _ = session.sync?.update(stream, jid: jid, conversationType: conversationType, status: value ? .active : .archived)
//            } fail: {
                AccountManager.shared.find(for: owner)?.action({ user, stream in
                    _ = user.syncManager.update(stream, jid: jid, conversationType: conversationType, status: value ? .active : .archived)
                })
//            }

        } catch {
            DDLogDebug("cant change archive state for \(jid)")
        }
    }

    internal func onDelete(_ jid: String, owner: String, conversationType: ClientSynchronizationManager.ConversationType, displayName: String) {

        YesNoPresenter().present(
            in: self,
            style: .actionSheet,
            title: L10n.text("delete_chat", fallback: "Delete chat"),
            message: L10n.text("last_chats__delete__all_messages_will_be_deleted", fallback: "All messages will be deleted"),
            yesText: L10n.text("common__action__delete", fallback: "Delete"),
            dangerYes: true,
            noText: L10n.text("common__action__cancel", fallback: "Cancel"),
            animated: true) { value in
                if value {
//                    XMPPUIActionManager.shared.performRequest(owner: owner) { stream, user in
//                        _ = user.sync?.update(
//                            stream,
//                            jid: jid,
//                            conversationType: conversationType,
//                            status: .deleted
//                        )
//                        user.retract?.deleteAllMessages(
//                            stream,
//                            jid: jid,
//                            conversationType: conversationType,
//                            callback: nil
//                        )
//                    } fail: {
                        AccountManager.shared.find(for: owner)?.action({ user, stream in
                            _ = user.syncManager.update(
                                stream,
                                jid: jid,
                                conversationType: conversationType,
                                status: .deleted
                            )
                            user.msgDeleteManager.deleteAllMessages(
                                stream,
                                jid: jid,
                                conversationType: conversationType,
                                callback: nil
                            )
                        })
//                    }
                    do {
                        let realm = try  WRealm.safe()

                        if let instance = realm.object(
                            ofType: LastChatsStorageItem.self,
                            forPrimaryKey: LastChatsStorageItem.genPrimary(
                                jid: jid,
                                owner: owner,
                                conversationType: conversationType
                            )
                        ) {

                            try realm.write {
                                realm.delete(instance)
                            }

                            if conversationType == .saved {
                                try AccountManager.shared.find(for: owner)?.favorites.createLastChatsStorageItem()
                            }
                        }

                        self.canUpdateDataset = true
                        self.runDatasetUpdateTask()
                    } catch {
                        DDLogDebug("ClientSynchronizationManager: \(#function). \(error.localizedDescription)")
                    }

                }
            }
    }

    internal func onChangeNotifications(jid: String, owner: String, isMuted: Bool, conversationType: ClientSynchronizationManager.ConversationType) {
        XMPPUIActionManager.shared.open(owner: owner)
        if isMuted {
//            XMPPUIActionManager.shared.performRequest(owner: owner) { stream, session in
//                _ = session.sync?.update(stream, jid: jid, conversationType: conversationType, mute: nil)
//            } fail: {
                AccountManager.shared.find(for: owner)?.action({ user, stream in
                    _ = user.syncManager.update(stream, jid: jid, conversationType: conversationType, mute: nil)
                })
//            }
        } else {
            let muteItems: [ActionSheetPresenter.Item] = [
                ActionSheetPresenter.Item(destructive: false, title: "Mute for 15 minutes"
                                            .localizeString(id: "mute_15_min", arguments: []),
                                          value: "mute_15_min"),
                ActionSheetPresenter.Item(destructive: false, title: "Mute for 1 hour"
                                            .localizeString(id: "mute_1_hour", arguments: []),
                                          value: "mute_1_hour"),
                ActionSheetPresenter.Item(destructive: false, title: "Mute for 2 hours"
                                            .localizeString(id: "mute_2_hours", arguments: []),
                                          value: "mute_2_hours"),
                ActionSheetPresenter.Item(destructive: false, title: "Mute for 1 day"
                                            .localizeString(id: "mute_1_day", arguments: []),
                                          value: "mute_1_day"),
                ActionSheetPresenter.Item(destructive: false, title: "Mute forever"
                                            .localizeString(id: "mute_forever", arguments: []),
                                          value: "mute_forever"),
            ]
            ActionSheetPresenter().present(
                in: self,
                title: nil,
                message: nil,
                cancel: "Cancel".localizeString(id: "cancel", arguments: []),
                values: muteItems,
                animated: true
            ) { value in
                var expiredAt: Double? = nil
                switch value {
                case "mute_15_min": expiredAt = 15 * 60
                case "mute_1_hour": expiredAt = 60 * 60
                case "mute_2_hours": expiredAt = 2 * 60 * 60
                case "mute_1_day": expiredAt = 24 * 60 * 60
                case "mute_forever": expiredAt = 0
                default: break
                }
//                XMPPUIActionManager.shared.performRequest(owner: owner) { stream, session in
//                    _ = session.sync?.update(stream, jid: jid, conversationType: conversationType, mute: expiredAt)
//                } fail: {
                    AccountManager.shared.find(for: owner)?.action({ user, stream in
                        _ = user.syncManager.update(stream, jid: jid, conversationType: conversationType, mute: expiredAt)
                    })
//                }
            }
        }
    }

}
