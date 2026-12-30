import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class GlobalNotificationRouteTests: XCTestCase {
    let owner = "viewer@example.test"
    let service = "notifications.example.test"
    var saved: Realm.Configuration!
    var realm: Realm!

    override func setUpWithError() throws {
        saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        realm = try WRealm.safe()
        let account = AccountStorageItem()
        account.jid = owner
        let node = XMPPNotificationsManagerStorageItem()
        node.owner = owner
        node.primary = XMPPNotificationsManagerStorageItem.genPrimary(owner: owner)
        node.node = service
        try realm.write { realm.add(account); realm.add(node) }
    }

    override func tearDown() {
        realm = nil
        Realm.Configuration.defaultConfiguration = saved
    }

    func add(_ id: String) throws -> NotificationSelectionKey {
        let row = NotificationStorageItem()
        row.primary = id
        row.category = .mention
        row.owner = owner
        row.jid = "room@example.test"
        row.uniqueId = "shared"
        row.stanzaId = "wrapper"
        row.text = "Garden"
        row.shouldShow = true
        row.isRead = false
        try realm.write { realm.add(row) }
        return NotificationSelectionKey(row, in: realm)
    }

    func hit(_ key: NotificationSelectionKey? = nil) -> NotificationSearchHit {
        let target = key.map(NotificationSearchHit.Target.local) ?? .archived(owner: owner, service: service,
            identity: .init(stanzaID: "wrapper", messageID: "", category: "mention"))
        return NotificationSearchHit(target: target, generation: 7, category: .mention,
                                     title: "Ada", body: "Garden", date: Date())
    }

    func testExactLocalKeyCannotBeReplacedAndRemoteCollisionIsAmbiguous() throws {
        let first = try add("first")
        let second = try add("second")
        XCTAssertNil(NotificationSearchRoute(hit(first), activeGeneration: 8))
        let exact = try XCTUnwrap(NotificationSearchRoute(hit(first), activeGeneration: 7))
        let remote = try XCTUnwrap(NotificationSearchRoute(hit(), activeGeneration: 7))
        XCTAssertEqual(exact.resolve(in: realm), .ready(first))
        XCTAssertEqual(remote.resolve(in: realm), .unavailable)
        let removed = try XCTUnwrap(first.visibleRow(in: realm))
        try realm.write { realm.delete(removed) }
        XCTAssertEqual(exact.resolve(in: realm), .unavailable)
        XCTAssertEqual(remote.resolve(in: realm), .ready(second))
        try realm.write { realm.objects(AccountStorageItem.self).first?.enabled = false }
        XCTAssertEqual(remote.resolve(in: realm), .unavailable)
    }

    func testRemoteProgressStopsAtEndNoProgressFailureAndPageLimit() throws {
        let initial = try XCTUnwrap(NotificationSearchRoute(hit(), activeGeneration: 7))
        XCTAssertEqual(initial.resolve(in: realm), .waiting)
        var route = initial
        XCTAssertEqual(route.advance(.older("A"), in: realm), .waiting)
        XCTAssertEqual(route.advance(.older("A"), in: realm), .unavailable)
        route = initial
        XCTAssertEqual(route.advance(.complete, in: realm), .unavailable)
        route = initial
        XCTAssertEqual(route.advance(.failed, in: realm), .retry)
        route = initial
        for i in 1..<40 { XCTAssertEqual(route.advance(.older("\(i)"), in: realm), .waiting) }
        XCTAssertEqual(route.advance(.older("40"), in: realm), .unavailable)
        let local = try add("arrived")
        route = initial
        XCTAssertEqual(route.advance(.complete, in: realm), .ready(local))
    }

    func testSecondRouteResetsFiltersAndHighlightsOnlyItsRowWithoutReading() throws {
        let first = try add("first")
        let second = try add("second")
        let controller = NotificationsListViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        // This fixture controls appearance explicitly, including disappearance
        // while the two-second highlight is active.
        final class Host: UIViewController {
            override var shouldAutomaticallyForwardAppearanceMethods: Bool { false }
        }
        let host = Host()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.addChild(controller)
        controller.beginAppearanceTransition(true, animated: false)
        controller.view.frame = host.view.bounds
        host.view.addSubview(controller.view)
        controller.didMove(toParent: host)
        window.layoutIfNeeded()
        controller.endAppearanceTransition()
        controller.filter.accept(.info)
        controller.filterAccount.accept("other@example.test")
        controller.unreadOnly.accept(true)
        controller.bottomSearchHostView.setQuery("unmatched", notify: true)
        controller.beginNotificationSelection()
        XCTAssertTrue(controller.openSearchNotification(hit(first)))
        XCTAssertTrue(controller.openSearchNotification(hit(second)))
        XCTAssertEqual(controller.filter.value, .all)
        XCTAssertNil(controller.filterAccount.value)
        XCTAssertFalse(controller.unreadOnly.value)
        XCTAssertFalse(controller.isSelectingNotifications)
        XCTAssertTrue(controller.bottomSearchHostView.query.isEmpty)
        let until = Date().addingTimeInterval(4)
        while controller.highlightedNotificationKey == nil && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        let applied = controller.datasource.flatMap(\.childs).compactMap(\.notificationKey)
        XCTAssertEqual(Set(applied), [first, second])
        XCTAssertEqual(controller.highlightedNotificationKey, second,
                       "visible rows \(controller.tableView.indexPathsForVisibleRows ?? [])")
        for key in [first, second] {
            let item = try XCTUnwrap(key.visibleRow(in: realm))
            XCTAssertFalse(item.isRead)
            XCTAssertFalse(item.mentionConsumed)
        }
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        XCTAssertNil(controller.highlightedNotificationKey)
    }
}
