import XCTest
import UIKit
@testable import xabber

final class DataStorageControlsTests: XCTestCase {
    func testIndependentMediaPreferencesAndLegacyDefaults() throws {
        let suite = "DataStorageControlsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DataStoragePreferences(defaults: defaults)
        XCTAssertTrue(preferences.enabled(.video, for: .privateChat))
        XCTAssertTrue(preferences.enabled(.file, for: .privateChat))
        XCTAssertFalse(preferences.enabled(.voice, for: .privateChat))
        XCTAssertFalse(preferences.enabled(.audio, for: .privateChat))
        preferences.setEnabled(true, .voice, for: .group)
        preferences.setEnabled(false, .video, for: .privateChat)
        let reloaded = DataStoragePreferences(defaults: defaults)
        XCTAssertTrue(reloaded.enabled(.voice, for: .group))
        XCTAssertFalse(reloaded.enabled(.voice, for: .privateChat))
        XCTAssertFalse(reloaded.enabled(.video, for: .privateChat))
        XCTAssertTrue(reloaded.enabled(.video, for: .group))
    }

    func testSelectionUsesDistinctAudioAndFileToggles() throws {
        let suite = "DataStorageSelectionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = DataStoragePreferences(defaults: defaults)
        prefs.setEnabled(true, .voice, for: .privateChat)
        prefs.setEnabled(false, .audio, for: .privateChat)
        XCTAssertTrue(DataStorageMediaPolicy.shouldPreload(media: .voice, kind: .privateChat, preferences: prefs, bytes: 42))
        XCTAssertFalse(DataStorageMediaPolicy.shouldPreload(media: .audio, kind: .privateChat, preferences: prefs, bytes: 42))
        XCTAssertTrue(DataStorageMediaPolicy.shouldPreload(media: .file, kind: .privateChat, preferences: prefs, bytes: 42))
        XCTAssertFalse(DataStorageMediaPolicy.shouldPreload(media: .voice, kind: .group, preferences: prefs, bytes: 42))
    }

    @MainActor
    func testStorageUsageShowsChartAndExplicitClearButtons() throws {
        let controller = DataStorageSettingsViewController()
        controller.loadViewIfNeeded()
        let graphCell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertNotNil(find(in: graphCell, identifier: "dataStorage.cache.usageChart"))
        for row in 1...4 {
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            XCTAssertEqual(cell.accessoryType, .none)
            let button = try XCTUnwrap(cell.accessoryView as? UIButton)
            XCTAssertNotNil(button.image(for: .normal))
            XCTAssertNil(button.title(for: .normal))
            XCTAssertEqual(button.tintColor, .systemRed)
            button.layoutIfNeeded()
            let imageView = try XCTUnwrap(button.imageView)
            XCTAssertEqual(button.bounds.size, CGSize(width: 44, height: 44))
            XCTAssertEqual(imageView.frame.size, CGSize(width: 24, height: 24))
            XCTAssertEqual(imageView.tintColor, .systemRed)
            XCTAssertEqual(imageView.tintAdjustmentMode, .normal)
            button.isEnabled = false
            button.layoutIfNeeded()
            XCTAssertEqual(imageView.tintColor, .systemRed)
            XCTAssertEqual(imageView.tintAdjustmentMode, .normal)
            button.isEnabled = true
            XCTAssertEqual(imageView.tintColor, .systemRed)
            XCTAssertEqual(button.accessibilityIdentifier, "dataStorage.cache.clear.\(row)")
        }
    }

    @MainActor
    func testMaximumCacheSliderSnapsToHalfGigabyteAndAllowsDisabling() throws {
        let suite = "DataStorageSliderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = DataStoragePreferences(defaults: defaults)
        let controller = DataStorageSettingsViewController(preferences: prefs)
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        let indexPath = IndexPath(row: 1, section: 1)
        let cell = controller.tableView(controller.tableView, cellForRowAt: indexPath)
        let slider = try XCTUnwrap(find(in: cell, identifier: "dataStorage.maximum.slider") as? UISlider)
        controller.tableView(controller.tableView, didSelectRowAt: indexPath)
        XCTAssertTrue(navigation.topViewController === controller)
        XCTAssertEqual(slider.minimumValue, 0)
        XCTAssertEqual(slider.maximumValue, 20)
        slider.setValue(3.2, animated: false)
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        XCTAssertEqual(prefs.maximumBytes, 1_500_000_000)
        slider.setValue(0, animated: false)
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        XCTAssertEqual(prefs.maximumBytes, 0)
    }

    @MainActor
    func testAutomaticDownloadRowsHaveNoSummaryAndStillNavigate() {
        let controller = DataStorageSettingsViewController()
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        for row in 0..<3 {
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: row, section: 2))
            XCTAssertNil(cell.detailTextLabel?.text)
            XCTAssertEqual(cell.accessoryType, .disclosureIndicator)
        }
        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 0, section: 2))
        XCTAssertFalse(navigation.topViewController === controller)
    }

    @MainActor
    func testChatSettingsShowIndependentTogglesForEveryMediaType() throws {
        let controller = DataStorageSettingsViewController()
        let navigation = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        controller.tableView(controller.tableView, didSelectRowAt: IndexPath(row: 0, section: 2))
        let chat = try XCTUnwrap(navigation.topViewController as? UITableViewController)
        chat.loadViewIfNeeded()
        XCTAssertEqual(chat.tableView.numberOfRows(inSection: 0), 5)
        for row in 0..<5 {
            let cell = chat.tableView(chat.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            XCTAssertNotNil(cell.accessoryView as? UISwitch)
        }
    }

    private func find(in root: UIView, identifier: String) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        return root.subviews.lazy.compactMap { self.find(in: $0, identifier: identifier) }.first
    }
}
