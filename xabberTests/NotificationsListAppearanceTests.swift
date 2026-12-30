//
//  NotificationsListAppearanceTests.swift
//  xabberTests
//
//  Created by Codex on 26.05.2026.
//  Copyright © 2026 Igor Boldin. All rights reserved.
//

import XCTest
import UIKit
import RealmSwift
@testable import xabber

@MainActor
final class NotificationsListAppearanceTests: XCTestCase {
    private var previousInterfaceType: String!
    private var previousUseLargeTitle: Bool!
    private var previousRealmConfiguration: Realm.Configuration!
    private var retainedTraitWindows: [UIWindow] = []

    override func setUp() {
        super.setUp()
        previousInterfaceType = CommonConfigManager.shared.config.interface_type
        previousUseLargeTitle = CommonConfigManager.shared.config.use_large_title
        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        CommonConfigManager.shared.config.interface_type = CommonConfigManager.InterfaceType.split.rawValue
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "NotificationsListAppearanceTests-\(name)-\(UUID().uuidString)"
        )
    }

    override func tearDown() {
        CommonConfigManager.shared.config.interface_type = previousInterfaceType
        CommonConfigManager.shared.config.use_large_title = previousUseLargeTitle
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        retainedTraitWindows.forEach { $0.isHidden = true }
        retainedTraitWindows.removeAll()
        previousInterfaceType = nil
        previousUseLargeTitle = nil
        previousRealmConfiguration = nil
        super.tearDown()
    }

    private func addEnabledAccount(owner: String, colorKey: String = "blue", order: Int = 0) {
        let realm = try! WRealm.safe()
        try! realm.write {
            let account = AccountStorageItem()
            account.jid = owner
            account.username = owner
            account.enabled = true
            account.colorKey = colorKey
            account.order = order
            realm.add(account, update: .modified)
        }
    }

    private func registerAccountColor(owner: String, colorKey: String) {
        AccountColorManager.shared.accounts.insert(
            AccountColorManager.ColorForJid(
                jid: owner,
                color: AccountColorManager.shared.colorForKey(colorKey)
            )
        )
    }

    private func assertNoSelectionOutline(
        in cell: UITableViewCell,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect, file: file, line: line)
        XCTAssertTrue(
            cell.backgroundConfiguration?.strokeColor == nil
                || cell.backgroundConfiguration?.strokeColor == .clear,
            file: file,
            line: line
        )
        XCTAssertEqual(cell.backgroundConfiguration?.strokeWidth ?? 0, 0, file: file, line: line)
        XCTAssertEqual(cell.backgroundConfiguration?.strokeOutset ?? 0, 0, file: file, line: line)
        XCTAssertNil(cell.backgroundView, file: file, line: line)
        XCTAssertNil(cell.selectedBackgroundView, file: file, line: line)
        XCTAssertNil(cell.multipleSelectionBackgroundView, file: file, line: line)
        XCTAssertEqual(cell.focusStyle, .custom, file: file, line: line)
        XCTAssertEqual(cell.layer.borderWidth, 0, file: file, line: line)
        XCTAssertEqual(cell.layer.shadowOpacity, 0, file: file, line: line)
        XCTAssertEqual(cell.contentView.layer.borderWidth, 0, file: file, line: line)
        XCTAssertEqual(cell.contentView.layer.shadowOpacity, 0, file: file, line: line)
    }

    private final class FilterSpy: NotificationsControllerFilterProtocol {
        var accountFilters: [String?] = []
        var categoryFilters: [String?] = []

        func shouldFilterBy(account: String?) {
            accountFilters.append(account)
        }

        func shouldFilterBy(category: String?) {
            categoryFilters.append(category)
        }
    }

    private final class TraitWindow: UIWindow {
        private let horizontalSizeClass: UIUserInterfaceSizeClass

        init(horizontalSizeClass: UIUserInterfaceSizeClass) {
            self.horizontalSizeClass = horizontalSizeClass
            super.init(frame: UIScreen.main.bounds)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var traitCollection: UITraitCollection {
            UITraitCollection(traitsFrom: [
                super.traitCollection,
                UITraitCollection(horizontalSizeClass: horizontalSizeClass)
            ])
        }
    }

    func testNotificationsRootLargeTitleFollowsCommonConfig() {
        assertLargeTitle(useLargeTitle: true, makeController: NotificationsListViewController.init)
        assertLargeTitle(useLargeTitle: false, makeController: NotificationsListViewController.init)
    }

    func testNotificationsCategoriesLargeTitleFollowsCommonConfig() {
        assertLargeTitle(useLargeTitle: true, makeController: NotificationsCategoriesViewController.init)
        assertLargeTitle(useLargeTitle: false, makeController: NotificationsCategoriesViewController.init)
    }

    private func assertLargeTitle(
        useLargeTitle: Bool,
        makeController: () -> UIViewController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        CommonConfigManager.shared.config.use_large_title = useLargeTitle
        let controller = makeController()
        let navigationController = UINavigationController(rootViewController: controller)
        NavigationLargeTitlePolicy.apply(to: navigationController, rootViewController: controller)

        navigationController.loadViewIfNeeded()
        controller.loadViewIfNeeded()

        XCTAssertEqual(navigationController.navigationBar.prefersLargeTitles, useLargeTitle, file: file, line: line)
        XCTAssertEqual(
            controller.navigationItem.largeTitleDisplayMode,
            useLargeTitle ? .automatic : .never,
            file: file,
            line: line
        )
    }

    private func assertInformationalHeaderDoesNotAcceptSelectionFeedback(
        _ cell: UITableViewCell,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(cell.selectionStyle, .none, file: file, line: line)
        XCTAssertNil(cell.backgroundView, file: file, line: line)
        XCTAssertNil(cell.selectedBackgroundView, file: file, line: line)
        XCTAssertNil(cell.multipleSelectionBackgroundView, file: file, line: line)
        XCTAssertEqual(cell.focusStyle, .custom, file: file, line: line)
        XCTAssertEqual(cell.layer.borderWidth, 0, file: file, line: line)
        XCTAssertEqual(cell.layer.shadowOpacity, 0, file: file, line: line)
        XCTAssertEqual(cell.contentView.layer.borderWidth, 0, file: file, line: line)
        XCTAssertEqual(cell.contentView.layer.shadowOpacity, 0, file: file, line: line)
        XCTAssertNil(cell.configurationUpdateHandler, file: file, line: line)

        cell.setHighlighted(true, animated: false)
        XCTAssertFalse(cell.isHighlighted, file: file, line: line)
        cell.setSelected(true, animated: false)
        XCTAssertFalse(cell.isSelected, file: file, line: line)
    }

    private func makeNotificationChild(
        owner: String,
        category: XMPPNotificationsManager.Category = .info,
        isHeader: Bool = false
    ) -> NotificationsListViewController.DatasourceChild {
        NotificationsListViewController.DatasourceChild(
            primary: "\(owner)-\(category.rawValue)-\(isHeader)",
            category: category,
            owner: owner,
            jid: "sender@example.com",
            title: NSAttributedString(string: isHeader ? "Information" : "Information from sender@example.com"),
            message: NSAttributedString(string: isHeader ? "Updates and system messages." : "Notification body"),
            key: "notification-key",
            date: Date(timeIntervalSince1970: 1_711_283_200),
            avatarUrl: nil,
            badgeIcon: isHeader ? "info.square.fill" : NotificationsSupport.badgeIcon(for: category),
            isRead: false,
            isHeader: isHeader
        )
    }

    private func addNotification(
        owner: String,
        uniqueId: String,
        category: XMPPNotificationsManager.Category = .info,
        isRead: Bool,
        text: String,
        jid: String = "server@example.com",
        associatedJid: String? = nil,
        originalSenderJid: String? = nil,
        dateOffset: TimeInterval = 0
    ) {
        let realm = try! WRealm.safe()
        try! realm.write {
            let item = NotificationStorageItem()
            item.owner = owner
            item.jid = jid
            item.uniqueId = uniqueId
            item.primary = NotificationStorageItem.genPrimary(owner: owner, jid: jid, uniqueId: uniqueId)
            item.category = category
            item.isRead = isRead
            item.text = text
            item.fallbackText = text
            item.associatedJid = associatedJid
            item.originalSenderJid = originalSenderJid
            item.shouldShow = true
            item.date = Date(timeIntervalSince1970: 1_711_283_200 + dateOffset)
            realm.add(item, update: .modified)
        }
    }

    private func setNotificationRead(
        owner: String,
        uniqueId: String,
        isRead: Bool,
        jid: String = "server@example.com"
    ) {
        let realm = try! WRealm.safe()
        let primary = NotificationStorageItem.genPrimary(owner: owner, jid: jid, uniqueId: uniqueId)
        try! realm.write {
            realm.object(ofType: NotificationStorageItem.self, forPrimaryKey: primary)?.isRead = isRead
        }
    }

    func testNotificationsListUsesInsetGroupedTransparentSplitAppearance() {
        let controller = NotificationsListViewController()
        let container = embedInTraitContainer(controller, horizontalSizeClass: .regular)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.tableView.style, .insetGrouped)
        XCTAssertNil(controller.tableView.tableHeaderView)
        XCTAssertNil(controller.tableView.tableFooterView)
        XCTAssertNil(controller.tableView.backgroundView)
        XCTAssertEqual(controller.tableView.backgroundColor, .clear)
        XCTAssertFalse(controller.tableView.isOpaque)
        XCTAssertEqual(controller.view.backgroundColor, .clear)
        XCTAssertFalse(controller.view.isOpaque)
        XCTAssertEqual(controller.emptyView.backgroundColor, .clear)
        XCTAssertFalse(controller.emptyView.isOpaque)
        XCTAssertNil(controller.navigationItem.standardAppearance)
        XCTAssertNil(controller.navigationItem.scrollEdgeAppearance)
        XCTAssertNil(controller.navigationItem.compactAppearance)
        if #available(iOS 15.0, *) {
            XCTAssertNil(controller.navigationItem.compactScrollEdgeAppearance)
        }
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:heightForHeaderInSection:))))
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:heightForFooterInSection:))))
    }

    func testNotificationsListKeepsChatWallpaperInCompactSplitWidth() throws {
        let controller = NotificationsListViewController()
        embedInTraitContainer(controller, horizontalSizeClass: .compact)
        let backdrop = try XCTUnwrap(controller.tableView.backgroundView as? ChatBackgroundBackdropView)

        controller.viewDidLayoutSubviews()

        XCTAssertTrue(controller.tableView.backgroundView === backdrop)
        XCTAssertEqual(backdrop.representedWallpaper, activeWallpaper)
        XCTAssertEqual(controller.tableView.backgroundColor, .clear)
        XCTAssertFalse(controller.tableView.isOpaque)
        XCTAssertEqual(controller.emptyView.backgroundColor, .clear)
        XCTAssertFalse(controller.emptyView.isOpaque)
    }

    func testNotificationsWallpaperNotificationRefreshesExistingBackdropInTabs() throws {
        CommonConfigManager.shared.config.interface_type = CommonConfigManager.InterfaceType.tabs.rawValue
        let controller = NotificationsListViewController()
        controller.loadViewIfNeeded()
        let backdrop = try XCTUnwrap(controller.tableView.backgroundView as? ChatBackgroundBackdropView)
        var preview = AppearanceSettingsDocument(profile: .default(accent: .systemBlue))
        let previewColor = try XCTUnwrap(AppearanceColor(hex: "#123456"))
        preview.profile.wallpaper = .gradient(stops: [previewColor], pattern: nil, intensity: 0)
        backdrop.configure(document: preview)
        XCTAssertEqual(backdrop.representedWallpaper, preview.profile.wallpaper)

        NotificationCenter.default.post(name: .chatBackgroundChanged, object: nil)

        XCTAssertTrue(controller.tableView.backgroundView === backdrop)
        XCTAssertEqual(backdrop.representedWallpaper, activeWallpaper)
    }

    private var activeWallpaper: AppearanceWallpaper {
        AppearanceSettingsStore()?.load().profile.wallpaper
            ?? AppearanceProfile.default(accent: .systemBlue).wallpaper
    }

    func testNotificationsKeepsLocalizedSharedTitleCapsuleWhenRefreshingBars() throws {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        embedInTraitContainer(navigationController, horizontalSizeClass: .regular)
        controller.configureBars(animated: false)
        let title = try XCTUnwrap(controller.navigationItem.titleView as? ListNavigationTitleView)
        let originalActions = controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier)

        controller.configureBars(animated: false)

        XCTAssertTrue(controller.navigationItem.titleView === title)
        XCTAssertEqual(title.titleLabel.text, L10n.text("notifications__screen__title", fallback: "Notifications"))
        XCTAssertTrue(title.titleLabel.isAccessibilityElement)
        XCTAssertTrue(title.titleLabel.accessibilityTraits.contains(.header))
        XCTAssertFalse(title.isUserInteractionEnabled)
        XCTAssertEqual(title.intrinsicContentSize.height, 44)
        XCTAssertEqual(controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier), originalActions)
        XCTAssertNil(controller.navigationItem.searchController)
        XCTAssertNotNil(controller.navigationItem.leftBarButtonItems?.first(where: {
            $0.customView is UISearchBar
        }))
    }

    func testNotificationsCategoriesUseInsetGroupedTransparentSplitAppearanceAndNativeSpacing() {
        let controller = NotificationsCategoriesViewController()
        let container = embedInTraitContainer(controller, horizontalSizeClass: .regular)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.tableView.style, .insetGrouped)
        XCTAssertEqual(controller.tableView.backgroundColor, .clear)
        XCTAssertFalse(controller.tableView.isOpaque)
        XCTAssertEqual(controller.view.backgroundColor, .clear)
        XCTAssertFalse(controller.view.isOpaque)
        XCTAssertNil(controller.navigationItem.standardAppearance)
        XCTAssertNil(controller.navigationItem.scrollEdgeAppearance)
        XCTAssertNil(controller.navigationItem.compactAppearance)
        if #available(iOS 15.0, *) {
            XCTAssertNil(controller.navigationItem.compactScrollEdgeAppearance)
        }
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:heightForHeaderInSection:))))
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:heightForFooterInSection:))))
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:viewForHeaderInSection:))))
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:viewForFooterInSection:))))
    }

    func testNotificationRowsUsePlainSystemBackgroundWithoutGlass() {
        let owner = "notifications-row-\(UUID().uuidString)@example.com"
        registerAccountColor(owner: owner, colorKey: "blue")
        addEnabledAccount(owner: owner, colorKey: "blue")
        let controller = NotificationsListViewController()
        controller.loadViewIfNeeded()
        controller.datasource = [
            NotificationsListViewController.Datasource(
                title: "Today",
                key: "notifications",
                childs: [makeNotificationChild(owner: owner)]
            )
        ]

        let cell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        )

        XCTAssertEqual(cell.backgroundColor, .systemBackground)
        XCTAssertEqual(cell.contentView.backgroundColor, .clear)
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
        XCTAssertNil(cell.selectedBackgroundView)
        XCTAssertEqual(cell.selectionStyle, .none)
        assertNoSelectionOutline(in: cell)
    }

    func testSubscriptionRowsUsePlainSystemBackgroundWithoutGlass() {
        let owner = "notifications-subscription-\(UUID().uuidString)@example.com"
        registerAccountColor(owner: owner, colorKey: "green")
        addEnabledAccount(owner: owner, colorKey: "green")
        let controller = NotificationsListViewController()
        controller.loadViewIfNeeded()
        controller.datasource = [
            NotificationsListViewController.Datasource(
                title: "Requests",
                key: "subscribtion_requests",
                childs: [makeNotificationChild(owner: owner, category: .contact)]
            )
        ]

        let cell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        )

        XCTAssertEqual(cell.backgroundColor, .systemBackground)
        XCTAssertEqual(cell.contentView.backgroundColor, .clear)
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
        XCTAssertNil(cell.selectedBackgroundView)
        XCTAssertEqual(cell.selectionStyle, .none)
        assertNoSelectionOutline(in: cell)
    }

    func testNotificationsCategoryRowsUseFilledSelectionWithoutOutlineAcrossReload() {
        let owner = "notifications-selected-\(UUID().uuidString)@example.com"
        registerAccountColor(owner: owner, colorKey: "orange")
        addEnabledAccount(owner: owner, colorKey: "orange")
        let controller = NotificationsCategoriesViewController()
        controller.loadViewIfNeeded()

        controller.selectFilter(.mentions, animated: false, notify: false)
        controller.tableView.reloadData()

        let selectedCell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 2, section: 2)
        )

        XCTAssertTrue(
            selectedCell.backgroundColor?.isEqual(AccountColorManager.shared.palette(for: owner).tint50) == true
        )
        XCTAssertNil(selectedCell.backgroundConfiguration?.visualEffect)
        XCTAssertNil(selectedCell.selectedBackgroundView)
        XCTAssertEqual(selectedCell.selectionStyle, .none)
        assertNoSelectionOutline(in: selectedCell)

        let unselectedCell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        )

        XCTAssertEqual(unselectedCell.backgroundColor, .systemBackground)
        XCTAssertNil(unselectedCell.backgroundConfiguration?.visualEffect)
        assertNoSelectionOutline(in: unselectedCell)
    }

    func testNotificationsCategoryIntroHeaderIsInformationalOnly() {
        let controller = NotificationsCategoriesViewController()
        controller.loadViewIfNeeded()
        let spy = FilterSpy()
        controller.filterDelegate = spy
        let headerIndexPath = IndexPath(row: 0, section: 0)
        let categoryIndexPath = IndexPath(row: 0, section: 1)
        let selectedRowsBeforeHeaderTap = controller.tableView.indexPathsForSelectedRows ?? []

        XCTAssertEqual(controller.datasource[headerIndexPath.section][headerIndexPath.row].isSelectable, false)
        XCTAssertTrue(controller.datasource[categoryIndexPath.section][categoryIndexPath.row].isSelectable)
        XCTAssertFalse(controller.tableView(controller.tableView, shouldHighlightRowAt: headerIndexPath))
        XCTAssertNil(controller.tableView(controller.tableView, willSelectRowAt: headerIndexPath))
        XCTAssertFalse(controller.tableView(controller.tableView, canFocusRowAt: headerIndexPath))
        XCTAssertEqual(
            controller.tableView(controller.tableView, heightForRowAt: headerIndexPath),
            UITableView.automaticDimension
        )

        let headerCell = controller.tableView(controller.tableView, cellForRowAt: headerIndexPath)
        assertInformationalHeaderDoesNotAcceptSelectionFeedback(headerCell)

        controller.tableView(controller.tableView, didSelectRowAt: headerIndexPath)
        XCTAssertTrue(spy.categoryFilters.isEmpty)
        XCTAssertEqual(controller.tableView.indexPathsForSelectedRows ?? [], selectedRowsBeforeHeaderTap)

        XCTAssertTrue(controller.tableView(controller.tableView, shouldHighlightRowAt: categoryIndexPath))
        XCTAssertEqual(controller.tableView(controller.tableView, willSelectRowAt: categoryIndexPath), categoryIndexPath)
        controller.tableView(controller.tableView, didSelectRowAt: categoryIndexPath)
        XCTAssertEqual(spy.categoryFilters, [NotificationsListViewController.Filter.all.rawValue])
    }

    func testNotificationsCategoryHeaderUsesAutomaticHeight() {
        let controller = NotificationsCategoriesViewController()
        controller.loadViewIfNeeded()

        XCTAssertEqual(
            controller.tableView(controller.tableView, heightForRowAt: IndexPath(row: 0, section: 0)),
            UITableView.automaticDimension
        )
    }

    func testPhoneNotificationsMenuContainsAllCategoriesAndTracksSelection() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        let button = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.first)
        XCTAssertEqual(button.image, UIImage(systemName: "line.3.horizontal.decrease"))
        let actions = try XCTUnwrap(button.menu).children.compactMap { $0 as? UIAction }
        XCTAssertEqual(actions.map(\.title), [
            L10n.text("notifications__filter__all", fallback: "All"),
            L10n.text("notifications__category__security", fallback: "Security"),
            L10n.text("notifications__category__mentions", fallback: "Mentions"),
            L10n.text("notifications__category__information", fallback: "Information")
        ])
        controller.shouldFilterBy(category: NotificationsListViewController.Filter.security.rawValue)
        controller.configureBars()
        let updatedActions = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.first?.menu).children.compactMap { $0 as? UIAction }
        XCTAssertEqual(updatedActions[1].state, .on)
    }

    func testCompactIPadDoesNotShowPhoneNotificationsFilterMenu() {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let controller = NotificationsListViewController()
        let navigation = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigation, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        XCTAssertEqual(controller.navigationItem.rightBarButtonItems?.first?.accessibilityIdentifier, "notifications_actions_menu_button")
    }

    func testMentionFeedHeaderUsesPlainAtAndOpaqueSystemBackground() throws {
        let controller = NotificationsListViewController()
        controller.loadViewIfNeeded()
        controller.datasource = controller.buildDatasourceSnapshot(filter: .mentions, filterAccount: nil).datasource
        let header = try XCTUnwrap(controller.datasource.first?.childs.first)
        XCTAssertTrue(header.isHeader)
        XCTAssertEqual(header.badgeIcon, "at")
        let cell = try XCTUnwrap(controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
            as? MenuItemHeaderTableCell)
        XCTAssertNotNil(cell.iconView.configuration?.image)
        XCTAssertEqual(cell.backgroundColor, .systemBackground)
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
        assertInformationalHeaderDoesNotAcceptSelectionFeedback(cell)
    }

    func testNotificationsCategoryIntroCardUsesSystemBackground() {
        let controller = NotificationsCategoriesViewController()
        controller.loadViewIfNeeded()

        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))

        XCTAssertEqual(cell.backgroundColor, .systemBackground)
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
        assertInformationalHeaderDoesNotAcceptSelectionFeedback(cell)
    }

    func testNotificationsCompactSplitShowsPhoneCategoryMenuAndBottomBar() throws {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertEqual(
            controller.navigationItem.leftBarButtonItem?.accessibilityIdentifier,
            UIDevice.current.userInterfaceIdiom == .pad ? nil : "notifications_back_to_chats_button"
        )
        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier) ?? [],
            UIDevice.current.userInterfaceIdiom == .phone ? ["notifications_filter_menu_button"] : ["notifications_actions_menu_button"]
        )
        XCTAssertFalse(controller.isNotificationsCompactBottomBarHidden)
        XCTAssertEqual(controller.notificationsCompactBottomBarFilterButton.accessibilityIdentifier, "notifications_unread_filter_button")
        XCTAssertEqual(controller.notificationsCompactBottomBarPrimaryButton.accessibilityIdentifier, "notifications_read_all_bottom_button")
        XCTAssertEqual(
            controller.notificationsCompactBottomBarCenterTitle,
            "Read all".localizeString(id: "notifications_read_all_button", arguments: [])
        )
        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
        XCTAssertFalse(controller.notificationsCompactBottomBarPrimaryButton.isEnabled)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.accessibilityElementsHidden)
        XCTAssertTrue(controller.bottomSearchHostView.superview === controller.view)
        XCTAssertFalse(controller.bottomSearchHostView.collapsedButton.isHidden)
    }

    func testZeroMatchingUnreadHidesUnreadFilterAndReadAll() {
        let owner = "notifications-zero-unread-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "read-info", category: .info, isRead: true, text: "Read info")
        addNotification(owner: owner, uniqueId: "unread-device", category: .device, isRead: false, text: "Security")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()

        let filterButton = controller.notificationsCompactBottomBarFilterButton
        let readAllButton = controller.notificationsCompactBottomBarPrimaryButton
        let filterPoint = controller.view.convert(
            CGPoint(x: filterButton.bounds.midX, y: filterButton.bounds.midY),
            from: filterButton
        )
        let readAllPoint = controller.view.convert(
            CGPoint(x: readAllButton.bounds.midX, y: readAllButton.bounds.midY),
            from: readAllButton
        )
        let searchButton = controller.bottomSearchHostView.collapsedButton
        let searchPoint = controller.view.convert(
            CGPoint(x: searchButton.bounds.midX, y: searchButton.bounds.midY),
            from: searchButton
        )

        XCTAssertTrue(filterButton.isHidden)
        XCTAssertFalse(filterButton.isEnabled)
        XCTAssertFalse(filterButton.isAccessibilityElement)
        XCTAssertTrue(filterButton.accessibilityElementsHidden)
        XCTAssertTrue(readAllButton.isHidden)
        XCTAssertFalse(readAllButton.isEnabled)
        XCTAssertFalse(readAllButton.isAccessibilityElement)
        XCTAssertTrue(readAllButton.accessibilityElementsHidden)
        XCTAssertFalse(controller.view.hitTest(filterPoint, with: nil) === filterButton)
        XCTAssertFalse(controller.view.hitTest(readAllPoint, with: nil) === readAllButton)
        XCTAssertTrue(controller.view.hitTest(searchPoint, with: nil) === searchButton)
    }

    func testMatchingUnreadShowsUnreadFilterAndReadAll() {
        let owner = "notifications-matching-unread-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Unread info")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertFalse(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isEnabled)
        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isAccessibilityElement)
        XCTAssertFalse(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isEnabled)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isAccessibilityElement)
    }

    func testReadNotificationInAnotherCategoryDoesNotAffectCurrentAvailability() {
        let owner = "notifications-other-category-read-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Unread info")
        addNotification(owner: owner, uniqueId: "read-device", category: .device, isRead: true, text: "Read security")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertFalse(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertFalse(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isEnabled)
    }

    func testUnreadNotificationInAnotherAccountDoesNotAffectPinnedAccountScope() {
        let owner = "notifications-pinned-\(UUID().uuidString)@example.com"
        let otherOwner = "notifications-other-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner, order: 0)
        addEnabledAccount(owner: otherOwner, order: 1)
        addNotification(owner: owner, uniqueId: "read-info", category: .info, isRead: true, text: "Read info")
        addNotification(owner: otherOwner, uniqueId: "unread-info", category: .info, isRead: false, text: "Other unread")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
    }

    func testLocalSearchDoesNotChangeUnreadActionAvailability() {
        let owner = "notifications-search-availability-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Alpha outage")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()

        controller.bottomSearchHostView.setQuery("no matching notification", notify: true)
        controller.updateNotificationsCompactBottomBarState()

        XCTAssertFalse(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertFalse(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isEnabled)
    }

    func testActiveUnreadFilterResetsWhenLastMatchingUnreadBecomesRead() {
        let owner = "notifications-reset-unread-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Unread info")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.unreadOnly.accept(true)
        controller.updateNotificationsCompactBottomBarState()
        setNotificationRead(owner: owner, uniqueId: "unread-info", isRead: true)

        controller.updateNotificationsCompactBottomBarState()

        XCTAssertFalse(controller.unreadOnly.value)
        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
    }

    func testMentionCardUsesScopedOriginalAndMasksSpoilersAfterAnEdit() throws {
        let realm = try WRealm.safe()
        let group = "room@example.test"
        let owner = "viewer@example.test"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "xen", category: .mention, isRead: false,
                        text: "Stale original", jid: group, associatedJid: group)
        let item = try XCTUnwrap(realm.objects(NotificationStorageItem.self).first)
        let source = MessageStorageItem()
        source.primary = "correct"
        source.owner = owner
        source.opponent = group
        source.conversationType = .group
        source.archivedId = "shared-id"
        source.displayAs = .text
        source.body = "Updated secret"
        let author = MessageReferenceStorageItem()
        author.primary = "author-ref"
        author.kind = .groupchat
        author.metadata = ["id": "member", "nickname": "Ana", "avatar_uri": "https://example.test/a.jpg"]
        let concealed = MessageReferenceStorageItem()
        concealed.primary = "spoiler-ref"
        concealed.kind = .markup
        concealed.metadata = ["structure": ["spoiler": "1"]]
        concealed.begin = 8
        concealed.end = 14
        source.references.append(objectsIn: [author, concealed])
        let foreign = MessageStorageItem()
        foreign.primary = "foreign"
        foreign.owner = "other@example.test"
        foreign.opponent = group
        foreign.conversationType = .group
        foreign.archivedId = source.archivedId
        foreign.body = "Private other account"
        let snapshot = GroupSnapshotStorageItem()
        snapshot.primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: group)
        snapshot.owner = owner
        snapshot.groupJID = group
        snapshot.name = "Book club"
        try realm.write {
            item.sourceChatJid = group
            item.sourceArchivedId = source.archivedId
            item.sourceSenderId = "member"
            realm.add([foreign, source])
            realm.add(snapshot)
        }
        let controller = NotificationsListViewController()
        func card() throws -> NotificationsListViewController.DatasourceChild {
            try XCTUnwrap(controller.buildDatasourceSnapshot(filter: .mentions, filterAccount: owner)
                .datasource.flatMap(\.childs).first { !$0.isHeader })
        }
        let first = try card()
        XCTAssertTrue(first.title.string.contains("Ana"))
        XCTAssertTrue(first.title.string.contains("Book club"))
        XCTAssertEqual(first.avatarUrl, "https://example.test/a.jpg")
        XCTAssertEqual(first.message?.string, "Updated ██████")
        let selection = try XCTUnwrap(first.notificationKey)
        XCTAssertEqual(NotificationSelectionActions.copyText([selection], in: realm), "Updated ██████")
        try realm.write {
            source.body = "Changed secret"
            source.editDate = Date()
        }
        XCTAssertEqual(try card().message?.string, "Changed ██████")
        for (query, expectedCount) in [("Changed", 1), ("Book club", 1), ("secret", 0), ("Stale", 0)] {
            let rows = controller.buildDatasourceSnapshot(filter: .mentions, filterAccount: owner, searchQuery: query)
                .datasource.flatMap(\.childs)
            XCTAssertEqual(rows.count, expectedCount, query)
        }
        try realm.write { source.isLocallyHiddenByReport = true }
        XCTAssertEqual(NotificationSelectionActions.copyText([selection], in: realm), "")
        XCTAssertFalse(controller.buildDatasourceSnapshot(filter: .mentions, filterAccount: owner)
            .datasource.flatMap(\.childs).contains { !$0.isHeader })
    }

    func testMentionCardRejectsForeignSnapshotAndUnsafeAvatarEvenWhenFallbackRepeatsIt() throws {
        let realm = try WRealm.safe()
        let owner = "viewer@example.test"
        let group = "room@example.test"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "copy", category: .mention, isRead: false,
                        text: "Foreign text", jid: group, associatedJid: group)
        let row = try XCTUnwrap(realm.objects(NotificationStorageItem.self).first)
        let controller = NotificationsListViewController()
        for (sourceOwner, sourceGroup) in [("other@example.test", group), (owner, "elsewhere@example.test")] {
            let foreign = MentionNotificationPreview(
                owner: sourceOwner, group: sourceGroup, author: "Private", authorID: "author",
                avatar: "https://example.test/a.jpg", body: "Foreign text", runs: [], attachments: [],
                hasForward: false, hasContact: false, hasLocation: false, hasSticker: false
            )
            try realm.write {
                row.sourceChatJid = group
                row.sourceArchivedId = "source"
                row.sourceSenderId = "author"
                row.metadata?["mentionPreview"] = foreign.dictionary
            }
            let item = try XCTUnwrap(controller.buildDatasourceSnapshot(filter: .mentions, filterAccount: owner)
                .datasource.flatMap(\.childs).first { !$0.isHeader })
            XCTAssertFalse(item.title.string.contains("Private"))
            XCTAssertNil(item.avatarUrl)
            XCTAssertEqual(item.message?.string,
                           L10n.text("notifications__mention__not_loaded", fallback: "Message not loaded yet"))
        }
        for url in ["file:///tmp/image", "http://example.test/a", "https://username:secret@example.test/a"] {
            XCTAssertNil(MentionNotificationPreview.safeAvatar(url))
        }
    }

    func testMentionCardResizesInBothThemesAndProvidesAnAccessibleExpansionAction() throws {
        let card = MentionNotificationCard(group: "room@example.test", participantID: "a", avatar: nil,
            title: "Ana mentioned you", body: "1\n2\n3\n4\n5", runs: [])
        func pointSize(_ size: UIContentSizeCategory, _ style: UIUserInterfaceStyle) throws -> CGFloat {
            let traits = UITraitCollection(traitsFrom: [UITraitCollection(preferredContentSizeCategory: size),
                                                       UITraitCollection(userInterfaceStyle: style)])
            let text = card.formattedBody(for: traits)
            let color = try XCTUnwrap(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            XCTAssertEqual(color.resolvedColor(with: traits), UIColor.secondaryLabel.resolvedColor(with: traits))
            let font = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            return font.pointSize
        }
        XCTAssertGreaterThan(try pointSize(.accessibilityExtraLarge, .dark), try pointSize(.large, .light))
        for width: CGFloat in [360, 768] {
            let cell = NotificationsListViewController.NotificationItemCell(style: .default, reuseIdentifier: nil)
            cell.frame = CGRect(x: 0, y: 0, width: width, height: 350)
            cell.configure(jid: "room@example.test", owner: "owner@example.test", avatarUrl: nil,
                           icon: "at", title: card.formattedTitle(), message: card.formattedBody(),
                           date: Date(), isRead: false, mentionCard: card)
            cell.layoutIfNeeded()
            XCTAssertFalse(cell.mentionExpansionButton.isHidden)
            XCTAssertEqual(cell.accessibilityCustomActions?.count, 1)
            cell.prepareForReuse()
            XCTAssertNil(cell.accessibilityCustomActions)
        }
    }

    func testMentionCardExpansionIsIndependentOfReadingRoutingAndCellReuse() throws {
        let owner = "viewer@example.test"
        let group = "room@example.test"
        let realm = try WRealm.safe()
        addEnabledAccount(owner: owner)
        for i in [1, 2] {
            addNotification(owner: owner, uniqueId: "\(i)", category: .mention, isRead: false,
                            text: String(repeating: "line\n", count: 10), jid: group, associatedJid: group)
        }
        try realm.write {
            for item in realm.objects(NotificationStorageItem.self) {
                item.sourceChatJid = group
                item.sourceArchivedId = item.uniqueId
            }
        }
        let controller = NotificationsListViewController()
        controller.datasource = controller.buildDatasourceSnapshot(filter: .all, filterAccount: owner).datasource
        let section = try XCTUnwrap(controller.datasource.firstIndex { $0.key == "notifications" })
        func cell(_ row: Int) throws -> NotificationsListViewController.NotificationItemCell {
            let path = IndexPath(row: row, section: section)
            let cell = try XCTUnwrap(controller.tableView(controller.tableView, cellForRowAt: path)
                as? NotificationsListViewController.NotificationItemCell)
            cell.frame = CGRect(x: 0, y: 0, width: 360, height: 240)
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
            return cell
        }
        let first = try cell(0)
        XCTAssertEqual(first.messageLabel.numberOfLines, 4)
        XCTAssertFalse(first.mentionExpansionButton.isHidden)
        XCTAssertTrue(first.messageLabel.adjustsFontForContentSizeCategory)
        first.mentionExpansionButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(try cell(0).messageLabel.numberOfLines, 0)
        XCTAssertEqual(try cell(1).messageLabel.numberOfLines, 4)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).filter("isRead == false").count, 2)
        XCTAssertTrue(controller.claimedMentionOpenNotificationPrimariesForTests.isEmpty)
        let expanded = try cell(0)
        expanded.mentionExpansionButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(try cell(0).messageLabel.numberOfLines, 4)
        expanded.prepareForReuse()
        XCTAssertTrue(expanded.mentionExpansionButton.isHidden)
        XCTAssertNil(expanded.messageLabel.attributedText)
    }

    func testRemovalConfirmationDescribesDeviceScopeAndCanBeDismissedWithoutReading() throws {
        let realm = try WRealm.safe()
        let owner = "viewer@example.test"
        addEnabledAccount(owner: owner)
        for id in ["one", "two"] {
            addNotification(owner: owner, uniqueId: id, category: .mention, isRead: false, text: id)
        }
        let controller = NotificationsListViewController()
        let container = embedInTraitContainer(UINavigationController(rootViewController: controller),
                                             horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.applyMentionOpenDatasourceForTests(controller.buildDatasourceSnapshot(
            filter: .all, filterAccount: owner).datasource)
        controller.beginNotificationSelection()
        for row in 0..<2 {
            controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: row, section: 0))
        }
        let remove = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.first {
            $0.accessibilityIdentifier == "notifications_selection_delete"
        })
        XCTAssertTrue(remove.isEnabled)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(remove.action), to: remove.target, from: remove, for: nil))
        let confirm = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
        XCTAssertEqual(confirm.title, L10n.format("notifications__delete_selection_local",
            fallback: "Remove selected notifications (%@) from this device only? Chat messages will stay.", arguments: ["2"]))
        XCTAssertEqual(confirm.actions.map(\.style), [.cancel, .destructive])
        confirm.dismiss(animated: false)
        XCTAssertEqual(controller.selectedNotificationKeys.count, 2)
        XCTAssertEqual(NotificationsSupport.unreadCounters(in: realm, owners: [owner]).mentions, 2)
    }

    func testMultiSelectionSurvivesOnlyVisibleIdentitiesAndNeverReadsOrOpens() throws {
        let realm = try WRealm.safe()
        let owners = ["first@example.test", "second@example.test"]
        let controller = NotificationsListViewController()
        controller.loadViewIfNeeded()
        for (i, owner) in owners.enumerated() {
            addEnabledAccount(owner: owner)
            addNotification(owner: owner, uniqueId: "shared", category: .mention, isRead: false,
                            text: "Visible \(i)", dateOffset: Double(i))
        }
        let table = controller.tableView
        func apply(_ owner: String? = nil) {
            controller.applyMentionOpenDatasourceForTests(controller.buildDatasourceSnapshot(
                filter: .all, filterAccount: owner).datasource)
        }
        func tap(_ row: Int) throws {
            let path = IndexPath(row: row, section: 0)
            XCTAssertEqual(controller.tableView(table, willSelectRowAt: path), path)
            controller.tableView(table, didSelectRowAt: path)
        }
        apply()
        controller.beginNotificationSelection()
        XCTAssertTrue(controller.selectedNotificationKeys.isEmpty)
        try tap(1)
        try tap(0)
        let selected = controller.selectedNotificationKeys
        XCTAssertEqual(selected.count, 2)
        XCTAssertEqual(controller.orderedNotificationSelection.map(\.owner), Array(owners.reversed()))
        XCTAssertEqual(NotificationSelectionActions.copyText(controller.orderedNotificationSelection, in: realm),
                       "Visible 1\nVisible 0")
        XCTAssertTrue(controller.claimedMentionOpenNotificationPrimariesForTests.isEmpty)
        XCTAssertEqual(NotificationsSupport.unreadCounters(in: realm, owners: owners).mentions, 2)
        XCTAssertNil(controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0)))
        addNotification(owner: owners[0], uniqueId: "new", category: .info, isRead: false, text: "New", dateOffset: 3)
        apply()
        XCTAssertEqual(controller.selectedNotificationKeys, selected)
        try tap(0)
        XCTAssertEqual(controller.selectedNotificationKeys.count, 3)
        XCTAssertEqual(NotificationsSupport.unreadCounters(in: realm, owners: owners).total, 3)
        try tap(0)
        apply(owners[0])
        XCTAssertEqual(controller.orderedNotificationSelection.map(\.owner), [owners[0]])
        apply()
        XCTAssertEqual(controller.selectedNotificationKeys.count, 1)
        controller.cancelNotificationSelection()
        XCTAssertTrue(controller.selectedNotificationKeys.isEmpty)
        XCTAssertFalse(controller.isSelectingNotifications)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).count, 3)
    }

    func testBulkDeleteRetriesOnlyOfflineOwnerAndIgnoresRemoteRemovalAndChangedService() throws {
        let realm = try WRealm.safe()
        let owners = ["a@example.test","b@example.test","c@example.test"]
        for owner in owners {
            addEnabledAccount(owner: owner)
            addNotification(owner: owner, uniqueId: "same", category: .mention, isRead: false, text: "Visible")
            let service = XMPPNotificationsManagerStorageItem()
            service.owner = owner
            service.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: owner)
            service.node = "notifications.example.test"
            try realm.write { realm.add(service) }
        }
        let rows = realm.objects(NotificationStorageItem.self).sorted(byKeyPath: "owner")
        let keys = rows.map { NotificationSelectionKey($0, in: realm) }
        let requests = Array(keys)
        XCTAssertEqual(Set(requests).count, 3)
        try realm.write { realm.delete(rows[2]) }
        var seen: [String] = []
        let failed = NotificationSelectionActions.delete(requests, in: realm) { key, source in
            seen.append(key.owner)
            XCTAssertNil(source)
            XCTAssertEqual(key.service, "notifications.example.test")
            return key.owner != owners[1]
        }
        XCTAssertEqual(seen, Array(owners.prefix(2)))
        XCTAssertEqual(failed, [requests[1]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertFalse(rows[0].isRead)
        let service = try XCTUnwrap(realm.object(ofType: XMPPNotificationsManagerStorageItem.self,
            forPrimaryKey: XMPPNotificationsManagerStorageItem.genPrimary(owner: owners[1])))
        try realm.write { service.node = "other.example.test" }
        _ = NotificationSelectionActions.delete(failed, in: realm) { _, _ in XCTFail("Stale service"); return true }
        XCTAssertEqual(rows.count, 1)
        try realm.write { service.node = "notifications.example.test" }
        let remaining = NotificationSelectionActions.delete(failed, in: realm) { key, _ in
            seen.append(key.owner)
            return true
        }
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(seen, [owners[0], owners[1], owners[1]])
        XCTAssertTrue(rows.isEmpty)
    }

    func testCalendarPageKeepsVisibleNotificationAtSamePosition() throws {
        let realm = try WRealm.safe()
        let owner = "local@example.test"
        addEnabledAccount(owner: owner)
        for i in 0..<45 {
            addNotification(owner: owner, uniqueId: "id-\(i)", isRead: false, text: "Text", dateOffset: Double(i))
        }
        let controller = NotificationsListViewController()
        let container = embedInTraitContainer(UINavigationController(rootViewController: controller),
                                             horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        let table = controller.tableView
        func apply() {
            controller.applyMentionOpenDatasourceForTests(controller.buildDatasourceSnapshot(
                filter: .all, filterAccount: owner).datasource)
            table.layoutIfNeeded()
        }
        apply()
        let path = IndexPath(row: 20, section: 0)
        table.scrollToRow(at: path, at: .top, animated: false)
        table.layoutIfNeeded()
        let id = controller.datasource[0].childs[20].primary
        let y = table.rectForRow(at: path).minY - table.contentOffset.y
        addNotification(owner: owner, uniqueId: "front", isRead: false, text: "New", dateOffset: 55)
        addNotification(owner: owner, uniqueId: "page", isRead: false, text: "Old", dateOffset: -100000)
        apply()
        let next = try XCTUnwrap(controller.datasource[0].childs.firstIndex { $0.primary == id })
        XCTAssertEqual(table.rectForRow(at: IndexPath(row: next, section: 0)).minY - table.contentOffset.y,
                       y, accuracy: 2)
        XCTAssertEqual(realm.objects(NotificationStorageItem.self).count, 47)
    }

    func testCalendarTargetsFirstFilteredRowAndHandlesAppendedPageWithoutOpeningOrReading() throws {
        let realm = try WRealm.safe()
        let owner = "owner@example.test"
        let second = "other@example.test"
        let day = Calendar.current.startOfDay(for: Date())
        let old = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: day))
        let epoch: TimeInterval = 1_711_283_200
        for account in [owner, second] {
            addEnabledAccount(owner: account)
            addNotification(owner: account, uniqueId: "older", category: .mention, isRead: false,
                            text: "Alpha", dateOffset: old.timeIntervalSince1970 - epoch + 10)
            addNotification(owner: account, uniqueId: "newer", category: .mention, isRead: false,
                            text: "Alpha", dateOffset: old.timeIntervalSince1970 - epoch + 60)
            addNotification(owner: account, uniqueId: "other", category: .mention, isRead: false,
                            text: "Beta", dateOffset: day.timeIntervalSince1970 - epoch)
            addNotification(owner: account, uniqueId: "read", category: .mention, isRead: true,
                            text: "Alpha", dateOffset: day.timeIntervalSince1970 - epoch)
            addNotification(owner: account, uniqueId: "info", isRead: false, text: "Alpha",
                            dateOffset: day.timeIntervalSince1970 - epoch)
        }
        let controller = NotificationsListViewController()
        controller.loadViewIfNeeded()
        controller.filter.accept(.mentions)
        controller.filterAccount.accept(owner)
        controller.unreadOnly.accept(true)
        func refresh() {
            controller.applyMentionOpenDatasourceForTests(controller.buildDatasourceSnapshot(
                filter: .mentions, filterAccount: owner, unreadOnly: true, searchQuery: "Alpha").datasource)
        }
        refresh()
        let unread = realm.objects(NotificationStorageItem.self).filter("isRead == false")
        let before = unread.count
        controller.showNotificationCalendar(animated: false)
        let calendar = try XCTUnwrap(controller.notificationCalendar)
        XCTAssertEqual(calendar.calendarView.titleLabel.text, L10n.text("chat_search_calendar", fallback: "Calendar"))
        controller.updateNotificationsCompactBottomBarState()
        XCTAssertIdentical(controller.view.subviews.last, calendar.view)
        XCTAssertNil(controller.notificationIndexPath(for: day))
        let path = try XCTUnwrap(controller.notificationIndexPath(for: old))
        XCTAssertEqual(controller.datasource[path.section].childs[path.row].primary,
                       NotificationStorageItem.genPrimary(owner: owner, jid: "server@example.com", uniqueId: "newer"))
        XCTAssertNil(calendar.calendarView.renderedSnapshot?.daySlots.first { $0.isToday && $0.isEnabled })
        addNotification(owner: owner, uniqueId: "page", category: .mention, isRead: false, text: "Alpha",
                        dateOffset: day.timeIntervalSince1970 - epoch)
        refresh()
        XCTAssertIdentical(controller.notificationCalendar, calendar)
        let today = try XCTUnwrap(calendar.calendarView.renderedSnapshot?.daySlots.first { $0.isToday && $0.isEnabled })
        calendar.calendarView.onSelectDay?(today.id)
        XCTAssertNil(controller.notificationCalendar)
        XCTAssertEqual(controller.filter.value, .mentions)
        XCTAssertEqual(controller.filterAccount.value, owner)
        XCTAssertTrue(controller.unreadOnly.value)
        XCTAssertEqual(unread.count, before + 1)
        XCTAssertTrue(controller.claimedMentionOpenNotificationPrimariesForTests.isEmpty)
    }

    func testIncomingUnreadMentionCategoryFollowsAccountBeforeSearchAndUnreadFilters() throws {
        let realm = try WRealm.safe()
        let owners = ["first@example.test", "second@example.test"]
        let controller = NotificationsListViewController()
        for (index, account) in owners.enumerated() {
            addEnabledAccount(owner: account)
            for i in 0..<(5 - index) {
                addNotification(owner: account, uniqueId: "id-\(i)", category: .mention,
                                isRead: i >= 2 - index, text: "Mention")
            }
            addNotification(owner: account, uniqueId: "hidden", category: .mention, isRead: false, text: "Hidden")
        }
        try realm.write {
            realm.objects(NotificationStorageItem.self).filter("uniqueId == 'hidden'").forEach { $0.shouldShow = false }
        }
        func state(_ account: String?) -> NotificationsListCoordinator.DerivedState {
            NotificationsListCoordinator.deriveState(realm: realm, owners: owners, filter: .mentions,
                filterAccount: account, unreadOnly: true, searchQuery: "not present",
                headerBuilder: { _ in nil }, listMapper: { _, _ in [] })
        }
        func count(_ account: String?) -> String? {
            state(account).categoriesDatasource.flatMap { $0 }.first { $0.key == "mentions" }?.subtitle
        }
        XCTAssertEqual(count(owners[0]), "2")
        XCTAssertEqual(count(owners[1]), "1")
        XCTAssertEqual(count(nil), "3")
        XCTAssertEqual(state(owners[0]).counters.mentions, 3)
        controller.filter.accept(.mentions)
        controller.filterAccount.accept(owners[0])
        let container = embedInTraitContainer(UINavigationController(rootViewController: controller),
                                             horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.updateNotificationsCompactBottomBarState()
        controller.notificationsCompactBottomBarPrimaryButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(count(nil), "1")
        XCTAssertEqual(count(owners[0]), "0")
        XCTAssertEqual(state(nil).counters.mentions, 1)
        addNotification(owner: owners[0], uniqueId: "outgoing", category: .mention,
                        isRead: false, text: "Sent", jid: owners[0])
        addNotification(owner: owners[1], uniqueId: "mine", category: .mention,
                        isRead: false, text: "Sent", originalSenderJid: owners[1])
        XCTAssertEqual(count(nil), "1")
        XCTAssertEqual(count(owners[0]), "0")
        XCTAssertEqual(count("disabled@example.test"), "0")
        XCTAssertEqual(state(nil).counters.mentions, 3, "The existing global badge is independent")
        let sidebar = NotificationsCategoriesViewController()
        sidebar.filterDelegate = controller
        sidebar.loadViewIfNeeded()
        func sidebarCount() -> String? {
            sidebar.datasource.flatMap { $0 }.first { $0.key == "mentions" }?.subtitle
        }
        XCTAssertEqual(sidebarCount(), "0")
        controller.shouldFilterBy(account: owners[1])
        XCTAssertEqual(sidebarCount(), "1")
    }

    func testFilteredReadAllConsumesOnlySelectedAccountMentions() throws {
        let owner = "mentions-\(UUID().uuidString)@example.test"
        let second = "other-\(UUID().uuidString)@example.test"
        for account in [owner, second] {
            addEnabledAccount(owner: account)
            addNotification(owner: account, uniqueId: "mention", category: .mention, isRead: false, text: "Mention")
            addNotification(owner: account, uniqueId: "info", category: .info, isRead: false, text: "Info")
        }
        let controller = NotificationsListViewController()
        controller.filter.accept(.mentions)
        controller.filterAccount.accept(owner)
        let container = embedInTraitContainer(UINavigationController(rootViewController: controller),
                                             horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.updateNotificationsCompactBottomBarState()
        controller.notificationsCompactBottomBarPrimaryButton.sendActions(for: .touchUpInside)

        let realm = try WRealm.safe()
        let rows = NotificationsSupport.notifications(in: realm, owners: [owner, second])
        XCTAssertEqual(rows.count, 4)
        for row in rows {
            let targeted = row.owner == owner && row.category == .mention
            XCTAssertEqual(row.isRead, targeted)
            XCTAssertEqual(row.metadata?["mentionConsumed"] as? Bool == true, targeted)
        }
    }

    func testReadAllHidesBothActionsAfterMatchingRowsAreMarkedRead() {
        let owner = "notifications-read-all-hide-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Unread info")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.unreadOnly.accept(true)
        controller.updateNotificationsCompactBottomBarState()

        controller.notificationsCompactBottomBarPrimaryButton.sendActions(for: .touchUpInside)

        XCTAssertFalse(controller.unreadOnly.value)
        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
        XCTAssertFalse(controller.notificationsCompactBottomBarPrimaryButton.isEnabled)
    }

    func testHiddenNotificationActionsDoNotMoveSearchFrame() {
        let owner = "notifications-fixed-search-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Unread info")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let visibleActionsSearchFrame = controller.bottomSearchHostView.collapsedButton.convert(
            controller.bottomSearchHostView.collapsedButton.bounds,
            to: controller.view
        )
        setNotificationRead(owner: owner, uniqueId: "unread-info", isRead: true)

        controller.updateNotificationsCompactBottomBarState()
        controller.view.layoutIfNeeded()

        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
        XCTAssertEqual(
            controller.bottomSearchHostView.collapsedButton.convert(
                controller.bottomSearchHostView.collapsedButton.bounds,
                to: controller.view
            ),
            visibleActionsSearchFrame
        )
    }

    func testRegularWidthNavbarReadAllAndFiltersRemainUnchanged() {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .regular)
        container.loadViewIfNeeded()
        let originalIdentifiers = controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier)

        controller.updateNotificationsCompactBottomBarState()
        controller.configureBars(animated: false)

        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier),
            originalIdentifiers
        )
        // On iPad the split sidebar already provides the categories. The
        // account filter menu appears only when there are multiple accounts.
        XCTAssertEqual(
            originalIdentifiers?.contains("notifications_filter_menu_button"),
            UIDevice.current.userInterfaceIdiom != .pad
        )
        XCTAssertTrue(originalIdentifiers?.contains("notifications_mark_all_read_button") == true)
        XCTAssertTrue(controller.isNotificationsCompactBottomBarHidden)
    }

    func testNotificationsLastRowRemainsAboveBottomSearchAtMaximumOffset() {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(
            navigationController,
            horizontalSizeClass: .compact
        )

        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        controller.tableView.contentSize = CGSize(width: 393, height: 1_600)
        controller.updateNotificationsTableInsetsForBottomSearch()
        let maximumOffsetY = max(
            -controller.tableView.adjustedContentInset.top,
            controller.tableView.contentSize.height
                + controller.tableView.adjustedContentInset.bottom
                - controller.tableView.bounds.height
        )
        controller.tableView.contentOffset.y = maximumOffsetY

        let contentBottomY = controller.tableView.convert(
            CGPoint(x: 0, y: controller.tableView.contentSize.height),
            to: controller.view
        ).y
        let searchFrame = controller.bottomSearchHostView.collapsedButton.convert(
            controller.bottomSearchHostView.collapsedButton.bounds,
            to: controller.view
        )

        XCTAssertLessThanOrEqual(
            contentBottomY,
            searchFrame.minY - FloatingBottomBarView.Metrics.tableInsetPadding + 0.001
        )
    }

    func testNotificationsUsesGeometryBasedBottomOverlayInsetCoordinator() {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        controller.updateNotificationsTableInsetsForBottomSearch()

        XCTAssertGreaterThan(controller.bottomOverlayInsetCoordinator.appliedBottomContribution, 0)
        XCTAssertEqual(
            controller.tableView.contentInset.bottom,
            controller.bottomOverlayInsetCoordinator.appliedBottomContribution,
            accuracy: 0.001
        )
    }

    func testNotificationsRegularWidthKeepsNavbarActionsAndHidesCompactBottomBar() throws {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .regular)

        container.loadViewIfNeeded()

        XCTAssertTrue(controller.isNotificationsCompactBottomBarHidden)
        XCTAssertFalse(controller.navigationItem.rightBarButtonItems?.isEmpty ?? true)
    }

    func testNotificationsCompactBottomFilterReceivesHitWhenSearchHostIsCollapsed() {
        let owner = "notifications-filter-hit-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-info", category: .info, isRead: false, text: "Unread info")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()

        let button = controller.notificationsCompactBottomBarFilterButton
        let buttonPoint = controller.view.convert(
            CGPoint(x: button.bounds.midX, y: button.bounds.midY),
            from: button
        )

        XCTAssertTrue(controller.view.hitTest(buttonPoint, with: nil) === button)
    }

    func testNotificationsCompactUnreadFilterTogglesWithoutChangingCategoryOrAccount() {
        let owner = "notifications-unread-filter-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "unread-mention", category: .mention, isRead: false, text: "Unread mention")
        let controller = NotificationsListViewController()
        controller.filter.accept(.mentions)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertFalse(controller.isNotificationsCompactUnreadFilterActive)

        controller.notificationsCompactBottomBarFilterButton.sendActions(for: .touchUpInside)

        XCTAssertTrue(controller.isNotificationsCompactUnreadFilterActive)
        XCTAssertEqual(controller.filter.value, .mentions)
        XCTAssertEqual(controller.filterAccount.value, owner)

        controller.notificationsCompactBottomBarFilterButton.sendActions(for: .touchUpInside)

        XCTAssertFalse(controller.isNotificationsCompactUnreadFilterActive)
        XCTAssertEqual(controller.filter.value, .mentions)
        XCTAssertEqual(controller.filterAccount.value, owner)
    }

    func testMarkAllStillTargetsOnlyCurrentCategoryAndAccountScope() throws {
        let owner = "notifications-read-all-\(UUID().uuidString)@example.com"
        let otherOwner = "notifications-read-all-other-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addEnabledAccount(owner: otherOwner)
        addNotification(owner: owner, uniqueId: "matching-unread", category: .info, isRead: false, text: "Matching info")
        addNotification(owner: owner, uniqueId: "wrong-category", category: .device, isRead: false, text: "Security")
        addNotification(owner: otherOwner, uniqueId: "wrong-owner", category: .info, isRead: false, text: "Other owner")
        addNotification(owner: owner, uniqueId: "already-read", category: .info, isRead: true, text: "Already read")
        let controller = NotificationsListViewController()
        controller.filter.accept(.info)
        controller.filterAccount.accept(owner)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        controller.notificationsCompactBottomBarPrimaryButton.sendActions(for: .touchUpInside)

        let realm = try WRealm.safe()
        func isRead(_ uniqueId: String, owner targetOwner: String = owner) -> Bool {
            realm.object(
                ofType: NotificationStorageItem.self,
                forPrimaryKey: NotificationStorageItem.genPrimary(
                    owner: targetOwner,
                    jid: "server@example.com",
                    uniqueId: uniqueId
                )
            )?.isRead ?? false
        }

        XCTAssertTrue(isRead("matching-unread"))
        XCTAssertFalse(isRead("wrong-category"))
        XCTAssertFalse(isRead("wrong-owner", owner: otherOwner))
        XCTAssertTrue(isRead("already-read"))
        XCTAssertFalse(controller.isNotificationsCompactReadAllButtonEnabled)
        XCTAssertTrue(controller.notificationsCompactBottomBarFilterButton.isHidden)
        XCTAssertTrue(controller.notificationsCompactBottomBarPrimaryButton.isHidden)
    }

    func testNotificationsLocalSearchFiltersStoredNotificationRows() {
        let owner = "notifications-search-\(UUID().uuidString)@example.com"
        addEnabledAccount(owner: owner)
        addNotification(owner: owner, uniqueId: "alpha", category: .info, isRead: false, text: "Alpha outage", dateOffset: 2)
        addNotification(owner: owner, uniqueId: "beta", category: .info, isRead: false, text: "Beta maintenance", dateOffset: 1)
        let controller = NotificationsListViewController()

        let snapshot = controller.buildDatasourceSnapshot(
            filter: .all,
            filterAccount: nil,
            unreadOnly: false,
            searchQuery: "alpha"
        )
        let rows = snapshot.datasource.flatMap(\.childs).filter { !$0.isHeader }

        XCTAssertEqual(rows.map(\.primary), [
            NotificationStorageItem.genPrimary(owner: owner, jid: "server@example.com", uniqueId: "alpha")
        ])
    }

    func testNotificationsCompactSearchExpansionHidesActionsOnlyAfterMorphAndRestoresBeforeCollapse() throws {
        let controller = NotificationsListViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        controller.bottomSearchHostView.animatorFactory = { _, curve in
            UIViewPropertyAnimator(duration: 10, curve: curve)
        }

        XCTAssertFalse(controller.isNotificationsCompactBottomBarHidden)

        controller.bottomSearchHostView.collapsedButton.sendActions(for: .touchUpInside)

        XCTAssertTrue(controller.bottomSearchHostView.isExpanded)
        XCTAssertEqual(controller.bottomSearchHostView.transitionPhase, .expanding)
        XCTAssertFalse(controller.isNotificationsCompactBottomBarHidden)
        let expansionAnimator = try XCTUnwrap(controller.bottomSearchHostView.transitionAnimator)
        expansionAnimator.pauseAnimation()
        expansionAnimator.stopAnimation(false)
        expansionAnimator.finishAnimation(at: .end)

        XCTAssertTrue(controller.isNotificationsCompactBottomBarHidden)

        controller.bottomSearchHostView.cancelButton.sendActions(for: .touchUpInside)

        XCTAssertFalse(controller.bottomSearchHostView.isExpanded)
        XCTAssertEqual(controller.bottomSearchHostView.transitionPhase, .collapsing)
        XCTAssertFalse(controller.isNotificationsCompactBottomBarHidden)
        let collapseAnimator = try XCTUnwrap(controller.bottomSearchHostView.transitionAnimator)
        collapseAnimator.pauseAnimation()
        collapseAnimator.stopAnimation(false)
        collapseAnimator.finishAnimation(at: .end)
    }

    func testNotificationsCategoriesRegularNavbarShowsSidebarButtonImmediately() {
        let controller = NotificationsCategoriesViewController()

        controller.loadViewIfNeeded()
        controller.configureLeadingNavigationItem(forRegularWidth: true, animated: false)

        XCTAssertEqual(controller.navigationItem.leftBarButtonItem?.accessibilityIdentifier, "notifications_sidebar_menu_button")
    }

    @discardableResult
    private func embedInTraitContainer(
        _ child: UIViewController,
        horizontalSizeClass: UIUserInterfaceSizeClass
    ) -> UIViewController {
        let parent = UIViewController()
        let window = TraitWindow(horizontalSizeClass: horizontalSizeClass)
        window.rootViewController = parent
        window.isHidden = false
        retainedTraitWindows.append(window)
        parent.loadViewIfNeeded()
        parent.addChild(child)
        parent.setOverrideTraitCollection(
            UITraitCollection(horizontalSizeClass: horizontalSizeClass),
            forChild: child
        )
        child.loadViewIfNeeded()
        parent.view.addSubview(child.view)
        child.didMove(toParent: parent)
        applyContinuousSplitAppearanceAfterAttach(to: child)
        return parent
    }

    private func applyContinuousSplitAppearanceAfterAttach(to viewController: UIViewController) {
        ContinuousSplitBackgroundExperiment.configureTransparentColumn(viewController)
        if let navigationController = viewController as? UINavigationController {
            navigationController.viewControllers.forEach(applyContinuousSplitAppearanceAfterAttach)
        }
        if let notificationsController = viewController as? NotificationsListViewController {
            notificationsController.refreshContinuousSplitBackgroundAppearance()
        }
        if let categoryController = viewController as? NotificationsCategoriesViewController {
            categoryController.viewDidLayoutSubviews()
        }
    }
}
