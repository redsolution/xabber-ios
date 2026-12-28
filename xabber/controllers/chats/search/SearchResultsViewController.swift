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
import RxRealm
import RxCocoa
import RxSwift
import DeepDiff
import XMPPFramework
import XMPPFramework.XMPPJID
import CocoaLumberjack

class SearchResultsViewController: SimpleBaseViewController {
    
    struct Section {
        enum Kind {
            case contacts
            case groups
            case messages
            case notifications
        }
        
        let header: String
        let footer: String
        let kind: Kind
    }

    static var searchPlaceholderText: String {
        "Search messages, contacts and groups".localizeString(id: "search_messages_contacts_groups", arguments: [])
    }

    static func makeSections(hasContacts: Bool, hasGroups: Bool = false, hasMessages: Bool) -> [Section] {
        var sections: [Section] = []
        if hasContacts {
            sections.append(
                Section(
                    header: "Contacts".localizeString(id: "contacts", arguments: []),
                    footer: "",
                    kind: .contacts
                )
            )
        }
        if hasGroups {
            sections.append(
                Section(
                    header: "Groups".localizeString(id: "channel_group_chat_title", arguments: []),
                    footer: "",
                    kind: .groups
                )
            )
        }
        if hasMessages {
            sections.append(
                Section(
                    header: "Messages".localizeString(id: "groupchat_member_messages", arguments: []),
                    footer: "",
                    kind: .messages
                )
            )
        }
        return sections
    }

    internal func updateSections() {
        sections = Self.makeSections(
            hasContacts: chatsDatasource.isNotEmpty,
            hasGroups: groupsDatasource.isNotEmpty,
            hasMessages: messagesDatasource.isNotEmpty
        )
    }
    
    struct Datasource: DiffAware {
        
        var diffId: String {
            get {
                return notification?.target.stableID ?? searchProvenance?.stableID ?? [jid, owner, conversationType.rawValue].prp()
            }
        }

        let jid: String
        let owner: String
        let username: String
        let attributedUsername: NSAttributedString?
        let message: String
        let date: Date?
        let state: MessageStorageItem.MessageSendingState?
        let isMute: Bool
        let isSynced: Bool
        let status: ResourceStatus
        let entity: RosterItemEntity?
        let conversationType: ClientSynchronizationManager.ConversationType
        let unread: Int
        let unreadString: String?
        let hasUnreadMention: Bool
        let color: UIColor
        let isDraft: Bool
        let hasAttachment: Bool
        let userNickname: String?
        let isSystemMessage: Bool
        let isPinned: Bool
        let subRequest: Bool
        let isEncrypted: Bool
        let avatarUrl: String?
        let hasErrorInChat: Bool
        let updateTS: Double
        let isVerificationActionRequired: Bool
        let messageArchiveId: String?
        var searchProvenance: LastChatsSearchResultProvenance? = nil
        
        var notification: NotificationSearchHit? = nil

        static func notificationRow(_ hit: NotificationSearchHit) -> Self {
            Self(jid: hit.target.service ?? "", owner: hit.target.owner, username: hit.title,
                attributedUsername: nil, message: hit.body, date: hit.date, state: nil, isMute: false,
                isSynced: true, status: .offline, entity: nil, conversationType: .notifications,
                unread: 0, unreadString: nil, hasUnreadMention: false, color: .clear, isDraft: false,
                hasAttachment: false, userNickname: hit.target.owner, isSystemMessage: false, isPinned: false,
                subRequest: false, isEncrypted: false, avatarUrl: nil, hasErrorInChat: false,
                updateTS: 0, isVerificationActionRequired: false, messageArchiveId: nil, notification: hit)
        }

        static func archiveHit(_ item: LastChatsSearchItem) -> Self? {
            guard let hit = item.archiveMessage, let provenance = item.provenance,
                  let type = ClientSynchronizationManager.ConversationType(rawValue: hit.conversationTypeRaw),
                  type != .notifications, hit.notification == nil, hit.conversationJID.isNotEmpty else { return nil }
            let room = type == .group || type == .channel
            let recent = (try? WRealm.safe())?.object(ofType: LastChatsStorageItem.self,
                forPrimaryKey: LastChatsStorageItem.genPrimary(jid: hit.conversationJID, owner: hit.owner, conversationType: type))
            return Self(jid: hit.conversationJID, owner: hit.owner, username: recent?.rosterItem?.displayName ?? hit.conversationJID,
                attributedUsername: nil, message: hit.body, date: hit.date, state: nil, isMute: false,
                isSynced: false, status: .offline, entity: room ? .groupchat : .contact, conversationType: type,
                unread: 0, unreadString: nil, hasUnreadMention: false, color: .clear, isDraft: false,
                hasAttachment: false, userNickname: hit.groupAuthorNickname, isSystemMessage: false, isPinned: false,
                subRequest: false, isEncrypted: type.isEncrypted, avatarUrl: recent?.rosterItem?.avatarUrl,
                hasErrorInChat: false, updateTS: 0, isVerificationActionRequired: false,
                messageArchiveId: hit.archiveID, searchProvenance: provenance)
        }

        static func compareContent(_ a: Datasource, _ b: Datasource) -> Bool {
            return a.jid == b.jid
                    && a.owner == b.owner
                    && a.username == b.username
                    && a.attributedUsername == b.attributedUsername
                    && a.message == b.message
                    && a.date == b.date
                    && a.state == b.state
                    && a.isMute == b.isMute
                    && a.isSynced == b.isSynced
                    && a.status == b.status
                    && a.entity == b.entity
                    && a.conversationType == b.conversationType
                    && a.unread == b.unread
                    && a.unreadString == b.unreadString
                    && a.hasUnreadMention == b.hasUnreadMention
                    && a.color == b.color
                    && a.isDraft == b.isDraft
                    && a.hasAttachment == b.hasAttachment
                    && a.userNickname == b.userNickname
                    && a.isSystemMessage == b.isSystemMessage
                    && a.isPinned == b.isPinned
                    && a.subRequest == b.subRequest
                    && a.isEncrypted == b.isEncrypted
                    && a.avatarUrl == b.avatarUrl
                    && a.hasErrorInChat == b.hasErrorInChat
                    && a.updateTS == b.updateTS
                    && a.messageArchiveId == b.messageArchiveId
                    && a.searchProvenance == b.searchProvenance
                    && a.notification == b.notification
        }
    }
    
    var chatsDatasource: [Datasource] = []
    var groupsDatasource: [Datasource] = []
    var messagesDatasource: [Datasource] = []
    
    var isLoadingDone: Bool = true
    
    struct SearchRequest: Hashable, Equatable {
        let owner: String
        let queryId: String
    }
    
    internal var sections: [Section] = []
    
    internal let tableView: UITableView = {
        let view = UITableView(frame: .zero, style: .insetGrouped)

        view.register(ChatListTableViewCell.self, forCellReuseIdentifier: ChatListTableViewCell.cellName)
        view.contentInsetAdjustmentBehavior = .scrollableAxes
        
        view.keyboardDismissMode = .interactive
        
        return view
    }()
    
    
    
//    open var delegate: SearchResultsDelegateProtocol? = nil
    
    open weak var presenter: UIViewController? = nil
    
//    internal func updateSearchResults(with text: String) {
//
//    }
    
    internal func subscribeDataset() {

    }
    
    internal var searchObserver: BehaviorRelay<String?> = BehaviorRelay(value: nil)
        
    internal var searchTextObserver: BehaviorRelay<String?> = BehaviorRelay(value: nil)
    internal var searchResultsObserver: BehaviorRelay<String?> = BehaviorRelay(value: nil)
    internal var currentQueries: Set<SearchRequest> = Set()
    
    internal var messagesQueue: [MessageStorageItem] = []

    private var archiveSearchGeneration: UInt64 = 0
    private var archiveSearchStateTasks: [ArchiveSearchScope: Task<Void, Never>] = [:]
    private var archiveSearchClientQueryIDs: [ArchiveSearchScope: String] = [:]
    private var archiveSearchSnapshots: [ArchiveSearchScope: ArchiveSearchSnapshot] = [:]
    
    internal var currentVc: ChatViewController? = nil
    
    internal lazy var enabledAccounts: [String] = {
        do {
            let realm = try WRealm.safe()
            return realm
                .objects(AccountStorageItem.self)
                .filter("enabled == %@", true)
                .compactMap { $0.jid }
        } catch {
            return []
        }
    }()
    
    override func subscribe() {
        super.subscribe()
        NotificationCenter.default.rx.notification(MessageDeleteManager.archiveSearchHistoryDidChange)
            .subscribe(onNext: { [weak self] notification in
                guard let self, let query = self.searchObserver.value, query.isNotEmpty,
                      let changed = notification.userInfo?["conversations"] as? Set<ArchiveConversationKey>,
                      changed.contains(where: { self.enabledAccounts.contains($0.owner) }) else { return }
                self.updateDatasource(query)
            }).disposed(by: bag)
        self.searchObserver
            .asObservable()
            .distinctUntilChanged()
            .debounce(.milliseconds(300), scheduler: MainScheduler.asyncInstance)
            .subscribe { searchText in
                self.updateDatasource(searchText)
            } onError: { _ in
                
            } onCompleted: {
                
            } onDisposed: {
                
            }.disposed(by: self.bag)

    }
    
    private final func registerSearchRequest(owner: String, queryId: String) {
        let registration = { [weak self] in
            guard let self else { return }
            guard queryId.isNotEmpty else {
                if self.currentQueries.isEmpty {
                    self.isLoadingDone = true
                }
                return
            }

            let request = SearchRequest(owner: owner, queryId: queryId)
            self.currentQueries.insert(request)
            self.isLoadingDone = false
        }
        if Thread.isMainThread {
            registration()
        } else {
            DispatchQueue.main.sync(execute: registration)
        }
    }

    private final func searchForAccount(_ owner: String, search text: String, withUIStream: Bool) {
        guard text.isNotEmpty else { return }
        do {
            let realm = try WRealm.safe()
            realm
                .objects(MessageStorageItem.self)
                .filter(
                    "owner == %@ AND isDeleted == false AND messageType != %@ AND body CONTAINS[cd] %@",
                    owner,
                    MessageStorageItem.MessageDisplayType.system.rawValue,
                    text
                )
                .sorted(byKeyPath: "date", ascending: false)
                .toArray()
                .forEach {
                    item in
                    self.messagesQueue.append(item)
            }
            guard AccountManager.shared.find(for: owner) != nil else {
                return
            }
            startArchiveEngineSearch(owner: owner, text: text)
        } catch {
            DDLogDebug("ChatViewController: \(#function). \(error.localizedDescription)")
        }
    }

    private func startArchiveEngineSearch(
        owner: String,
        text: String
    ) {
        guard let account = AccountManager.shared.find(for: owner) else { return }
        let scope = ArchiveSearchScope.accountAll(owner: owner)
        let clientQueryID = UUID().uuidString
        archiveSearchClientQueryIDs[scope] = clientQueryID
        registerSearchRequest(owner: owner, queryId: clientQueryID)
        archiveSearchStateTasks[scope]?.cancel()
        archiveSearchStateTasks[scope] = Task { [weak self, weak account] in
            guard let account else { return }
            let states = await account.archiveEngine.searchStates(for: scope)
            _ = await account.archiveEngine.startSearch(
                ArchiveSearchIntent(
                    clientQueryID: clientQueryID,
                    scope: scope,
                    query: text
                )
            )
            for await state in states {
                guard !Task.isCancelled else { return }
                self?.receiveArchiveEngineSearchState(
                    state,
                    scope: scope,
                    clientQueryID: clientQueryID
                )
            }
        }
    }

    private func receiveArchiveEngineSearchState(
        _ state: ArchiveSearchState,
        scope: ArchiveSearchScope,
        clientQueryID: String
    ) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.receiveArchiveEngineSearchState(
                    state,
                    scope: scope,
                    clientQueryID: clientQueryID
                )
            }
            return
        }
        guard archiveSearchClientQueryIDs[scope] == clientQueryID else { return }
        switch state {
        case .loading(let snapshot):
            guard snapshot.clientQueryID == clientQueryID else { return }
            archiveSearchSnapshots[scope] = snapshot
            isLoadingDone = false
        case .results(let snapshot):
            guard snapshot.clientQueryID == clientQueryID else { return }
            archiveSearchSnapshots[scope] = snapshot
            refreshArchiveSearchMessages()
            markArchiveSearchScopeTerminalIfNeeded(scope, snapshot: snapshot)
        case .retryableFailure(let snapshot, _):
            guard snapshot.clientQueryID == clientQueryID else { return }
            archiveSearchSnapshots[scope] = snapshot
            refreshArchiveSearchMessages()
            markArchiveSearchScopeTerminalIfNeeded(scope, snapshot: snapshot)
        }
    }

    private func refreshArchiveSearchMessages() {
        do {
            try updateMessagesSearchResults()
        } catch {
            DDLogDebug("SearchResultsViewController: \(error.localizedDescription)")
        }
    }

    private func markArchiveSearchScopeTerminalIfNeeded(
        _ scope: ArchiveSearchScope,
        snapshot: ArchiveSearchSnapshot
    ) {
        if snapshot.isComplete {
            let registrationID = archiveSearchClientQueryIDs[scope]
            currentQueries = currentQueries.filter {
                $0.owner != scope.owner || $0.queryId != registrationID
            }
        }
        isLoadingDone = archiveSearchSnapshots.values.allSatisfy {
            $0.isComplete || (!$0.isLoading && $0.continuationCursor == nil)
        }
    }

    internal func requestNextArchiveSearchPageIfNeeded(at indexPath: IndexPath) {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].kind == .messages,
              indexPath.row >= max(0, messagesDatasource.count - 12) else {
            return
        }
        archiveSearchSnapshots.forEach { scope, snapshot in
            guard snapshot.canRequestNextPage,
                  let clientQueryID = archiveSearchClientQueryIDs[scope],
                  let account = AccountManager.shared.find(for: scope.owner) else {
                return
            }
            Task {
                _ = await account.archiveEngine.requestNextSearchPage(
                    scope: scope,
                    clientQueryID: clientQueryID
                )
            }
        }
    }

    private func cancelArchiveEngineSearches() {
        archiveSearchGeneration &+= 1
        archiveSearchStateTasks.values.forEach { $0.cancel() }
        archiveSearchStateTasks.removeAll(keepingCapacity: false)
        let queryIDs = archiveSearchClientQueryIDs
        archiveSearchClientQueryIDs.removeAll(keepingCapacity: false)
        archiveSearchSnapshots.removeAll(keepingCapacity: false)
        queryIDs.forEach { scope, clientQueryID in
            guard let account = AccountManager.shared.find(for: scope.owner) else { return }
            Task {
                await account.archiveEngine.cancelSearch(
                    scope: scope,
                    clientQueryID: clientQueryID
                )
            }
        }
    }
    
    internal final func updateMessagesSearchResults() throws {
        self.messagesDatasource = try self.messagesQueue.sorted(by: { $0.date > $1.date }).compactMap { messageItem -> Datasource? in
            
            let realm = try WRealm.safe()
            guard let item = realm.object(ofType: LastChatsStorageItem.self, forPrimaryKey: LastChatsStorageItem.genPrimary(jid: messageItem.opponent, owner: messageItem.owner, conversationType: messageItem.conversationType)) else {
                return nil
            }
            
            if (XMPPJID(string: item.jid)?.isServer ?? false) && item.conversationType != .saved {
                return nil
            }
                       
            let date = messageItem.date
            
            var message: String = messageItem.previewBody
            
            var isAttachment: Bool = [
                MessageStorageItem.MessageDisplayType.sticker,
                MessageStorageItem.MessageDisplayType.call].contains(messageItem.displayAs)
            if !isAttachment,
               let authMessageMetadata = messageItem.systemMetadata?["auth_message"] as? Bool,
               authMessageMetadata {
                isAttachment = true
            }
            
            let isInvite = false//item.unread > 0 ? (messageItem.displayAs  == .initial ? true : false) : false
            
            var nickname: String? = nil//messageItem.groupchatDisplayedNickname
//            if messageItem.inlineForwards.isNotEmpty {
//                let sender = messageItem.inlineForwards.first
//                var nick = sender?.forwardNickname
//                if nick == "" || nick == nil {
//                    nick = String(JidManager.shared.prepareJid(jid: sender?.forwardJid ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])))
//                }
//                switch messageItem.inlineForwards.first?.kind {
//                case .text:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])): \(messageItem.inlineForwards.first?.body ?? "")"
//                case .images:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " image".localizeString(id: "forward_image", arguments: [])
//                case .videos:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " video".localizeString(id: "forward_video", arguments: [])
//                case .files:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " file".localizeString(id: "forward_file", arguments: [])
//                case .voice:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " voice message".localizeString(id: "forward_voice", arguments: [])
//                case .quote:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])): \(messageItem.inlineForwards.first?.body ?? "")"
//                case .none:
//                    nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: []))"
//                }
//            }
            
            var isSystemMessage: Bool = [.system].contains(messageItem.displayAs)
            if LastChatMessagePreviewPolicy.shouldShowEmptyEncryptedPlaceholder(
                for: item,
                message: messageItem
            ) {
                message = L10n.text("chat__empty_conversation__encrypted_message_placeholder", fallback: "Write your encrypted messages here")
                isSystemMessage = true
            }
            
            let username = messageItem.outgoing ? AccountManager.shared.find(for: messageItem.owner)?.username ?? messageItem.opponent : item.rosterItem?.displayName ?? item.jid
            var attributedUsername: NSAttributedString? = nil
            
                            
            if item.conversationType.isEncrypted {
                let attributedTitle: NSMutableAttributedString = NSMutableAttributedString()
                let indicatorAttach = NSTextAttachment()
                var color: UIColor = .label
                do {
                    let realm = try WRealm.safe()
                    let collectionJid = realm
                        .objects(SignalDeviceStorageItem.self)
                        .filter("jid == %@ AND owner == %@ AND isInDeviceList == true", item.jid, item.owner)
                    if collectionJid.count == 0 {
                        color = .secondaryLabel
                        indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.secondaryLabel)
                        attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                    } else if collectionJid.contains(where: { $0.state == .fingerprintChanged || $0.state == .revoked }) {
                        color = .systemRed
                        indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemRed)
                        attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                    } else if collectionJid.contains(where: { $0.state != .trusted }) {
                        color = .systemOrange
                        indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemOrange)
                        attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                    } else if collectionJid.contains(where: { $0.isTrustedByCertificate }) {
                        color = .systemGreen
                        indicatorAttach.image = UIImage(systemName: "lock.circle.fill")?.withTintColor(.systemGreen)
                        attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                    } else {
                        color = .systemGreen
                        indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.systemGreen)
                        attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                    }
                } catch {
                    DDLogDebug("ChatViewController: \(#function). \(error.localizedDescription)")
                }
                
                attributedTitle.append(NSAttributedString(string: username, attributes: [
                    .foregroundColor: color,
                    .font: UIFont.systemFont(ofSize: 17, weight: .medium)
                ]))
                attributedUsername = attributedTitle as NSAttributedString
            }
            let searchProvenance = SearchResultMessageProvenanceFactory.make(
                for: messageItem
            )
            return Datasource(
                jid: messageItem.opponent,//item.jid,
                owner: messageItem.owner,
                username: username,
                attributedUsername: attributedUsername,
                message: message,
                date: date,
                state: messageItem.outgoing ? messageItem.state : nil,
                isMute: false,
                isSynced: false,
                status: .offline,//primaryResource?.status ?? .offline,
                entity: .contact,
                conversationType: item.conversationType,
                unread: 0,//messageItem.outgoing ? 0 : item.unread,
                unreadString: isInvite ? "1" : nil,
                hasUnreadMention: item.hasUnreadMention,
                color: AccountManager.shared.users.count <= 1 ? .clear : AccountColorManager.shared.primaryColor(for: item.owner),
                isDraft: false,
                hasAttachment: isAttachment,
                userNickname: nickname,
                isSystemMessage: isSystemMessage,
                isPinned: false,
                subRequest: false,//(XMPPJID(string: item.jid)?.isServer ?? true) ? false :  subscriptionRequest,
                isEncrypted: item.conversationType.isEncrypted,
                avatarUrl: item.rosterItem?.avatarUrl,
                hasErrorInChat: false,
                updateTS: item.updateTS,
                isVerificationActionRequired: false,
                messageArchiveId: SearchResultMessageProvenanceFactory
                    .strictMAMArchiveID(for: messageItem),
                searchProvenance: searchProvenance
            )
        }
        var seen = Set(messagesDatasource.map(\.diffId))
        for (scope, snapshot) in archiveSearchSnapshots {
            let request = LastChatsSearchPageRequest(generation: archiveSearchGeneration,
                provider: .remoteArchive(owner: scope.owner), query: snapshot.query, cursor: nil, ordinal: 0, limit: ArchivePageSizing.search)
            for hit in snapshot.residentMessages {
                let projection = LastChatsSearchLocalPageLoader.messageProjection(hit, request: request)
                if seen.insert(projection.stableID).inserted, let row = Datasource.archiveHit(projection) {
                    messagesDatasource.append(row)
                }
            }
        }
        messagesDatasource.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        self.updateSections()
        self.tableView.reloadData()
    }
    
    private func updateDatasource(_ searchText: String?) {
        cancelArchiveEngineSearches()
        do {
            self.chatsDatasource = []
            let realm = try WRealm.safe()
            guard let searchText = searchText else {
                return
            }
            let chats = realm
                .objects(LastChatsStorageItem.self)
                .filter("owner IN %@ AND (jid CONTAINS[cd] %@ OR rosterItem.customUsername CONTAINS[cd] %@ OR rosterItem.username CONTAINS[cd] %@)", enabledAccounts, searchText, searchText, searchText)
                .sorted(byKeyPath: "messageDate", ascending: false)
            let roster = realm
                .objects(RosterStorageItem.self)
                .filter("owner IN %@ AND (jid CONTAINS[cd] %@ OR customUsername CONTAINS[cd] %@ OR username CONTAINS[cd] %@)", enabledAccounts, searchText, searchText, searchText)
                .sorted(byKeyPath: "jid", ascending: true)
            let jids = Set(self.chatsDatasource.compactMap { return [$0.owner, $0.jid].prp() })
            self.chatsDatasource = chats.compactMap { item -> Datasource? in
                // TODO: fixme
                if (XMPPJID(string: item.jid)?.isServer ?? false) && item.conversationType != .saved {
                    return nil
                }
                let blankMessageText: String = "Start messaging here".localizeString(id: "chat_message_start_messaging", arguments: [])
                
                let subscriptionRequest: Bool = item.rosterItem?.isThereSubscriptionRequest() ?? false
                
                let primaryResource = item.rosterItem?.getPrimaryResource()
                
                let date = item.messageDate == Date(timeIntervalSince1970: 0) ? nil : item.messageDate
                
                var message: String
                
                if let lastMessage = item.lastMessage {
                    message = lastMessage.displayedBody()
                    if message.isEmpty {
                        message = blankMessageText
                    }
                    if lastMessage.isDeleted {
                        message = blankMessageText
                    }
                } else if item.conversationType == .saved {
                    let usersCount = AccountManager.shared.users.count
                    message = usersCount > 1 ? item.owner : L10n.text("saved_messages__placeholder__save_messages_here", fallback: "Save messages here")
                } else {
                    message = blankMessageText
                }
                
                var isDraft: Bool = false
                if let draft = item.draftMessage {
                    message = draft
                    isDraft = true
                }
                if item.conversationType != .group {
                    if let action = CommonChatStatesManager.shared.actionText(for: item.jid, owner: item.owner) {
                        message = action
                    }
                }
                var isAttachment: Bool = [
                    MessageStorageItem.MessageDisplayType.sticker,
                    MessageStorageItem.MessageDisplayType.call].contains(item.lastMessage?.displayAs ?? .text)
                if !isAttachment,
                   let authMessageMetadata = item.lastMessage?.systemMetadata?["auth_message"] as? Bool,
                   authMessageMetadata {
                    isAttachment = true
                }
                
                let isInvite = false//item.unread > 0 ? ((item.lastMessage?.displayAs ?? .text) == .initial ? true : false) : false
                
                var nickname: String? = item.lastMessage?.groupchatDisplayedNickname
//                if item.lastMessage?.inlineForwards.isNotEmpty ?? false {
//                    let sender = item.lastMessage?.inlineForwards.first
//                    var nick = sender?.forwardNickname
//                    if nick == "" || nick == nil {
//                        nick = String(JidManager.shared.prepareJid(jid: sender?.forwardJid ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])))
//                    }
//                    switch item.lastMessage?.inlineForwards.first?.kind {
//                    case .text:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])): \(item.lastMessage?.inlineForwards.first?.body ?? "")"
//                    case .images:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " image".localizeString(id: "forward_image", arguments: [])
//                    case .videos:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " video".localizeString(id: "forward_video", arguments: [])
//                    case .files:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " file".localizeString(id: "forward_file", arguments: [])
//                    case .voice:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])):" + " voice message".localizeString(id: "forward_voice", arguments: [])
//                    case .quote:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: [])): \(item.lastMessage?.inlineForwards.first?.body ?? "")"
//                    case .none:
//                        nickname = "\(nick ?? "Forwarded message".localizeString(id: "chat_message_forwarded_message", arguments: []))"
//                    }
//                }
                
                var isSystemMessage: Bool = [.system].contains(item.lastMessage?.displayAs ?? .text)
                if LastChatMessagePreviewPolicy.shouldShowEmptyEncryptedPlaceholder(
                    for: item,
                    message: item.lastMessage
                ) {
                    message = L10n.text("chat__empty_conversation__encrypted_message_placeholder", fallback: "Write your encrypted messages here")
                    isSystemMessage = true
                }
                if item.lastMessage == nil {
                    isSystemMessage = true
                }
                
                let username = item.rosterItem?.displayName ?? item.jid
                var attributedUsername: NSAttributedString? = nil
                
                var isVerificationActionRequired: Bool = false
                                
                if item.conversationType.isEncrypted {
                    let attributedTitle: NSMutableAttributedString = NSMutableAttributedString()
                    let indicatorAttach = NSTextAttachment()
                    var color: UIColor = .label
                    do {
                        let realm = try WRealm.safe()
                        let collectionJid = realm
                            .objects(SignalDeviceStorageItem.self)
                            .filter("jid == %@ AND owner == %@ AND isInDeviceList == true", item.jid, item.owner)
                        if collectionJid.count == 0 {
                            color = .secondaryLabel
                            indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.secondaryLabel)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else if collectionJid.contains(where: { $0.state == .fingerprintChanged || $0.state == .revoked }) {
                            color = .systemRed
                            indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemRed)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else if collectionJid.contains(where: { $0.state != .trusted }) {
                            color = .systemOrange
                            indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemOrange)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else if collectionJid.contains(where: { $0.isTrustedByCertificate }) {
                            color = .systemGreen
                            indicatorAttach.image = UIImage(systemName: "lock.circle.fill")?.withTintColor(.systemGreen)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else {
                            color = .systemGreen
                            indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.systemGreen)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        }
                        
                        let verificationInstance = realm.objects(VerificationSessionStorageItem.self).filter("owner == %@ AND jid == %@", item.owner, item.jid).first
                        if verificationInstance != nil &&
                            [.receivedRequest, .receivedRequestAccept].contains((verificationInstance! as VerificationSessionStorageItem).state) {
                           isVerificationActionRequired = true
                        }
                        
                    } catch {
                        DDLogDebug("ChatViewController: \(#function). \(error.localizedDescription)")
                    }
                    
                    attributedTitle.append(NSAttributedString(string: username, attributes: [
                        .foregroundColor: color,
                        .font: UIFont.systemFont(ofSize: 17, weight: .medium)
                    ]))
                    attributedUsername = attributedTitle as NSAttributedString
                }
                return Datasource(
                    jid: item.jid,
                    owner: item.owner,
                    username: username,
                    attributedUsername: attributedUsername,
                    message: message,
                    date: date,
                    state: item.lastMessage?.outgoing ?? true ? item.lastMessage?.state ?? nil : nil,
                    isMute: item.isMuted,
                    isSynced: item.isSynced,
                    status: primaryResource?.status ?? .offline,
                    entity: primaryResource?.entity ?? .contact,
                    conversationType: item.conversationType,
                    unread: item.lastMessage?.outgoing ?? false ? 0 : item.unread,
                    unreadString: isInvite ? "1" : nil,
                    hasUnreadMention: item.hasUnreadMention,
                    color: AccountManager.shared.users.count <= 1 ? .clear : AccountColorManager.shared.primaryColor(for: item.owner),
                    isDraft: isDraft,
                    hasAttachment: isAttachment,
                    userNickname: nickname,
                    isSystemMessage: isSystemMessage,
                    isPinned: item.isPinned,
                    subRequest: (XMPPJID(string: item.jid)?.isServer ?? true) ? false :  subscriptionRequest,
                    isEncrypted: item.conversationType.isEncrypted,
                    avatarUrl: item.rosterItem?.avatarMinUrl ?? item.rosterItem?.avatarMaxUrl ?? item.rosterItem?.oldschoolAvatarKey,
                    hasErrorInChat: item.hasErrorInChat,
                    updateTS: item.updateTS,
                    isVerificationActionRequired: isVerificationActionRequired,
                    messageArchiveId: nil
                )
            }
            
            self.chatsDatasource.append(contentsOf: roster.compactMap({ item -> Datasource? in
                if jids.contains([item.owner, item.jid].prp()) { return nil }
                let primaryResource = item.getPrimaryResource()
                return Datasource(
                    jid: item.jid,
                    owner: item.owner,
                    username: item.displayName,
                    attributedUsername: nil,
                    message: "Start messaging here".localizeString(id: "chat_message_start_messaging", arguments: []),
                    date: nil,
                    state: nil,
                    isMute: false,
                    isSynced: true,
                    status: primaryResource?.status ?? .offline,
                    entity: primaryResource?.entity ?? .contact,
                    conversationType: ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular,
                    unread: 0,
                    unreadString: nil,
                    hasUnreadMention: false,
                    color: AccountManager.shared.users.count <= 1 ? .clear : AccountColorManager.shared.primaryColor(for: item.owner),
                    isDraft: false,
                    hasAttachment: false,
                    userNickname: nil,
                    isSystemMessage: true,
                    isPinned: false,
                    subRequest: false,
                    isEncrypted: (ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular).isEncrypted,
                    avatarUrl: item.avatarUrl,
                    hasErrorInChat: false,
                    updateTS: 0,
                    isVerificationActionRequired: false,
                    messageArchiveId: nil
                )
            }))
            self.messagesDatasource = []
            self.messagesQueue = []
            self.isLoadingDone = false
            self.currentQueries = Set()
            self.updateSections()
            if self.enabledAccounts.count == 1 {
                if let jid = enabledAccounts.first {
                    self.searchForAccount(jid, search: searchText, withUIStream: true)
                }
            } else {
                self.enabledAccounts.forEach {
                    self.searchForAccount($0, search: searchText, withUIStream: true)
                }
            }
            self.tableView.reloadData()
        } catch {
            DDLogDebug("SearchResultsViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
    
    override func configure() {
        super.configure()
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(self)
        tableView.applyContinuousSplitInsetGroupedAppearance()

        view.addSubview(tableView)
        tableView.fillSuperview()
        
        tableView.dataSource = self
        tableView.delegate = self
    }
}

enum InPlaceSearchHostHelper {
    static func makeSearchController(
        updater: UISearchResultsUpdating,
        placeholder: String = ChatSearchResultsController.placeholderText
    ) -> UISearchController {
        let controller = UISearchController(searchResultsController: nil)

        controller.searchResultsUpdater = updater
        controller.searchBar.searchBarStyle = .default
        controller.searchBar.placeholder = placeholder
        // Apple recommends disabling obscuring when the same controller shows content and in-place results.
        controller.obscuresBackgroundDuringPresentation = false

        return controller
    }

    static func attach(
        searchController: UISearchController,
        to viewController: UIViewController,
        updater: ChatSearchResultsController,
        searchControllerDelegate: UISearchControllerDelegate?,
        searchBarDelegate: UISearchBarDelegate?,
        reload: @escaping () -> Void
    ) {
        let isAlreadyAttached = viewController.navigationItem.searchController === searchController
        if !isAlreadyAttached {
            viewController.navigationItem.searchController = searchController
        }
        if #available(iOS 16.0, *) {
            viewController.navigationItem.preferredSearchBarPlacement = .stacked
        }
        viewController.navigationItem.hidesSearchBarWhenScrolling = true
        searchController.searchResultsUpdater = updater
        updater.onSnapshotChanged = reload
        searchController.delegate = searchControllerDelegate
        searchController.searchBar.delegate = searchBarDelegate
        viewController.definesPresentationContext = true
    }

    static func dismissBeforeResultRoute(
        searchController: UISearchController,
        updater: ChatSearchResultsController,
        reload: () -> Void
    ) {
        UIView.performWithoutAnimation {
            if searchController.isActive {
                searchController.isActive = false
            }
            updater.reset()
            reload()
        }
    }
}

final class EmptySearchResultsUpdater: NSObject, UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {}
}

enum BottomInPlaceSearchHostHelper {
    static func install(
        searchView: BottomSearchHostView,
        in containerView: UIView
    ) {
        guard searchView.superview == nil else {
            containerView.bringSubviewToFront(searchView)
            return
        }

        containerView.addSubview(searchView)
        NSLayoutConstraint.activate([
            searchView.leadingAnchor.constraint(equalTo: containerView.safeAreaLayoutGuide.leadingAnchor),
            searchView.trailingAnchor.constraint(equalTo: containerView.safeAreaLayoutGuide.trailingAnchor),
            searchView.bottomAnchor.constraint(
                equalTo: containerView.keyboardLayoutGuide.topAnchor,
                constant: -BottomSearchHostView.Metrics.bottomOffset
            ),
            searchView.heightAnchor.constraint(equalToConstant: BottomSearchHostView.Metrics.height)
        ])
        containerView.bringSubviewToFront(searchView)
    }

    static func configure(
        searchView: BottomSearchHostView,
        updater: ChatSearchResultsController,
        placeholder: String = ChatSearchResultsController.placeholderText,
        reload: @escaping () -> Void,
        activeChanged: @escaping (Bool) -> Void
    ) {
        searchView.searchTextField.placeholder = placeholder
        updater.onSnapshotChanged = reload
        searchView.onTransitionPhaseChanged = { [weak searchView] _ in
            guard let searchView else { return }
            activeChanged(searchView.isExpanded)
        }
        searchView.onBegin = { [weak searchView, weak updater] in
            guard let searchView, let updater else { return }
            updater.updateSearchResults(with: searchView.query)
            reload()
        }
        searchView.onQueryChanged = { [weak updater] text in
            guard let updater else { return }
            updater.updateSearchResults(with: text)
            reload()
        }
        searchView.onCancel = { [weak updater] in
            guard let updater else { return }
            updater.reset()
            reload()
        }
    }

    static func shouldShowResults(
        searchView: BottomSearchHostView,
        updater: ChatSearchResultsController
    ) -> Bool {
        updater.shouldShowResults(
            isActive: searchView.isExpanded,
            query: searchView.query
        )
    }

    static func dismiss(
        searchView: BottomSearchHostView,
        updater: ChatSearchResultsController,
        reload: () -> Void,
        activeChanged: (Bool) -> Void
    ) {
        UIView.performWithoutAnimation {
            searchView.setQuery("", notify: false)
            searchView.setExpanded(false, animated: false)
            updater.reset()
            activeChanged(false)
            reload()
        }
    }
}

enum LastChatsSearchRouteOutcome: Equatable {
    case latest(LastChatsSearchConversation)
    case message(ChatOpenMessageRequest)
    case unavailable(LastChatsSearchRouteUnavailableReason)
}

enum LastChatsSearchRouteFactory {
    static func outcome(
        for provenance: LastChatsSearchResultProvenance,
        activeGeneration: UInt64
    ) -> LastChatsSearchRouteOutcome {
        guard provenance.queryGeneration == activeGeneration else {
            return .unavailable(.staleGeneration)
        }

        switch provenance.targetKind {
        case .latest:
            return .latest(provenance.conversation)
        case .message:
            if let source = provenance.sourceArchiveJID, source != provenance.expectedArchiveJID {
                return .unavailable(.targetNotFound)
            }
            guard provenance.hasMessageIdentity else {
                return .unavailable(.missingMessageIdentity)
            }
            return .message(
                ChatOpenMessageRequest(
                    chatJid: provenance.conversation.jid,
                    owner: provenance.conversation.owner,
                    conversationType: provenance.conversation.conversationType,
                    anchor: ChatMessageAnchorRef(
                        messagePrimary: provenance.messagePrimary,
                        archivedId: provenance.archivedId,
                        archiveCursor: provenance.archiveCursor,
                        messageId: provenance.messageId,
                        authorId: provenance.authorId,
                        bodyFingerprint: provenance.bodyFingerprint,
                        sourceDate: provenance.sourceDate
                    ),
                    highlight: true,
                    markReadOnVisible: false,
                    source: .search
                )
            )
        }
    }
}

struct LastChatsSearchUnavailablePresentation: Equatable {
    let reason: LastChatsSearchRouteUnavailableReason
    let title: String
    let message: String
    let accessibilityIdentifier: String

    static func make(reason: LastChatsSearchRouteUnavailableReason) -> LastChatsSearchUnavailablePresentation {
        let message: String
        switch reason {
        case .staleGeneration:
            message = "Search results have changed. Please select the message again."
                .localizeString(id: "chat_search_result_stale_message", arguments: [])
        case .missingMessageIdentity:
            message = "This search result does not contain enough information to open its message."
                .localizeString(id: "chat_search_result_missing_identity_message", arguments: [])
        case .targetNotFound:
            message = "The message is no longer available."
                .localizeString(id: "chat_search_result_not_found_message", arguments: [])
        case .ambiguousMessageID, .ambiguousFingerprintDate:
            message = "Several messages match this result, so none was opened."
                .localizeString(id: "chat_search_result_ambiguous_message", arguments: [])
        case .fallbackCandidateLimitExceeded:
            message = "The message could not be identified within the bounded search window."
                .localizeString(id: "chat_search_result_bounded_window_message", arguments: [])
        }
        return LastChatsSearchUnavailablePresentation(
            reason: reason,
            title: "Message unavailable"
                .localizeString(id: "chat_search_result_unavailable_title", arguments: []),
            message: message,
            accessibilityIdentifier: "chat_search_result_unavailable"
        )
    }
}

enum SearchResultMessageProvenanceFactory {
    static func strictMAMArchiveID(for item: MessageStorageItem) -> String? {
        let archiveID = item.mamArchiveId
        guard archiveID.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isNotEmpty else {
            return nil
        }
        // Preserve the server-provided outer result id exactly. Its typed
        // cursor normalization, when possible, belongs to ArchiveCursor.
        return archiveID
    }

    static func make(
        for item: MessageStorageItem,
        provider: LastChatsSearchProviderID = .localMessages,
        queryGeneration: UInt64 = 0
    ) -> LastChatsSearchResultProvenance {
        let archiveID = strictMAMArchiveID(for: item)
        return LastChatsSearchResultProvenance(
            targetKind: .message,
            conversation: LastChatsSearchConversation(
                owner: item.owner,
                jid: item.opponent,
                conversationTypeRawValue: item.conversationType.rawValue
            ),
            messagePrimary: item.primary,
            archivedId: item.archivedId,
            archiveCursor: archiveID.flatMap(ArchiveCursor.init(rawValue:)),
            messageId: item.messageId,
            authorId: item.groupchatAuthorId,
            sourceDate: item.date,
            bodyFingerprint: item.displayedBody(),
            provider: provider,
            queryGeneration: queryGeneration
        )
    }
}

enum SearchResultOpenRequestFactory {
    static func outcome(
        for item: SearchResultsViewController.Datasource,
        activeGeneration: UInt64? = nil
    ) -> LastChatsSearchRouteOutcome {
        guard let provenance = item.searchProvenance else {
            let legacy = legacyProvenance(for: item)
            return LastChatsSearchRouteFactory.outcome(
                for: legacy,
                activeGeneration: legacy.queryGeneration
            )
        }
        return LastChatsSearchRouteFactory.outcome(
            for: provenance,
            activeGeneration: activeGeneration ?? provenance.queryGeneration
        )
    }

    static func request(for item: SearchResultsViewController.Datasource) -> ChatOpenMessageRequest? {
        guard case .message(let request) = outcome(for: item) else { return nil }
        return request
    }

    private static func legacyProvenance(
        for item: SearchResultsViewController.Datasource
    ) -> LastChatsSearchResultProvenance {
        let conversation = LastChatsSearchConversation(
            owner: item.owner,
            jid: item.jid,
            conversationTypeRawValue: item.conversationType.rawValue
        )
        guard item.messageArchiveId?.isNotEmpty == true else {
            return .latest(
                conversation: conversation,
                provider: .localDirectory,
                queryGeneration: 0
            )
        }
        return LastChatsSearchResultProvenance(
            targetKind: .message,
            conversation: conversation,
            messagePrimary: nil,
            archivedId: item.messageArchiveId,
            // A provenance-less legacy datasource cannot establish that its
            // historical `messageArchiveId` is an outer MAM `<result id>`.
            // Keep it available for local/raw resolution only; MAM/RSM
            // navigation must be backed by explicit typed provenance.
            archiveCursor: nil,
            messageId: nil,
            authorId: nil,
            sourceDate: item.date,
            bodyFingerprint: nil,
            provider: .localMessages,
            queryGeneration: 0
        )
    }
}

enum SearchRemoteQueryCompletionPolicy {
    typealias SearchRequest = SearchResultsViewController.SearchRequest

    struct EndPageDecision: Equatable {
        let remainingQueries: Set<SearchRequest>
        let isStale: Bool
        let isLoadingDone: Bool
    }

    static func endPageDecision(
        queryId: String,
        currentQueries: Set<SearchRequest>
    ) -> EndPageDecision {
        guard currentQueries.contains(where: { $0.queryId == queryId }) else {
            return EndPageDecision(
                remainingQueries: currentQueries,
                isStale: true,
                isLoadingDone: currentQueries.isEmpty
            )
        }

        let remainingQueries = currentQueries.filter { $0.queryId != queryId }
        return EndPageDecision(
            remainingQueries: remainingQueries,
            isStale: false,
            isLoadingDone: remainingQueries.isEmpty
        )
    }

    static func shouldAcceptMessage(
        queryId: String,
        currentQueries: Set<SearchRequest>
    ) -> Bool {
        currentQueries.contains(where: { $0.queryId == queryId })
    }
}

enum LastChatsSearchRouteDisposition: Equatable {
    case staysOnSource
    case opensNewChat
}

enum LastChatsSearchDismissalTiming: Equatable {
    case immediate
    case afterSourceDidDisappear
}

enum LastChatsSearchDismissalPolicy {
    static func timing(
        for disposition: LastChatsSearchRouteDisposition,
        route: StackedNavigationRoute
    ) -> LastChatsSearchDismissalTiming {
        guard disposition == .opensNewChat,
              route == .currentNavigationPush else {
            return .immediate
        }
        return .afterSourceDidDisappear
    }
}

enum InPlaceSearchResultRouteHelper {
    typealias DismissSearch = (LastChatsSearchRouteDisposition) -> Void
    typealias OpenNewChat = (
        _ item: SearchResultsViewController.Datasource,
        _ openMessageRequest: ChatOpenMessageRequest?,
        _ completion: @escaping (ChatViewController?) -> Void
    ) -> Void

    static func open(
        _ item: SearchResultsViewController.Datasource,
        updater: ChatSearchResultsController,
        dismissSearch: @escaping DismissSearch,
        reload: @escaping () -> Void,
        onUnavailable: @escaping (LastChatsSearchUnavailablePresentation) -> Void = { _ in },
        openNewChat: OpenNewChat
    ) {
        let outcome = SearchResultOpenRequestFactory.outcome(
            for: item,
            activeGeneration: updater.activeQueryGeneration
        )

        if case .unavailable(let reason) = outcome {
            dismissSearch(.staysOnSource)
            onUnavailable(.make(reason: reason))
            return
        }

        if let vc = updater.currentVc,
           vc.jid == item.jid,
           vc.owner == item.owner,
           vc.conversationType == item.conversationType {
            dismissSearch(.staysOnSource)
            showMessageJumpIfNeeded(outcome, in: vc)
            return
        }

        let openMessageRequest: ChatOpenMessageRequest?
        if case .message(let request) = outcome {
            openMessageRequest = request
        } else {
            openMessageRequest = nil
        }
        dismissSearch(.opensNewChat)
        openNewChat(item, openMessageRequest) { chatVc in
            guard let chatVc else { return }
            updater.currentVc = chatVc
        }
    }

    private static func showMessageJumpIfNeeded(
        _ outcome: LastChatsSearchRouteOutcome,
        in chatViewController: ChatViewController
    ) {
        guard case .message(let request) = outcome else { return }
        chatViewController.queueOpenMessageRequest(
            request,
            hooks: ChatAnchorExecutionHooks(
                direction: .up,
                animatedScroll: true,
                onFailed: {},
                onPositioned: nil
            )
        )
    }
}

final class ChatSearchResultsController: NSObject, UISearchResultsUpdating {
    typealias Section = SearchResultsViewController.Section
    typealias Datasource = SearchResultsViewController.Datasource
    typealias SearchRequest = SearchResultsViewController.SearchRequest

    static var placeholderText: String {
        SearchResultsViewController.searchPlaceholderText
    }

    internal var chatsDatasource: [Datasource] = []
    internal var groupsDatasource: [Datasource] = []
    internal var messagesDatasource: [Datasource] = []
    private(set) var notificationsDatasource: [Datasource] = []
    private(set) var notificationsOnly = false
    private var searchTokens = [NotificationToken]()
    internal var isLoadingDone: Bool = true
    internal var sections: [Section] = []
    internal weak var currentVc: ChatViewController?
    internal var onSnapshotChanged: (() -> Void)?
    internal var activeQueryGeneration: UInt64 {
        pipeline.snapshot.generation
    }

    private let bag = DisposeBag()
    private let searchObserver: BehaviorRelay<String?> = BehaviorRelay(value: nil)
    private var usesInjectedSnapshot: Bool = false
    private var activeInputQuery: String?
    private var pipeline = LastChatsSearchPipeline()
    private var localPageCancellations: [LastChatsSearchProviderID: LastChatsSearchCancellationToken] = [:]
    private var presentationByStableID: [String: (revision: UInt64, datasource: Datasource)] = [:]

    private struct RemoteArchiveEngineBinding {
        let scope: ArchiveSearchScope
        let clientQueryID: String
    }

    private var remoteArchiveEngineBindings: [LastChatsSearchProviderID: RemoteArchiveEngineBinding] = [:]
    private var remoteArchiveEngineRequests: [LastChatsSearchProviderID: LastChatsSearchPageRequest] = [:]
    private var remoteArchiveEngineStateTasks: [LastChatsSearchProviderID: Task<Void, Never>] = [:]

    internal lazy var enabledAccounts: [String] = {
        do {
            let realm = try WRealm.safe()
            return realm
                .objects(AccountStorageItem.self)
                .filter("enabled == %@", true)
                .compactMap { $0.jid }
        } catch {
            return []
        }
    }()

    override init() {
        super.init()
        subscribe()
    }

    func updateSearchResults(for searchController: UISearchController) {
        updateSearchResults(with: searchController.searchBar.text)
    }

    internal func updateSearchResults(with text: String?) {
        let normalized = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if activeInputQuery != normalized {
            cancelActiveSearch(clearPresentation: normalized.isEmpty)
            activeInputQuery = normalized.isEmpty ? nil : normalized
        }
        searchObserver.accept(text)

        guard text?.isEmpty ?? true else { return }
        reset()
    }

    internal func shouldShowResults(for searchController: UISearchController) -> Bool {
        shouldShowResults(
            isActive: searchController.isActive,
            query: searchController.searchBar.text
        )
    }

    internal func shouldShowResults(isActive: Bool, query: String?) -> Bool {
        (isActive || usesInjectedSnapshot)
            && (query?.isNotEmpty ?? false)
    }

    internal func reset() {
        cancelActiveSearch(clearPresentation: true)
        activeInputQuery = nil
        usesInjectedSnapshot = false
        chatsDatasource = []
        groupsDatasource = []
        messagesDatasource = []
        notificationsDatasource = []
        sections = []
        isLoadingDone = true
        onSnapshotChanged?()
    }

    internal func replaceSnapshot(
        chats: [Datasource] = [],
        groups: [Datasource] = [],
        messages: [Datasource] = [],
        notifications: [Datasource] = [],
        isLoadingDone: Bool = true
    ) {
        cancelActiveSearch(clearPresentation: true)
        usesInjectedSnapshot = true
        chatsDatasource = chats
        groupsDatasource = groups
        messagesDatasource = messages
        notificationsDatasource = notifications
        self.isLoadingDone = isLoadingDone
        updateSections()
        onSnapshotChanged?()
    }

    internal func numberOfSections() -> Int {
        sections.count
    }

    internal func numberOfRows(in section: Int) -> Int {
        guard sections.indices.contains(section) else { return 0 }
        switch sections[section].kind {
        case .contacts:
            return chatsDatasource.count
        case .groups:
            return groupsDatasource.count
        case .notifications:
            return notificationsDatasource.count
        case .messages:
            return messagesDatasource.count
        }
    }

    internal func titleForHeader(in section: Int) -> String? {
        guard sections.indices.contains(section) else { return nil }
        return sections[section].header
    }

    internal func item(at indexPath: IndexPath) -> Datasource? {
        guard sections.indices.contains(indexPath.section) else { return nil }
        switch sections[indexPath.section].kind {
        case .contacts:
            guard chatsDatasource.indices.contains(indexPath.row) else {
                return nil
            }
            return chatsDatasource[indexPath.row]
        case .groups:
            guard groupsDatasource.indices.contains(indexPath.row) else {
                return nil
            }
            return groupsDatasource[indexPath.row]
        case .notifications:
            guard notificationsDatasource.indices.contains(indexPath.row) else { return nil }
            return notificationsDatasource[indexPath.row]
        case .messages:
            guard messagesDatasource.indices.contains(indexPath.row) else {
                return nil
            }
            return messagesDatasource[indexPath.row]
        }
    }

    internal func configureSearchResultCell(_ cell: ChatListTableViewCell, at indexPath: IndexPath) {
        guard let item = item(at: indexPath) else { return }
        configureSearchResultCell(cell, with: item)
    }

    internal func configureSearchResultCell(_ cell: ChatListTableViewCell, with item: Datasource) {
        cell.configure(
            item.jid,
            owner: item.owner,
            username: item.username,
            attributedUsername: item.attributedUsername,
            message: item.message,
            date: item.date,
            deliveryState: item.state,
            isMute: item.isMute,
            isSynced: item.isSynced,
            isGroupchat: [.groupchat, .incognitoChat].contains(item.entity),
            status: item.status,
            entity: item.entity,
            conversationType: item.conversationType,
            unread: item.unread,
            unreadString: item.unreadString,
            hasUnreadMention: item.hasUnreadMention,
            indicator: item.color,
            isDraft: item.isDraft,
            isAttachment: item.hasAttachment,
            groupchatNickname: item.userNickname,
            isSystem: item.isSystemMessage,
            isPinned: item.isPinned,
            subRequest: item.subRequest,
            avatarUrl: item.avatarUrl,
            hasErrorInChat: item.hasErrorInChat,
            verAction: item.isVerificationActionRequired
        )
        if let hit = item.notification {
            // The chat list uses plain UILabel.text for unstyled fields. Build
            // each result from the sanitized hit, including on query changes.
            for (label, field) in [(cell.usernameLabel, hit.title), (cell.messageLabel, hit.body)] {
                let text = NSAttributedString(string: field, attributes: [
                    .font: label.font as Any, .foregroundColor: label.textColor as Any
                ])
                label.attributedText = NotificationSearchMatch.highlighted(text, query: hit.searchQuery)
            }
            let symbol: String
            switch hit.category {
            case .mention: symbol = "at"
            case .device: symbol = "checkmark.shield"
            default: symbol = "info.circle"
            }
            cell.avatarView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24))
        }
        cell.setMask()

        let isSelected = isCurrentSearchResult(item)
        cell.applyPlainGroupedSystemBackground(
            selectedColor: isSelected
                ? AccountSelectionHighlightStyle.tint50(
                    owner: item.owner,
                    fallbackOwners: Set(enabledAccounts)
                )
                : nil,
            isSelected: isSelected,
            usesHighlightedStateForSelection: false,
            usesStateDrivenSelection: false
        )
    }

    internal func isCurrentSearchResult(_ item: Datasource) -> Bool {
        guard let currentVc else { return false }

        return currentVc.jid == item.jid
            && currentVc.owner == item.owner
            && currentVc.conversationType == item.conversationType
    }

    private func subscribe() {
        NotificationCenter.default.rx.notification(MessageDeleteManager.archiveSearchHistoryDidChange)
            .subscribe(onNext: { [weak self] notification in
                guard let self, let query = self.activeInputQuery, self.pipeline.snapshot.query == query,
                      let changed = notification.userInfo?["conversations"] as? Set<ArchiveConversationKey>,
                      changed.contains(where: { self.enabledAccounts.contains($0.owner) }) else { return }
                self.updateDatasource(query)
            }).disposed(by: bag)
        searchObserver
            .asObservable()
            .skip(1)
            .distinctUntilChanged()
            .debounce(.milliseconds(300), scheduler: MainScheduler.asyncInstance)
            .subscribe { [weak self] searchText in
                self?.updateDatasource(searchText)
            } onError: { _ in

            } onCompleted: {

            } onDisposed: {

            }
            .disposed(by: bag)
    }

    private func updateSections() {
        sections = SearchResultsViewController.makeSections(
            hasContacts: chatsDatasource.isNotEmpty,
            hasGroups: groupsDatasource.isNotEmpty,
            hasMessages: messagesDatasource.isNotEmpty
        )
        if notificationsDatasource.isEmpty { notificationsOnly = false }
        if notificationsOnly { sections.removeAll() }
        if !notificationsDatasource.isEmpty {
            sections.append(Section(header: L10n.text("notifications__screen__title", fallback: "Notifications"),
                                    footer: "", kind: .notifications))
        }
    }

    func toggleNotificationResults() {
        notificationsOnly.toggle()
        updateSections()
        onSnapshotChanged?()
    }

    private static func isGroupSearchResult(_ item: Datasource) -> Bool {
        guard item.conversationType == .group || item.conversationType == .channel else {
            if let entity = item.entity {
                return [.groupchat, .incognitoChat, .privateChat].contains(entity)
            }
            return false
        }
        return true
    }

    private func cancelActiveSearch(clearPresentation: Bool) {
        searchTokens.forEach { $0.invalidate() }
        searchTokens.removeAll()
        notificationsOnly = false
        pipeline.cancel()
        localPageCancellations.values.forEach { $0.cancel() }
        localPageCancellations.removeAll(keepingCapacity: false)
        remoteArchiveEngineStateTasks.values.forEach { $0.cancel() }
        remoteArchiveEngineStateTasks.removeAll(keepingCapacity: false)
        let bindings = remoteArchiveEngineBindings
        remoteArchiveEngineBindings.removeAll(keepingCapacity: false)
        remoteArchiveEngineRequests.removeAll(keepingCapacity: false)
        bindings.forEach { provider, binding in
            guard case .remoteArchive(let owner) = provider,
                  let account = AccountManager.shared.find(for: owner) else {
                return
            }
            Task {
                await account.archiveEngine.cancelSearch(
                    scope: binding.scope,
                    clientQueryID: binding.clientQueryID
                )
            }
        }
        if clearPresentation {
            presentationByStableID.removeAll(keepingCapacity: false)
        }
    }

    private func updateDatasource(_ searchText: String?) {
        let normalized = searchText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard normalized.isNotEmpty else {
            reset()
            return
        }

        cancelActiveSearch(clearPresentation: true)
        activeInputQuery = normalized
        observeNotificationSearch(normalized)
        usesInjectedSnapshot = false
        let requests = pipeline.begin(
            query: normalized,
            providers: normalized.count < 2 ? [.localDirectory] : LastChatsSearchProviderPlan.make(enabledOwners: enabledAccounts)
        )
        isLoadingDone = requests.isEmpty
        applyPipelineSnapshot()
        requests.forEach(startPage)
    }

    private func observeNotificationSearch(_ query: String) {
        guard query.count >= 2, let realm = try? WRealm.safe() else { return }
        let accounts = realm.objects(AccountStorageItem.self).filter("enabled == true")
        #if DEBUG || CHAT_PERFORMANCE_LAB
        if GlobalSearchMockFixture.isEnabled { return }
        #endif
        enabledAccounts = Array(accounts.map(\.jid))
        searchTokens.append(accounts.observe(keyPaths: ["enabled", "jid"]) { [weak self] change in
            guard case .update(let rows, _, _, _) = change, let self, self.activeInputQuery == query,
                  Set(rows.map(\.jid)) != Set(self.enabledAccounts) else { return }
            self.updateDatasource(query)
        })
        let rows = NotificationsSupport.notifications(in: realm, owners: enabledAccounts)
        searchTokens.append(rows.observe { [weak self] change in
            guard case .update = change, let self, self.activeInputQuery == query,
                  let realm = try? WRealm.safe(),
                  let request = self.pipeline.refreshNotifications(keepingRemote: { target in
                      if case .absent = GlobalNotificationSearch.match(target, in: realm) { return true }
                      return false
                  }) else { return }
            self.startLocalPage(request)
        })
    }

    private func startPage(_ request: LastChatsSearchPageRequest) {
        switch request.provider {
        case .remoteArchive:
            startRemotePage(request)
        case .localDirectory, .localMessages, .encryptedMessages, .localNotifications:
            startLocalPage(request)
        }
    }

    private func startLocalPage(_ request: LastChatsSearchPageRequest) {
        #if DEBUG || CHAT_PERFORMANCE_LAB
        // Exercise the remote hit explicitly. The same message is present in
        // the in-memory chat store, where local search would otherwise win the
        // normal deduplication and hide the remote result.
        if GlobalSearchMockFixture.isEnabled,
           ProcessInfo.processInfo.arguments.contains("--xabber-global-search-native-route"),
           request.provider == .localMessages {
            receive(.page(LastChatsSearchProviderPage(request: request, items: [], nextCursor: nil)))
            receive(.finished(request))
            return
        }
        #endif
        localPageCancellations[request.provider]?.cancel()
        let loader = LastChatsSearchLocalPageLoader(enabledOwners: enabledAccounts)
        let executor = LastChatsSearchBackgroundPageExecutor(loader: loader.load)
        localPageCancellations[request.provider] = executor.load(request: request) { [weak self] page in
            guard let self else { return }
            self.localPageCancellations.removeValue(forKey: request.provider)
            self.receive(.page(page))
            if page.nextCursor == nil {
                self.receive(.finished(request))
            }
        }
    }

    private func receive(_ event: LastChatsSearchProviderEvent) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.receive(event)
            }
            return
        }
        guard pipeline.receive(event) else { return }
        applyPipelineSnapshot()
    }

    internal func loadNextSearchPageIfNeeded(at indexPath: IndexPath) {
        guard sections.indices.contains(indexPath.section),
              [.notifications, .messages].contains(sections[indexPath.section].kind),
              indexPath.row >= max(0, numberOfRows(in: indexPath.section) - 12) else { return }
        let notificationSection = sections[indexPath.section].kind == .notifications
        LastChatsSearchProviderPlan.make(enabledOwners: enabledAccounts).forEach { provider in
            switch provider {
            case .localNotifications: guard notificationSection else { return }
            case .remoteArchive: break
            default: guard !notificationSection else { return }
            }
            guard let request = pipeline.requestNextPage(for: provider) else { return }
            startPage(request)
        }
    }

    private func startRemotePage(_ request: LastChatsSearchPageRequest) {
        guard case .remoteArchive(let owner) = request.provider else {
            receive(.failed(request, reason: .providerUnavailable))
            return
        }

        #if DEBUG || CHAT_PERFORMANCE_LAB
        if GlobalSearchMockFixture.isEnabled && owner == GlobalSearchMockFixture.owner {
            let body = "Meet me in the garden"
            let messages: [LastChatsSearchItem]
            if body.localizedCaseInsensitiveContains(request.query) {
                let hit = ArchiveSearchMessage(primaryID: "", archiveID: "archive-1", messageID: "",
                    owner: owner, conversationJID: GlobalSearchMockFixture.peer, conversationTypeRaw: ClientSynchronizationManager.ConversationType.regular.rawValue,
                    body: body, date: Date(timeIntervalSince1970: 1_700_000_000 + 42 * 60), outgoing: false, deliveryStateRaw: 0,
                    groupAuthorID: nil, groupAuthorNickname: nil, groupAuthorAvatarURL: nil, sourceArchiveJID: owner)
                messages = [LastChatsSearchLocalPageLoader.messageProjection(hit, request: request)]
            } else {
                messages = []
            }
            receive(.page(LastChatsSearchProviderPage(request: request, items: messages, nextCursor: nil)))
            receive(.finished(request))
            return
        }
        #endif

        guard let account = AccountManager.shared.find(for: owner) else {
            DispatchQueue.main.async { [weak self] in
                self?.receive(.failed(request, reason: .providerUnavailable))
            }
            return
        }
        let scope = ArchiveSearchScope.accountAll(owner: owner)
        let clientQueryID: String
        if request.ordinal == 0 {
            clientQueryID = UUID().uuidString
        } else if let binding = remoteArchiveEngineBindings[request.provider], binding.scope == scope {
            clientQueryID = binding.clientQueryID
        } else {
            receive(.failed(request, reason: .providerUnavailable))
            return
        }
        remoteArchiveEngineRequests[request.provider] = request

        if request.ordinal == 0 {
            remoteArchiveEngineStateTasks[request.provider]?.cancel()
            let binding = RemoteArchiveEngineBinding(
                scope: scope,
                clientQueryID: clientQueryID
            )
            remoteArchiveEngineBindings[request.provider] = binding
            remoteArchiveEngineStateTasks[request.provider] = Task { [weak self, weak account] in
                guard let account else { return }
                let states = await account.archiveEngine.searchStates(for: scope)
                _ = await account.archiveEngine.startSearch(
                    ArchiveSearchIntent(
                        clientQueryID: clientQueryID,
                        scope: scope,
                        query: request.query
                    )
                )
                for await state in states {
                    guard !Task.isCancelled else { return }
                    self?.receiveRemoteArchiveEngineState(
                        state,
                        provider: request.provider,
                        binding: binding
                    )
                }
            }
            return
        }

        guard remoteArchiveEngineBindings[request.provider]?.clientQueryID == clientQueryID else {
            receive(.failed(request, reason: .cancelled))
            return
        }
        Task { [weak self, weak account] in
            guard let account else { return }
            let accepted = await account.archiveEngine.requestNextSearchPage(
                scope: scope,
                clientQueryID: clientQueryID
            )
            guard !accepted else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.remoteArchiveEngineRequests[request.provider] == request else {
                    return
                }
                self.receive(.failed(request, reason: .queryFailed))
            }
        }
    }

    private func receiveRemoteArchiveEngineState(
        _ state: ArchiveSearchState,
        provider: LastChatsSearchProviderID,
        binding: RemoteArchiveEngineBinding
    ) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.receiveRemoteArchiveEngineState(
                    state,
                    provider: provider,
                    binding: binding
                )
            }
            return
        }
        guard remoteArchiveEngineBindings[provider]?.clientQueryID == binding.clientQueryID,
              let request = remoteArchiveEngineRequests[provider],
              request.generation == pipeline.snapshot.generation else {
            return
        }

        let snapshot: ArchiveSearchSnapshot
        switch state {
        case .loading(let loading):
            guard loading.clientQueryID == binding.clientQueryID else { return }
            isLoadingDone = false
            onSnapshotChanged?()
            return
        case .results(let results):
            snapshot = results
        case .retryableFailure(let retained, let failure):
            guard retained.clientQueryID == binding.clientQueryID else { return }
            if failure.canRetry, let continuation = retained.continuationCursor {
                receive(
                    .page(
                        LastChatsSearchProviderPage(
                            request: request,
                            items: [],
                            nextCursor: LastChatsSearchCursor(opaque: continuation)
                        )
                    )
                )
            } else if failure.canRetry {
                // Keep the first-page request owned by the pipeline. The
                // archive engine resumes it after reconnect; marking the
                // provider terminal here would make that valid receipt stale.
                isLoadingDone = true
                onSnapshotChanged?()
            } else {
                receive(.failed(request, reason: .queryFailed))
            }
            return
        }

        guard snapshot.clientQueryID == binding.clientQueryID,
              let page = snapshot.residentPages.last(where: {
                  $0.requestCursor.flatMap(ArchiveCursor.init(rawValue:)) ==
                      request.cursor.flatMap { ArchiveCursor(rawValue: $0.opaque) }
              }) else {
            return
        }
        let executor = LastChatsSearchBackgroundPageExecutor { request in
            let realm = try? WRealm.safe()
            let items = page.messages.prefix(request.limit).compactMap { hit -> LastChatsSearchItem? in
                if hit.conversationTypeRaw == XMPPNotificationsManager.xmlns || hit.notification != nil {
                    guard let realm else { return nil }
                    return GlobalNotificationSearch.remote(hit, request: request, in: realm)
                }
                return LastChatsSearchLocalPageLoader.messageProjection(hit, request: request)
            }
            return LastChatsSearchProviderPage(request: request, items: items,
                nextCursor: page.continuationCursor.map(LastChatsSearchCursor.init(opaque:)))
        }
        localPageCancellations[provider]?.cancel()
        localPageCancellations[provider] = executor.load(request: request) { [weak self] projected in
            guard let self, self.remoteArchiveEngineRequests[provider] == request else { return }
            self.localPageCancellations[provider] = nil
            self.receive(.page(projected))
            if page.isComplete {
                self.receive(.finished(request))
            } else if projected.items.isEmpty, projected.nextCursor != request.cursor,
                      let next = self.pipeline.requestNextPage(for: provider) {
                self.startPage(next)
            }
        }
    }

    internal final func replaceMessageStorageItemsForTesting(
        _ messageItems: [MessageStorageItem],
        provenanceByPrimary: [String: LastChatsSearchResultProvenance] = [:]
    ) throws {
        var seen = Set<String>()
        messagesDatasource = try messageItems.compactMap { item in
            guard seen.insert(item.primary).inserted else { return nil }
            return try localMessageRow(item, provenance: provenanceByPrimary[item.primary])
        }
        updateSections()
        onSnapshotChanged?()
    }

    private func localMessageRow(_ messageItem: MessageStorageItem, provenance: LastChatsSearchResultProvenance?) throws -> Datasource? {
        let realm = try WRealm.safe()
        guard let item = realm.object(
            ofType: LastChatsStorageItem.self,
            forPrimaryKey: LastChatsStorageItem.genPrimary(
                jid: messageItem.opponent,
                owner: messageItem.owner,
                conversationType: messageItem.conversationType
            )
        ) else {
            return nil
        }

        if (XMPPJID(string: item.jid)?.isServer ?? false) && item.conversationType != .saved {
            return nil
        }

        let date = messageItem.date
        var message: String = messageItem.previewBody
        var isAttachment: Bool = [
            MessageStorageItem.MessageDisplayType.sticker,
            MessageStorageItem.MessageDisplayType.call
        ].contains(messageItem.displayAs)
        if !isAttachment,
           let authMessageMetadata = messageItem.systemMetadata?["auth_message"] as? Bool,
           authMessageMetadata {
            isAttachment = true
        }

        let isInvite = false
        var nickname: String? = nil
        var isSystemMessage: Bool = [.system].contains(messageItem.displayAs)
        if LastChatMessagePreviewPolicy.shouldShowEmptyEncryptedPlaceholder(
            for: item,
            message: messageItem
        ) {
            message = L10n.text("chat__empty_conversation__encrypted_message_placeholder", fallback: "Write your encrypted messages here")
            isSystemMessage = true
        }

        let username = item.rosterItem?.displayName ?? item.jid
        var attributedUsername: NSAttributedString? = nil
        let primaryResource = item.rosterItem?.getPrimaryResource()
        let entity: RosterItemEntity = {
            if item.conversationType == .group {
                return primaryResource?.entity ?? .groupchat
            }
            return primaryResource?.entity ?? .contact
        }()

        if item.conversationType.isEncrypted {
            let attributedTitle: NSMutableAttributedString = NSMutableAttributedString()
            let indicatorAttach = NSTextAttachment()
            var color: UIColor = .label
            do {
                let realm = try WRealm.safe()
                let collectionJid = realm
                    .objects(SignalDeviceStorageItem.self)
                    .filter("jid == %@ AND owner == %@ AND isInDeviceList == true", item.jid, item.owner)
                if collectionJid.count == 0 {
                    color = .secondaryLabel
                    indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.secondaryLabel)
                    attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                } else if collectionJid.contains(where: { $0.state == .fingerprintChanged || $0.state == .revoked }) {
                    color = .systemRed
                    indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemRed)
                    attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                } else if collectionJid.contains(where: { $0.state != .trusted }) {
                    color = .systemOrange
                    indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemOrange)
                    attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                } else if collectionJid.contains(where: { $0.isTrustedByCertificate }) {
                    color = .systemGreen
                    indicatorAttach.image = UIImage(systemName: "lock.circle.fill")?.withTintColor(.systemGreen)
                    attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                } else {
                    color = .systemGreen
                    indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.systemGreen)
                    attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                }
            } catch {
                DDLogDebug("ChatSearchResultsController: \(#function). \(error.localizedDescription)")
            }

            attributedTitle.append(NSAttributedString(string: username, attributes: [
                .foregroundColor: color,
                .font: UIFont.systemFont(ofSize: 17, weight: .medium)
            ]))
            attributedUsername = attributedTitle as NSAttributedString
        }

        let searchProvenance = provenance
            ?? SearchResultMessageProvenanceFactory.make(for: messageItem)
        return Datasource(
            jid: messageItem.opponent,
            owner: messageItem.owner,
            username: username,
            attributedUsername: attributedUsername,
            message: message,
            date: date,
            state: messageItem.outgoing ? messageItem.state : nil,
            isMute: false,
            isSynced: false,
            status: primaryResource?.status ?? .offline,
            entity: entity,
            conversationType: item.conversationType,
            unread: 0,
            unreadString: isInvite ? "1" : nil,
            hasUnreadMention: item.hasUnreadMention,
            color: AccountManager.shared.users.count <= 1 ? .clear : AccountColorManager.shared.primaryColor(for: item.owner),
            isDraft: false,
            hasAttachment: isAttachment,
            userNickname: nickname,
            isSystemMessage: isSystemMessage,
            isPinned: false,
            subRequest: false,
            isEncrypted: item.conversationType.isEncrypted,
            avatarUrl: item.rosterItem?.avatarUrl,
            hasErrorInChat: false,
            updateTS: item.updateTS,
            isVerificationActionRequired: false,
            messageArchiveId: SearchResultMessageProvenanceFactory
                .strictMAMArchiveID(for: messageItem),
            searchProvenance: searchProvenance
        )
    }

    private func applyPipelineSnapshot() {
        do {
            usesInjectedSnapshot = false
            chatsDatasource = []
            groupsDatasource = []
            let snapshot = pipeline.snapshot
            notificationsDatasource = []
            guard snapshot.query?.isNotEmpty == true else {
                messagesDatasource = []
                isLoadingDone = true
                updateSections()
                onSnapshotChanged?()
                return
            }

            let provenanceByStoragePrimary = Dictionary(
                snapshot.items.compactMap { projection in
                    projection.provenance.map { (projection.storagePrimary, $0) }
                },
                uniquingKeysWith: { _, newest in newest }
            )

            let realm = try WRealm.safe()
            let chats = snapshot.items.compactMap { projection -> LastChatsStorageItem? in
                guard projection.kind == .conversation else { return nil }
                return realm.object(
                    ofType: LastChatsStorageItem.self,
                    forPrimaryKey: projection.storagePrimary
                )
            }
            let roster = snapshot.items.compactMap { projection -> RosterStorageItem? in
                guard projection.kind == .roster else { return nil }
                return realm.object(
                    ofType: RosterStorageItem.self,
                    forPrimaryKey: projection.storagePrimary
                )
            }

            let chatResults: [Datasource] = chats.compactMap { item -> Datasource? in
                if (XMPPJID(string: item.jid)?.isServer ?? false) && item.conversationType != .saved {
                    return nil
                }
                let blankMessageText: String = "Start messaging here".localizeString(id: "chat_message_start_messaging", arguments: [])
                let subscriptionRequest: Bool = item.rosterItem?.isThereSubscriptionRequest() ?? false
                let primaryResource = item.rosterItem?.getPrimaryResource()
                let entity = primaryResource?.entity ?? (item.conversationType == .group ? RosterItemEntity.groupchat : .contact)
                let date = item.messageDate == Date(timeIntervalSince1970: 0) ? nil : item.messageDate
                var message: String

                if let lastMessage = item.lastMessage {
                    message = lastMessage.displayedBody()
                    if message.isEmpty || lastMessage.isDeleted {
                        message = blankMessageText
                    }
                } else if item.conversationType == .saved {
                    let usersCount = AccountManager.shared.users.count
                    message = usersCount > 1 ? item.owner : L10n.text("saved_messages__placeholder__save_messages_here", fallback: "Save messages here")
                } else {
                    message = blankMessageText
                }

                var isDraft: Bool = false
                if let draft = item.draftMessage {
                    message = draft
                    isDraft = true
                }
                if item.conversationType != .group {
                    if let action = CommonChatStatesManager.shared.actionText(for: item.jid, owner: item.owner) {
                        message = action
                    }
                }
                var isAttachment: Bool = [
                    MessageStorageItem.MessageDisplayType.sticker,
                    MessageStorageItem.MessageDisplayType.call
                ].contains(item.lastMessage?.displayAs ?? .text)
                if !isAttachment,
                   let authMessageMetadata = item.lastMessage?.systemMetadata?["auth_message"] as? Bool,
                   authMessageMetadata {
                    isAttachment = true
                }

                let isInvite = false
                let nickname: String? = item.lastMessage?.groupchatDisplayedNickname
                var isSystemMessage: Bool = [.system].contains(item.lastMessage?.displayAs ?? .text)
                if LastChatMessagePreviewPolicy.shouldShowEmptyEncryptedPlaceholder(
                    for: item,
                    message: item.lastMessage
                ) {
                    message = L10n.text("chat__empty_conversation__encrypted_message_placeholder", fallback: "Write your encrypted messages here")
                    isSystemMessage = true
                }
                if item.lastMessage == nil {
                    isSystemMessage = true
                }

                let username = item.rosterItem?.displayName ?? item.jid
                var attributedUsername: NSAttributedString? = nil
                var isVerificationActionRequired: Bool = false

                if item.conversationType.isEncrypted {
                    let attributedTitle: NSMutableAttributedString = NSMutableAttributedString()
                    let indicatorAttach = NSTextAttachment()
                    var color: UIColor = .label
                    do {
                        let realm = try WRealm.safe()
                        let collectionJid = realm
                            .objects(SignalDeviceStorageItem.self)
                            .filter("jid == %@ AND owner == %@ AND isInDeviceList == true", item.jid, item.owner)
                        if collectionJid.count == 0 {
                            color = .secondaryLabel
                            indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.secondaryLabel)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else if collectionJid.contains(where: { $0.state == .fingerprintChanged || $0.state == .revoked }) {
                            color = .systemRed
                            indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemRed)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else if collectionJid.contains(where: { $0.state != .trusted }) {
                            color = .systemOrange
                            indicatorAttach.image = UIImage(systemName: "exclamationmark.triangle.fill")?.withTintColor(.systemOrange)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else if collectionJid.contains(where: { $0.isTrustedByCertificate }) {
                            color = .systemGreen
                            indicatorAttach.image = UIImage(systemName: "lock.circle.fill")?.withTintColor(.systemGreen)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        } else {
                            color = .systemGreen
                            indicatorAttach.image = UIImage(systemName: "lock.fill")?.withTintColor(.systemGreen)
                            attributedTitle.append(NSAttributedString(attachment: indicatorAttach))
                        }

                        let verificationInstance = realm.objects(VerificationSessionStorageItem.self).filter("owner == %@ AND jid == %@", item.owner, item.jid).first
                        if verificationInstance != nil &&
                            [.receivedRequest, .receivedRequestAccept].contains((verificationInstance! as VerificationSessionStorageItem).state) {
                            isVerificationActionRequired = true
                        }
                    } catch {
                        DDLogDebug("ChatSearchResultsController: \(#function). \(error.localizedDescription)")
                    }

                    attributedTitle.append(NSAttributedString(string: username, attributes: [
                        .foregroundColor: color,
                        .font: UIFont.systemFont(ofSize: 17, weight: .medium)
                    ]))
                    attributedUsername = attributedTitle as NSAttributedString
                }

                return Datasource(
                    jid: item.jid,
                    owner: item.owner,
                    username: username,
                    attributedUsername: attributedUsername,
                    message: message,
                    date: date,
                    state: item.lastMessage?.outgoing ?? true ? item.lastMessage?.state ?? nil : nil,
                    isMute: item.isMuted,
                    isSynced: item.isSynced,
                    status: primaryResource?.status ?? .offline,
                    entity: entity,
                    conversationType: item.conversationType,
                    unread: item.lastMessage?.outgoing ?? false ? 0 : item.unread,
                    unreadString: isInvite ? "1" : nil,
                    hasUnreadMention: item.hasUnreadMention,
                    color: AccountManager.shared.users.count <= 1 ? .clear : AccountColorManager.shared.primaryColor(for: item.owner),
                    isDraft: isDraft,
                    hasAttachment: isAttachment,
                    userNickname: nickname,
                    isSystemMessage: isSystemMessage,
                    isPinned: item.isPinned,
                    subRequest: (XMPPJID(string: item.jid)?.isServer ?? true) ? false : subscriptionRequest,
                    isEncrypted: item.conversationType.isEncrypted,
                    avatarUrl: item.rosterItem?.avatarMinUrl ?? item.rosterItem?.avatarMaxUrl ?? item.rosterItem?.oldschoolAvatarKey,
                    hasErrorInChat: item.hasErrorInChat,
                    updateTS: item.updateTS,
                    isVerificationActionRequired: isVerificationActionRequired,
                    messageArchiveId: nil,
                    searchProvenance: provenanceByStoragePrimary[item.primary]
                )
            }

            chatsDatasource = chatResults.filter { !Self.isGroupSearchResult($0) }
            groupsDatasource = chatResults.filter { Self.isGroupSearchResult($0) }

            let jids = Set((chatsDatasource + groupsDatasource).compactMap { [$0.owner, $0.jid].prp() })
            let rosterResults: [Datasource] = roster.compactMap({ item -> Datasource? in
                if jids.contains([item.owner, item.jid].prp()) { return nil }
                let primaryResource = item.getPrimaryResource()
                let conversationType = item.isContact
                    ? ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular
                    : .group
                let entity = primaryResource?.entity ?? (item.isContact ? RosterItemEntity.contact : .groupchat)
                return Datasource(
                    jid: item.jid,
                    owner: item.owner,
                    username: item.displayName,
                    attributedUsername: nil,
                    message: "Start messaging here".localizeString(id: "chat_message_start_messaging", arguments: []),
                    date: nil,
                    state: nil,
                    isMute: false,
                    isSynced: true,
                    status: primaryResource?.status ?? .offline,
                    entity: entity,
                    conversationType: conversationType,
                    unread: 0,
                    unreadString: nil,
                    hasUnreadMention: false,
                    color: AccountManager.shared.users.count <= 1 ? .clear : AccountColorManager.shared.primaryColor(for: item.owner),
                    isDraft: false,
                    hasAttachment: false,
                    userNickname: nil,
                    isSystemMessage: true,
                    isPinned: false,
                    subRequest: false,
                    isEncrypted: conversationType.isEncrypted,
                    avatarUrl: item.avatarUrl,
                    hasErrorInChat: false,
                    updateTS: 0,
                    isVerificationActionRequired: false,
                    messageArchiveId: nil,
                    searchProvenance: provenanceByStoragePrimary[item.primary]
                )
            })
            chatsDatasource.append(contentsOf: rosterResults.filter { !Self.isGroupSearchResult($0) })
            groupsDatasource.append(contentsOf: rosterResults.filter { Self.isGroupSearchResult($0) })
            notificationsDatasource = snapshot.items.compactMap { projection in
                guard let hit = projection.notification, enabledAccounts.contains(hit.target.owner) else { return nil }
                return Datasource.notificationRow(hit)
            }
            messagesDatasource = try snapshot.items.compactMap { projection in
                guard projection.kind == .message else { return nil }
                if projection.archiveMessage != nil { return Datasource.archiveHit(projection) }
                guard let local = realm.object(ofType: MessageStorageItem.self, forPrimaryKey: projection.storagePrimary),
                      !local.isDeleted else { return nil }
                return try localMessageRow(local, provenance: projection.provenance)
            }
            isLoadingDone = !snapshot.isLoading
            updateSections()
            onSnapshotChanged?()
        } catch {
            DDLogDebug("ChatSearchResultsController: \(#function). \(error.localizedDescription)")
        }
    }

}

extension SearchResultsViewController: UITableViewDelegate {
    func tableView(
        _ tableView: UITableView,
        willDisplay cell: UITableViewCell,
        forRowAt indexPath: IndexPath
    ) {
        requestNextArchiveSearchPageIfNeeded(at: indexPath)
    }
}

#if DEBUG || CHAT_PERFORMANCE_LAB
/// Isolated UI harness for the production global-search controller.
final class GlobalSearchMockFixture: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    static let owner = "chat-performance-owner@invalid"
    static let peer = "chat-performance-peer@invalid"

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["XABBER_SEARCH_MOCK_UI_TEST"] == "1" &&
        ProcessInfo.processInfo.arguments.contains("--xabber-global-search-ui-fixture") &&
        ChatPerformanceUITestLaunchPolicy.descriptor() != nil &&
        Realm.Configuration.defaultConfiguration.inMemoryIdentifier != nil
    }

    private let updater = ChatSearchResultsController()
    private let search = UISearchBar()
    private let table = UITableView(frame: .zero, style: .insetGrouped)

    override func viewDidLoad() {
        super.viewDidLoad()
        precondition(Self.isEnabled)
        title = "Search fixture"
        view.backgroundColor = .systemBackground
        updater.enabledAccounts = [Self.owner]
        updater.onSnapshotChanged = { [weak self] in self?.table.reloadData() }

        search.delegate = self
        search.searchTextField.accessibilityIdentifier = "fixture.global.search"
        search.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(search)
        table.register(ChatListTableViewCell.self, forCellReuseIdentifier: ChatListTableViewCell.cellName)
        table.dataSource = self
        table.delegate = self
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)

        let clear = UIButton(type: .system)
        clear.setTitle("Clear", for: .normal)
        clear.accessibilityIdentifier = "fixture.global.clear"
        clear.addTarget(self, action: #selector(clearSearch), for: .touchUpInside)
        clear.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(clear)
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            search.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: clear.leadingAnchor),
            clear.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            clear.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            table.topAnchor.constraint(equalTo: search.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        updater.updateSearchResults(with: searchText)
    }

    @objc private func clearSearch() {
        search.text = ""
        updater.updateSearchResults(with: "")
    }

    func numberOfSections(in tableView: UITableView) -> Int { updater.numberOfSections() }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        updater.numberOfRows(in: section)
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        updater.titleForHeader(in: section)
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ChatListTableViewCell.cellName, for: indexPath) as! ChatListTableViewCell
        updater.configureSearchResultCell(cell, at: indexPath)
        cell.accessibilityIdentifier = "fixture.global.result.\(updater.item(at: indexPath)?.messageArchiveId ?? "unknown")"
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let item = updater.item(at: indexPath) else { return }
        search.endEditing(true)
        InPlaceSearchResultRouteHelper.open(
            item, updater: updater, dismissSearch: { _ in }, reload: {},
            openNewChat: { [weak self] item, request, completion in
                guard let self, let request,
                      request.owner == Self.owner, request.chatJid == Self.peer,
                      request.conversationType == .regular,
                      request.anchor.archiveCursor?.rawValue == "archive-1",
                      item.owner == Self.owner, item.jid == Self.peer,
                      let descriptor = ChatPerformanceUITestLaunchPolicy.descriptor(),
                      descriptor.openScenario == nil,
                      let navigationController = self.navigationController else {
                    completion(nil)
                    return
                }
                let destination = ChatPerformanceFixtureViewController(descriptor: descriptor)
                destination.globalSearchOpenRequest = request
                navigationController.pushViewController(destination, animated: true)
                completion(destination)
            }
        )
    }
}
#endif
