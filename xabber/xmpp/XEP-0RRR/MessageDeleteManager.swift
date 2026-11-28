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
import XMPPFramework
import RealmSwift
import CryptoSwift

class MessageDeleteManager: AbstractXMPPManager {
    internal var omemo2OptOutStorage: XabberOMEMO2Storage?
    internal func outgoingIQWasBlocked(_ iq: XMPPIQ) {
        guard let id = iq.elementID,
              !SCEReceivePolicy.children(of: iq, named: "replace", xmlns: Self.namespace).isEmpty else { return }
        queryIds.remove(id)
    }
    
    internal class Item: Hashable {
        
        static func == (lhs: Item, rhs: Item) -> Bool {
            return lhs.messageId == rhs.messageId && lhs.iqId == rhs.iqId
        }
        
        enum Kind {
            case retract
            case rewrite
        }
        
        var messagePrimary: String
        var kind: Kind
        var messageId: String
        var iqId: String
        let callback: ((String?, Bool) -> Void)?
        
        init(_ messagePrimary: String, kind: Kind, messageId: String, iqId: String, callback: ((String?, Bool) -> Void)?) {
            self.messagePrimary = messagePrimary
            self.kind = kind
            self.messageId = messageId
            self.iqId = iqId
            self.callback = callback
        }
        
        func hash(into hasher: inout Hasher) {
            hasher.combine(messageId)
            hasher.combine(iqId)
        }
    }
    
    open var isAvailable: Bool = false
    open var version: String = ""
    
    internal var isEnabled: Bool = false
    internal var itemsQuery: SynchronizedArray<Item> = SynchronizedArray<Item>()
    internal var queuedMessageManagerResolver: (String) -> MessageManager? = {
        AccountManager.shared.find(for: $0)?.messages
    }
    
    override func namespaces() -> [String] {
        return [getPrimaryNamespace()]
    }
    
    static public let namespace = "https://xabber.com/protocol/rewrite"
    
    override func getPrimaryNamespace() -> String {
        return MessageDeleteManager.namespace
    }
    
    static public func availability(_ owner: String) -> Bool {
        guard let node = SettingManager
            .shared
            .getKey(for: owner, scope: SettingManager.KeyScope.messageDeleteRewrite, key: "node"),
            node == MessageDeleteManager.namespace else {
                return false
        }
        return true
    }
    
    open func checkAvailability() {
        isAvailable = MessageDeleteManager.availability(owner)
    }
    
    internal func updateVersion(_ version: String) {
        self.version = version
        SettingManager.shared.saveItem(for: owner, scope: .messageDeleteRewrite, key: "version", value: version)
    }
    
    override init(withOwner owner: String) {
        super.init(withOwner: owner)
        checkAvailability()
        version = SettingManager.shared.getKey(for: owner, scope: .messageDeleteRewrite, key: "version") ?? ""
        if version.isEmpty {
            SettingManager.shared.saveItem(for: owner, scope: .messageDeleteRewrite, key: "version", value: "")
        }
    }
    
    func read(headline message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext,
              authenticatedSender: OMEMOAuthenticatedSender? = nil) -> Bool {
        switch true {
        case readRetractAllNotify(message): return true
        case readRetractUserNotify(message): return true
        case readRetractMessageNotify(message): return true
        case readRewriteNotify(message, encryption: encryption, authenticatedSender: authenticatedSender): return true
        default: return false
        }
    }

    private func notificationConversationType(
        rawValue: String
    ) -> ClientSynchronizationManager.ConversationType? {
        // Rewrite notifications in the deployed protocol still use the
        // compact `regular` alias, while Realm stores the canonical namespace.
        if rawValue == "regular" {
            return .regular
        }
        return ClientSynchronizationManager.ConversationType(rawValue: rawValue)
            ?? ClientSynchronizationManager.ConversationType(
                rawValue: CommonConfigManager.shared.config.locked_conversation_type
            )
    }

    /// Release the START admission only when a trusted full-history retract
    /// actually removes the acknowledged message to which the receipt refers.
    /// A missing row or a still-queued send cannot establish that it is safe
    /// to admit another START.
    private func reconcileBotStartAfterRetractAll(
        _ message: XMPPMessage,
        conversation: String,
        rawType: String,
        version: String,
        messages: Results<MessageStorageItem>,
        chat: LastChatsStorageItem?,
        in realm: Realm
    ) {
        guard realm.isInWriteTransaction,
              rawType == "regular" || rawType == ClientSynchronizationManager.ConversationType.regular.rawValue,
              !version.isEmpty,
              message.type == "headline",
              let ownerJID = XMPPJID(string: owner), ownerJID.bare == owner,
              let from = message.from, let to = message.to,
              (from.full == ownerJID.bare || from.full == ownerJID.domain),
              to.bare == ownerJID.bare,
              XMPPJID(string: conversation)?.bare == conversation,
              let receipt = realm.object(ofType: BotStartReceipt.self, forPrimaryKey: [conversation, owner].prp()),
              receipt.owner == owner, receipt.jid == conversation, !receipt.messageID.isEmpty,
              let start = messages.first(where: {
                  $0.messageId == receipt.messageID && $0.outgoing && $0.body == BotStartReceipt.commandText &&
                  $0.references.isEmpty && $0.inlineForwards.isEmpty && $0.displayAs == .text
              }),
              !start.archivedId.isEmpty,
              [.sended, .deliver, .read].contains(start.state),
              realm.objects(OutgoingMessageQueueItem.self).filter(
                  "owner == %@ AND conversationJid == %@ AND conversationType_ == %@ AND (originId == %@ OR messagePrimary == %@)",
                  owner, conversation, ClientSynchronizationManager.ConversationType.regular.rawValue,
                  receipt.messageID, start.primary
              ).isEmpty else { return }

        if let chat, !chat.isInvalidated {
            let lastMessageID = chat.lastMessageId
            if !lastMessageID.isEmpty && messages.contains(where: {
                $0.messageId == lastMessageID || $0.archivedId == lastMessageID || $0.mamArchiveId == lastMessageID
            }) {
                chat.lastMessageId = ""
            }
            if let lastArchiveID = chat.syncSnapshotLastArchiveId, !lastArchiveID.isEmpty,
               messages.contains(where: { $0.archivedId == lastArchiveID || $0.mamArchiveId == lastArchiveID }) {
                chat.syncSnapshotLastArchiveId = nil
            }
        }
        // Preserve the durable subscription request and its session.
        receipt.messageID = ""
    }
    
    internal func readRetractAllNotify(_ message: XMPPMessage) -> Bool {
        guard let retract = SCEReceivePolicy.children(of: message, named: "retract-all", xmlns: [getPrimaryNamespace(), "notify"].joined(separator: "#")).first,
              let jid = retract.attributeStringValue(forName: "conversation"),
              let conversationTypeRaw = retract.attributeStringValue(forName: "type"),
              let conversationType = notificationConversationType(
                  rawValue: conversationTypeRaw
              ),
              let version = retract.attributeStringValue(forName: "version") else {
                return false
        }
        let storedConversationTypeRaw = conversationType.rawValue
        updateVersion(version)
        do {
            let realm = try  WRealm.safe()
            let messages = realm
                .objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND opponent == %@ AND conversationType_ == %@",
                    owner,
                    jid,
                    storedConversationTypeRaw
                )
            let instance = realm
                .object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(
                        jid: jid,
                        owner: self.owner,
                        conversationType: conversationType
                    )
                )
            let references = realm
                .objects(MessageReferenceStorageItem.self)
                .filter(
                    "owner == %@ AND jid == %@ AND conversationType_ == %@",
                    owner,
                    jid,
                    storedConversationTypeRaw
                )
            if messages.isEmpty { return false }
            try realm.write {
                self.reconcileBotStartAfterRetractAll(
                    message,
                    conversation: jid,
                    rawType: conversationTypeRaw,
                    version: version,
                    messages: messages,
                    chat: instance,
                    in: realm
                )
                if !(instance?.isInvalidated ?? true) {
                    if let instance {
                        messages.forEach {
                            LastChatUnreadCounter.removeUnreadContribution(for: $0, from: instance)
                        }
                    }
                    instance?.lastMessage = nil
                    instance?.retractVersion = version
//                    instance?.isSynced = false
                }
                realm.delete(messages)
                realm.delete(references)
            }
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). \(error.localizedDescription)")
        }
        return true
    }
    
    internal func readRetractUserNotify(_ message: XMPPMessage) -> Bool {
        guard let retract = SCEReceivePolicy.children(of: message, named: "retract-user", xmlns: [getPrimaryNamespace(), "notify"].joined(separator: "#")).first,
            retract.attributeStringValue(forName: "conversation") != nil,
            let version = retract.attributeStringValue(forName: "version") else {
                return false
        }
        
        updateVersion(version)
        return true
    }
    
    internal func readRetractMessageNotify(_ message: XMPPMessage) -> Bool {
        guard let retract = SCEReceivePolicy.children(of: message, named: "retract-message", xmlns: [getPrimaryNamespace(), "notify"].joined(separator: "#")).first,
              let conversation = retract.attributeStringValue(forName: "conversation"),
              let conversationTypeRaw = retract.attributeStringValue(forName: "type"),
              let conversationType = notificationConversationType(
                  rawValue: conversationTypeRaw
              ),
              let stanzaId = retract.attributeStringValue(forName: "id"),
              let version = retract.attributeStringValue(forName: "version") else {
                return false
        }
        let storedConversationTypeRaw = conversationType.rawValue
        do {
            let realm = try  WRealm.safe()
            let candidates = realm
                .objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND opponent == %@ AND archivedId == %@ AND conversationType_ == %@",
                    owner,
                    conversation,
                    stanzaId,
                    storedConversationTypeRaw
                )
            if let instance = candidates.first {
                let hasKeyboard = candidates.contains { candidate in
                    candidate.references.contains { $0.kind == .keyboard }
                }
                if hasKeyboard {
                    guard candidates.count == 1, conversationType == .regular,
                          let ownerJID = XMPPJID(string: owner),
                          let from = message.from, let to = message.to,
                          (from.full == ownerJID.bare || from.full == ownerJID.domain),
                          to.bare == ownerJID.bare,
                          XMPPJID(string: conversation)?.bare == conversation,
                          conversationTypeRaw == "regular" || conversationTypeRaw == conversationType.rawValue
                    else { return true }
                }
                try realm.write {
                    if hasKeyboard {
                        _ = BotReplyKeyboardBoundaryStore.markUnknown(
                            scope: .init(owner: owner, peer: conversation), in: realm
                        )
                    }
                    if let lastChat = realm.object(
                        ofType: LastChatsStorageItem.self,
                        forPrimaryKey: LastChatsStorageItem.genPrimary(
                            jid: conversation,
                            owner: self.owner,
                            conversationType: conversationType
                        )
                    ) {
                        LastChatUnreadCounter.removeUnreadContribution(for: instance, from: lastChat)
                        realm.delete(instance)
                        let lastMessage = realm
                            .objects(MessageStorageItem.self)
                            .filter(
                                "owner == %@ AND opponent == %@ AND isDeleted == false AND conversationType_ == %@",
                                self.owner,
                                conversation,
                                storedConversationTypeRaw
                            )
                            .sorted(byKeyPath: "date", ascending: false)
                            .first
                        lastChat.lastMessage = lastMessage
                        if let date = lastMessage?.date {
                            lastChat.messageDate = date
                        }
//                        lastChat.isSynced = false
                        lastChat.retractVersion = version
                    } else {
                        realm.delete(instance)
                    }
                }
                LastChats.updateErrorState(for: conversation, owner: self.owner, conversationType: conversationType)
            } else {
                if deferMutationUntilQueuedMessageIsPersisted(
                    stanzaId: stanzaId,
                    retry: { [weak self] in
                        _ = self?.readRetractMessageNotify(message)
                    }
                ) {
                    return true
                }
            }
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). \(error.localizedDescription)")
        }
        updateVersion(version)
        return true
    }
    
    internal func readRewriteNotify(_ message: XMPPMessage, encryption: MessageEncryptionProvenance = .plaintext,
                                    authenticatedSender: OMEMOAuthenticatedSender? = nil) -> Bool {
        let replacements = SCEReceivePolicy.children(of: message, named: "replace", xmlns: "https://xabber.com/protocol/rewrite#notify")
        guard replacements.count == 1 else { return false }
        let replace = replacements[0]
        let messages = SCEReceivePolicy.rewriteMessages(in: replace)
        guard messages.count == 1 else { return false }
        // KissXML's detached attribute copy drops the reserved xml prefix.
        // Capture language on the original tree before copying the message.
        let originalBodies = (messages[0].children?.compactMap { $0 as? DDXMLElement } ?? [])
            .filter { $0.localName == "body" &&
                ($0.uri == SCEReceivePolicy.client || $0.uri == messages[0].uri) }
        let originalBodyLanguages = originalBodies.map {
            ($0.attributeStringValue(forName: "xml:lang"),
             $0.attributeStringValue(forName: "lang"))
        }
        let originalReferences = SCEReceivePolicy.children(
            of: messages[0], named: "reference", xmlns: BotKeyboardParser.referencesNamespace
        )
        let originalReferenceLanguages = originalReferences.map {
            ($0.attributeStringValue(forName: "xml:lang"),
             $0.attributeStringValue(forName: "lang"))
        }
        let messageContainer = messages[0].copy() as! DDXMLElement
        // Ciphertext never grants permission to apply its plaintext siblings.
        // Only the receive pipeline can provide evidence for reconstructed edits.
        if SCEReceivePolicy.hasOMEMO2(messageContainer) {
            guard encryption.isAuthenticated else { return true }
            // Decrypt proves the inner content's sender. The owning server's
            // wrapper independently authorizes the archive mutation and cursor.
            guard message.from?.bare == owner, message.to?.bare == owner else { return true }
        } else {
            // The server's plaintext rewrite body is a codec field, qualified
            // by the embedded message namespace. Translate only that field
            // before the ordinary jabber:client content consumers run.
            if messageContainer.uri != SCEReceivePolicy.client {
                let bodies = SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: messageContainer.uri ?? "")
                for body in bodies {
                    let clientBody = DDXMLElement(name: "body", xmlns: SCEReceivePolicy.client)
                    for attribute in body.attributes ?? [] {
                        clientBody.addAttribute(attribute.copy() as! DDXMLNode)
                    }
                    clientBody.stringValue = body.stringValue
                    body.detach()
                    messageContainer.addChild(clientBody)
                }
            }
            guard !SCEReceivePolicy.children(of: messageContainer, named: "body", xmlns: SCEReceivePolicy.client).isEmpty ||
                  !SCEReceivePolicy.children(of: messageContainer, named: "reference", xmlns: "https://xabber.com/protocol/references").isEmpty ||
                  !SCEReceivePolicy.children(of: messageContainer, named: "reference", xmlns: "urn:xmpp:reference:0").isEmpty else { return true }
        }
        guard let version = replace.attributeStringValue(forName: "version"),
              let conversation = replace.attributeStringValue(forName: "conversation"),
              let conversationTypeRaw = replace.attributeStringValue(forName: "type"),
              let conversationType = notificationConversationType(
                  rawValue: conversationTypeRaw
              ),
              let stanzaId = replace.attributeStringValue(forName: "id"),
              let editDate = SCEReceivePolicy.children(of: messageContainer, named: "replaced", xmlns: MessageDeleteManager.namespace).first?.attributeStringValue(forName: "stamp")?.xmppDate else {
                return false
        }
        do {
            let realm = try  WRealm.safe()
            let candidates = realm
                .objects(MessageStorageItem.self)
                .filter("owner == %@ AND opponent == %@ AND archivedId == %@", owner, conversation, stanzaId)
            let sourceHasKeyboard = candidates.contains { row in
                row.references.contains { $0.kind == .keyboard }
            }
            let replacementHasKeyboard = SCEReceivePolicy.children(
                of: messageContainer, named: "reference",
                xmlns: BotKeyboardParser.referencesNamespace
            ).contains { reference in
                !SCEReceivePolicy.children(of: reference, named: "keyboard",
                                           xmlns: BotKeyboardParser.namespace).isEmpty
            }
            let hasKeyboard = sourceHasKeyboard || replacementHasKeyboard
            var instance = candidates.first
            if hasKeyboard {
                // This is an address and target check. The account stream
                // must independently authenticate the incoming notification.
                let strictType: ClientSynchronizationManager.ConversationType? = conversationTypeRaw == "regular"
                    ? .regular : ClientSynchronizationManager.ConversationType(rawValue: conversationTypeRaw)
                guard let ownerJID = XMPPJID(string: owner),
                      let from = message.from, let to = message.to,
                      (from.full == ownerJID.bare || from.full == ownerJID.domain),
                      to.bare == ownerJID.bare,
                      XMPPJID(string: conversation)?.bare == conversation,
                      let strictType, strictType == conversationType
                else { return true }
                let matching = candidates.filter("conversationType_ == %@", conversationType.rawValue)
                guard matching.count == 1, let target = matching.first else { return true }
                let expectedFrom = target.outgoing ? owner : conversation
                let expectedTo = target.outgoing ? conversation : owner
                if let innerFrom = messageContainer.attributeStringValue(forName: "from"),
                   XMPPJID(string: innerFrom)?.bare != expectedFrom { return true }
                if let innerTo = messageContainer.attributeStringValue(forName: "to"),
                   XMPPJID(string: innerTo)?.bare != expectedTo { return true }
                instance = target
            }
            if let instance {
                try realm.write {
                    if instance.isInvalidated { return }
                    // Keep expanded content QNames explicit while translating
                    // the server codec's message wrapper into a client source.
                    let normalized = DDXMLElement(name: "message", xmlns: SCEReceivePolicy.client)
                    SCEReceivePolicy.copyDeclaredNamespaces(from: messageContainer, to: normalized)
                    for attribute in messageContainer.attributes ?? [] {
                        normalized.addAttribute(attribute.copy() as! DDXMLNode)
                    }
                    for child in messageContainer.children ?? [] {
                        if let child = child as? DDXMLElement {
                            normalized.addChild(SCEReceivePolicy.canonicalElementCopy(child))
                        } else {
                            normalized.addChild(child.copy() as! DDXMLNode)
                        }
                    }
                    let normalizedBodies = SCEReceivePolicy.children(
                        of: normalized, named: "body", xmlns: SCEReceivePolicy.client
                    )
                    if normalizedBodies.count == originalBodyLanguages.count {
                        for (body, languages) in zip(normalizedBodies, originalBodyLanguages) {
                            guard let language = languages.0 else { continue }
                            body.removeAttribute(forName: "lang")
                            if let unqualified = languages.1 {
                                body.addAttribute(withName: "lang", stringValue: unqualified)
                            }
                            body.addAttribute(withName: "xml:lang", stringValue: language)
                        }
                    }
                    let normalizedReferences = SCEReceivePolicy.children(
                        of: normalized, named: "reference", xmlns: BotKeyboardParser.referencesNamespace
                    )
                    if normalizedReferences.count == originalReferenceLanguages.count {
                        for (reference, languages) in zip(normalizedReferences, originalReferenceLanguages) {
                            guard let language = languages.0 else { continue }
                            reference.removeAttribute(forName: "lang")
                            if let unqualified = languages.1 {
                                reference.addAttribute(withName: "lang", stringValue: unqualified)
                            }
                            reference.addAttribute(withName: "xml:lang", stringValue: language)
                        }
                    }
                    if normalized.attribute(forName: "to") == nil {
                        normalized.addAttribute(withName: "to", stringValue: instance.outgoing ? instance.opponent : owner)
                    }
                    if hasKeyboard && normalized.attribute(forName: "from") == nil {
                        normalized.addAttribute(withName: "from", stringValue: instance.outgoing ? owner : instance.opponent)
                    }
                    if hasKeyboard && conversationType == .regular &&
                        normalized.attribute(forName: "type") == nil {
                        normalized.addAttribute(withName: "type", stringValue: "chat")
                    }
                    if normalized.attribute(forName: "id") == nil, instance.messageId.isNotEmpty {
                        normalized.addAttribute(withName: "id", stringValue: instance.messageId)
                    }
                    let pendingMediaAttachments = instance.editMessage(
                        XMPPMessage(from: normalized),
                        editDate: editDate
                    )
                    if hasKeyboard && conversationType == .regular {
                        _ = BotReplyKeyboardBoundaryStore.markUnknown(
                            scope: .init(owner: owner, peer: conversation), in: realm
                        )
                    }
                    instance.incomingEncryption = encryption
                    instance.applyIncomingSenderTrust(authenticatedSender, encryption: encryption)
                    instance.storeStanza(in: realm)
                    MessageStorageItem.persistPendingMediaAttachments(
                        pendingMediaAttachments,
                        forMessagePrimary: instance.primary,
                        in: realm
                    )
                    realm
                        .object(ofType: LastChatsStorageItem.self,
                                forPrimaryKey: LastChatsStorageItem.genPrimary(
                                    jid: conversation,
                                    owner: self.owner,
                                    conversationType: conversationType
                                )
                        )?
                        .retractVersion = version
                }
            } else {
                if deferMutationUntilQueuedMessageIsPersisted(
                    stanzaId: stanzaId,
                    retry: { [weak self] in
                        _ = self?.readRewriteNotify(message, encryption: encryption, authenticatedSender: authenticatedSender)
                    }
                ) {
                    return true
                }
            }
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). \(error.localizedDescription)")
        }
        updateVersion(version)
        return true
    }

    private func deferMutationUntilQueuedMessageIsPersisted(
        stanzaId: String,
        retry: @escaping () -> Void
    ) -> Bool {
        guard let messages = queuedMessageManagerResolver(owner),
              messages.messagesQueue.value.contains(where: {
                  getStanzaId($0.message, owner: self.owner) == stanzaId
              }) else {
            return false
        }
        messages.persistQueuedMessageForMutation(
            archivedId: stanzaId,
            completion: retry
        )
        return true
    }
    
    override func read(withIQ iq: XMPPIQ) -> Bool {
        switch true {
        case readEnabled(iq): return true
        case readError(iq): return true
        case readSuccess(iq): return true
        default: return false
        }
    }
    
    internal func readError(_ iq: XMPPIQ) -> Bool {
        guard let elementId = iq.elementID,
            queryIds.contains(elementId),
            let error = iq.element(forName: "error") else {
                return false
        }
        var deleteAnyway: Bool = false
        var errorMessage: String? = nil
        if error.element(forName: "not-allowed") != nil {
            errorMessage = "not allowed".localizeString(id: "not_allowed_error", arguments: [])
        }
        else if error.element(forName: "not-acceptable") != nil {
            errorMessage = "not acceptable".localizeString(id: "not_acceptable_error", arguments: [])
        }
        else if error.element(forName: "item-not-found") != nil {
            errorMessage = "message not found".localizeString(id: "message_not_found_error", arguments: [])
            deleteAnyway = true
        }
        if let errorText = error.element(forName: "text")?.stringValue {
            errorMessage = errorText
        }
        queryIds.remove(elementId)
        if let item = itemsQuery.first(where: { $0.iqId == elementId }) {
            if deleteAnyway {
                item.callback?(nil, true)
            } else {
                item.callback?(["Can`t delete message:".localizeString(id: "cant_delete_message_first_part", arguments: []), errorMessage ?? "unexpected error".localizeString(id: "unexpected_error", arguments: [])].joined(separator: " "), false)
            }
            if item.messagePrimary.isNotEmpty {
                do {
                    let realm = try  WRealm.safe()
                    if let instance = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: item.messagePrimary) {
                        let jid = instance.opponent
                        let conversationType = instance.conversationType
                        try realm.write {
                            if deleteAnyway {
                                realm.delete(instance)
                            } else {
                                instance.messageError = errorMessage
                                instance.isDeleted = false
                            }
                        }
                        LastChats.updateErrorState(for: jid, owner: self.owner, conversationType: conversationType)
                    }
                    
                } catch {
                    DDLogDebug("MessageDeleteManager: \(#function). \(error.localizedDescription)")
                }
            }
            itemsQuery.remove(item)
        }
        return true
    }
    
    private final func readEnabled(_ iq: XMPPIQ) -> Bool {
        guard let query = iq.element(forName: "query", xmlns: getPrimaryNamespace()),
              let version = query.attributeStringValue(forName: "version") else {
            return false
        }
        updateVersion(version)
        return true
    }
    
    internal func readSuccess(_ iq: XMPPIQ) -> Bool {
        guard let elementId = iq.elementID,
            queryIds.contains(elementId),
            iq.elements(forName: "error").isEmpty else {
                return false
        }
        queryIds.remove(elementId)
        if let item = itemsQuery.first(where: { $0.iqId == elementId }) {
            item.callback?(nil, true)
            itemsQuery.remove(item)
        }
        return true
    }

    private func savedConversationJid(for instance: MessageStorageItem, in realm: Realm) -> String {
        if let node = realm
            .object(
                ofType: XMPPFavoritesManagerStorageItem.self,
                forPrimaryKey: XMPPFavoritesManagerStorageItem.genPrimary(owner: owner)
            )?
            .node,
           node.isNotEmpty {
            return node
        }

        if let node = AccountManager.shared.find(for: owner)?.favorites.node,
           node.isNotEmpty {
            return node
        }

        return instance.opponent
    }
    
    open func deleteMessage(_ xmppStream: XMPPStream, primary: String, symmetric: Bool, callback: ((String?, Bool) -> Void)?) {
        
        do {
            let realm = try  WRealm.safe()
            if let instance = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary) {
                guard instance.archivedId.isNotEmpty else {
                    callback?("Can`t delete message: unexpected error".localizeString(id: "cant_delete_message_error", arguments: []), false)
                    return
                }

                let elementId = "RRR: \(NanoID.new(8))"
                
                let retract = DDXMLElement(name: "retract-message", xmlns: getPrimaryNamespace())
                retract.addAttribute(withName: "symmetric", boolValue: symmetric)
                retract.addAttribute(withName: "id", stringValue: instance.archivedId)
                retract.addAttribute(withName: "type", stringValue: instance.conversationType_)
                if instance.conversationType == .saved {
                    retract.addAttribute(withName: "conversation", stringValue: savedConversationJid(for: instance, in: realm))
                }
                xmppStream.send(XMPPIQ(iqType: .set, to: instance.conversationType == .group ? XMPPJID(string: instance.opponent) : nil, elementID: elementId, child: retract))
                
                queryIds.insert(elementId)
                itemsQuery.insert(Item(primary, kind: .retract, messageId: instance.archivedId, iqId: elementId, callback: callback))
            }
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). Cant get message for key \(primary). \(error.localizedDescription)")
        }
        
    }
    
    open func deleteAllMessages(_ xmppStream: XMPPStream, jid: String, conversationType: ClientSynchronizationManager.ConversationType, callback: ((String?, Bool) -> Void)?) {
        let retract = DDXMLElement(name: "retract-all", xmlns: getPrimaryNamespace())
        retract.addAttribute(withName: "conversation", stringValue: jid)
        retract.addAttribute(withName: "symmetric", boolValue: false)
        retract.addAttribute(withName: "type", stringValue: conversationType.rawValue)
        let elementId = "RRR: \(NanoID.new(8))"
        xmppStream.send(XMPPIQ(iqType: .set, to: nil, elementID: elementId, child: retract))
        queryIds.insert(elementId)
        itemsQuery.insert(Item("", kind: .retract, messageId: "", iqId: elementId, callback: callback))
        do {
            let realm = try WRealm.safe()
            try realm.write {
                let messages = realm
                    .objects(MessageStorageItem.self)
                    .filter("owner == %@ AND opponent == %@ AND conversationType_ == %@", owner, jid, conversationType.rawValue)
                let chat = realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: LastChatsStorageItem.genPrimary(jid: jid, owner: self.owner, conversationType: conversationType)
                )
                messages.forEach {
                    if let chat {
                        LastChatUnreadCounter.removeUnreadContribution(for: $0, from: chat)
                    }
                    $0.markDeleted()
                }
            }
            LastChats.updateErrorState(for: jid, owner: self.owner, conversationType: conversationType)
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). \(error.localizedDescription)")
        }
    }
    
    open func deleteMessageGroupchat(_ xmppStream: XMPPStream, chat: String, userId: String, callback: ((String?, Bool) -> Void)?) {
        let retract = DDXMLElement(name: "retract-user", xmlns: getPrimaryNamespace())
        retract.addAttribute(withName: "symmetric", stringValue: "true")
        retract.addAttribute(withName: "id", stringValue: userId)
        let elementId = "RRR: \(NanoID.new(8))"
        xmppStream.send(XMPPIQ(iqType: .set, to: XMPPJID(string: chat), elementID: elementId, child: retract))
        queryIds.insert(elementId)
        itemsQuery.insert(Item("", kind: .retract, messageId: "", iqId: elementId, callback: callback))
    }
    
    open func deleteMessageGroupchat(_ xmppStream: XMPPStream, chat: String, callback: ((String?, Bool) -> Void)?) {
        let retract = DDXMLElement(name: "retract-all", xmlns: getPrimaryNamespace())
        retract.addAttribute(withName: "symmetric", stringValue: "true")
        retract.addAttribute(withName: "conversation", stringValue: chat)
        let elementId = "RRR: \(NanoID.new(8))"
        xmppStream.send(XMPPIQ(iqType: .set, to: XMPPJID(string: chat), elementID: elementId, child: retract))
        queryIds.insert(elementId)
        itemsQuery.insert(Item("", kind: .retract, messageId: "", iqId: elementId, callback: callback))
    }
    
    open func editMessage(_ xmppStream: XMPPStream, primary: String, editedMessage: XMPPMessage, conversationType: ClientSynchronizationManager.ConversationType) {
        do {
            let realm = try  WRealm.safe()
            if let instance = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: primary) {
                guard instance.owner == owner, instance.archivedId.isNotEmpty else { return }
                guard OMEMO2OptOutPolicy.allowsMessage(owner: owner, jid: instance.opponent, storage: omemo2OptOutStorage) else { return }
                let replacement: XMPPMessage
                do {
                    replacement = try prepareEditedMessage(editedMessage, for: instance)
                } catch {
                    // A failed encrypted edit must never fall back to the draft's
                    // plaintext body or register an IQ that was not transmitted.
                    try realm.write {
                        instance.messageError = "Can`t find any OMEMO device".localizeString(id: "message_manager_error_no_omemo", arguments: [])
                        instance.messageErrorCode = "omemo"
                    }
                    LastChats.updateErrorState(for: instance.opponent, owner: owner, conversationType: instance.conversationType)
                    DDLogDebug("MessageDeleteManager: OMEMO replacement preparation failed")
                    return
                }
                let elementId = "RRR: \(NanoID.new(8))"
                let replace = DDXMLElement(name: "replace", xmlns: getPrimaryNamespace())
                replace.addAttribute(withName: "id", stringValue: instance.archivedId)
                // The persisted conversation owns its encryption identity;
                // a caller-provided type cannot downgrade an encrypted edit.
                replace.addAttribute(withName: "type", stringValue: instance.conversationType.rawValue)
                replace.addChild(rewriteWireMessage(replacement))
                let iq = XMPPIQ(iqType: .set, to: nil, elementID: elementId, child: replace)
                iq.addAttribute(withName: "to", stringValue: instance.groupchatMetadata != nil ? instance.opponent : owner)
                iq.addAttribute(withName: "from", stringValue: owner)
                guard OMEMO2OptOutPolicy.allowsOutgoing(iq, owner: owner, storage: omemo2OptOutStorage) else { return }
                queryIds.insert(elementId)
                xmppStream.send(iq)
            }
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). Cant get message for key \(primary). \(error.localizedDescription)")
        }
    }

    private func prepareEditedMessage(_ draft: XMPPMessage, for instance: MessageStorageItem) throws -> XMPPMessage {
        let message = draft.copy() as! XMPPMessage
        guard instance.conversationType.isEncrypted else { return message }
        guard let omemo = AccountManager.shared.find(for: owner)?.omemo else {
            throw OmemoManagerError.encryptionFailed
        }
        let bodies = SCEReceivePolicy.children(of: message, named: "body", xmlns: "jabber:client")
        guard bodies.count == 1 else { throw OmemoManagerError.invalidEncryptedPayload }
        let children = message.children?.compactMap { $0 as? DDXMLElement } ?? []
        let protectedChildren = children.filter {
            !SCEReceivePolicy.matches($0, name: "body", namespace: "jabber:client") &&
            !SCEReceivePolicy.isServerProcessed($0) && !Self.isPlaintextEditMarker($0)
        }
        guard let payload = omemo.prepareStanzaContent(
            message: bodies[0].stringValue ?? "",
            date: instance.editDate ?? Date(),
            jid: instance.opponent,
            additionalContent: protectedChildren.map { SCEReceivePolicy.canonicalElementCopy($0) },
            ignoreTimeSignature: instance.displayAs == .system
        ), let encrypted = try omemo.encryptMessage(message: payload, to: instance.opponent) else {
            throw OmemoManagerError.encryptionFailed
        }
        for child in children where !SCEReceivePolicy.isServerProcessed(child) && !Self.isPlaintextEditMarker(child) {
            // The server retains archived routing IDs. Existing origin/thread
            // remain compatible transport metadata, with authenticated copies
            // inside SCE; receive semantics ignore the external copies.
            if !SCEReceivePolicy.matches(child, name: "origin-id", namespace: "urn:xmpp:sid:0") &&
                !SCEReceivePolicy.matches(child, name: "thread", namespace: "jabber:client") { child.detach() }
        }
        message.addChild(encrypted)
        message.addBody("Message was encrypted by OMEMO".localizeString(id: "message_omemo_encryption", arguments: []))
        OmemoManager.synchronizeOutgoingEncryptionMetadata(message)
        return message
    }

    private func rewriteWireMessage(_ message: XMPPMessage) -> DDXMLElement {
        // Pinned xep_rewrite decodes its nested message and body in the rewrite
        // namespace. Keep this transport separate from the client-QName draft
        // validated and protected by the common SCE sender.
        let namespace = getPrimaryNamespace()
        let wire = DDXMLElement(name: "message", xmlns: namespace)
        for attribute in message.attributes ?? [] { wire.addAttribute(attribute.copy() as! DDXMLNode) }
        for child in message.children ?? [] {
            if let element = child as? DDXMLElement {
                if element.localName == "body" && ((element.uri ?? "").isEmpty || element.uri == "jabber:client") {
                    // XMPPFramework addBody creates a namespace-less DOM node;
                    // the existing fallback belongs to the rewrite codec body.
                    let body = DDXMLElement(name: "body", xmlns: namespace)
                    for attribute in element.attributes ?? [] { body.addAttribute(attribute.copy() as! DDXMLNode) }
                    for part in element.children ?? [] { body.addChild(part.copy() as! DDXMLNode) }
                    wire.addChild(body)
                } else {
                    wire.addChild(SCEReceivePolicy.canonicalElementCopy(element))
                }
            } else {
                wire.addChild(child.copy() as! DDXMLNode)
            }
        }
        return wire
    }

    private static func isPlaintextEditMarker(_ element: DDXMLElement) -> Bool {
        // Delivery/read markers and receipts remain open under the existing
        // product contract, including in encrypted conversations.
        switch element.uri {
        case "urn:xmpp:chat-markers:0":
            return ["markable", "received", "displayed", "acknowledged"].contains(element.localName ?? "")
        case "urn:xmpp:receipts":
            return ["request", "received"].contains(element.localName ?? "")
        default: return false
        }
    }
    
    open func enable(_ xmppStream: XMPPStream, maxItems: Int? = nil) {
        if isEnabled { return }
        isEnabled = true
        let activate = DDXMLElement(name: "query", xmlns: getPrimaryNamespace())
        if version.isNotEmpty {
            activate.addAttribute(withName: "version", stringValue: version)
        }
        if let maxItems = maxItems {
            activate.addAttribute(withName: "less-than", integerValue: maxItems)
        }
        let elementId = "RRR: \(NanoID.new(8))"
        xmppStream.send(XMPPIQ(iqType: .get, to: nil, elementID: elementId, child: activate))
        queryIds.insert(elementId)
    }
    
    open func enableForGroupchat(_ xmppStream: XMPPStream, jid: String, maxItems: Int? = nil, currentVersion: String? = nil) {
        var version: String? = nil
        do {
            let realm = try  WRealm.safe()
            if let retractVersion = realm.object(
                ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(
                    jid: jid,
                    owner: self.owner,
                    conversationType: .group
                )
            )?.retractVersion {
                version = retractVersion
            }
        } catch {
            DDLogDebug("MessageDeleteManager: \(#function). \(error.localizedDescription)")
        }
        if currentVersion == version { return }
        let activate = DDXMLElement(name: "query", xmlns: getPrimaryNamespace())
        if let version = version {
            activate.addAttribute(withName: "version", stringValue: version)
        }
        if let maxItems = maxItems {
            activate.addAttribute(withName: "less-than", integerValue: maxItems)
        }
        let elementId = xmppStream.generateUUID
        xmppStream.send(XMPPIQ(iqType: .get, to: XMPPJID(string: jid), elementID: elementId, child: activate))
        queryIds.insert(elementId)
    }
    
    override func clearSession() {
        isEnabled = false
        queryIds.removeAll()
        itemsQuery.removeAll()
    }
    
    static func remove(for owner: String, commitTransaction: Bool) {
        SettingManager.shared.saveItem(for: owner, scope: .messageDeleteRewrite, key: "node", value: "")
    }
}
