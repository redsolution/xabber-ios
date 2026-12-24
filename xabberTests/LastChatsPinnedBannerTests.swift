import XCTest
import UIKit
import RealmSwift
@testable import xabber

@MainActor
final class LastChatsPinnedBannerTests: XCTestCase {
    private let owner = "banner-owner@example.test"
    private let requester = "requester@example.test"
    private var previousConfiguration: Realm.Configuration!
    private var realm: Realm!

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "LastChatsPinnedBannerTests-\(UUID().uuidString)"
        )
        realm = try WRealm.safe()
        let account = AccountStorageItem()
        account.jid = owner
        account.enabled = true
        let roster = RosterStorageItem()
        roster.owner = owner
        roster.jid = requester
        roster.primary = RosterStorageItem.genPrimary(jid: requester, owner: owner)
        roster.username = "Requester"
        let request = UINotificationStorageItem()
        request.owner = owner
        request.jid = requester
        request.primary = UINotificationStorageItem.genPrimary(owner: owner, jid: requester)
        request.kind_ = UINotificationStorageItem.Kind.contactRequest.rawValue
        request.isRead = false
        try realm.write {
            realm.add(account)
            realm.add(roster)
            realm.add(request)
            for index in 0..<14 {
                let chat = LastChatsStorageItem()
                chat.owner = owner
                chat.jid = "chat-\(index)@example.test"
                chat.conversationType = .regular
                chat.setPrimary(withOwner: owner)
                realm.add(chat)
            }
        }
        try GroupRepository(realm: realm).storeInvite(
            GroupInviteRecord(groupJID: "reading-group@example.test", direction: .incoming, target: "inviter"),
            owner: owner
        )
    }

    override func tearDownWithError() throws {
        realm = nil
        Realm.Configuration.defaultConfiguration = previousConfiguration
        try super.tearDownWithError()
    }

    func testNotificationsPinAboveChatRowsAndFollowTheListWhenPulledDown() throws {
        let controller = makeList()
        let table = controller.tableView
        XCTAssertEqual(table.numberOfSections, 1)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 14)

        let contact = try banner("contact-request", in: controller)
        let invite = try banner("group-invite", in: controller)
        let initialContactFrame = frame(of: contact, in: controller)
        let initialInviteFrame = frame(of: invite, in: controller)
        let firstChat = table.convert(table.rectForRow(at: IndexPath(row: 0, section: 0)), to: controller.view)
        XCTAssertLessThan(initialContactFrame.maxY, initialInviteFrame.minY)
        XCTAssertEqual(
            firstChat.minY - initialInviteFrame.maxY,
            initialInviteFrame.minY - initialContactFrame.maxY,
            accuracy: 1
        )
        XCTAssertGreaterThan(initialContactFrame.minX, controller.view.safeAreaLayoutGuide.layoutFrame.minX)
        XCTAssertEqual(contact.backgroundColor, .systemBackground)
        XCTAssertEqual(invite.backgroundColor, .systemBackground)

        let top = -table.adjustedContentInset.top
        table.contentOffset.y = top + 160
        XCTAssertEqual(frame(of: contact, in: controller).minY, initialContactFrame.minY, accuracy: 1)
        XCTAssertEqual(frame(of: invite, in: controller).minY, initialInviteFrame.minY, accuracy: 1)

        table.contentOffset.y = top - 28
        XCTAssertEqual(frame(of: contact, in: controller).minY, initialContactFrame.minY + 28, accuracy: 1)
        XCTAssertEqual(frame(of: invite, in: controller).minY, initialInviteFrame.minY + 28, accuracy: 1)
    }

    func testBannerAlignsWithVisibleChatCell() throws {
        let controller = makeList()
        controller.view.frame = CGRect(x: 0, y: 0, width: 414, height: 900)
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
        let cell = try XCTUnwrap(controller.tableView.cellForRow(at: IndexPath(row: 0, section: 0)))
        let banner = try banner("contact-request", in: controller)
        let cellFrame = cell.convert(cell.bounds, to: controller.view)
        let bannerFrame = frame(of: banner, in: controller)
        XCTAssertEqual(bannerFrame.minX, cellFrame.minX, accuracy: 0.5)
        XCTAssertEqual(bannerFrame.maxX, cellFrame.maxX, accuracy: 0.5)
        XCTAssertEqual(banner.layer.cornerRadius, cell.layer.cornerRadius, accuracy: 0.5)
    }

    func testNotificationTextPositionDoesNotDependOnAvatarCount() throws {
        let avatars = (0..<3).map {
            AvatarStructItem(jid: "avatar-\($0)@example.test", owner: owner, name: "Avatar", url: nil, isGroup: false, uuid: "")
        }
        var positions: [CGFloat] = []
        for count in 0...3 {
            let banner = LastChatsNotificationBannerView(identifier: "alignment-test")
            banner.frame = CGRect(x: 0, y: 0, width: 380, height: 54)
            banner.configure(title: "Title", subtitle: "Subtitle", avatars: Array(avatars.prefix(count)))
            banner.layoutIfNeeded()
            let label = try XCTUnwrap(allSubviews(in: banner).compactMap { $0 as? UILabel }.first { $0.text == "Title" })
            positions.append(label.convert(label.bounds, to: banner).minX)
        }
        positions.forEach { XCTAssertEqual($0, positions[0], accuracy: 0.5) }
    }

    private func allSubviews(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { allSubviews(in: $0) }
    }

    func testPlayerSharesTheStackAndReleasesItsSpaceWhenHidden() throws {
        let controller = makeList()
        let table = controller.tableView
        let contact = try banner("contact-request", in: controller)
        let initialContactFrame = frame(of: contact, in: controller)
        let initialTopInset = table.contentInset.top
        let player = controller.pinnedVoicePlayerView
        player.render(snapshot: VoiceMessagePlaybackSnapshot(
            referencePrimary: "voice",
            containerMessagePrimary: "message",
            state: .paused(currentTime: 3, duration: 12),
            title: "Ada",
            subtitle: "Voice message",
            route: nil
        ))
        controller.view.layoutIfNeeded()

        let playerFrame = frame(of: player, in: controller)
        XCTAssertEqual(playerFrame.minX, 16, accuracy: 0.5)
        XCTAssertEqual(controller.view.bounds.width - playerFrame.maxX, 16, accuracy: 0.5)
        XCTAssertLessThan(playerFrame.maxY, frame(of: contact, in: controller).minY)
        let inviteFrame = frame(of: try banner("group-invite", in: controller), in: controller)
        let firstChat = table.convert(table.rectForRow(at: IndexPath(row: 0, section: 0)), to: controller.view)
        XCTAssertEqual(firstChat.minY - inviteFrame.maxY, frame(of: contact, in: controller).minY - playerFrame.maxY, accuracy: 1)
        XCTAssertGreaterThan(table.contentInset.top, initialTopInset)
        XCTAssertEqual(player.backgroundColor, .systemBackground)
        XCTAssertEqual(player.layer.cornerRadius, contact.layer.cornerRadius)
        XCTAssertEqual(player.timeLabel.text, "0:03 / 0:12")

        for width: CGFloat in [320, 414, 632] {
            controller.view.frame.size.width = width
            controller.view.layoutIfNeeded()
            let resized = frame(of: player, in: controller)
            XCTAssertEqual(resized.minX, 16, accuracy: 0.5)
            XCTAssertEqual(width - resized.maxX, 16, accuracy: 0.5)
        }
        player.render(snapshot: nil)
        controller.view.layoutIfNeeded()

        XCTAssertEqual(table.contentInset.top, initialTopInset, accuracy: 1)
        XCTAssertEqual(frame(of: contact, in: controller).minY, initialContactFrame.minY, accuracy: 1)
    }

    func testBannersOpenTheirSectionsAndCloseIndependently() throws {
        let controller = makeList()
        let router = RouteRecorder()
        controller.leftMenuSelectRootCategoryDelegate = router

        let contactBody = try control("contact-request.open", in: controller)
        let inviteBody = try control("group-invite.open", in: controller)
        contactBody.sendActions(for: .touchUpInside)
        inviteBody.sendActions(for: .touchUpInside)
        XCTAssertEqual(router.destinations, ["contacts/show_all_contacts", "groups/show_all_invites"])

        try control("contact-request.close", in: controller).sendActions(for: .touchUpInside)
        XCTAssertTrue(try banner("contact-request", in: controller).isHidden)
        XCTAssertFalse(try banner("group-invite", in: controller).isHidden)
        let request = realm.object(
            ofType: UINotificationStorageItem.self,
            forPrimaryKey: UINotificationStorageItem.genPrimary(owner: owner, jid: requester)
        )
        XCTAssertEqual(request?.isRead, true)

        try control("group-invite.close", in: controller).sendActions(for: .touchUpInside)
        controller.view.layoutIfNeeded()
        XCTAssertTrue(try banner("group-invite", in: controller).isHidden)
        XCTAssertEqual(controller.dismissedCanonicalInviteBannerPrimaries.count, 1)
        XCTAssertEqual(controller.tableView.contentInset.top, 0, accuracy: 1)
    }

    func testSearchHidesNotificationsAndRestoresTheirSpaceOnReturn() throws {
        let controller = makeList()
        let contact = try banner("contact-request", in: controller)
        let invite = try banner("group-invite", in: controller)

        controller.bottomSearchHostView.setExpanded(true, animated: false)
        controller.bottomSearchPresentationStateDidChange()
        controller.view.layoutIfNeeded()

        XCTAssertTrue(contact.isHidden)
        XCTAssertTrue(invite.isHidden)
        XCTAssertEqual(controller.tableView.contentInset.top, 0, accuracy: 1)

        controller.bottomSearchHostView.setExpanded(false, animated: false)
        controller.bottomSearchPresentationStateDidChange()
        controller.view.layoutIfNeeded()

        XCTAssertFalse(contact.isHidden)
        XCTAssertFalse(invite.isHidden)
        XCTAssertGreaterThan(controller.tableView.contentInset.top, 0)
    }

    private func makeList() -> LastChatsViewController {
        let controller = LastChatsViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: UIScreen.main.bounds.size)
        controller.enabledAccounts.accept([owner])
        controller.showSkeleton.accept(false)
        let rows = controller.mapDataset(in: realm, showsSpecialMessageBanners: true, dismissedInvitePrimaries: [])
        let sections = LastChatsViewController.makeDatasourceSections(from: rows)
        controller.setDatasource(rows, sections: sections, showsSkeleton: false)
        controller.tableView.reloadData()
        controller.view.layoutIfNeeded()
        controller.tableView.contentOffset.y = -controller.tableView.adjustedContentInset.top
        return controller
    }

    private func frame(of view: UIView, in controller: LastChatsViewController) -> CGRect {
        view.convert(view.bounds, to: controller.view)
    }

    private func banner(_ name: String, in controller: LastChatsViewController) throws -> UIView {
        try XCTUnwrap(findView("last-chats.\(name).banner", in: controller.view))
    }

    private func control(_ name: String, in controller: LastChatsViewController) throws -> UIControl {
        try XCTUnwrap(findView("last-chats.\(name)", in: controller.view) as? UIControl)
    }

    private func findView(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let match = findView(identifier, in: child) { return match }
        }
        return nil
    }

    private final class RouteRecorder: LeftMenuSelectRootScreenDelegate {
        private(set) var destinations: [String] = []

        func selectRootScreenAndCategory(screen key: String, category: String?) -> Bool {
            destinations.append("\(key)/\(category ?? "")")
            return true
        }

        func openChatlistWithChat(
            owner: String,
            jid: String,
            conversationType: ClientSynchronizationManager.ConversationType,
            openMessageRequest: ChatOpenMessageRequest?,
            navigationSource: ChatOpenNavigationSource,
            configure: ((ChatViewController?) -> Void)?
        ) -> Bool { false }
    }
}
