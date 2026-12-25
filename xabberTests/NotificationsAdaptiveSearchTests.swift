import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class NotificationsAdaptiveSearchTests: XCTestCase {
    let owner = "viewer@example.test"
    var saved: Realm.Configuration!
    var realm: Realm!
    var window: UIWindow!
    var container: UIViewController!
    var navigation: UINavigationController!
    private final class ObservedList: NotificationsListViewController {
        var beforeBarLayout: (() -> Void)?

        override func configureBars(animated: Bool) {
            beforeBarLayout?()
            super.configureBars(animated: animated)
        }
    }

    private var list: ObservedList!

    override func setUpWithError() throws {
        saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        realm = try WRealm.safe()
        try realm.write {
            let account = AccountStorageItem()
            account.jid = owner
            realm.add(account)
            for name in ["Garden 🌱", "South"] {
                let item = NotificationStorageItem()
                item.primary = name
                item.uniqueId = name
                item.owner = owner
                item.jid = "room@example.test"
                item.text = name
                item.category = .mention
                item.shouldShow = true
                item.isRead = false
                realm.add(item)
            }
        }
        list = ObservedList()
        navigation = UINavigationController(rootViewController: list)
        container = UIViewController()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 900))
        window.rootViewController = container
        window.makeKeyAndVisible()
        container.addChild(navigation)
        container.setOverrideTraitCollection(UITraitCollection(horizontalSizeClass: .compact), forChild: navigation)
        container.view.addSubview(navigation.view)
        navigation.didMove(toParent: container)
        list.loadViewIfNeeded()
        list.filterAccount.accept(owner)
        list.filter.accept(.mentions)
        list.unreadOnly.accept(true)
        changeWidth(.compact)
    }

    override func tearDown() {
        window.isHidden = true
        window = nil
        navigation = nil
        container = nil
        list = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = saved
    }

    private func changeWidth(_ width: UIUserInterfaceSizeClass) {
        container.setOverrideTraitCollection(UITraitCollection(horizontalSizeClass: width), forChild: navigation)
        navigation.view.frame = CGRect(x: 0, y: 0, width: width == .compact ? 375 : 820, height: 890)
        navigation.view.layoutIfNeeded()
        list.configureNotificationsBottomSearchIfNeeded()
        list.view.layoutIfNeeded()
    }

    private var navigationSearchBar: UISearchBar? {
        list.navigationItem.leftBarButtonItems?.compactMap { $0.customView as? UISearchBar }.first
    }

    func testCompactRegularCompactPreservesQueryRangeAndFilters() throws {
        let bottom = list.bottomSearchHostView
        let query = "Garden 🌱"
        bottom.setExpanded(true, animated: false)
        bottom.setQuery(query, notify: true)
        let input = bottom.searchTextField
        let start = try XCTUnwrap(input.position(from: input.beginningOfDocument, offset: 2))
        let end = try XCTUnwrap(input.position(from: input.beginningOfDocument, offset: 4))
        input.selectedTextRange = input.textRange(from: start, to: end)
        let wasFocused = input.isFirstResponder
        changeWidth(.regular)
        let regular = try XCTUnwrap(navigationSearchBar)
        XCTAssertEqual(regular.text, query)
        XCTAssertTrue(bottom.isHidden)
        XCTAssertTrue(list.isNotificationsCompactBottomBarHidden)
        XCTAssertFalse(list.navigationItem.rightBarButtonItems?.isEmpty ?? true)
        let field = regular.searchTextField
        XCTAssertTrue(wasFocused)
        XCTAssertTrue(field.isFirstResponder)
        XCTAssertEqual(field.text(in: try XCTUnwrap(field.selectedTextRange)), "rd")
        changeWidth(.compact)
        XCTAssertNil(navigationSearchBar)
        XCTAssertFalse(bottom.isHidden)
        XCTAssertTrue(bottom.isExpanded)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertEqual(bottom.query, query)
        XCTAssertEqual(input.text(in: try XCTUnwrap(input.selectedTextRange)), "rd")
        XCTAssertEqual(list.filterAccount.value, owner)
        XCTAssertEqual(list.filter.value, .mentions)
        XCTAssertTrue(list.unreadOnly.value)
        XCTAssertEqual(list.matchingUnreadNotificationCount(), 2)
    }

    func testEmptySearchReplacesTableSectionsBeforeBarsReenterLayout() throws {
        let initial = list.buildDatasourceSnapshot(filter: .mentions, filterAccount: owner, unreadOnly: false)
        list.datasource = initial.datasource
        list.tableView.reloadData()
        XCTAssertGreaterThan(list.tableView.numberOfSections, 0)
        let updated = expectation(description: "bars for the empty results")
        list.beforeBarLayout = { [weak list] in
            guard let list, list.datasource.isEmpty else { return }
            list.beforeBarLayout = nil
            // The inset coordinator can force cell creation synchronously here.
            XCTAssertEqual(list.tableView.numberOfSections, 0)
            list.tableView.layoutIfNeeded()
            updated.fulfill()
        }
        list.filter.accept(.info)
        list.bottomSearchHostView.setQuery("no matching notifications", notify: true)
        wait(for: [updated], timeout: 4)
    }

    func testWideKeyboardReservesOnlyItsOverlapAndReleasesItOnDismissal() {
        changeWidth(.regular)
        let table = list.tableView
        let baseline = table.contentInset.bottom - list.bottomOverlayInsetCoordinator.appliedBottomContribution
        let screen = list.view.bounds
        let keyboard = CGRect(x: 0, y: screen.maxY - 270, width: screen.width, height: 270)
        let coordinator = list.bottomOverlayInsetCoordinator
        coordinator.apply(to: table, in: list.view, overlays: [], additionalFrames: [keyboard])
        XCTAssertGreaterThanOrEqual(table.adjustedContentInset.bottom, 270)
        coordinator.apply(to: table, in: list.view, overlays: [])
        XCTAssertEqual(table.contentInset.bottom, baseline, accuracy: 1)
    }

    func testRegularEditsSelectionAndCancellationKeepTheSameLocalScope() throws {
        changeWidth(.regular)
        let bar = try XCTUnwrap(navigationSearchBar)
        bar.text = "Garden"
        bar.delegate?.searchBar?(bar, textDidChange: "Garden")
        XCTAssertEqual(list.notificationSearchQuery, "Garden")
        let snapshot = list.buildDatasourceSnapshot(filter: list.filter.value, filterAccount: list.filterAccount.value,
                                                    unreadOnly: true, searchQuery: list.notificationSearchQuery)
        XCTAssertEqual(snapshot.datasource.flatMap(\.childs).filter { !$0.isHeader }.map(\.primary), ["Garden 🌱"])
        list.beginNotificationSelection()
        XCTAssertNil(navigationSearchBar)
        list.cancelNotificationSelection()
        XCTAssertTrue(navigationSearchBar === bar)
        XCTAssertEqual(bar.text, "Garden")
        bar.delegate?.searchBarCancelButtonClicked?(bar)
        XCTAssertTrue(list.notificationSearchQuery.isEmpty)
        XCTAssertEqual(list.filter.value, .mentions)
        XCTAssertEqual(list.filterAccount.value, owner)
        XCTAssertTrue(list.unreadOnly.value)
        XCTAssertEqual(list.matchingUnreadNotificationCount(), 2)
    }
}
