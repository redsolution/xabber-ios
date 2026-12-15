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
import RxSwift
import RxCocoa
import CocoaLumberjack
import XMPPFramework

enum ContactInfoLeadingNavigationStyle: Equatable {
    case systemBack
    case dismissModal
    case revealSplitList
    case none
}

struct ContactInfoNavigationBarConfiguration: Equatable {
    let leadingStyle: ContactInfoLeadingNavigationStyle
    let leftItemsSupplementBackButton: Bool
    let showsDevicesActionInRightItems: Bool
}

enum ContactInfoNavigationBarPolicy {
    static let devicesButtonAccessibilityIdentifier = "contact_info_devices_button"
    static let searchButtonAccessibilityIdentifier =
        ChatSearchAccessibilityIdentifier.contactInfoEntry
    static let dismissButtonAccessibilityIdentifier = "contact_info_dismiss_button"
    static let revealSplitListButtonAccessibilityIdentifier = "contact_info_reveal_split_list_button"

    static func configuration(exitAction: NavigationExitAction) -> ContactInfoNavigationBarConfiguration {
        let leadingStyle: ContactInfoLeadingNavigationStyle
        switch exitAction {
        case .dismissModal:
            leadingStyle = .dismissModal
        case .popNavigationStack:
            leadingStyle = .systemBack
        case .revealSplitList:
            leadingStyle = .revealSplitList
        case .none:
            leadingStyle = .none
        }

        return ContactInfoNavigationBarConfiguration(
            leadingStyle: leadingStyle,
            leftItemsSupplementBackButton: false,
            showsDevicesActionInRightItems: true
        )
    }
}

enum ContactInfoBlockedSectionPolicy {
    static let blockedSectionKey = "blocked_contact_section"
    static let unblockRowKey = "unblock_contact"
    static let safetySectionKey = "safety_section"

    static func reconcile(
        sections: [ContactInfoViewController.Datasource],
        isBlocked: Bool
    ) -> [ContactInfoViewController.Datasource] {
        var reconciled = sections.filter { $0.key != blockedSectionKey }
        guard isBlocked else {
            return reconciled
        }

        let blockedSection = ContactInfoViewController.Datasource(
            .text,
            title: "Contact blocked".localizeString(
                id: "blocked_contact_message",
                arguments: []
            ),
            key: blockedSectionKey,
            childs: [
                ContactInfoViewController.Datasource(
                    .button,
                    isDanger: true,
                    icon: "nosign",
                    title: "Unblock".localizeString(
                        id: "contact_bar_unblock",
                        arguments: []
                    ),
                    key: unblockRowKey
                )
            ]
        )
        let insertionIndex = reconciled.firstIndex {
            $0.key == safetySectionKey
        } ?? reconciled.endIndex
        reconciled.insert(blockedSection, at: insertionIndex)
        return reconciled
    }
}

enum ContactInfoActionExitAction: Equatable {
    case dismissThenPerform
    case performImmediately
    case ignore
}

struct ContactInfoActionExitResolution {
    let action: ContactInfoActionExitAction
    let routePresenter: UIViewController?
}

enum ContactInfoActionExitPolicy {
    static func resolve(
        currentController: UIViewController,
        presentingViewController: UIViewController?,
        isBlockedByUnrelatedPresentedModal: Bool,
        exitAction: NavigationExitAction
    ) -> ContactInfoActionExitResolution {
        guard !isBlockedByUnrelatedPresentedModal else {
            return ContactInfoActionExitResolution(action: .ignore, routePresenter: nil)
        }

        if exitAction == .dismissModal {
            guard let presentingViewController else {
                return ContactInfoActionExitResolution(action: .ignore, routePresenter: nil)
            }

            return ContactInfoActionExitResolution(
                action: .dismissThenPerform,
                routePresenter: presentingViewController
            )
        }

        return ContactInfoActionExitResolution(
            action: .performImmediately,
            routePresenter: currentController
        )
    }
}

struct InfoCardChatSearchRoute {
    let owner: String
    let jid: String
    let conversationType: ClientSynchronizationManager.ConversationType
}

enum InfoCardChatSearchRouting {
    static func route(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType
    ) -> InfoCardChatSearchRoute {
        InfoCardChatSearchRoute(
            owner: owner,
            jid: jid,
            conversationType: conversationType
        )
    }

    static func searchModeConfigurator() -> ((ChatViewController?) -> Void) {
        { chatViewController in
            chatViewController?.activateSearchModeFromExternalRoute()
        }
    }

    static func matchingCurrentChat(
        in routePresenter: UIViewController,
        route: InfoCardChatSearchRoute
    ) -> ChatViewController? {
        matchingCurrentChat(in: routePresenter, route: route, visited: [])
    }

    private static func matchingCurrentChat(
        in routePresenter: UIViewController,
        route: InfoCardChatSearchRoute,
        visited: Set<ObjectIdentifier>
    ) -> ChatViewController? {
        let identifier = ObjectIdentifier(routePresenter)
        guard !visited.contains(identifier) else {
            return nil
        }
        let visited = visited.union([identifier])

        if let chatViewController = routePresenter as? ChatViewController,
           matches(chatViewController, route: route) {
            return chatViewController
        }

        for child in currentChatSearchCandidates(for: routePresenter) {
            if let matchingChat = matchingCurrentChat(
                in: child,
                route: route,
                visited: visited
            ) {
                return matchingChat
            }
        }

        return routePresenter.children.lazy.compactMap {
            matchingCurrentChat(in: $0, route: route, visited: visited)
        }.first
    }

    static func makeChatViewController(
        for route: InfoCardChatSearchRoute,
        configure: ((ChatViewController?) -> Void)?
    ) -> ChatViewController {
        let chatViewController = ChatViewController()
        chatViewController.owner = route.owner
        chatViewController.jid = route.jid
        chatViewController.conversationType = route.conversationType
        configure?(chatViewController)
        return chatViewController
    }

    private static func matches(
        _ chatViewController: ChatViewController,
        route: InfoCardChatSearchRoute
    ) -> Bool {
        chatViewController.owner == route.owner
            && chatViewController.jid == route.jid
            && chatViewController.conversationType == route.conversationType
    }

    private static func currentChatSearchCandidates(
        for routePresenter: UIViewController
    ) -> [UIViewController] {
        if let navigationController = routePresenter as? UINavigationController {
            var candidates: [UIViewController] = []
            if let visibleViewController = navigationController.visibleViewController {
                candidates.append(visibleViewController)
            }
            if let topViewController = navigationController.topViewController,
               topViewController !== navigationController.visibleViewController {
                candidates.append(topViewController)
            }
            candidates.append(contentsOf: navigationController.viewControllers.reversed())
            return candidates
        }

        if let splitViewController = routePresenter as? UISplitViewController {
            return splitViewController.viewControllers.reversed()
        }

        if let tabBarController = routePresenter as? UITabBarController,
           let selectedViewController = tabBarController.selectedViewController {
            return [selectedViewController]
        }

        return []
    }
}

class ContactInfoViewController: BaseViewController {
    
    class Datasource {
        enum Kind {
            case text
            case resource
            case vcard
            case button
            case session
            case jid
        }
        
        var kind: Kind
        var title: String
        var subtitle: String?
        var image: UIImage? = nil
        var key: String?
        var color: UIColor?
        var verificationSid: String?
        var verificationJid: String?
        var icon: String?
        var isDanger: Bool = false
        
        var childs: [Datasource]
        
        init(_ kind: Kind, isDanger: Bool = false, icon: String? = nil, title: String, subtitle: String? = nil, image: UIImage? = nil, color: UIColor? = nil,  key: String? = nil, childs: [Datasource] = [], verificationSid: String? = nil, verificationJid: String? = nil) {
            self.kind = kind
            self.title = title
            self.isDanger = isDanger
            if subtitle?.isEmpty ?? true {
                self.subtitle = nil
            } else {
                self.subtitle = subtitle
            }
            self.key = key
            self.childs = childs
            self.image = image
            self.color = color
            self.verificationSid = verificationSid
            self.verificationJid = verificationJid
            self.icon = icon
        }
    }
        
    
    public var conversationType: ClientSynchronizationManager.ConversationType = ClientSynchronizationManager.ConversationType(rawValue: CommonConfigManager.shared.config.locked_conversation_type) ?? .regular
    
    open var chatStateDelegate: ChangeChatStateProtocol? = nil
    open var leftMenuDelegate: LeftMenuSelectRootScreenDelegate? = nil
    
    internal let headerView: InfoScreenHeaderView = {
        let view = InfoScreenHeaderView(frame: .zero)
        
        view.showButtons = true
        
        return view
    }()
    
    internal let footerView: InfoScreenFooterView = {
        let view = InfoScreenFooterView(frame: .zero)
        view.isGroupChat = false
        
        return view
    }()
    
    internal let tableView: UITableView = {
        let view = UITableView(frame: .zero, style: .insetGrouped)
        
        view.register(UITableViewCell.self, forCellReuseIdentifier: "TextCell")
        view.register(XMPPIDInfoScreenYableViewCell.self, forCellReuseIdentifier: XMPPIDInfoScreenYableViewCell.cellName)
        view.register(UITableViewCell.self, forCellReuseIdentifier: "ButtonCell")
        view.register(VCardCell.self, forCellReuseIdentifier: VCardCell.cellName)
        view.register(ResourceInfoCell.self, forCellReuseIdentifier: ResourceInfoCell.cellName)
        view.register(EditCirclesCell.self, forCellReuseIdentifier: EditCirclesCell.cellName)
        view.register(SettingsViewController.DeviceCell.self, forCellReuseIdentifier: SettingsViewController.DeviceCell.cellName)
        
        return view
    }()
    
    internal let searchButton: UIBarButtonItem = {
        let button = UIBarButtonItem(image: imageLiteral("magnifyingglass"), style: .plain, target: nil, action: nil)
        button.accessibilityIdentifier = ContactInfoNavigationBarPolicy.searchButtonAccessibilityIdentifier
        button.accessibilityLabel = "Search".localizeString(id: "search", arguments: [])
        
        return button
    }()
    
    internal let showQRCodeButton: UIBarButtonItem = {
//        let button = UIBarButtonItem(image: imageLiteral( "qrcode").withRenderingMode(.alwaysTemplate), style: .plain, target: nil, action: nil)
        let button = UIBarButtonItem(image: UIImage(systemName: "qrcode"), style: .done, target: nil, action: nil)
        
        return button
    }()
    
    internal var bag: DisposeBag = DisposeBag()
    
    
    internal var datasource: [Datasource] = []
    static let xmppIDSectionKey = "xmpp_id_section"
    private(set) var lastSeenFooterText: String?
    private var onlineResources: Results<ResourceStorageItem>?
    private var lastSeenObservation: NotificationToken?
    private var lastSeenRefresh: AccountConnectionResilienceCancellable?
    private var lastSeenPresenceIsOnline: Bool?
    private var lastSeenRequest: UUID?
    
    internal var isBlocked: Bool = false
    internal var isMuted: Bool = false
    
    internal var isDeleted: Bool = false
    
    internal var nickname: String = ""
    
    internal var circles: [String] = []
    
    var activeVerificationSessionSid: String? = nil
    
    internal let leftDevicesNavBarButton: UIBarButtonItem = {
        let button = UIBarButtonItem()
        button.accessibilityIdentifier = ContactInfoNavigationBarPolicy.devicesButtonAccessibilityIdentifier
        
        return button
    }()
    
    internal func subscribe() {
        stopObservingLastSeen()
        datasource = []
        bag = DisposeBag()
        do {
            let realm = try WRealm.safe()
            observeLastSeen(in: realm)

            let blockedItems = realm.objects(BlockStorageItem.self)
                .filter("owner == %@ AND jid == %@", owner, jid)
            isBlocked = !blockedItems.isEmpty
            
            
            
            circles = realm.object(ofType: RosterStorageItem.self, forPrimaryKey: RosterStorageItem.genPrimary(jid: jid, owner: owner))?.groups.toArray() ?? []
            circles = Array(Set(circles)).sorted()
            
            if let item = realm.object(ofType: RosterStorageItem.self, forPrimaryKey: RosterStorageItem.genPrimary(jid: self.jid, owner: self.owner)) {
                self.nickname = item.displayName
                self.headerView.configure(
                    avatarUrl: item.avatarUrl,
                    owner: self.owner,
                    jid: self.jid,
                    titleColor: .label,//AccountColorManager.shared.primaryColor(for: self.owner),
                    title: self.nickname,
                    subtitle: nil,
                    thirdLine: nil
                )
                if item.subscribtion == .undefined {
                    self.isDeleted = true
                }
                if item.groups.toArray().sorted() != self.circles.sorted() {
                    self.circles = item.groups.toArray().sorted()
                    if let circleSection = self.datasource.firstIndex(where: { $0.childs.first(where: { $0.key == "circles" }) != nil }),
                       let circleRow = self.datasource[circleSection].childs.firstIndex(where: { $0.key == "circles" }) {
                        self.tableView.reloadRows(at: [IndexPath(row: circleRow, section: circleSection)], with: .none)
                    }
                }
            } else {
                self.nickname = self.jid
                self.isDeleted = true
                self.headerView.configure(
                    avatarUrl: nil,
                    owner: self.owner,
                    jid: self.jid,
                    titleColor: .label,//AccountColorManager.shared.primaryColor(for: self.owner),
                    title: self.jid,
                    subtitle: nil,
                    thirdLine: nil
                )
            }
            
            Observable
                .collection(from: realm
                    .objects(RosterStorageItem.self)
                    .filter("owner == %@ AND jid == %@", owner, jid))
                .skip(1)
                .debounce(.milliseconds(50), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { (results) in
                    if let item = results.first {
                        self.nickname = item.displayName
                        self.headerView.configure(
                            avatarUrl: item.avatarUrl,
                            owner: self.owner,
                            jid: self.jid,
                            titleColor: .label,//AccountColorManager.shared.primaryColor(for: self.owner),
                            title: self.nickname,
                            subtitle: nil,
                            thirdLine: nil
                        )
                        if item.subscribtion == .undefined {
                            self.isDeleted = true
                        }
                        if item.groups.toArray().sorted() != self.circles.sorted() {
                            self.circles = item.groups.toArray().sorted()
                            if let circleSection = self.datasource.firstIndex(where: { $0.childs.first(where: { $0.key == "circles" }) != nil }),
                               let circleRow = self.datasource[circleSection].childs.firstIndex(where: { $0.key == "circles" }) {
                                self.tableView.reloadRows(at: [IndexPath(row: circleRow, section: circleSection)], with: .none)
                            }
                        }
                    } else {
                        self.nickname = self.jid
                        self.isDeleted = true
                        self.headerView.configure(
                            avatarUrl: nil,
                            owner: self.owner,
                            jid: self.jid,
                            titleColor: .label,//AccountColorManager.shared.primaryColor(for: self.owner),
                            title: self.jid,
                            subtitle: nil,
                            thirdLine: nil
                        )
                    }
                }).disposed(by: bag)
                        
            Observable
                .collection(from: realm.objects(vCardStorageItem.self).filter("jid == %@", jid))
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { (results) in
                    var newDatasource: [Datasource] = []
                    do {
                        let realm = try WRealm.safe()
                        
                        let verificationInstance = realm.objects(VerificationSessionStorageItem.self).filter("owner == %@ AND jid == %@", self.owner, self.jid).first
                        if verificationInstance != nil && verificationInstance?.state != .trusted {
                            let (text, secondaryText) = TrustedDevicesViewController.getCellPropertiesForVerificationSession(withOwnDevice: false, verificationState: verificationInstance!.state)
                            let verificationDatasource = Datasource(.text, title: "", key: "verification-session", childs: [
                                Datasource(.session, title: text, subtitle: secondaryText, verificationSid: verificationInstance!.sid, verificationJid: self.jid)
                            ])
                            
                            newDatasource.append(verificationDatasource)
                        }
                        
                        let collectionJid = realm
                            .objects(SignalDeviceStorageItem.self)
                            .filter("jid == %@ AND owner == %@ AND isInDeviceList == true", self.jid, self.owner, SignalDeviceStorageItem.TrustState.trusted.rawValue)
                        
                        
                        var indicator: UIImage? = nil
                        var color: UIColor? = nil
                        
                        if collectionJid.toArray().filter({ $0.state == .fingerprintChanged || $0.state == .revoked }).count > 0 {
                            color = .systemRed
                            indicator = UIImage(systemName: "exclamationmark.triangle.fill")
                        } else if collectionJid.toArray().filter({ $0.state != .trusted }).count > 0 {
                            color = .systemOrange
                            indicator = UIImage(systemName: "exclamationmark.triangle.fill")
                        } else if collectionJid.count == 0 {
                            color = .secondaryLabel
                            indicator = UIImage(systemName: "lock.fill")
                        } else if collectionJid.toArray().filter({ $0.isTrustedByCertificate }).count > 0 {
                            color = .systemGreen
                            indicator = UIImage(systemName: "lock.circle.fill")
                        } else {
                            color = .systemGreen
                            indicator = UIImage(systemName: "lock.fill")
                        }
                        self.leftDevicesNavBarButton.image = indicator
                        self.leftDevicesNavBarButton.tintColor = color
                    } catch {
                        DDLogDebug("ContactInfoViewController: \(#function). \(error.localizedDescription)")
                    }
                    newDatasource.append(contentsOf: [
//                        Datasource(.text, title: "", childs: [
//                            Datasource(.button, icon: "bubble", title: "Chat".localizeString(id: "chat", arguments: []), key: "chat"),
//                            Datasource(.button, icon: "custom.lock.bubble.left", title: "Secure chat".localizeString(id: "chat_type_secure", arguments: []), key: "encrypted"),
//                            Datasource(.button, icon: "phone", title: "Call".localizeString(id: "contact_bar_call", arguments: []), key: "call"),
//                            Datasource(.button, isDanger: true, icon: "circle.slash", title: "Block".localizeString(id: "contact_bar_block", arguments: []), key: "block")
//                        ]),
                        Datasource(.text, title: "XMPP ID".localizeString(id: "jid", arguments: []),
                                   key: Self.xmppIDSectionKey, childs: [
                            Datasource(.jid, title: self.jid, subtitle: self.jid),
                        ]),
                    ])
                    if let item = results.first {
                        var vcardSection: [Datasource] = []
                        
                        if item.given.isNotEmpty {
                            vcardSection.append(Datasource(.vcard, title: "First name".localizeString(id: "vcard_given_name", arguments: []), subtitle: item.given))
                        }
                        if item.family.isNotEmpty {
                            vcardSection.append(Datasource(.vcard, title: "Surname".localizeString(id: "vcard_family_name", arguments: []), subtitle: item.family))
                        }
                        if item.birthdayString.isNotEmpty {
                            vcardSection.append(Datasource(.vcard, title: "Birthday".localizeString(id: "vcard_birth_date", arguments: []), subtitle: item.birthdayString))
                        }
                        
                        if vcardSection.isNotEmpty {
                            newDatasource.append(Datasource(.vcard, title: "About".localizeString(id: "about", arguments: []), subtitle: L10n.text("contact_view_full_vcard", fallback: "View full vCard"), key: "about_section", childs: vcardSection))
                        }
                    }
                    
                    let imagesCount = realm
                        .objects(MessageMediaAttachmentStorageItem.self)
                        .filter("owner == %@ AND jid == %@ AND conversationType_ == %@ AND kind_ == %@", self.owner, self.jid, self.conversationType.rawValue, MessageMediaAttachmentStorageItem.Kind.image.rawValue)
                        .count
                    let videosCount = realm
                        .objects(MessageMediaAttachmentStorageItem.self)
                        .filter("owner == %@ AND jid == %@ AND conversationType_ == %@ AND kind_ == %@", self.owner, self.jid, self.conversationType.rawValue, MessageMediaAttachmentStorageItem.Kind.video.rawValue)
                        .count
                    let audiosCount = realm
                        .objects(MessageMediaAttachmentStorageItem.self)
                        .filter("owner == %@ AND jid == %@ AND conversationType_ == %@ AND kind_ == %@", self.owner, self.jid, self.conversationType.rawValue, MessageMediaAttachmentStorageItem.Kind.voice.rawValue)
                        .count
                    let filesCount = realm
                        .objects(MessageMediaAttachmentStorageItem.self)
                        .filter("owner == %@ AND jid == %@ AND conversationType_ == %@ AND kind_ == %@", self.owner, self.jid, self.conversationType.rawValue, MessageMediaAttachmentStorageItem.Kind.file.rawValue)
                        .count
                    
                    newDatasource.append(
                        Datasource(.text, title: L10n.text("contact_circle", fallback: "Circles"), childs: [
                            Datasource(.button, icon: "xabber.circles", title: "Circles".localizeString(id: "contact_circle", arguments: []), key: "circles"),
                        ])
                    )
                    
                    newDatasource.append(Datasource(.text, title: "", childs: [
                        Datasource(.button, title: L10n.text("images", fallback: "Images"), subtitle: String(imagesCount), key: "images"),
                        Datasource(.button, title: L10n.text("videos", fallback: "Videos"), subtitle: String(videosCount), key: "videos"),
                        Datasource(.button, title: L10n.text("files", fallback: "Files"), subtitle: String(filesCount), key: "files"),
                        Datasource(.button, title: L10n.text("voice", fallback: "Voice messages"), subtitle: String(audiosCount), key: "voice")
                    ]))

                    #if DEBUG
                    if CommonConfigManager.shared.config.support_calls {
                        let count = CallsListCoordinator.contactCalls(in: realm, owner: self.owner, jid: self.jid).count
                        if count > 0 {
                            newDatasource.last?.childs.append(Datasource(.button,
                                title: "Calls".localizeString(id: "chat_calls_title", arguments: []),
                                subtitle: String(count), key: "calls"))
                        }
                    }
                    #endif

                    newDatasource.append(Datasource(.text, title: "Safety".localizeString(id: "report_safety_section", arguments: []), key: ContactInfoBlockedSectionPolicy.safetySectionKey, childs: [
                        Datasource(.button, icon: "exclamationmark.circle", title: "Report User".localizeString(id: "report_user_action", arguments: []), key: "report_user")
                    ]))
                    
                    self.datasource = ContactInfoBlockedSectionPolicy.reconcile(
                        sections: newDatasource,
                        isBlocked: self.isBlocked
                    )
                    self.tableView.reloadData()
                })
                .disposed(by: bag)
            
            
            Observable.collection(from: blockedItems)
                .debounce(.milliseconds(10), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { (results) in
                    self.isBlocked = !results.isEmpty
                    self.datasource = ContactInfoBlockedSectionPolicy.reconcile(
                        sections: self.datasource,
                        isBlocked: self.isBlocked
                    )
                    self.tableView.reloadData()
                })
                .disposed(by: bag)
            
            Observable.collection(from: realm.objects(LastChatsStorageItem.self)
                    .filter("owner == %@ AND jid == %@", self.owner, self.jid))
                .debounce(.milliseconds(80), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { (results) in
                    if self.datasource.isNotEmpty {
                        let section = self.datasource.count - 1
                        guard let row = self.datasource[section]
                            .childs
                            .firstIndex(where: { $0.key == "notify_chat_button" }) else { return }
                        let indexPath = IndexPath(row: row, section: section)
                        UIView.performWithoutAnimation {
                            if let visibleIndexPaths = self.tableView.indexPathsForVisibleRows,
                                visibleIndexPaths.contains(indexPath) {
                                self.tableView.reloadRows(at: [indexPath], with: .none)
                            }
                        }
                    }
                }).disposed(by: bag)
            
            Observable
                .collection(from: realm
                    .objects(VerificationSessionStorageItem.self)
                    .filter("owner == %@ AND jid == %@", owner, jid))
                .debounce(.milliseconds(100), scheduler: MainScheduler.asyncInstance)
                .subscribe(onNext: { (results) in
                    if self.datasource.isEmpty {
                        return
                    }
                    guard let item = results.first else {
                        let section = self.datasource.firstIndex(where: { $0.key == "verification-session" })
                        if let section = section {
                            self.activeVerificationSessionSid = nil
                            
                            self.datasource.remove(at: section)
                            self.tableView.reloadData()
                        }
                        
                        return
                    }
                    
                    do {
                        let section = self.datasource.firstIndex(where: { $0.key == "verification-session" })
                        if section != nil && item.state != .trusted {
                            let (text, secondaryText) = TrustedDevicesViewController.getCellPropertiesForVerificationSession(withOwnDevice: false, verificationState: item.state)
                            let verificationDatasource = Datasource(.text, title: "", key: "verification-session", childs: [
                                Datasource(.session, title: text, subtitle: secondaryText, verificationSid: item.sid, verificationJid: self.jid)
                            ])
                            
                            self.activeVerificationSessionSid = item.sid
                            self.datasource[section!] = verificationDatasource
                            self.tableView.reloadData()
                            
                            return
                        }
                        
                        let realm = try WRealm.safe()
                        
                        let verificationInstance = realm.objects(VerificationSessionStorageItem.self).filter("owner == %@ AND jid == %@", self.owner, self.jid).first
                        if verificationInstance != nil && verificationInstance?.state != .trusted {
                            let (text, secondaryText) = TrustedDevicesViewController.getCellPropertiesForVerificationSession(
                                withOwnDevice: false, verificationState: verificationInstance!.state
                            )
                            let verificationDatasource = Datasource(.text, title: "", key: "verification-session", childs: [
                                Datasource(.session, title: text, subtitle: secondaryText, verificationSid: verificationInstance!.sid, verificationJid: self.jid)
                            ])
                            
                            self.activeVerificationSessionSid = item.sid
                            self.datasource.insert(verificationDatasource, at: 0)
                            self.tableView.reloadData()
                            
                            return
                        }
                        
                    } catch {
                        DDLogDebug("ContactInfoViewController: \(#function). \(error.localizedDescription)")
                    }
                }).disposed(by: bag)
        } catch {
            DDLogDebug("ContactInfoViewController: \(#function). \(error.localizedDescription)")
        }
    }
    
    internal func unsubscribe() {
        stopObservingLastSeen()
        bag = DisposeBag()
    }

    private func observeLastSeen(in realm: Realm) {
        guard let contact = XMPPJID(string: jid)?.bare, let account = AccountManager.shared.find(for: owner),
              contact != owner else { return }
        let onlineStatuses = [ResourceStatus.chat, .online, .away, .xa, .dnd].map(\.rawValue)
        let groupEntities = [RosterItemEntity.groupchat.rawValue, RosterItemEntity.incognitoChat.rawValue,
                             ResourceStorageItem.pendingGroupStatusExt]
        let resources = realm.objects(ResourceStorageItem.self)
            .filter("owner == %@ AND jid == %@ AND status_ IN %@ AND NOT (statusExt IN %@)",
                    owner, contact, onlineStatuses, groupEntities)
        onlineResources = resources
        lastSeenObservation = resources.observe { [weak self, weak account] change in
            guard let self, let account else { return }
            if case .error = change {
                self.setLastSeenFooterText(nil)
                self.stopObservingLastSeen()
                return
            }
            self.updateLastSeenPresence(for: contact, account: account)
        }
        updateLastSeenPresence(for: contact, account: account)
    }

    private func updateLastSeenPresence(for contact: String, account: Account) {
        guard let onlineResources else { return }
        let isOnline = !onlineResources.isEmpty
        guard lastSeenPresenceIsOnline != isOnline else { return }
        lastSeenPresenceIsOnline = isOnline
        if isOnline {
            // Invalidate any result or callback belonging to the previous offline period.
            lastSeenRequest = nil
            lastSeenRefresh?.cancel()
            lastSeenRefresh = nil
            setLastSeenFooterText(nil)
            account.action { account, _ in account.contactLastActivity.contactBecameAvailable(contact) }
            return
        }
        let request = UUID()
        lastSeenRequest = request
        setLastSeenFooterText(L10n.text("groupchat_status_offline", fallback: "Offline"))
        account.requestContactLastActivity(for: contact) { [weak self, weak account] sample in
            guard let sample else { return }
            DispatchQueue.main.async {
                guard let self, let account else { return }
                self.showLastSeen(sample, for: contact, account: account, request: request)
            }
        }
    }

    private func showLastSeen(_ sample: ContactLastActivitySample, for contact: String,
                              account: Account, request: UUID) {
        guard lastSeenRequest == request, onlineResources?.isEmpty == true,
              XMPPJID(string: jid)?.bare == contact, AccountManager.shared.find(for: owner) === account else { return }
        let scheduler = account.contactLastActivity.scheduler
        let elapsed = sample.secondsAtReceipt + max(0, scheduler.now - sample.receivedAt)
        let (text, nextUpdate) = Self.lastSeenPresentation(elapsed: elapsed, date: sample.lastSeenAt)
        setLastSeenFooterText(text)
        lastSeenRefresh = nextUpdate.map { boundary in
            scheduler.schedule(after: boundary - elapsed) { [weak self, weak account] in
                DispatchQueue.main.async {
                    guard let self, let account else { return }
                    self.showLastSeen(sample, for: contact, account: account, request: request)
                }
            }
        }
    }

    private static func lastSeenPresentation(elapsed: TimeInterval, date: Date) -> (String, TimeInterval?) {
        let minute: TimeInterval = 60
        let hour = 60 * minute
        let day = 24 * hour
        if elapsed < 121 {
            return (L10n.text("last_seen_now", fallback: "last seen just now"), 121)
        }
        if elapsed >= 7 * day {
            let dateText = L10n.formatters.dateFormatter(dateStyle: .medium).string(from: date)
            return (L10n.format("last_seen_date", fallback: "last seen %1$@", arguments: [dateText]), nil)
        }

        let components: DateComponents
        let nextUpdate: TimeInterval
        if elapsed < hour {
            let minutes = Int(elapsed / minute)
            components = DateComponents(minute: -minutes)
            nextUpdate = TimeInterval(minutes + 1) * minute
        } else if elapsed < day {
            let hours = Int(elapsed / hour)
            components = DateComponents(hour: -hours)
            nextUpdate = TimeInterval(hours + 1) * hour
        } else {
            let days = Int(elapsed / day)
            components = DateComponents(day: -days)
            nextUpdate = TimeInterval(days + 1) * day
        }
        let style: RelativeDateTimeFormatter.DateTimeStyle = components.day == -1 ? .named : .numeric
        let timeText = L10n.formatters.relativeDateTimeFormatter(dateTimeStyle: style).localizedString(from: components)
        return (L10n.format("last_seen_date", fallback: "last seen %1$@", arguments: [timeText]), nextUpdate)
    }

    private func setLastSeenFooterText(_ text: String?) {
        guard lastSeenFooterText != text else { return }
        lastSeenFooterText = text
        if let section = datasource.firstIndex(where: { $0.key == Self.xmppIDSectionKey }),
           tableView.numberOfSections == datasource.count {
            tableView.reloadSections(IndexSet(integer: section), with: .none)
        }
    }

    private func stopObservingLastSeen() {
        lastSeenObservation?.invalidate()
        lastSeenObservation = nil
        onlineResources = nil
        lastSeenPresenceIsOnline = nil
        lastSeenRequest = nil
        lastSeenRefresh?.cancel()
        lastSeenRefresh = nil
        lastSeenFooterText = nil
    }
    
    
    internal func configure() {
        view.addSubview(tableView)
        
        tableView.delegate = self
        tableView.dataSource = self
        
        tableView.tableHeaderView = headerView
        headerView.delegate = self
        searchButton.target = self
        searchButton.action = #selector(onSearchButtonTouchUpInside)
        showQRCodeButton.target = self
        showQRCodeButton.action = #selector(showQRCode)
        
        footerView.imagesButton.isSelected = true
        leftDevicesNavBarButton.target = self
        leftDevicesNavBarButton.action = #selector(onLeftDevicesNavBarButtonTouchUp)
        
        applyNavigationBarConfiguration(animated: false)
        
        self.headerView.configureButtons {
            let call = InfoHeaderButton(frame: CGRect(width: 72, height: 40))
            call.configure(icon: "phone", title: L10n.text("contact_bar_call", fallback: "Call"))
            call.addTarget(self, action: #selector(onCallButtonTouchUpInside), for: .touchUpInside)
            call.isEnabled = true
            
            let write = InfoHeaderButton(frame: CGRect(width: 72, height: 40))
            write.configure(icon: "message", title: L10n.text("contact_bar_chat", fallback: "Chat"))
            write.addTarget(self, action: #selector(onWriteButtonTouchUpInside), for: .touchUpInside)
                        
            let mute = InfoHeaderButton(frame: CGRect(width: 72, height: 40))
            mute.configure(icon: "bell", title: L10n.text("events_sound", fallback: "Sound"), forceStrong: false)
            mute.addTarget(self, action: #selector(onNotifyButtonTouchUpInside), for: .touchUpInside)
            
            let more = InfoHeaderButton(frame: CGRect(width: 72, height: 40))
            more.configure(icon: "ellipsis", title: L10n.text("chat_more_actions", fallback: "More"), forceStrong: true)
            var childs: [UIMenuElement] = []
            if self.conversationType.isEncrypted {
                childs = [
                    UIAction(
                        title: L10n.text("common__action__edit", fallback: "Edit"),
                        image: imageLiteral("xabber.pencil.cap"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("common__action__edit", fallback: "Edit"),
                        attributes: [],
                        state: .off,//filter.value == .all ? .on : .off,
                        handler: { action in
                            self.editContact()
                        }
                    ),
                    UIAction(
                        title: L10n.text("contact_bar_block", fallback: "Block"),
                        image: imageLiteral("nosign"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contact_bar_block", fallback: "Block"),
                        attributes: [],
                        state: .off,//filter.value == .all ? .on : .off,
                        handler: { action in
                            self.onBlock()
                        }
                    ),
                    UIAction(
                        title: "Report User".localizeString(id: "report_user_action", arguments: []),
                        image: UIImage(systemName: "exclamationmark.circle"),
                        identifier: .none,
                        discoverabilityTitle: "Report User".localizeString(id: "report_user_action", arguments: []),
                        attributes: [],
                        state: .off,
                        handler: { action in
                            self.reportUser()
                        }
                    ),
                ]
            } else {
                childs = [
                    UIAction(
                        title: L10n.text("common__action__edit", fallback: "Edit"),
                        image: imageLiteral("xabber.pencil.cap"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("common__action__edit", fallback: "Edit"),
                        attributes: [],
                        state: .off,//filter.value == .all ? .on : .off,
                        handler: { action in
                            self.editContact()
                        }
                    ),
                    
                    UIAction(
                        title: L10n.text("contact_info__menu__secret_chat", fallback: "Secret chat"),
                        image: imageLiteral("lock"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contact_info__menu__secret_chat", fallback: "Secret chat"),
                        attributes: [],
                        state: .off,//filter.value == .all ? .on : .off,
                        handler: { action in
                            self.openChat(conversationType: .omemo)
                        }
                    ),
                    
                    UIAction(
                        title: L10n.text("contact_bar_block", fallback: "Block"),
                        image: imageLiteral("nosign"),
                        identifier: .none,
                        discoverabilityTitle: L10n.text("contact_bar_block", fallback: "Block"),
                        attributes: [],
                        state: .off,//filter.value == .all ? .on : .off,
                        handler: { action in
                            self.onBlock()
                        }
                    ),
                    UIAction(
                        title: "Report User".localizeString(id: "report_user_action", arguments: []),
                        image: UIImage(systemName: "exclamationmark.circle"),
                        identifier: .none,
                        discoverabilityTitle: "Report User".localizeString(id: "report_user_action", arguments: []),
                        attributes: [],
                        state: .off,
                        handler: { action in
                            self.reportUser()
                        }
                    ),
                ]
            }
            more.menu = UIMenu(options: [], children: childs)
            more.showsMenuAsPrimaryAction = true
            return [write, call, mute, more]
        }
    }

    private func navigationExitAction() -> NavigationExitAction {
        NavigationExitPolicy.action(
            for: NavigationExitPolicyContext(destination: self, route: .currentNavigationPush)
        )
    }

    internal func applyNavigationBarConfiguration(animated: Bool) {
        let configuration = ContactInfoNavigationBarPolicy.configuration(
            exitAction: navigationExitAction()
        )

        navigationItem.leftItemsSupplementBackButton = configuration.leftItemsSupplementBackButton

        switch configuration.leadingStyle {
        case .systemBack, .none:
            navigationItem.setLeftBarButton(nil, animated: animated)
        case .dismissModal, .revealSplitList:
            navigationItem.setLeftBarButton(
                makeNavigationExitBarButton(for: configuration.leadingStyle),
                animated: animated
            )
        }

        var rightItems: [UIBarButtonItem] = [searchButton]
        if configuration.showsDevicesActionInRightItems {
            rightItems.append(leftDevicesNavBarButton)
        }
        navigationItem.setRightBarButtonItems(rightItems, animated: animated)
    }

    private func makeNavigationExitBarButton(for style: ContactInfoLeadingNavigationStyle) -> UIBarButtonItem {
        switch style {
        case .dismissModal:
            let item = UIBarButtonItem(
                barButtonSystemItem: .close,
                target: self,
                action: #selector(onNavigationExitButtonTouchUp)
            )
            item.accessibilityIdentifier = ContactInfoNavigationBarPolicy.dismissButtonAccessibilityIdentifier
            return item
        case .revealSplitList:
            let item = UIBarButtonItem(
                image: UIImage(systemName: "chevron.left"),
                style: .plain,
                target: self,
                action: #selector(onNavigationExitButtonTouchUp)
            )
            item.accessibilityIdentifier = ContactInfoNavigationBarPolicy.revealSplitListButtonAccessibilityIdentifier
            return item
        case .systemBack, .none:
            return UIBarButtonItem()
        }
    }
    
    @objc
    internal func onCallButtonTouchUpInside(_ sender: InfoHeaderButton) {
        let owner = self.owner
        let jid = self.jid
        performAfterResolvedContactInfoExit { _ in
            VoIPManager.shared.startCall(owner: owner, jid: jid)
        }
    }
    
    @objc
    internal func onWriteButtonTouchUpInside(_ sender: InfoHeaderButton) {
        self.openChat()
    }
    
    @objc
    internal func onSearchButtonTouchUpInside(_ sender: UIBarButtonItem) {
        self.searchChat()
    }
    
    @objc
    internal func onNotifyButtonTouchUpInside(_ sender: InfoHeaderButton) {
        self.onChangeNotifications()
    }
    
    @objc
    internal func onMoreButtonTouchUpInside(_ sender: InfoHeaderButton) {
        
    }
    
    @objc
    func onLeftDevicesNavBarButtonTouchUp(_ sender: UIBarButtonItem) {
        showFingerprints()
    }

    @objc
    func onNavigationExitButtonTouchUp(_ sender: UIBarButtonItem) {
        switch navigationExitAction() {
        case .dismissModal:
            dismiss(animated: true)
        case .popNavigationStack:
            navigationController?.popViewController(animated: true)
        case .revealSplitList:
            splitViewController?.show(.primary)
        case .none:
            break
        }
    }
    
    @objc
    func onCloseVerificationButtonPressed() {
        guard let jid = XMPPJID(string: self.jid),
              let sid = datasource.first(where: { $0.key == "verification-session" })?.childs.first?.verificationSid else {
            DDLogDebug("ContactInfoViewController: \(#function).")
            return
        }
        do {
            let realm = try WRealm.safe()
            let instance = realm.object(ofType: VerificationSessionStorageItem.self, forPrimaryKey: VerificationSessionStorageItem.genPrimary(owner: self.owner, sid: sid))
            
            if instance?.state == .receivedRequest {
                AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                    user.akeManager.rejectRequestToVerify(jid: self.jid, sid: sid)
                })
                
                return
            } else if instance?.state != VerificationSessionStorageItem.VerififcationState.failed && instance?.state != VerificationSessionStorageItem.VerififcationState.trusted && instance?.state != VerificationSessionStorageItem.VerififcationState.rejected {
                AccountManager.shared.find(for: self.owner)?.action({ user, stream in
                    user.akeManager.sendErrorMessage(fullJID: jid, sid: sid, reason: "Сontact canceled verification session")
                })
                
            }
            
            activeVerificationSessionSid = nil
            
            try realm.write {
                realm.delete(instance!)
            }
            
            return
        } catch {
            DDLogDebug("ContactInfoViewController: \(#function). \(error.localizedDescription)")
            return
        }
    }

    
    override func viewDidLoad() {
        super.viewDidLoad()
        configure()
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(reloadDatasource),
                                               name: .newMaskSelected,
                                               object: nil)
        
        AccountManager.shared.find(for: owner)?.action({ (user, stream) in
            _ = user.vcards.requestItem(stream, jid: self.jid)
        })
    }
    
    override func reloadDatasource() {
        headerView.setMask()
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyNavigationBarConfiguration(animated: false)
        subscribe()
        navigationController?.navigationBar.setBackgroundImage(UIImage(), for: .default)
        navigationController?.navigationBar.shadowImage = UIImage()
        tableView.fillSuperview()
        self.headerView.applyHeaderLayout(to: tableView, width: view.bounds.width)
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationItem.backButtonDisplayMode = .minimal
        unsubscribe()
    }
    
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
    }
    
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
    }
    
    @objc
    func showVerificationConfirmationViewController(_ notification: Notification) {
        if let userInfo = notification.userInfo {
            let sid = userInfo["sid"] as! String
            let deviceId = userInfo["device-id"] as! String
            
            var jid = ""
            
            do {
                let realm = try WRealm.safe()
                guard let instance = realm.object(ofType: VerificationSessionStorageItem.self, forPrimaryKey: VerificationSessionStorageItem.genPrimary(owner: self.owner, sid: sid)) else {
                    return
                }
                jid = instance.jid
                
            } catch {
                DDLogDebug("ContactInfoViewController: \(#function). \(error.localizedDescription)")
                return
            }
            
            DispatchQueue.main.async {
                let vc = VerificationViewController()
                vc.owner = self.owner
                vc.jid = jid
                vc.sid = sid
                vc.deviceId = deviceId

                showModal(vc, parent: self)
            }
        }
    }
    
    @objc
    func onAcceptButtonPressed() {
        AccountManager.shared.find(for: self.owner)?.action { user, stream in
            DispatchQueue.main.async {
                _ = user.akeManager.acceptVerificationRequest(jid: self.jid, sid: self.activeVerificationSessionSid ?? "")
                
                NotificationCenter.default.post(name: AuthenticatedKeyExchangeManager.showCodeOutputViewNotification,
                                                object: self,
                                                userInfo: [
                                                    "owner": self.owner,
                                                    "sid": self.activeVerificationSessionSid ?? ""
                                                ])
            }
        }
    }
    
    @objc
    func onShowCodePressed() {
        NotificationCenter.default.post(name: AuthenticatedKeyExchangeManager.showCodeOutputViewNotification,
                                        object: self,
                                        userInfo: [
                                            "owner": self.owner,
                                            "sid": activeVerificationSessionSid ?? ""
                                        ])
    }
    
    @objc
    func onEnterCodePressed() {
        NotificationCenter.default.post(
            name: AuthenticatedKeyExchangeManager.showCodeInputViewNotification,
            object: self,
            userInfo: ["owner": self.owner, "sid": activeVerificationSessionSid ?? ""]
        )
    }
}
