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
import CocoaLumberjack

extension LastChatsViewController: UITableViewDataSource {
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isShowingSearchResults {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: ChatListTableViewCell.cellName,
                for: indexPath
            ) as? ChatListTableViewCell else {
                fatalError()
            }
            chatSearchResultsController.configureSearchResultCell(cell, at: indexPath)
            #if DEBUG || CHAT_PERFORMANCE_LAB
            if GlobalSearchMockFixture.isEnabled,
               ProcessInfo.processInfo.arguments.contains("--xabber-global-search-native-route"),
               let item = chatSearchResultsController.item(at: indexPath),
               case .remoteArchive = item.searchProvenance?.provider {
                cell.accessibilityIdentifier = "fixture.global.native.result.\(item.messageArchiveId ?? "unknown")"
            }
            #endif
            return cell
        }

        guard let item = item(at: indexPath),
              let sectionKind = sectionKind(at: indexPath.section) else {
            fatalError()
        }

        if datasourceShowsSkeleton {
            guard let cell = tableView.dequeueReusableCell(withIdentifier: SkeletonCell.cellName, for: indexPath) as? SkeletonCell else {
                fatalError()
            }
            cell.applyContinuousSplitGlassBackground()
            return cell
        }

        switch sectionKind {
            case .chats:
                guard item.specialMessageKind == .none else {
                    fatalError()
                }
                guard let cell = tableView.dequeueReusableCell(withIdentifier: ChatListTableViewCell.cellName,
                                                               for: indexPath) as? ChatListTableViewCell else {
                    fatalError()
                }
                configureChatCell(cell, with: item)
                return cell
            case .specialMessages:
                guard item.specialMessageKind != .none else {
                    fatalError()
                }
                guard let cell = tableView.dequeueReusableCell(withIdentifier: SpecialMessageTableViewCell.cellName, for: indexPath) as? SpecialMessageTableViewCell else {
                    fatalError()
                }
                configureSpecialMessageCell(cell, with: item)
                return cell
        }
    }

    internal func configureChatCell(_ cell: ChatListTableViewCell, with item: Datasource) {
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
            groupchatAuthorColorKey: item.userColorKey,
            isSystem: item.isSystemMessage,
            isPinned: item.isPinned,
            subRequest: item.subRequest,
            avatarUrl: item.avatarUrl,
            hasErrorInChat: item.hasErrorInChat,
            verAction: item.isVerificationActionRequired
        )
        if item.hasBotMiniApp {
            let owner = item.owner
            let jid = item.jid
            let displayName = item.username
            let color = AccountColorManager.shared.colorForKey(item.botMiniAppColorKey).primary
            cell.setMiniAppAction(color: color) { [weak self] in
                self?.openBotMiniApp(owner: owner, jid: jid, displayName: displayName)
            }
        } else {
            cell.setMiniAppAction(nil)
        }
        if let thumbnail = item.stickerThumbnail {
            cell.applyStickerThumbnail(thumbnail, accessibilityLabel: item.message)
        }
        cell.setMask()
        #if DEBUG || CHAT_PERFORMANCE_LAB
        cell.accessibilityIdentifier =
            performanceChatRowAccessibilityIdentifierProvider?(item)
        #endif
        applyChatSelectionAppearance(cell, with: item)
    }

    internal func applyChatSelectionAppearance(_ cell: ChatListTableViewCell, with item: Datasource) {
        let isSelected = isSelectedChat(item)
        cell.applyPlainGroupedSystemBackground(
            selectedColor: isSelected
                ? AccountSelectionHighlightStyle.tint50(
                    owner: item.owner,
                    fallbackOwners: enabledAccounts.value
                )
                : nil,
            isSelected: isSelected,
            usesHighlightedStateForSelection: false,
            usesStateDrivenSelection: false
        )
    }

    internal func configureSpecialMessageCell(_ cell: SpecialMessageTableViewCell, with item: Datasource) {
        switch item.specialMessageKind {
        case .contact:
            cell.configure(
                title: L10n.text("last_chats__notification__new_contact_request", fallback: "New contact request"),
                subtitle: item.unread > 1 ? L10n.format("last_chats__subtitle__new_contact_requests_from_value_and_others", fallback: "New contact requests from: %@ and others", arguments: [String(describing: item.username)]) : L10n.format("last_chats__subtitle__new_contact_request_from_value", fallback: "New contact request from %@", arguments: [String(describing: item.username)]),
                avatars: item.avatars,
                owner: item.owner,
                key: "contact"
            )
        case .invite:
            cell.configure(
                title: L10n.text("last_chats__notification__new_invitations", fallback: "New invitations"),
                subtitle: item.unread > 1 ? L10n.format("last_chats__subtitle__join_new_groups_value_and_more", fallback: "Join new groups: %@ and more", arguments: [String(describing: item.username)]) : L10n.format("last_chats__subtitle__join_value", fallback: "Join %@", arguments: [String(describing: item.username)]),
                avatars: item.avatars,
                owner: item.owner,
                key: "invite"
            )
        case .none:
            return
        }
        cell.closeCallback = onCloseNotificationCallback
        cell.applyContinuousSplitGlassBackground()
    }
    
    public func onCloseNotificationCallback(_ key: String) {
        do {
            let realm = try WRealm.safe()
            let jids = realm.objects(AccountStorageItem.self).filter("enabled == true").toArray().compactMap { $0.jid }
            switch key {
                case "contact":
                    let requests = realm
                        .objects(UINotificationStorageItem.self)
                        .filter("owner IN %@ AND isRead == %@ AND kind_ == %@", jids, false, UINotificationStorageItem.Kind.contactRequest.rawValue)
                    try realm.write {
                        requests.forEach {
                            $0.isRead = true
                            $0.readAt = Date()
                        }
                    }
                case "invite":
                    let uiInvites = realm
                        .objects(UINotificationStorageItem.self)
                        .filter("owner IN %@ AND isRead == %@ AND kind_ == %@", jids, false, UINotificationStorageItem.Kind.invite.rawValue)
                    let invitePrimaries = try CanonicalGroupInviteUIQuery
                        .incoming(in: realm, owners: jids)
                        .map(\.primary)
                    try realm.write {
                        uiInvites.forEach {
                            $0.isRead = true
                            $0.readAt = Date()
                        }
                    }
                    dismissedCanonicalInviteBannerPrimaries.formUnion(invitePrimaries)
                default:
                    break
            }
            self.canUpdateDataset = true
            self.runDatasetUpdateTask()
        } catch {
            DDLogDebug("LastChatsViewController: \(#function). \(error.localizedDescription)")
        }
        
    }
    
    func numberOfSections(in tableView: UITableView) -> Int {
        if isShowingSearchResults {
            return chatSearchResultsController.numberOfSections()
        }
        return datasourceSections.count
    }
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if isShowingSearchResults {
            return chatSearchResultsController.numberOfRows(in: section)
        }
        guard datasourceSections.indices.contains(section) else { return 0 }
        return datasourceSections[section].rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard isShowingSearchResults else { return nil }
        return chatSearchResultsController.titleForHeader(in: section)
    }
    
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
//        if showArchivedSection.value && !(tableView.indexPathsForVisibleRows?.contains(IndexPath(row: 0, section: 0)) ?? false) {
//            showArchivedSection.accept(false)
//        }
    }
    
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
//        if scrollView.contentOffset.y < -132 && scrollView.contentOffset.y > -232 {
//            if archivedChats?.isEmpty ?? true { return }
//            if filter.value != .chats { return }
//            let alpha = (abs(scrollView.contentOffset.y) - 132.0) / 100
//            if showArchivedSection.value {
//                if self.pullDownTableHeaderView.alpha > alpha {
//                    UIView.performWithoutAnimation {
//                        self.pullDownTableHeaderView.alpha = alpha
//                    }
//                }
//            } else {
//                UIView.performWithoutAnimation {
//                    self.pullDownTableHeaderView.alpha = alpha
//                }
//            }
//            
//        }
    }
    
    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if self.datasourceShowsSkeleton {
            (cell as? SkeletonCell)?.animate()
            return
        }
        guard !isShowingSearchResults,
              let item = item(at: indexPath),
              item.specialMessageKind == .none else {
            return
        }
        requestVisibleVCard(owner: item.owner, jid: item.jid)
    }

}
