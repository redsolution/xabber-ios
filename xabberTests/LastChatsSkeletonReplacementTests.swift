import XCTest
import UIKit
import RealmSwift
@testable import xabber

@MainActor
final class LastChatsSkeletonReplacementTests: XCTestCase {
    private var previousRealmConfiguration: Realm.Configuration!
    private var retainedRealm: Realm!
    private var previousAnimationsEnabled = true

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "LastChatsSkeletonReplacementTests-\(UUID().uuidString)"
        )
        retainedRealm = try WRealm.safe()
        previousAnimationsEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
    }

    override func tearDownWithError() throws {
        UIView.setAnimationsEnabled(previousAnimationsEnabled)
        retainedRealm = nil
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        try super.tearDownWithError()
    }

    func testFirstRowSilhouettesContrastWithGroupedSectionWithoutShimmer() throws {
        try withAttachedTable(style: .insetGrouped) { controller, table in
            controller.showSkeleton.accept(true)
            _ = install([], showsSkeleton: true, in: controller)
            let overlay = controller.skeletonView
            overlay.screenActive = false
            for style in [UIUserInterfaceStyle.light, .dark] {
                controller.overrideUserInterfaceStyle = style
                controller.view.layoutIfNeeded()
                let color = try XCTUnwrap(overlay.recentsCards.last?.backgroundColor)
                let expected = UIColor.systemBackground.resolvedColor(with: overlay.traitCollection)
                XCTAssertEqual(color, expected.withAlphaComponent(0.5).cgColor)
                let width = Int(overlay.bounds.width)
                let height = Int(overlay.bounds.height)
                let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
                bitmap.translateBy(x: 0, y: CGFloat(height))
                bitmap.scaleBy(x: 1, y: -1)
                overlay.layer.render(in: bitmap)
                let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
                let background = Int(pixels[42 * width + 88])
                let row = overlay.shapes.prefix { $0.frame.minY < 84 }
                XCTAssertEqual(row.count, 5)
                for shape in row {
                    let center = Int(shape.frame.midY) * width + Int(shape.frame.midX)
                    XCTAssertGreaterThan(abs(Int(pixels[center]) - background), 24, "style \(style), \(shape.frame)")
                }
            }
        }
    }

    func testLoadingPreservesBothBannersAndGroupedSectionFrame() throws {
        try withAttachedTable(style: .insetGrouped) { controller, table in
            _ = try makeChatRows(count: 12, controller: controller)
            controller.installPinnedBannersIfNeeded()
            let roster = RosterStorageItem()
            roster.owner = "skeleton-owner@example.test"
            roster.jid = "requester@example.test"
            roster.primary = RosterStorageItem.genPrimary(jid: roster.jid, owner: roster.owner)
            roster.username = "Requester"
            let request = UINotificationStorageItem()
            request.owner = roster.owner
            request.jid = roster.jid
            request.primary = UINotificationStorageItem.genPrimary(owner: request.owner, jid: request.jid)
            request.kind_ = UINotificationStorageItem.Kind.contactRequest.rawValue
            request.isRead = false
            try retainedRealm.write {
                retainedRealm.add(roster)
                retainedRealm.add(request)
            }
            try GroupRepository(realm: retainedRealm).storeInvite(
                GroupInviteRecord(
                    groupJID: "group@example.test",
                    direction: .incoming,
                    target: "inviter"
                ),
                owner: "skeleton-owner@example.test"
            )

            for banners in [false, true] {
                @MainActor func present(loading: Bool) {
                    controller.showSkeleton.accept(loading)
                    let rows = controller.mapDataset(showsSpecialMessageBanners: banners, dismissedInvitePrimaries: [])
                    _ = install(rows, showsSkeleton: loading, in: controller)
                    controller.view.layoutIfNeeded()
                    controller.updateTableInsetsForPinnedBanners()
                    controller.updateRecentsSkeleton()
                }
                present(loading: true)
                XCTAssertEqual(controller.contactRequestBanner.isHidden, !banners)
                XCTAssertEqual(controller.groupInviteBanner.isHidden, !banners)
                XCTAssertTrue(table.visibleCells.isEmpty)
                let overlay = controller.skeletonView
                let section = try XCTUnwrap(overlay.recentsCards.last)
                let frame = overlay.convert(section.frame, to: controller.view)
                let height = controller.pinnedBannerStack.bounds.height
                XCTAssertEqual(overlay.recentsCards.count, banners ? 3 : 1)
                let cards = overlay.recentsCards
                let bannerFrames = cards.dropLast().map { overlay.convert($0.frame, to: controller.view) }
                if banners {
                    let preview = UIGraphicsImageRenderer(size: overlay.bounds.size).image {
                        overlay.layer.render(in: $0.cgContext)
                    }
                    let attachment = XCTAttachment(image: preview)
                    attachment.name = "loading-recents-cards"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    XCTAssertEqual(controller.contactRequestBanner.alpha, 0)
                    XCTAssertEqual(controller.groupInviteBanner.alpha, 0)
                    for card in overlay.recentsCards.dropLast() {
                        XCTAssertEqual(overlay.shapes.filter { card.frame.contains($0.frame) }.count, 4)
                    }
                }
                present(loading: false)
                let cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)))
                let actual = cell.convert(cell.bounds, to: controller.view)
                let views: [UIView] = banners ? [controller.contactRequestBanner, controller.groupInviteBanner, cell] : [cell]
                for (card, view) in zip(cards, views) {
                    let color = try XCTUnwrap(view.backgroundColor).resolvedColor(with: view.traitCollection)
                    XCTAssertEqual(card.backgroundColor, color.withAlphaComponent(0.5).cgColor)
                }
                XCTAssertEqual(section.cornerRadius, cell.layer.cornerRadius, accuracy: 0.5)
                for (banner, expected) in zip([controller.contactRequestBanner, controller.groupInviteBanner], bannerFrames) {
                    XCTAssertEqual(banner.alpha, 1)
                    XCTAssertEqual(banner.convert(banner.bounds, to: controller.view), expected)
                }
                XCTAssertEqual(frame.minX, actual.minX, accuracy: 0.5)
                XCTAssertEqual(frame.width, actual.width, accuracy: 0.5)
                XCTAssertEqual(frame.minY, actual.minY, accuracy: 0.5)
                XCTAssertEqual(controller.pinnedBannerStack.bounds.height, height)
            }
        }
    }

    func testSkeletonReplacementWithOneChatDisablesAnimationsForSmallAndLargeDiffs() throws {
        for height: CGFloat in [320, 1024] {
            try withAttachedTable { controller, table in
                table.frame.size.height = height
                controller.showSkeleton.accept(true)
                let skeleton = controller.mapDataset(showsSpecialMessageBanners: false, dismissedInvitePrimaries: [])
                let oldSections = install(skeleton, showsSkeleton: true, in: controller)
                XCTAssertTrue(controller.skeletonView.isInstalled)
                XCTAssertTrue(skeleton.isEmpty)
                XCTAssertFalse(table.isScrollEnabled)
                XCTAssertTrue(table.visibleCells.isEmpty)
                let chats = try makeChatRows(count: 1, controller: controller)
                let newSections = LastChatsViewController.makeDatasourceSections(from: chats)
                var animationsDuringPrepare: Bool?
                table.resetObservations()

                controller.apply(
                    changes: LastChatsViewController.sectionedChanges(oldSections: oldSections, newSections: newSections),
                    oldSections: oldSections, newSections: newSections,
                    oldShowsSkeleton: true, newShowsSkeleton: false
                ) {
                    animationsDuringPrepare = UIView.areAnimationsEnabled
                    controller.setDatasource(chats, sections: newSections, showsSkeleton: false)
                }
                table.layoutIfNeeded()

                XCTAssertEqual(animationsDuringPrepare, false, "height: \(height)")
                XCTAssertEqual(table.reloadAnimationStates, [false])
                XCTAssertEqual(table.batchCount, 0)
                XCTAssertTrue(table.rowAnimations.isEmpty)
                XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
                XCTAssertTrue(table.isScrollEnabled)
                XCTAssertTrue(table.visibleCells.contains { $0 is ChatListTableViewCell })
                XCTAssertTrue(UIView.areAnimationsEnabled)
            }
        }
    }

    func testSkeletonReplacementWithEmptyListAlsoDisablesAnimations() throws {
        try withAttachedTable { controller, table in
            controller.showSkeleton.accept(true)
            let skeleton = controller.mapDataset(showsSpecialMessageBanners: false, dismissedInvitePrimaries: [])
            let oldSections = install(skeleton, showsSkeleton: true, in: controller)
            let chats = try makeChatRows(count: 0, controller: controller)
            let newSections = LastChatsViewController.makeDatasourceSections(from: chats)
            var animationsDuringPrepare: Bool?
            table.resetObservations()

            controller.apply(
                changes: LastChatsViewController.sectionedChanges(oldSections: oldSections, newSections: newSections),
                oldSections: oldSections, newSections: newSections,
                oldShowsSkeleton: true, newShowsSkeleton: false
            ) {
                animationsDuringPrepare = UIView.areAnimationsEnabled
                controller.setDatasource(chats, sections: newSections, showsSkeleton: false)
            }
            table.layoutIfNeeded()

            XCTAssertEqual(animationsDuringPrepare, false)
            XCTAssertEqual(table.reloadAnimationStates, [false])
            XCTAssertEqual(table.batchCount, 0)
            XCTAssertTrue(table.rowAnimations.isEmpty)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 0)
            XCTAssertTrue(table.visibleCells.isEmpty)
            XCTAssertTrue(UIView.areAnimationsEnabled)
        }
    }

    func testSearchTemporarilyReleasesSkeletonLock() throws {
        try withAttachedTable { controller, table in
            install([], showsSkeleton: true, in: controller)
            XCTAssertFalse(table.isScrollEnabled)
            showSearchResult(in: controller)
            XCTAssertTrue(table.isScrollEnabled)
            XCTAssertFalse(controller.skeletonView.isInstalled)
            controller.bottomSearchHostView.setQuery("", notify: false)
            controller.clearInPlaceSearchResultsForDismissal()
            XCTAssertFalse(table.isScrollEnabled)
            XCTAssertTrue(controller.skeletonView.isInstalled)
        }
    }

    func testSubsequentRealChatInsertionPreservesNormalTableAnimations() throws {
        try withAttachedTable { controller, table in
            let initialChats = try makeChatRows(count: 1, controller: controller)
            let oldSections = install(initialChats, showsSkeleton: false, in: controller)
            let updatedChats = try makeChatRows(count: 2, controller: controller)
            let newSections = LastChatsViewController.makeDatasourceSections(from: updatedChats)
            var animationsDuringPrepare: Bool?
            table.resetObservations()

            controller.apply(
                changes: LastChatsViewController.sectionedChanges(oldSections: oldSections, newSections: newSections),
                oldSections: oldSections, newSections: newSections,
                oldShowsSkeleton: false, newShowsSkeleton: false
            ) {
                animationsDuringPrepare = UIView.areAnimationsEnabled
                controller.setDatasource(updatedChats, sections: newSections, showsSkeleton: false)
            }

            XCTAssertEqual(animationsDuringPrepare, true)
            XCTAssertTrue(table.reloadAnimationStates.isEmpty)
            XCTAssertEqual(table.batchCount, 1)
            XCTAssertEqual(table.rowAnimations, [.automatic])
            XCTAssertEqual(table.numberOfRows(inSection: 0), 2)
            XCTAssertTrue(UIView.areAnimationsEnabled)
        }
    }

    func testChatInsertionDuringSearchKeepsResultsAndPublishesUpdatedRecents() throws {
        try withAttachedTable { controller, table in
            let chats = try makeChatRows(count: 2, controller: controller)
            let initialChat = try XCTUnwrap(chats.first)
            let oldSections = install([initialChat], showsSkeleton: false, in: controller)
            let newSections = LastChatsViewController.makeDatasourceSections(from: chats)
            controller.setSelectedChat(
                jid: initialChat.jid, owner: initialChat.owner,
                conversationType: initialChat.conversationType, animated: false
            )
            showSearchResult(in: controller)
            XCTAssertTrue(controller.isShowingSearchResults)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
            table.deselectRow(at: IndexPath(row: 0, section: 0), animated: false)
            table.resetObservations()

            UIView.performWithoutAnimation {
                controller.apply(
                    changes: LastChatsViewController.sectionedChanges(oldSections: oldSections, newSections: newSections),
                    oldSections: oldSections, newSections: newSections,
                    oldShowsSkeleton: false, newShowsSkeleton: false
                ) {
                    controller.setDatasource(chats, sections: newSections, showsSkeleton: false)
                }
            }

            XCTAssertEqual(table.batchCount, 0)
            XCTAssertTrue(table.reloadAnimationStates.isEmpty)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
            XCTAssertNil(table.indexPathForSelectedRow)
            controller.bottomSearchHostView.setQuery("", notify: false)
            controller.clearInPlaceSearchResultsForDismissal()
            XCTAssertEqual(table.numberOfRows(inSection: 0), 2)
        }
    }

    func testUpdatingHiddenRecentsToEmptyKeepsSearchResultsVisible() throws {
        try withAttachedTable { controller, table in
            let chats = try makeChatRows(count: 1, controller: controller)
            install(chats, showsSkeleton: false, in: controller)
            showSearchResult(in: controller)
            let emptySections = LastChatsViewController.makeDatasourceSections(from: [])

            controller.setDatasource([], sections: emptySections, showsSkeleton: false)

            XCTAssertFalse(controller.isEmptyViewShowed.value)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
        }
    }

    func testChatInsertionReloadsWhenTableRowsDifferFromDiffBaseline() throws {
        try withAttachedTable { controller, table in
            let chats = try makeChatRows(count: 3, controller: controller)
            install(Array(chats.prefix(1)), showsSkeleton: false, in: controller)
            let oldSections = LastChatsViewController.makeDatasourceSections(from: Array(chats.prefix(2)))
            let newSections = LastChatsViewController.makeDatasourceSections(from: chats)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
            table.resetObservations()

            controller.apply(
                changes: LastChatsViewController.sectionedChanges(oldSections: oldSections, newSections: newSections),
                oldSections: oldSections, newSections: newSections,
                oldShowsSkeleton: false, newShowsSkeleton: false
            ) {
                controller.setDatasource(chats, sections: newSections, showsSkeleton: false)
            }

            XCTAssertEqual(table.batchCount, 0)
            XCTAssertEqual(table.reloadAnimationStates.count, 1)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 3)
        }
    }

    func testDeferredChatRowReloadKeepsVisibleSearchResults() throws {
        try withAttachedTable { controller, table in
            let chats = try makeChatRows(count: 2, controller: controller)
            let sections = install(chats, showsSkeleton: false, in: controller)
            let update = IndexPath(row: 1, section: 0)
            showSearchResult(in: controller)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 1)

            controller.applyReplacementUpdates(
                changes: ChangesWithIndexPath(inserts: [], deletes: [], replaces: [update], moves: []),
                oldSections: sections,
                newSections: sections,
                reloads: [update],
                reconfigures: []
            )

            XCTAssertTrue(table.reloadedRows.isEmpty)
            XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
        }
    }

    private func showSearchResult(in controller: LastChatsViewController) {
        let result = SearchResultsViewController.Datasource(
            jid: "search-result@example.test", owner: "skeleton-owner@example.test", username: "Search Result",
            attributedUsername: nil, message: "", date: nil, state: nil, isMute: false, isSynced: true,
            status: .offline, entity: .contact, conversationType: .regular, unread: 0, unreadString: nil,
            hasUnreadMention: false, color: .clear, isDraft: false, hasAttachment: false, userNickname: nil,
            isSystemMessage: false, isPinned: false, subRequest: false, isEncrypted: false, avatarUrl: nil,
            hasErrorInChat: false, updateTS: 0, isVerificationActionRequired: false, messageArchiveId: nil
        )
        controller.bottomSearchHostView.setExpanded(true, animated: false)
        controller.bottomSearchHostView.setQuery("search", notify: false)
        controller.chatSearchResultsController.replaceSnapshot(chats: [result])
        controller.reloadInPlaceSearchResultsIfNeeded()
        controller.tableView.layoutIfNeeded()
    }

    @discardableResult
    private func install(
        _ rows: [LastChatsViewController.Datasource], showsSkeleton: Bool,
        in controller: LastChatsViewController
    ) -> [LastChatsViewController.DatasourceSection] {
        let sections = LastChatsViewController.makeDatasourceSections(from: rows)
        controller.setDatasource(rows, sections: sections, showsSkeleton: showsSkeleton)
        controller.tableView.reloadData()
        controller.tableView.layoutIfNeeded()
        return sections
    }

    private func makeChatRows(count: Int, controller: LastChatsViewController) throws -> [LastChatsViewController.Datasource] {
        let account = AccountStorageItem()
        account.jid = "skeleton-owner@example.test"
        try retainedRealm.write {
            retainedRealm.add(account, update: .modified)
            for index in 0..<count {
                let chat = LastChatsStorageItem()
                chat.owner = account.jid
                chat.jid = "peer-\(index)@example.test"
                chat.conversationType = .regular
                chat.setPrimary(withOwner: account.jid)
                retainedRealm.add(chat, update: .modified)
            }
        }
        controller.enabledAccounts.accept([account.jid])
        controller.showSkeleton.accept(false)
        return controller.mapDataset(showsSpecialMessageBanners: false, dismissedInvitePrimaries: [])
    }

    private func withAttachedTable(style: UITableView.Style = .plain, _ body: (LastChatsViewController, RecordingTableView) throws -> Void) throws {
        let controller = FixtureViewController()
        let table = RecordingTableView(frame: .zero, style: style)
        if style == .insetGrouped { table.contentInsetAdjustmentBehavior = .scrollableAxes }
        table.register(ChatListTableViewCell.self, forCellReuseIdentifier: ChatListTableViewCell.cellName)
        controller.tableView = table
        table.dataSource = controller
        table.delegate = controller
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let batchCompleted = XCTestExpectation(description: "native table batch completes before fixture teardown")
        table.onBatchCompletion = { batchCompleted.fulfill() }
        defer {
            if table.batchCount > 0 { wait(for: [batchCompleted], timeout: 2) }
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        XCTAssertTrue(table.window === window)
        try body(controller, table)
    }

    private final class RecordingTableView: UITableView {
        var reloadAnimationStates: [Bool] = []
        var rowAnimations: [UITableView.RowAnimation] = []
        private(set) var reloadedRows: [IndexPath] = []
        var batchCount = 0
        var onBatchCompletion: (() -> Void)?

        func resetObservations() { reloadAnimationStates = []; rowAnimations = []; batchCount = 0 }
        override func reloadData() { reloadAnimationStates.append(UIView.areAnimationsEnabled); super.reloadData() }
        override func insertRows(at indexPaths: [IndexPath], with animation: UITableView.RowAnimation) {
            rowAnimations.append(animation); super.insertRows(at: indexPaths, with: animation)
        }
        override func deleteRows(at indexPaths: [IndexPath], with animation: UITableView.RowAnimation) {
            rowAnimations.append(animation); super.deleteRows(at: indexPaths, with: animation)
        }
        override func reloadRows(at indexPaths: [IndexPath], with animation: UITableView.RowAnimation) {
            reloadedRows.append(contentsOf: indexPaths)
            super.reloadRows(at: indexPaths, with: animation)
        }
        override func performBatchUpdates(_ updates: (() -> Void)?, completion: ((Bool) -> Void)? = nil) {
            batchCount += 1
            super.performBatchUpdates(updates) { result in completion?(result); self.onBatchCompletion?() }
        }
    }

    private final class FixtureViewController: LastChatsViewController {
        override func loadView() {
            view = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: 640))
            view.addSubview(tableView)
            tableView.frame = view.bounds
            tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        override func viewDidLoad() {}
        override func viewDidLayoutSubviews() {}
        override func viewSafeAreaInsetsDidChange() {}
        override func viewWillAppear(_ animated: Bool) {}
        override func viewDidAppear(_ animated: Bool) {}
        override func viewWillDisappear(_ animated: Bool) {}
        override func viewDidDisappear(_ animated: Bool) {}
        override func shouldChangeFrame() {}
    }
}
