//
//  ContactsListAppearanceTests.swift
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
final class ContactsListAppearanceTests: XCTestCase {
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
            inMemoryIdentifier: "ContactsListAppearanceTests-\(name)-\(UUID().uuidString)"
        )
    }

    override func tearDown() {
        retainedTraitWindows.forEach { $0.isHidden = true }
        retainedTraitWindows.removeAll()
        CommonConfigManager.shared.config.interface_type = previousInterfaceType
        CommonConfigManager.shared.config.use_large_title = previousUseLargeTitle
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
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

    private func addCircle(name: String, owner: String) {
        let realm = try! WRealm.safe()
        try! realm.write {
            let group = RosterGroupStorageItem()
            group.primary = RosterGroupStorageItem.genPrimary(name: name, owner: owner)
            group.owner = owner
            group.name = name
            group.isSystemGroup = false
            realm.add(group, update: .modified)
        }
    }

    private func addRosterItem(
        owner: String,
        jid: String,
        isContact: Bool = true,
        subscription: RosterStorageItem.Subsccribtion = .both,
        ask: RosterStorageItem.Ask = .none,
        groups: [String] = []
    ) {
        let realm = try! WRealm.safe()
        try! realm.write {
            let item = RosterStorageItem()
            item.primary = RosterStorageItem.genPrimary(jid: jid, owner: owner)
            item.owner = owner
            item.jid = jid
            item.username = jid
            item.isContact = isContact
            item.subscribtion = subscription
            item.ask = ask
            item.groups.append(objectsIn: groups)
            realm.add(item, update: .modified)
        }
    }

    private func addJoinedGroup(
        owner: String,
        jid: String,
        privacy: GroupPrivacy = .publicGroup,
        peerToPeer: Bool = false,
        groups: [String] = []
    ) {
        let realm = try! WRealm.safe()
        let repository = GroupRepository(realm: realm)
        try! repository.admitSnapshot(
            GroupSnapshot(
                jid: jid,
                privacy: privacy,
                parentJID: peerToPeer ? "parent@example.com" : nil,
                info: GroupInfo(name: jid)
            ),
            membership: .both,
            memberID: "self-member",
            owner: owner,
            groupJID: jid,
            members: [
                GroupMember(
                    id: "self-member",
                    jid: owner,
                    role: .member
                )
            ]
        )
        try! realm.write {
            let rosterItem = RosterStorageItem()
            rosterItem.primary = RosterStorageItem.genPrimary(jid: jid, owner: owner)
            rosterItem.owner = owner
            rosterItem.jid = jid
            rosterItem.username = jid
            rosterItem.isContact = false
            rosterItem.subscribtion = .both
            rosterItem.groups.append(objectsIn: groups)
            realm.add(rosterItem, update: .modified)
        }
    }

    private func addIncomingGroupInvite(owner: String, groupJid: String) {
        let realm = try! WRealm.safe()
        try! GroupRepository(realm: realm).storeInvite(
            GroupInviteRecord(
                groupJID: groupJid,
                direction: .incoming,
                target: "inviter@example.com",
                inviter: GroupMember(
                    id: "inviter-member",
                    jid: "inviter@example.com"
                ),
                preview: GroupSnapshot(
                    jid: groupJid,
                    privacy: .publicGroup,
                    info: GroupInfo(name: groupJid)
                )
            ),
            owner: owner
        )
    }

    private func addGroupRosterItem(
        owner: String,
        jid: String,
        entity: RosterItemEntity? = nil,
        subscription: RosterStorageItem.Subsccribtion = .both,
        in realm: Realm
    ) throws {
        addRosterItem(owner: owner, jid: jid, subscription: subscription)
        guard let entity else { return }
        let resource = ResourceStorageItem()
        resource.owner = owner
        resource.jid = jid
        resource.primary = ResourceStorageItem.genPrimary(jid: jid, owner: owner, resource: resource.resource)
        resource.entity = entity
        try realm.write { realm.add(resource, update: .modified) }
    }

    private func addSyncedChatProjection(
        owner: String,
        jid: String,
        conversationType: ClientSynchronizationManager.ConversationType = .group,
        in realm: Realm
    ) throws {
        let chat = LastChatsStorageItem()
        chat.owner = owner
        chat.jid = jid
        chat.conversationType = conversationType
        chat.primary = LastChatsStorageItem.genPrimary(jid: jid, owner: owner, conversationType: conversationType)
        try realm.write { realm.add(chat, update: .modified) }
    }

    private func loadGroupsRows(in controller: ContactsViewController) async -> [ContactsViewController.Datasource] {
        controller.isGroup = true
        controller.loadViewIfNeeded()
        let didApplyDataset = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            controller.currentSnapshotIsResolved
        }, object: nil)
        await fulfillment(of: [didApplyDataset], timeout: 3)
        return groupRows(in: controller)
    }

    private func groupRows(in controller: ContactsViewController) -> [ContactsViewController.Datasource] {
        controller.datasource.flatMap { $0 }.filter { !$0.isHeader && !$0.isButton }
    }

    private func deriveContactsState(
        category: String?,
        filteredAccounts: Set<String> = [],
        filteredGroups: Set<String> = [],
        showOffline: Bool = true,
        isGroup: Bool = false,
        searchQuery: String? = nil
    ) -> ContactsListCoordinator.DerivedState {
        let realm = try! WRealm.safe()
        let state = ContactsFilterState(
            category: category,
            filteredAccounts: filteredAccounts,
            filteredGroups: filteredGroups,
            showOffline: showOffline,
            isGroup: isGroup,
            searchQuery: searchQuery
        )
        return ContactsListCoordinator.deriveState(
            realm: realm,
            state: state,
            datasourceBuilder: { _, _ in [[]] }
        )
    }

    private func registerAccountColor(owner: String, colorKey: String) {
        AccountColorManager.shared.accounts.insert(
            AccountColorManager.ColorForJid(
                jid: owner,
                color: AccountColorManager.shared.colorForKey(colorKey)
            )
        )
    }

    private func makeSolidAvatarImage(color: UIColor = .systemRed, size: CGSize = CGSize(width: 64, height: 64)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func assertImage(
        _ image: UIImage?,
        matches expectedImage: UIImage,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(image?.size, expectedImage.size, file: file, line: line)
        XCTAssertEqual(image?.pngData(), expectedImage.pngData(), file: file, line: line)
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

    private final class FilterSpy: ContactsControllerFilterProtocol {
        var offlineVisibilityCalls = 0
        var categoryFilters: [String?] = []
        var accountFilters: [String?] = []
        var groupFilters: [[String]] = []

        func changeOfflineVisibilityState() -> Bool {
            offlineVisibilityCalls += 1
            return false
        }

        func shouldFilterBy(groups: [String]) {
            groupFilters.append(groups)
        }

        func shouldFilterBy(account: String?) {
            accountFilters.append(account)
        }

        func shouldFilterBy(category: String?) {
            categoryFilters.append(category)
        }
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
        if let contactsController = viewController as? ContactsViewController {
            contactsController.viewDidLayoutSubviews()
        }
        if let categoryController = viewController as? ContactsCategoryViewController {
            categoryController.viewDidLayoutSubviews()
        }
    }

    func testContactsRootLargeTitleFollowsCommonConfig() {
        assertContactsLargeTitle(useLargeTitle: true, isGroup: false)
        assertContactsLargeTitle(useLargeTitle: false, isGroup: false)
    }

    func testGroupsRootLargeTitleFollowsCommonConfig() {
        assertContactsLargeTitle(useLargeTitle: true, isGroup: true)
        assertContactsLargeTitle(useLargeTitle: false, isGroup: true)
    }

    func testScopedContactSearchFiltersContactRowsAndDropsHeadersAndButtons() {
        let contact = ContactsViewController.Datasource(
            owner: "owner@example.com",
            title: "Alice Contact",
            jid: "alice@example.com",
            subtitle: "alice@example.com",
            groups: ["Friends"],
            conversationType: .regular
        )
        let header = ContactsViewController.Datasource(
            owner: "",
            title: "Contact Requests",
            jid: "",
            subtitle: "",
            groups: [],
            conversationType: .regular,
            isHeader: true
        )
        let button = ContactsViewController.Datasource(
            owner: "",
            title: "Show all",
            jid: "",
            subtitle: "",
            groups: [],
            conversationType: .regular,
            isButton: true
        )

        let results = ContactsListSupport.filteredDatasourceRows(
            [header, button, contact],
            searchQuery: "alice"
        )

        XCTAssertEqual(results, [contact])
    }

    func testScopedGroupSearchMatchesGroupMetadataAndMembers() {
        let group = ContactsViewController.Datasource(
            owner: "owner@example.com",
            title: "Roadmap Group",
            jid: "roadmap@example.com",
            subtitle: "Planning",
            groups: ["Work"],
            conversationType: .group,
            descr: "Product planning",
            members: [
                ContactsViewController.GroupDisplayMember(
                    name: "Juliet",
                    jid: "juliet@example.com",
                    uuid: "member-1"
                )
            ],
            entity: .groupchat
        )
        let otherGroup = ContactsViewController.Datasource(
            owner: "owner@example.com",
            title: "Random Group",
            jid: "random@example.com",
            subtitle: "Other",
            groups: [],
            conversationType: .group,
            entity: .groupchat
        )

        let results = ContactsListSupport.filteredDatasourceRows(
            [group, otherGroup],
            searchQuery: "juliet"
        )

        XCTAssertEqual(results, [group])
    }

    func testContactsCategoriesLargeTitleFollowsCommonConfig() {
        assertCategoryLargeTitle(useLargeTitle: true, isGroup: false)
        assertCategoryLargeTitle(useLargeTitle: false, isGroup: false)
    }

    private func assertContactsLargeTitle(
        useLargeTitle: Bool,
        isGroup: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        CommonConfigManager.shared.config.use_large_title = useLargeTitle
        let controller = ContactsViewController()
        controller.isGroup = isGroup
        let navigationController = UINavigationController(rootViewController: controller)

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

    private func assertCategoryLargeTitle(
        useLargeTitle: Bool,
        isGroup: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        CommonConfigManager.shared.config.use_large_title = useLargeTitle
        let controller = ContactsCategoryViewController()
        controller.isGroup = isGroup
        let navigationController = UINavigationController(rootViewController: controller)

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

    func testContactsListUsesInsetGroupedTransparentSplitAppearanceAndBottomSearchInRegularWidth() {
        let controller = ContactsViewController()
        XCTAssertEqual(controller.searchController.searchBar.searchBarStyle, .default)
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .regular)

        XCTAssertFalse(controller.searchController.hidesBottomBarWhenPushed)
        XCTAssertFalse(controller.searchController.definesPresentationContext)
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
        XCTAssertEqual(
            (controller.navigationItem.titleView as? ListNavigationTitleView)?.titleLabel.text,
            L10n.text("contacts", fallback: "Contacts")
        )
        XCTAssertNil(controller.navigationItem.searchController)
        XCTAssertTrue(controller.bottomSearchHostView.superview === controller.view)
        XCTAssertFalse(controller.bottomSearchHostView.isExpanded)
        XCTAssertFalse(controller.bottomSearchHostView.collapsedButton.isHidden)
        XCTAssertTrue(controller.isContactsCompactBottomBarHidden)
        XCTAssertFalse(controller.searchController.hidesBottomBarWhenPushed)
        XCTAssertFalse(controller.searchController.definesPresentationContext)
    }

    func testContactsListKeepsChatWallpaperAndBottomSearchInCompactSplitWidth() throws {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        let backdrop = try XCTUnwrap(controller.tableView.backgroundView as? ChatBackgroundBackdropView)
        controller.viewDidLayoutSubviews()

        XCTAssertEqual(controller.tableView.style, .insetGrouped)
        XCTAssertNil(controller.tableView.tableHeaderView)
        XCTAssertNil(controller.tableView.tableFooterView)
        assertLocalWallpaper(on: controller, backdrop: backdrop)
        XCTAssertNil(controller.navigationItem.searchController)
        XCTAssertTrue(controller.bottomSearchHostView.superview === controller.view)
        XCTAssertFalse(controller.bottomSearchHostView.isExpanded)
        XCTAssertFalse(controller.bottomSearchHostView.collapsedButton.isHidden)
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        XCTAssertEqual(
            controller.contactsCompactBottomBarCenterTitle,
            "Add Contact".localizeString(id: "contacts_empty_add_contact", arguments: [])
        )
    }

    func testContactsAndGroupsRefreshExistingChatWallpaperInTabs() throws {
        CommonConfigManager.shared.config.interface_type = CommonConfigManager.InterfaceType.tabs.rawValue
        let previewColor = try XCTUnwrap(AppearanceColor(hex: "#123456"))
        var preview = AppearanceSettingsDocument(profile: .default(accent: .systemBlue))
        preview.profile.wallpaper = .gradient(stops: [previewColor], pattern: nil, intensity: 0)

        for isGroup in [false, true] {
            let controller = ContactsViewController()
            controller.isGroup = isGroup
            controller.loadViewIfNeeded()
            let backdrop = try XCTUnwrap(controller.tableView.backgroundView as? ChatBackgroundBackdropView)
            backdrop.configure(document: preview)
            XCTAssertEqual(backdrop.representedWallpaper, preview.profile.wallpaper)

            NotificationCenter.default.post(name: .chatBackgroundChanged, object: nil)

            assertLocalWallpaper(on: controller, backdrop: backdrop)
        }
    }

    private func assertLocalWallpaper(
        on controller: ContactsViewController,
        backdrop: ChatBackgroundBackdropView,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let activeWallpaper = AppearanceSettingsStore()?.load().profile.wallpaper
            ?? AppearanceProfile.default(accent: .systemBlue).wallpaper
        XCTAssertTrue(controller.tableView.backgroundView === backdrop, file: file, line: line)
        XCTAssertEqual(backdrop.representedWallpaper, activeWallpaper, file: file, line: line)
        XCTAssertEqual(controller.tableView.backgroundColor, .clear, file: file, line: line)
        XCTAssertFalse(controller.tableView.isOpaque, file: file, line: line)
        XCTAssertEqual(controller.emptyView.backgroundColor, .clear, file: file, line: line)
        XCTAssertFalse(controller.emptyView.isOpaque, file: file, line: line)
    }

    func testContactsUsesGeometryBasedBottomOverlayInsetCoordinator() {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        controller.updateTableInsetsForBottomSearch()

        XCTAssertGreaterThan(controller.bottomOverlayInsetCoordinator.appliedBottomContribution, 0)
        XCTAssertEqual(
            controller.tableView.contentInset.bottom,
            controller.bottomOverlayInsetCoordinator.appliedBottomContribution,
            accuracy: 0.001
        )
    }

    func testContactsConfigureSearchBarInstallsBottomSearchWithoutMutatingAppearance() {
        let controller = ContactsViewController()
        _ = UINavigationController(rootViewController: controller)
        let standardAppearance = UINavigationBarAppearance()
        let scrollEdgeAppearance = UINavigationBarAppearance()
        let compactAppearance = UINavigationBarAppearance()
        standardAppearance.backgroundColor = .systemRed
        scrollEdgeAppearance.backgroundColor = .systemGreen
        compactAppearance.backgroundColor = .systemBlue
        controller.navigationItem.standardAppearance = standardAppearance
        controller.navigationItem.scrollEdgeAppearance = scrollEdgeAppearance
        controller.navigationItem.compactAppearance = compactAppearance
        let searchBar = controller.searchController.searchBar
        let searchBarBackground = searchBar.backgroundColor
        let textFieldBackground = searchBar.searchTextField.backgroundColor
        let textFieldLayerBackground = searchBar.searchTextField.layer.backgroundColor

        controller.loadViewIfNeeded()
        controller.configureSearchBar()

        XCTAssertNil(controller.navigationItem.searchController)
        XCTAssertTrue(controller.bottomSearchHostView.superview === controller.view)
        XCTAssertFalse(controller.bottomSearchHostView.isExpanded)
        XCTAssertFalse(controller.bottomSearchHostView.collapsedButton.isHidden)
        XCTAssertEqual(controller.navigationItem.standardAppearance?.backgroundColor, standardAppearance.backgroundColor)
        XCTAssertEqual(controller.navigationItem.scrollEdgeAppearance?.backgroundColor, scrollEdgeAppearance.backgroundColor)
        XCTAssertEqual(controller.navigationItem.compactAppearance?.backgroundColor, compactAppearance.backgroundColor)
        XCTAssertEqual(searchBar.backgroundColor, searchBarBackground)
        XCTAssertEqual(searchBar.searchTextField.backgroundColor, textFieldBackground)
        XCTAssertTrue(searchBar.searchTextField.layer.backgroundColor === textFieldLayerBackground)
    }

    func testContactsConfigureBarsReusesNavigationItemsWhenStateIsUnchanged() {
        let controller = ContactsViewController()

        controller.configureBars(animated: false)
        let leftItem = controller.navigationItem.leftBarButtonItem
        let rightItems = controller.navigationItem.rightBarButtonItems

        controller.configureBars(animated: false)

        XCTAssertTrue(controller.navigationItem.leftBarButtonItem === leftItem)
        XCTAssertEqual(controller.navigationItem.rightBarButtonItems?.count, rightItems?.count)
        zip(controller.navigationItem.rightBarButtonItems ?? [], rightItems ?? []).forEach { current, previous in
            XCTAssertTrue(current === previous)
        }
        XCTAssertNil(controller.navigationItem.searchController)
    }

    func testContactsBottomSearchExpandsWithoutShowingLegacyBottomBar() throws {
        let controller = ContactsViewController()
        let container = embedInTraitContainer(controller, horizontalSizeClass: .regular)

        container.loadViewIfNeeded()
        controller.configureSearchBar()

        XCTAssertNil(controller.navigationItem.searchController)
        XCTAssertTrue(controller.bottomBar.superview == nil || controller.bottomBar.isHidden)
        XCTAssertFalse(controller.bottomSearchHostView.isExpanded)
        controller.bottomSearchHostView.animatorFactory = { _, curve in
            UIViewPropertyAnimator(duration: 10, curve: curve)
        }

        controller.bottomSearchHostView.collapsedButton.sendActions(for: .touchUpInside)
        let expansionAnimator = try XCTUnwrap(controller.bottomSearchHostView.transitionAnimator)
        expansionAnimator.pauseAnimation()
        expansionAnimator.stopAnimation(false)
        expansionAnimator.finishAnimation(at: .end)

        XCTAssertTrue(controller.bottomSearchHostView.isExpanded)
        XCTAssertTrue(controller.bottomSearchHostView.collapsedButton.isHidden)
        XCTAssertFalse(controller.bottomSearchHostView.surfaceView.isHidden)
        XCTAssertTrue(controller.bottomBar.superview == nil || controller.bottomBar.isHidden)
    }

    func testContactsCompactBottomSearchExpansionHidesActionBarOnlyAfterMorphAndRestoresBeforeCollapse() throws {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        controller.bottomSearchHostView.animatorFactory = { _, curve in
            UIViewPropertyAnimator(duration: 10, curve: curve)
        }

        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)

        controller.bottomSearchHostView.collapsedButton.sendActions(for: .touchUpInside)

        XCTAssertTrue(controller.bottomSearchHostView.isExpanded)
        XCTAssertFalse(controller.bottomSearchHostView.surfaceView.isHidden)
        XCTAssertEqual(controller.bottomSearchHostView.transitionPhase, .expanding)
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        let expansionAnimator = try XCTUnwrap(controller.bottomSearchHostView.transitionAnimator)
        expansionAnimator.pauseAnimation()
        expansionAnimator.stopAnimation(false)
        expansionAnimator.finishAnimation(at: .end)

        XCTAssertTrue(controller.isContactsCompactBottomBarHidden)

        controller.bottomSearchHostView.cancelButton.sendActions(for: .touchUpInside)

        XCTAssertFalse(controller.bottomSearchHostView.isExpanded)
        XCTAssertEqual(controller.bottomSearchHostView.transitionPhase, .collapsing)
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        let collapseAnimator = try XCTUnwrap(controller.bottomSearchHostView.transitionAnimator)
        collapseAnimator.pauseAnimation()
        collapseAnimator.stopAnimation(false)
        collapseAnimator.finishAnimation(at: .end)

        XCTAssertFalse(controller.bottomSearchHostView.collapsedButton.isHidden)
    }

    func testGroupsListUsesSameInsetGroupedTransparentSplitAppearanceInRegularWidth() {
        let controller = ContactsViewController()
        controller.isGroup = true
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
        XCTAssertEqual(
            (controller.navigationItem.titleView as? ListNavigationTitleView)?.titleLabel.text,
            L10n.text("contacts__list__groups", fallback: "Groups")
        )
    }

    func testGroupsListKeepsChatWallpaperInCompactSplitWidth() throws {
        let controller = ContactsViewController()
        controller.isGroup = true
        let container = embedInTraitContainer(controller, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        let backdrop = try XCTUnwrap(controller.tableView.backgroundView as? ChatBackgroundBackdropView)
        controller.viewDidLayoutSubviews()

        XCTAssertEqual(controller.tableView.style, .insetGrouped)
        XCTAssertNil(controller.tableView.tableHeaderView)
        XCTAssertNil(controller.tableView.tableFooterView)
        assertLocalWallpaper(on: controller, backdrop: backdrop)
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        XCTAssertEqual(
            controller.contactsCompactBottomBarCenterTitle,
            "Create Group".localizeString(id: "create_group", arguments: [])
        )
    }

    func testContactsCategoryUsesInsetGroupedTransparentSplitAppearanceAndNativeSpacingInRegularWidth() {
        let controller = ContactsCategoryViewController()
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
        XCTAssertFalse(controller.responds(to: #selector(UITableViewDelegate.tableView(_:viewForFooterInSection:))))
    }

    func testContactsCategoryUsesWallpaperInCompactSplitWidth() {
        let controller = ContactsCategoryViewController()
        let container = embedInTraitContainer(controller, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.tableView.style, .insetGrouped)
        XCTAssertEqual(controller.tableView.backgroundColor, .clear)
        XCTAssertNotNil(controller.tableView.backgroundView as? ChatBackgroundBackdropView)
        XCTAssertFalse(controller.tableView.isOpaque)
        XCTAssertTrue(controller.view.backgroundColor?.isEqual(UIColor.systemBackground) == true)
        XCTAssertTrue(controller.view.isOpaque)
        XCTAssertNil(controller.navigationItem.standardAppearance)
        XCTAssertNil(controller.navigationItem.scrollEdgeAppearance)
        XCTAssertNil(controller.navigationItem.compactAppearance)
        if #available(iOS 15.0, *) {
            XCTAssertNil(controller.navigationItem.compactScrollEdgeAppearance)
        }
    }

    func testContactsFirstLoadShowsCachedRowsForSelectedAccountAndCircle() throws {
        let realm = try WRealm.safe()
        defer { withExtendedLifetime(realm) {} }
        let owner = "first-frame-contacts@example.com"
        let otherOwner = "other-contacts@example.com"
        let expected = "included@example.com"
        addEnabledAccount(owner: owner)
        addEnabledAccount(owner: otherOwner)
        addRosterItem(owner: owner, jid: expected, groups: ["Friends"])
        addRosterItem(owner: owner, jid: "other-circle@example.com", groups: ["Work"])
        addRosterItem(owner: otherOwner, jid: "other-account@example.com", groups: ["Friends"])

        let controller = ContactsViewController()
        controller.filteredAccounts = [owner]
        controller.filteredGroups = ["Friends"]
        controller.loadViewIfNeeded()

        XCTAssertEqual(controller.datasource.flatMap { $0 }.map(\.jid), [expected])
        let table = controller.tableView
        XCTAssertEqual((0..<table.numberOfSections).map { table.numberOfRows(inSection: $0) }, [1])
        XCTAssertTrue(controller.emptyView.isHidden)
    }

    func testGroupsFirstLoadShowsMutualRosterRowsForSelectedCategory() throws {
        let realm = try WRealm.safe()
        let owner = "first-frame-groups@example.com"
        let expected = "incognito@groups.example.com"
        addEnabledAccount(owner: owner)
        try addGroupRosterItem(owner: owner, jid: expected, entity: .incognitoChat, in: realm)
        try addGroupRosterItem(owner: owner, jid: "public@groups.example.com", entity: .groupchat, in: realm)

        let controller = ContactsViewController()
        controller.isGroup = true
        controller.category = "incognito"
        controller.loadViewIfNeeded()

        XCTAssertEqual(controller.category, "incognito")
        XCTAssertEqual(groupRows(in: controller).map(\.jid), [expected])
        let table = controller.tableView
        XCTAssertEqual((0..<table.numberOfSections).map { table.numberOfRows(inSection: $0) }, [1, 1])
        XCTAssertTrue(controller.emptyView.isHidden)
        withExtendedLifetime(realm) {}
    }

    func testReopeningGroupsShowsTheNewCategoryBeforeAppearanceCompletes() async throws {
        let realm = try WRealm.safe()
        let owner = "reopen-groups@example.com"
        let publicGroup = "public@groups.example.com"
        let incognitoGroup = "incognito@groups.example.com"
        addEnabledAccount(owner: owner)
        try addGroupRosterItem(owner: owner, jid: publicGroup, entity: .groupchat, in: realm)
        try addGroupRosterItem(owner: owner, jid: incognitoGroup, entity: .incognitoChat, in: realm)
        let controller = ContactsViewController()
        controller.category = "public"
        let initialRows = await loadGroupsRows(in: controller)
        XCTAssertEqual(initialRows.map(\.jid), [publicGroup])

        controller.selectSpecialCategory("all")
        controller.beginAppearanceTransition(true, animated: false)
        defer {
            controller.endAppearanceTransition()
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
            controller.unsubscribe()
        }

        XCTAssertEqual(controller.category, "all")
        XCTAssertEqual(groupRows(in: controller).map(\.jid).sorted(), [incognitoGroup, publicGroup])
        XCTAssertTrue(controller.emptyView.isHidden)
        withExtendedLifetime(realm) {}
    }

    func testFirstLoadShowsResolvedEmptyStateForEnabledAccount() throws {
        let realm = try WRealm.safe()
        defer { withExtendedLifetime(realm) {} }
        addEnabledAccount(owner: "first-frame-empty@example.com")

        for isGroup in [false, true] {
            let controller = ContactsViewController()
            controller.isGroup = isGroup
            controller.loadViewIfNeeded()

            XCTAssertTrue(controller.currentSnapshotIsResolved)
            XCTAssertTrue(ContactsViewController.visibleDatasourceIsEmpty(controller.datasource))
            XCTAssertFalse(controller.emptyView.isHidden)
            XCTAssertEqual(controller.emptyView.accessibilityIdentifier, isGroup ? "groups_empty_view" : "contacts_empty_view")
        }
    }

    func testOpenContactsRefreshesVisiblePresenceWhenResourcesAreReplaced() async throws {
        let owner = "presence-owner@example.test"
        let jid = "presence-contact@example.test"
        let realm = try WRealm.safe()
        addEnabledAccount(owner: owner)
        addRosterItem(owner: owner, jid: jid)

        let roster = try XCTUnwrap(realm.object(
            ofType: RosterStorageItem.self,
            forPrimaryKey: RosterStorageItem.genPrimary(jid: jid, owner: owner)
        ))
        let resource = ResourceStorageItem()
        resource.owner = owner
        resource.jid = jid
        resource.resource = "desktop"
        resource.primary = ResourceStorageItem.genPrimary(jid: jid, owner: owner, resource: resource.resource)
        resource.status = .online
        try realm.write { realm.add(resource) }

        let controller = ContactsViewController()
        let container = embedInTraitContainer(controller, horizontalSizeClass: .regular)
        controller.view.frame = container.view.bounds
        controller.unsubscribe()
        defer { controller.unsubscribe() }
        let indexPath = IndexPath(row: 0, section: 0)
        func visibleContact() -> ContactsViewController.ContactCell? {
            controller.view.layoutIfNeeded()
            return controller.tableView.cellForRow(at: indexPath) as? ContactsViewController.ContactCell
        }
        let initialOnline = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            visibleContact()?.statusIndicator.color.isEqual(UIColor.clear) == false
        }, object: nil)
        await fulfillment(of: [initialOnline], timeout: 3)

        // Wait for the first subscription refresh as well as viewDidLoad's
        // initial mapping, so neither can accidentally publish the deletion.
        let subscribedTitle = "Observed contact"
        try realm.write { roster.username = subscribedTitle }
        controller.subscribe()
        let initialObservation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            visibleContact()?.titleLabel.text == subscribedTitle
        }, object: nil)
        await fulfillment(of: [initialObservation], timeout: 3)

        try realm.write { realm.delete(resource) }

        let offline = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            visibleContact()?.statusIndicator.color.isEqual(UIColor.clear) == true
        }, object: nil)
        await fulfillment(of: [offline], timeout: 3)
        XCTAssertEqual(visibleContact()?.titleLabel.text, subscribedTitle)
        XCTAssertEqual(controller.datasource.first?.first?.status, .offline)

        let freshResource = ResourceStorageItem()
        freshResource.owner = owner
        freshResource.jid = jid
        freshResource.resource = "mobile"
        freshResource.primary = ResourceStorageItem.genPrimary(jid: jid, owner: owner, resource: freshResource.resource)
        freshResource.status = .away
        try realm.write { realm.add(freshResource) }

        let freshPresence = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            visibleContact()?.statusIndicator.color.isEqual(UIColor.clear) == false
                && controller.datasource.first?.first?.status == .away
        }, object: nil)
        await fulfillment(of: [freshPresence], timeout: 3)
    }

    func testContactRowsUsePlainSystemBackgroundWithoutGlass() {
        let cell = ContactsViewController.ContactCell(
            style: .default,
            reuseIdentifier: ContactsViewController.ContactCell.cellName
        )

        cell.configure(
            title: "Alice",
            subtitle: "alice@example.com",
            bottomLine: nil,
            groups: ["Friends"],
            jid: "alice@example.com",
            owner: "owner@example.com",
            showAvatar: true,
            avatarUrl: nil,
            entity: .contact,
            status: .online
        )
        cell.applyPlainGroupedSystemBackground()

        XCTAssertEqual(cell.backgroundColor, .systemBackground)
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
        XCTAssertEqual(cell.contentView.backgroundColor, .clear)
        XCTAssertNil(cell.configurationUpdateHandler)
        XCTAssertNil(cell.selectedBackgroundView)
        XCTAssertEqual(cell.selectionStyle, .none)
        XCTAssertEqual(cell.layer.borderWidth, 0)
        XCTAssertEqual(cell.layer.shadowOpacity, 0)
        assertNoSelectionOutline(in: cell)

        cell.prepareForReuse()
        cell.applyPlainGroupedSystemBackground()

        XCTAssertEqual(cell.backgroundColor, .systemBackground)
        XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
        assertNoSelectionOutline(in: cell)
    }

    func testContactCellUsesCachedAvatarSynchronously() {
        let avatarURL = "https://example.com/contact-avatar-\(UUID().uuidString).png"
        let cachedImage = makeSolidAvatarImage(color: .systemBlue)
        DefaultAvatarManager.shared.storeImage(for: avatarURL, image: cachedImage)
        let cell = ContactsViewController.ContactCell(
            style: .default,
            reuseIdentifier: ContactsViewController.ContactCell.cellName
        )

        cell.configure(
            title: "Alice",
            subtitle: "alice@example.com",
            bottomLine: nil,
            groups: ["Friends"],
            jid: "alice@example.com",
            owner: "owner@example.com",
            showAvatar: true,
            avatarUrl: avatarURL,
            entity: .contact,
            status: .online
        )

        assertImage(cell.avatarView.image, matches: cachedImage)
    }

    func testDefaultAvatarManagerCachedAvatarDoesNotSendIntermediateNil() {
        let avatarURL = "https://example.com/default-avatar-manager-\(UUID().uuidString).png"
        let cachedImage = makeSolidAvatarImage(color: .systemGreen)
        DefaultAvatarManager.shared.storeImage(for: avatarURL, image: cachedImage)
        let imageReceived = expectation(description: "cached image received")
        var callbacks: [UIImage?] = []

        DefaultAvatarManager.shared.getAvatar(
            url: avatarURL,
            jid: "alice@example.com",
            owner: "owner@example.com",
            size: 64
        ) { image in
            callbacks.append(image)
            if image != nil {
                imageReceived.fulfill()
            }
        }

        wait(for: [imageReceived], timeout: 1.0)

        XCTAssertEqual(callbacks.count, 1)
        assertImage(callbacks.first ?? nil, matches: cachedImage)
    }

    func testContactsCategoryRowsUsePlainSystemBackgroundWithSelectedTint() {
        let owner = "contacts-selected-\(UUID().uuidString)@example.com"
        registerAccountColor(owner: owner, colorKey: "red")
        addEnabledAccount(owner: owner, colorKey: "red", order: 0)
        let selectedController = ContactsCategoryViewController()
        selectedController.loadViewIfNeeded()
        selectedController.filterDidSelect(category: "all")

        XCTAssertTrue(selectedController.tableView.indexPathsForSelectedRows?.isEmpty ?? true)

        let selectedCell = selectedController.tableView(
            selectedController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        )

        XCTAssertTrue(
            selectedCell.backgroundColor?.isEqual(AccountColorManager.shared.palette(for: owner).tint50) == true
        )
        XCTAssertNil(selectedCell.backgroundConfiguration?.visualEffect)
        XCTAssertEqual(selectedCell.contentView.backgroundColor, .clear)
        XCTAssertNotNil(selectedCell.configurationUpdateHandler)
        XCTAssertNil(selectedCell.selectedBackgroundView)
        XCTAssertEqual(selectedCell.selectionStyle, .none)
        XCTAssertEqual(selectedCell.layer.borderWidth, 0)
        XCTAssertEqual(selectedCell.layer.shadowOpacity, 0)
        assertNoSelectionOutline(in: selectedCell)

        let unselectedController = ContactsCategoryViewController()
        unselectedController.loadViewIfNeeded()
        unselectedController.filterDidSelect(category: "requests")
        let unselectedCell = unselectedController.tableView(
            unselectedController.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        )

        XCTAssertEqual(unselectedCell.backgroundColor, .systemBackground)
        XCTAssertNil(unselectedCell.backgroundConfiguration?.visualEffect)
        assertNoSelectionOutline(in: unselectedCell)
    }

    func testContactsCategoryIntroHeaderIsInformationalOnly() {
        let controller = ContactsCategoryViewController()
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
        XCTAssertTrue(spy.groupFilters.isEmpty)
        XCTAssertEqual(controller.tableView.indexPathsForSelectedRows ?? [], selectedRowsBeforeHeaderTap)

        XCTAssertTrue(controller.tableView(controller.tableView, shouldHighlightRowAt: categoryIndexPath))
        XCTAssertEqual(controller.tableView(controller.tableView, willSelectRowAt: categoryIndexPath), categoryIndexPath)
        controller.tableView(controller.tableView, didSelectRowAt: categoryIndexPath)
        XCTAssertEqual(spy.categoryFilters, ["all"])
    }

    func testCategoryCirclesHeaderAppearsOnlyWhenSectionHasRows() {
        for isGroup in [false, true] {
            let controller = ContactsCategoryViewController()
            controller.isGroup = isGroup
            controller.loadViewIfNeeded()
            controller.datasource[3] = []

            XCTAssertNil(controller.tableView(controller.tableView, titleForHeaderInSection: 3))

            controller.datasource[3] = [ContactsCategoryViewController.Datasource(
                title: "Friends", icon: "tag", key: "Friends", subtitle: "0",
                color: .tintColor, isImportant: false, value: 0, isHeader: false
            )]
            XCTAssertEqual(
                controller.tableView(controller.tableView, titleForHeaderInSection: 3),
                L10n.text("contact_circle", fallback: "Circles")
            )
            XCTAssertNil(controller.tableView(controller.tableView, titleForHeaderInSection: 2))
        }
    }

    func testContactsAndGroupsIntroCardsUseSystemBackground() {
        for isGroup in [false, true] {
            let controller = ContactsCategoryViewController()
            controller.isGroup = isGroup
            controller.loadViewIfNeeded()
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))

            XCTAssertEqual(cell.backgroundColor, .systemBackground)
            XCTAssertNil(cell.backgroundConfiguration?.visualEffect)
            assertInformationalHeaderDoesNotAcceptSelectionFeedback(cell)
        }
    }

    func testContactsCategoryCircleSelectionKeepsPlainSelectedBackground() {
        let owner = "contacts-circle-\(UUID().uuidString)@example.com"
        registerAccountColor(owner: owner, colorKey: "orange")
        addEnabledAccount(owner: owner, colorKey: "orange", order: 0)
        addCircle(name: "Friends", owner: owner)
        let controller = ContactsCategoryViewController()
        controller.loadViewIfNeeded()
        controller.filterDidSelect(groups: ["Friends"])

        XCTAssertTrue(controller.tableView.indexPathsForSelectedRows?.isEmpty ?? true)

        let circleCell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 3)
        )

        XCTAssertTrue(
            circleCell.backgroundColor?.isEqual(AccountColorManager.shared.palette(for: owner).tint50) == true
        )
        XCTAssertNil(circleCell.backgroundConfiguration?.visualEffect)
        XCTAssertNil(circleCell.selectedBackgroundView)
        XCTAssertEqual(circleCell.selectionStyle, .none)
        assertNoSelectionOutline(in: circleCell)
    }

    func testGroupsCategoryRowsUsePlainSystemBackgroundWithSelectedTint() {
        let owner = "groups-selected-\(UUID().uuidString)@example.com"
        registerAccountColor(owner: owner, colorKey: "blue")
        addEnabledAccount(owner: owner, colorKey: "blue", order: 0)
        let controller = ContactsCategoryViewController()
        controller.isGroup = true
        controller.loadViewIfNeeded()
        let groups = ContactsViewController()
        groups.isGroup = true
        groups.categoryDelegate = controller
        groups.loadViewIfNeeded()

        XCTAssertEqual(controller.filterCategory, "all")
        XCTAssertEqual(controller.datasource[1].map(\.key), ["all", "public", "incognito", "private"])
        XCTAssertTrue(controller.tableView.indexPathsForSelectedRows?.isEmpty ?? true)

        let selectedCell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 1)
        )

        XCTAssertTrue(
            selectedCell.backgroundColor?.isEqual(AccountColorManager.shared.palette(for: owner).tint50) == true
        )
        XCTAssertNil(selectedCell.backgroundConfiguration?.visualEffect)
        assertNoSelectionOutline(in: selectedCell)

        controller.filterDidSelect(category: "public")
        let publicCell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 1, section: 1))
        XCTAssertEqual(publicCell.backgroundColor, AccountColorManager.shared.palette(for: owner).tint50)
    }

    func testGroupsCategoryIntroHeaderIsInformationalOnly() {
        let controller = ContactsCategoryViewController()
        controller.isGroup = true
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
        XCTAssertTrue(spy.groupFilters.isEmpty)
        XCTAssertEqual(controller.tableView.indexPathsForSelectedRows ?? [], selectedRowsBeforeHeaderTap)

        XCTAssertTrue(controller.tableView(controller.tableView, shouldHighlightRowAt: categoryIndexPath))
        XCTAssertEqual(controller.tableView(controller.tableView, willSelectRowAt: categoryIndexPath), categoryIndexPath)
        controller.tableView(controller.tableView, didSelectRowAt: categoryIndexPath)
        XCTAssertEqual(spy.categoryFilters, ["all"])
    }

    func testContactsOnlineFilterHiddenWhenCurrentUnfilteredScopeHasNoRosterRows() {
        addEnabledAccount(owner: "owner@example.com")

        let derivedState = deriveContactsState(category: "all")

        XCTAssertEqual(derivedState.filterablePresenceRowCount, 0)
    }

    func testContactsRequestOnlyScopeDoesNotCountAsOnlineFilterData() {
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addRosterItem(
            owner: owner,
            jid: "request@example.com",
            subscription: .none,
            ask: .in
        )
        let derivedState = deriveContactsState(category: "subscribtions")

        XCTAssertTrue(ContactsListSupport.hasAnyContactAreaContent(context: derivedState.context))
        XCTAssertEqual(derivedState.filterablePresenceRowCount, 0)
    }

    func testContactsOnlineFilterVisibleWithOfflineOnlyContact() {
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addRosterItem(owner: owner, jid: "offline@example.com")

        let derivedState = deriveContactsState(category: "all")

        XCTAssertEqual(derivedState.filterablePresenceRowCount, 1)
    }

    func testContactsOnlineFilterAvailabilityIgnoresSearchQuery() {
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addRosterItem(owner: owner, jid: "alice@example.com")

        let derivedState = deriveContactsState(category: "all", searchQuery: "missing")

        XCTAssertEqual(derivedState.filterablePresenceRowCount, 1)
    }

    func testContactsOnlineFilterAvailabilityIgnoresCurrentOnlineFilterResult() {
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addRosterItem(owner: owner, jid: "offline@example.com")

        let derivedState = deriveContactsState(category: "online", showOffline: false)

        XCTAssertEqual(derivedState.filterablePresenceRowCount, 1)
    }

    func testContactsActiveOnlineFilterResetsWhenLastApplicableContactDisappears() {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.category = "online"
        controller.showOffline = false

        controller.applyMappedDataset(
            [[]],
            featureHasAnyContent: true,
            hasResolvedSnapshot: true,
            filterablePresenceRowCount: 0,
            forceFullReload: true
        )

        XCTAssertEqual(controller.category, "all")
        XCTAssertTrue(controller.showOffline)
        XCTAssertTrue(controller.contactsCompactBottomBarFilterButton.isHidden)
    }

    func testGroupsOnlineFilterHiddenWhenCurrentUnfilteredScopeHasNoJoinedGroups() {
        addEnabledAccount(owner: "owner@example.com")

        let derivedState = deriveContactsState(category: "public", isGroup: true)

        XCTAssertEqual(derivedState.filterablePresenceRowCount, 0)
    }

    func testDefaultGroupsShowsMutuallySubscribedGroupRosterEntriesWithoutDuplicates() async throws {
        let realm = try WRealm.safe()
        let owner = "groups-roster-owner@example.com"
        let rosterOnly = "roster-only@groups.example.com"
        let rosterAndSync = "roster-and-sync@groups.example.com"
        let rosterAndSnapshot = "roster-and-snapshot@groups.example.com"
        let otherOwner = "other-owner@example.com"
        let crossAccount = "other-account@groups.example.com"
        let confirmed = "confirmed@groups.example.com"
        let pending = "pending@groups.example.com"
        let syncOnly = "sync-only@groups.example.com"
        let left = "left@groups.example.com"
        let contact = "contact@example.com"
        addEnabledAccount(owner: owner)
        addEnabledAccount(owner: otherOwner)
        try addGroupRosterItem(owner: owner, jid: rosterOnly, entity: .groupchat, in: realm)
        try addGroupRosterItem(owner: owner, jid: rosterAndSync.uppercased(), in: realm)
        try addSyncedChatProjection(owner: owner, jid: rosterAndSync, in: realm)
        try addGroupRosterItem(owner: owner, jid: rosterAndSnapshot, in: realm)
        try GroupRepository(realm: realm).applySnapshot(
            GroupSnapshot(jid: rosterAndSnapshot, privacy: .incognito, info: GroupInfo(name: "Cached group name")),
            owner: owner,
            groupJID: rosterAndSnapshot
        )
        try addGroupRosterItem(owner: owner, jid: crossAccount, in: realm)
        try addSyncedChatProjection(owner: otherOwner, jid: crossAccount, in: realm)
        addJoinedGroup(owner: owner, jid: confirmed)
        try addSyncedChatProjection(owner: owner, jid: confirmed, in: realm)
        try addGroupRosterItem(owner: owner, jid: pending, entity: .groupchat, subscription: .to, in: realm)
        try addSyncedChatProjection(owner: owner, jid: pending, in: realm)
        try addSyncedChatProjection(owner: owner, jid: syncOnly, in: realm)
        try addGroupRosterItem(owner: owner, jid: left, entity: .groupchat, in: realm)
        try addSyncedChatProjection(owner: owner, jid: left, in: realm)
        try GroupRepository(realm: realm).setSelfMembership(.none, memberID: nil, owner: owner, groupJID: left)
        addRosterItem(owner: owner, jid: contact)
        try addSyncedChatProjection(owner: owner, jid: contact, conversationType: .regular, in: realm)

        let controller = ContactsViewController()
        let rows = await loadGroupsRows(in: controller)

        XCTAssertEqual(controller.category, "all")
        XCTAssertEqual(rows.map(\.jid).sorted(), [confirmed, rosterAndSnapshot, rosterAndSync, rosterOnly].sorted())
        XCTAssertEqual(rows.first(where: { $0.jid == rosterAndSnapshot })?.title, "Cached group name")
        XCTAssertTrue(rows.allSatisfy { $0.conversationType == .group })
        withExtendedLifetime(realm) {}
    }

    func testGroupPrivacyFiltersUseKnownPrivacyAndKeepUnknownGroupsInAll() async throws {
        let realm = try WRealm.safe()
        let owner = "groups-privacy-owner@example.com"
        let publicGroup = "public@groups.example.com"
        let incognitoGroup = "incognito@groups.example.com"
        let unknownGroup = "unknown@groups.example.com"
        addEnabledAccount(owner: owner)
        try addGroupRosterItem(owner: owner, jid: publicGroup, entity: .groupchat, in: realm)
        try addGroupRosterItem(owner: owner, jid: incognitoGroup, entity: .incognitoChat, in: realm)
        try addGroupRosterItem(owner: owner, jid: unknownGroup, in: realm)
        try addSyncedChatProjection(owner: owner, jid: unknownGroup, in: realm)

        for (category, expected) in [
            ("all", [publicGroup, incognitoGroup, unknownGroup]),
            ("public", [publicGroup]),
            ("incognito", [incognitoGroup])
        ] {
            let controller = ContactsViewController()
            controller.category = category
            let rows = await loadGroupsRows(in: controller)

            XCTAssertEqual(rows.map(\.jid).sorted(), expected.sorted(), "Category: \(category)")
        }
        withExtendedLifetime(realm) {}
    }

    func testOpenGroupsUpdatesWhenChatKindAndRosterMembershipChange() async throws {
        let realm = try WRealm.safe()
        let owner = "live-groups-owner@example.com"
        let known = "known@groups.example.com"
        let late = "late@groups.example.com"
        addEnabledAccount(owner: owner)
        try addGroupRosterItem(owner: owner, jid: known, entity: .groupchat, subscription: .to, in: realm)
        try addGroupRosterItem(owner: owner, jid: late, in: realm)
        let knownRoster = try XCTUnwrap(realm.object(
            ofType: RosterStorageItem.self,
            forPrimaryKey: RosterStorageItem.genPrimary(jid: known, owner: owner)
        ))
        let lateRoster = try XCTUnwrap(realm.object(
            ofType: RosterStorageItem.self,
            forPrimaryKey: RosterStorageItem.genPrimary(jid: late, owner: owner)
        ))
        let controller = ContactsViewController()
        controller.category = "all"
        let initialRows = await loadGroupsRows(in: controller)
        XCTAssertTrue(initialRows.isEmpty)

        func waitForRows(_ expected: [String]) async {
            let expected = expected.sorted()
            let didPublishRows = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                self.groupRows(in: controller).map(\.jid).sorted() == expected
            }, object: nil)
            await fulfillment(of: [didPublishRows], timeout: 3)
            XCTAssertEqual(groupRows(in: controller).map(\.jid).sorted(), expected)
        }

        controller.subscribe()
        defer { controller.unsubscribe() }
        try realm.write { knownRoster.subscribtion = .both }
        // Observe a completed subscription refresh before inserting the new chat.
        await waitForRows([known])

        try addSyncedChatProjection(owner: owner, jid: late, in: realm)
        await waitForRows([known, late])

        try realm.write { lateRoster.subscribtion = .none }
        await waitForRows([known])
    }

    func testGroupsInvitationOnlyScopeDoesNotCountAsOnlineFilterData() {
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addIncomingGroupInvite(owner: owner, groupJid: "invited@conference.example.com")
        let derivedState = deriveContactsState(category: "invitations", isGroup: true)

        XCTAssertTrue(ContactsListSupport.hasAnyGroupAreaContent(context: derivedState.context))
        XCTAssertEqual(derivedState.filterablePresenceRowCount, 0)
    }

    func testGroupsOnlineFilterVisibleWithOfflineOnlyJoinedGroup() {
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addJoinedGroup(owner: owner, jid: "room@conference.example.com")

        let derivedState = deriveContactsState(category: "public", isGroup: true)

        XCTAssertEqual(derivedState.filterablePresenceRowCount, 1)
    }

    func testGroupsActiveOnlineFilterResetsWhenLastApplicableGroupDisappears() {
        let controller = ContactsViewController()
        controller.isGroup = true
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        controller.category = "public"
        controller.showOffline = false

        controller.applyMappedDataset(
            [[]],
            featureHasAnyContent: true,
            hasResolvedSnapshot: true,
            filterablePresenceRowCount: 0,
            forceFullReload: true
        )

        XCTAssertEqual(controller.category, "public")
        XCTAssertTrue(controller.showOffline)
        XCTAssertTrue(controller.contactsCompactBottomBarFilterButton.isHidden)
    }

    func testCategoryAccountAndCircleScopeDriveFilterableRowCount() {
        let firstOwner = "first@example.com"
        let secondOwner = "second@example.com"
        addEnabledAccount(owner: firstOwner)
        addEnabledAccount(owner: secondOwner, order: 1)
        addRosterItem(owner: firstOwner, jid: "friend@example.com", groups: ["Friends"])
        addRosterItem(owner: firstOwner, jid: "coworker@example.com", groups: ["Work"])
        addRosterItem(owner: secondOwner, jid: "other@example.com", groups: ["Friends"])

        let scopedState = deriveContactsState(
            category: "all",
            filteredAccounts: [firstOwner],
            filteredGroups: ["Friends"]
        )
        let requestCategoryState = deriveContactsState(
            category: "requests",
            filteredAccounts: [firstOwner],
            filteredGroups: ["Friends"]
        )

        XCTAssertEqual(scopedState.filterablePresenceRowCount, 1)
        XCTAssertEqual(requestCategoryState.filterablePresenceRowCount, 0)
    }

    func testHidingOnlineFilterDoesNotMovePrimaryOrSearchFrames() {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        controller.applyMappedDataset(
            [[]],
            featureHasAnyContent: true,
            hasResolvedSnapshot: true,
            filterablePresenceRowCount: 1,
            forceFullReload: true
        )
        controller.view.layoutIfNeeded()
        let primaryFrame = controller.contactsCompactBottomBarPrimaryButton.convert(
            controller.contactsCompactBottomBarPrimaryButton.bounds,
            to: controller.view
        )
        let searchFrame = controller.bottomSearchHostView.collapsedButton.convert(
            controller.bottomSearchHostView.collapsedButton.bounds,
            to: controller.view
        )

        controller.applyMappedDataset(
            [[]],
            featureHasAnyContent: false,
            hasResolvedSnapshot: true,
            filterablePresenceRowCount: 0,
            forceFullReload: true
        )
        controller.view.layoutIfNeeded()

        XCTAssertTrue(controller.contactsCompactBottomBarFilterButton.isHidden)
        XCTAssertEqual(
            controller.contactsCompactBottomBarPrimaryButton.convert(
                controller.contactsCompactBottomBarPrimaryButton.bounds,
                to: controller.view
            ),
            primaryFrame
        )
        XCTAssertEqual(
            controller.bottomSearchHostView.collapsedButton.convert(
                controller.bottomSearchHostView.collapsedButton.bounds,
                to: controller.view
            ),
            searchFrame
        )
    }

    func testRegularWidthNavbarActionsRemainUnchangedWhenOnlineFilterHasNoData() {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .regular)
        container.loadViewIfNeeded()
        let identifiers = controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier)

        controller.applyMappedDataset(
            [[]],
            featureHasAnyContent: false,
            hasResolvedSnapshot: true,
            filterablePresenceRowCount: 0,
            forceFullReload: true
        )

        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier),
            identifiers
        )
    }

    func testContactsCompactSplitShowsPhoneCategoryMenuAndBottomActions() throws {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.navigationItem.leftBarButtonItem?.accessibilityIdentifier, "contacts_back_to_chats_button")
        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier) ?? [],
            UIDevice.current.userInterfaceIdiom == .phone ? ["\(controller.isGroup ? "groups" : "contacts")_filter_menu_button"] : []
        )
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        XCTAssertEqual(controller.contactsCompactBottomBarFilterButton.accessibilityIdentifier, "contacts_online_filter_button")
        XCTAssertEqual(controller.contactsCompactBottomBarPrimaryButton.accessibilityIdentifier, "contacts_add_contact_bottom_button")
    }

    func testGroupsCompactSplitShowsPhoneCategoryMenuAndBottomActions() throws {
        let controller = ContactsViewController()
        controller.isGroup = true
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.navigationItem.leftBarButtonItem?.accessibilityIdentifier, "groups_back_to_chats_button")
        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier) ?? [],
            UIDevice.current.userInterfaceIdiom == .phone ? ["\(controller.isGroup ? "groups" : "contacts")_filter_menu_button"] : []
        )
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        XCTAssertEqual(controller.contactsCompactBottomBarFilterButton.accessibilityIdentifier, "groups_online_filter_button")
        XCTAssertEqual(controller.contactsCompactBottomBarPrimaryButton.accessibilityIdentifier, "groups_create_group_bottom_button")
    }

    func testPhoneContactsAndGroupsMenusIncludeCategoriesAndCircles() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        addEnabledAccount(owner: "owner@example.com")
        addCircle(name: "Friends", owner: "owner@example.com")

        for isGroup in [false, true] {
            let controller = ContactsViewController()
            controller.isGroup = isGroup
            let navigationController = UINavigationController(rootViewController: controller)
            let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)
            container.loadViewIfNeeded()
            controller.configureBars()
            let button = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.first)
            XCTAssertEqual(button.image, UIImage(systemName: "line.3.horizontal.decrease"))
            let menus = try XCTUnwrap(button.menu).children.compactMap { $0 as? UIMenu }
            let actions = menus.flatMap { $0.children.compactMap { $0 as? UIAction } }
            let expected = isGroup
                ? [L10n.text("contacts__list__groups", fallback: "Groups"), L10n.text("contacts__list__public_groups", fallback: "Public Groups"), L10n.text("contacts__list__incognito_groups", fallback: "Incognito Groups"), L10n.text("contacts__list__private_chats", fallback: "Private Chats"), L10n.text("groupchat_invitations", fallback: "Invitations")]
                : [L10n.text("contacts", fallback: "Contacts"), L10n.text("contacts__list__contact_requests", fallback: "Contact Requests"), L10n.text("contacts__list__outgoing_requests", fallback: "Outgoing Requests")]
            XCTAssertTrue(Set(expected).isSubset(of: Set(actions.map(\.title))))
            XCTAssertEqual(actions.first(where: { $0.title == "Friends" })?.state, .off)
            controller.shouldFilterBy(groups: ["Friends"])
            controller.configureBars()
            let updated = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.first?.menu)
            let circle = updated.children.compactMap { $0 as? UIMenu }
                .flatMap { $0.children.compactMap { $0 as? UIAction } }
                .first { $0.title == "Friends" }
            XCTAssertEqual(circle?.state, .on)
        }
    }

    func testPhoneCategoryAndCircleSelectionMatchesSidebarBehavior() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        for isGroup in [false, true] {
            let controller = ContactsViewController()
            controller.isGroup = isGroup
            controller.loadViewIfNeeded()
            controller.selectCategoryFromFilterMenu(isGroup ? "invitations" : "requests")
            controller.toggleCircleFromFilterMenu("Friends")
            controller.toggleCircleFromFilterMenu("Family")
            XCTAssertEqual(controller.category, "all")
            XCTAssertEqual(controller.filteredGroups, Set(["Friends", "Family"]))
            controller.toggleCircleFromFilterMenu("Friends")
            XCTAssertEqual(controller.filteredGroups, Set(["Family"]))
            controller.selectCategoryFromFilterMenu(isGroup ? "public" : "subscribtions")
            XCTAssertTrue(controller.filteredGroups.isEmpty)
            XCTAssertEqual(controller.category, isGroup ? "public" : "subscribtions")
        }
    }

    func testCompactIPadDoesNotShowPhoneFilterMenu() {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        for isGroup in [false, true] {
            let controller = ContactsViewController()
            controller.isGroup = isGroup
            let navigation = UINavigationController(rootViewController: controller)
            let container = embedInTraitContainer(navigation, horizontalSizeClass: .compact)
            container.loadViewIfNeeded()
            XCTAssertTrue(controller.navigationItem.rightBarButtonItems?.isEmpty ?? true)
        }
    }

    func testContactsCompactBottomFilterReceivesHitWhenSearchHostIsCollapsed() {
        let realm = try! WRealm.safe()
        defer { withExtendedLifetime(realm) {} }
        let owner = "owner@example.com"
        addEnabledAccount(owner: owner)
        addRosterItem(owner: owner, jid: "contact@example.com")

        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()
        container.view.layoutIfNeeded()
        navigationController.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()

        let button = controller.contactsCompactBottomBarFilterButton
        let buttonPoint = controller.view.convert(
            CGPoint(x: button.bounds.midX, y: button.bounds.midY),
            from: button
        )

        XCTAssertTrue(controller.view.hitTest(buttonPoint, with: nil) === button)
    }

    func testContactsCompactPrimaryFlowBuildsAddContactController() {
        let controller = ContactsViewController()

        let flowController = controller.makeAddContactFlowViewController()

        XCTAssertTrue(flowController is AddNewContactViewController)
    }

    func testGroupsCompactPrimaryFlowBuildsPublicCreateGroupController() throws {
        let controller = ContactsViewController()
        controller.isGroup = true

        let flowController = try XCTUnwrap(
            controller.makeCreatePublicGroupFlowViewController() as? CreateNewGroupViewController
        )

        XCTAssertFalse(flowController.createIncognitoGroup)
    }

    func testContactsCompactBottomFilterTogglesAllAndOnlineContacts() {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.category, "all")
        XCTAssertTrue(controller.showOffline)
        XCTAssertFalse(controller.isContactsCompactOnlineFilterActive)

        controller.contactsCompactBottomBarFilterButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(controller.category, "online")
        XCTAssertFalse(controller.showOffline)
        XCTAssertTrue(controller.isContactsCompactOnlineFilterActive)

        controller.contactsCompactBottomBarFilterButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(controller.category, "all")
        XCTAssertTrue(controller.showOffline)
        XCTAssertFalse(controller.isContactsCompactOnlineFilterActive)
    }

    func testGroupsCompactBottomFilterTogglesOnlineWithoutChangingCategory() {
        let controller = ContactsViewController()
        controller.isGroup = true
        let navigationController = UINavigationController(rootViewController: controller)
        let container = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        container.loadViewIfNeeded()

        XCTAssertEqual(controller.category, "all")
        XCTAssertTrue(controller.showOffline)
        XCTAssertFalse(controller.isContactsCompactOnlineFilterActive)

        controller.contactsCompactBottomBarFilterButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(controller.category, "all")
        XCTAssertFalse(controller.showOffline)
        XCTAssertTrue(controller.isContactsCompactOnlineFilterActive)

        controller.contactsCompactBottomBarFilterButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(controller.category, "all")
        XCTAssertTrue(controller.showOffline)
        XCTAssertFalse(controller.isContactsCompactOnlineFilterActive)
    }

    func testContactsTraitChangeRestoresRegularNavbarAndHidesCompactBottomBar() {
        let controller = ContactsViewController()
        let navigationController = UINavigationController(rootViewController: controller)
        let parent = embedInTraitContainer(navigationController, horizontalSizeClass: .compact)

        parent.loadViewIfNeeded()
        XCTAssertFalse(controller.isContactsCompactBottomBarHidden)
        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier) ?? [],
            UIDevice.current.userInterfaceIdiom == .phone ? ["\(controller.isGroup ? "groups" : "contacts")_filter_menu_button"] : []
        )

        parent.setOverrideTraitCollection(
            UITraitCollection(horizontalSizeClass: .regular),
            forChild: navigationController
        )
        controller.traitCollectionDidChange(UITraitCollection(horizontalSizeClass: .compact))

        XCTAssertTrue(controller.isContactsCompactBottomBarHidden)
        let expectedActionIdentifiers = UIDevice.current.userInterfaceIdiom == .pad
            ? ["contacts_add_button"]
            : ["contacts_filter_menu_button", "contacts_add_button"]
        XCTAssertEqual(
            controller.navigationItem.rightBarButtonItems?.compactMap(\.accessibilityIdentifier),
            expectedActionIdentifiers
        )
    }

    func testContactsCompactTitleSurvivesRepeatedBarConfiguration() {
        let controller = ContactsViewController()

        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.title, "Contacts")

        controller.configureBars(animated: false)

        XCTAssertEqual(controller.title, "Contacts")
    }

    func testGroupsCompactTitleSurvivesRepeatedBarConfiguration() {
        let controller = ContactsViewController()
        controller.isGroup = true
        let groups = L10n.text("contacts__list__groups", fallback: "Groups")

        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.title, groups)

        controller.configureBars(animated: false)

        XCTAssertEqual(controller.title, groups)
    }

    func testContactsAndGroupsCompactTitlesSurviveAccountFilterBarRefresh() {
        let contactsController = ContactsViewController()
        contactsController.loadViewIfNeeded()

        contactsController.shouldFilterBy(account: "owner@example.com")

        XCTAssertEqual(contactsController.title, "Contacts")

        let groupsController = ContactsViewController()
        groupsController.isGroup = true
        groupsController.loadViewIfNeeded()

        groupsController.shouldFilterBy(account: "owner@example.com")

        XCTAssertEqual(groupsController.title, L10n.text("contacts__list__groups", fallback: "Groups"))
    }

    func testContactsAndGroupsCompactCategoryTitlesUpdateInStableSharedCapsules() throws {
        let contactsController = ContactsViewController()
        contactsController.loadViewIfNeeded()
        let contactsTitle = try XCTUnwrap(contactsController.navigationItem.titleView as? ListNavigationTitleView)
        XCTAssertTrue(contactsTitle.titleLabel.accessibilityTraits.contains(.header))
        XCTAssertFalse(contactsTitle.isUserInteractionEnabled)
        XCTAssertEqual(contactsTitle.intrinsicContentSize.height, 44)

        contactsController.shouldFilterBy(category: "online")

        let onlineTitle = L10n.text("contacts__list__online_contacts", fallback: "Online contacts")
        XCTAssertTrue(contactsController.navigationItem.titleView === contactsTitle)
        XCTAssertEqual(contactsController.title, onlineTitle)
        XCTAssertEqual(contactsTitle.titleLabel.text, onlineTitle)

        let groupsController = ContactsViewController()
        groupsController.isGroup = true
        groupsController.loadViewIfNeeded()
        let groupsTitle = try XCTUnwrap(groupsController.navigationItem.titleView as? ListNavigationTitleView)

        groupsController.shouldFilterBy(category: "private")

        let privateTitle = L10n.text("contacts__list__private_groups", fallback: "Private groups")
        XCTAssertTrue(groupsController.navigationItem.titleView === groupsTitle)
        XCTAssertEqual(groupsController.title, privateTitle)
        XCTAssertEqual(groupsTitle.titleLabel.text, privateTitle)
    }

    func testContactsAndGroupsRowsDoNotUseUIKitFocusOutline() {
        let contactsController = ContactsViewController()
        contactsController.loadViewIfNeeded()

        XCTAssertFalse(contactsController.tableView(contactsController.tableView, canFocusRowAt: IndexPath(row: 0, section: 0)))

        let contactsCategoriesController = ContactsCategoryViewController()
        contactsCategoriesController.loadViewIfNeeded()

        XCTAssertFalse(
            contactsCategoriesController.tableView(
                contactsCategoriesController.tableView,
                canFocusRowAt: IndexPath(row: 0, section: 1)
            )
        )

        let groupsCategoriesController = ContactsCategoryViewController()
        groupsCategoriesController.isGroup = true
        groupsCategoriesController.loadViewIfNeeded()

        XCTAssertFalse(
            groupsCategoriesController.tableView(
                groupsCategoriesController.tableView,
                canFocusRowAt: IndexPath(row: 0, section: 1)
            )
        )
    }

    func testContactsAndGroupsCategoryHeadersUseAutomaticHeight() {
        let contactsController = ContactsCategoryViewController()
        contactsController.loadViewIfNeeded()

        XCTAssertEqual(
            contactsController.tableView(contactsController.tableView, heightForRowAt: IndexPath(row: 0, section: 0)),
            UITableView.automaticDimension
        )

        let groupsController = ContactsCategoryViewController()
        groupsController.isGroup = true
        groupsController.loadViewIfNeeded()

        XCTAssertEqual(
            groupsController.tableView(groupsController.tableView, heightForRowAt: IndexPath(row: 0, section: 0)),
            UITableView.automaticDimension
        )
    }

    func testContactsAndGroupsCategoriesRegularNavbarShowsSidebarButtonImmediately() {
        let contactsController = ContactsCategoryViewController()
        contactsController.loadViewIfNeeded()
        contactsController.configureLeadingNavigationItem(forRegularWidth: true, animated: false)

        XCTAssertEqual(contactsController.navigationItem.leftBarButtonItem?.accessibilityIdentifier, "contacts_sidebar_menu_button")

        let groupsController = ContactsCategoryViewController()
        groupsController.isGroup = true
        groupsController.loadViewIfNeeded()
        groupsController.configureLeadingNavigationItem(forRegularWidth: true, animated: false)

        XCTAssertEqual(groupsController.navigationItem.leftBarButtonItem?.accessibilityIdentifier, "groups_sidebar_menu_button")
    }
}
