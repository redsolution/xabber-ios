import XCTest
import UIKit
@testable import xabber

final class DataStorageSettingsViewControllerTests: XCTestCase {
    @MainActor
    func testScreenOpensChatSettingsAndPersistsPhotoAndPreloadChoices() throws {
        let suite = "DataStorageScreenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DataStoragePreferences(defaults: defaults)
        let controller = DataStorageSettingsViewController(preferences: preferences)
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.tableView.numberOfSections, 3)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 0), 6)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 1), 2)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 2), 3)
        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 1, section: 2))
        let chat = try XCTUnwrap(navigation.topViewController as? UITableViewController)
        chat.loadViewIfNeeded()
        let photoCell = chat.tableView(chat.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let photoSwitch = try XCTUnwrap(photoCell.accessoryView as? UISwitch)
        photoSwitch.setOn(false, animated: false)
        photoSwitch.sendActions(for: .valueChanged)
        chat.tableView(chat.tableView, didSelectRowAt: IndexPath(row: 2, section: 1))
        XCTAssertFalse(preferences.photos(.group))
        XCTAssertEqual(preferences.preloadMegabytes(.group), 100)
        XCTAssertTrue(preferences.photos(.privateChat))
    }
}
