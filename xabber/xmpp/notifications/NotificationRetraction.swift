import Foundation
import RealmSwift
import XMPPFramework

/// A personal archive receipt, never the ID of the referenced group message.
struct NotificationRetraction: Hashable {
    static let metadataKey = "xenArchiveStanzaID"

    let service: String
    let target: RewriteV3.Target

    init(service: String, target: RewriteV3.Target) {
        self.service = service
        self.target = target
    }

    init?(_ key: NotificationSelectionKey, in realm: Realm) {
        guard let service = key.service, !service.isEmpty, service != key.owner,
              XMPPJID(string: service)?.bare == service,
              let item = key.visibleRow(in: realm), item.isMentionNotification,
              let metadata = item.metadata, metadata["xenService"] as? String == service,
              let id = metadata[Self.metadataKey] as? String, !id.isEmpty,
              id.utf8.elementsEqual(item.stanzaId.utf8),
              realm.objects(NotificationStorageItem.self)
                .filter("owner == %@ AND stanzaId == %@", key.owner, id).count == 1 else { return nil }
        self.init(service: service, target: .init(id: id, by: key.owner))
    }

    var payload: DDXMLElement {
        RewriteV3.retractMessage(conversation: service, target: target, origin: nil, symmetric: false)
    }

    /// The caller has already authenticated the headline and bound it to
    /// the owner's archive. The receipt and tombstone commit together.
    func apply(in realm: Realm) {
        let rows = realm.objects(NotificationStorageItem.self)
            .filter("owner == %@ AND stanzaId == %@", target.by, target.id)
        guard rows.count == 1, let row = rows.first, row.isMentionNotification,
              let metadata = row.metadata, metadata["xenService"] as? String == service,
              let id = metadata[Self.metadataKey] as? String, id.utf8.elementsEqual(target.id.utf8) else { return }
        let group = row.sourceChatJid
        MentionNotificationCopies.shared.remove(primary: row.primary)
        realm.delete(row)
        if let group {
            MentionNotificationSync.refreshLastChatMentionIds(owner: target.by, groupchatJids: [group], in: realm)
        }
    }

    func send(for key: NotificationSelectionKey, completion: @escaping (Bool) -> Void) {
        guard let account = AccountManager.shared.find(for: key.owner) else { completion(false); return }
        account.action { user, stream in
            guard let realm = try? WRealm.safe(),
                  realm.object(ofType: AccountStorageItem.self, forPrimaryKey: key.owner)?.enabled == true,
                  user.notifications.node == service, user.sendReadiness.snapshot.canFlushApplicationStanzas,
                  user.jid == key.owner, user.msgDeleteManager.isAvailable else { completion(false); return }
            if MessageDeleteManager.hasRetraction(conversation: service, target: target, in: realm) {
                completion(true)
                return
            }
            guard NotificationRetraction(key, in: realm) == self else { completion(false); return }
            NotificationRetractionRequests.shared.submit(self, send: { reply in
                user.msgDeleteManager.retractNotification(self, stream: stream, completion: reply)
            }, completion: completion)
        }
    }
}

/// A result IQ only acknowledges the request. Wait for a committed archive
/// correction, including when it precedes the IQ or arrives during replay.
final class NotificationRetractionRequests {
    static let shared = NotificationRetractionRequests(timeout: 35)
    private struct Pending {
        let id = UUID()
        var waiters: [(Bool) -> Void]
    }
    private let lock = NSLock()
    private var pending = [NotificationRetraction: Pending]()
    private let timeout: TimeInterval

    init(timeout: TimeInterval) { self.timeout = timeout }

    func submit(_ operation: NotificationRetraction, send: (@escaping (Bool) -> Void) -> Void,
                completion: @escaping (Bool) -> Void) {
        lock.lock()
        if pending[operation] != nil {
            pending[operation]?.waiters.append(completion)
            lock.unlock()
            return
        }
        let job = Pending(waiters: [completion])
        pending[operation] = job
        lock.unlock()
        let id = job.id
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(operation, failedRequest: id)
        }
        send { [weak self] accepted in
            if !accepted { self?.finish(operation, failedRequest: id) }
        }
    }

    func committed(_ operation: NotificationRetraction) {
        finish(operation, failedRequest: nil)
    }

    private func finish(_ operation: NotificationRetraction, failedRequest: UUID?) {
        lock.lock()
        guard let job = pending[operation], failedRequest == nil || job.id == failedRequest else {
            lock.unlock()
            return
        }
        pending.removeValue(forKey: operation)
        lock.unlock()
        job.waiters.forEach { $0(failedRequest == nil) }
    }
}
