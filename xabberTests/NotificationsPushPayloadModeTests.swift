import XCTest
import UIKit
@testable import xabber

final class NotificationsPushPayloadModeTests: XCTestCase {
    private final class SoundStore: NotificationsSettingsStoring {
        func bool(for key: String, default defaultValue: Bool) -> Bool { defaultValue }
        func setBool(_ value: Bool, for key: String) {}
    }

    private final class ModeStore {
        var value: PushPayloadMode
        private(set) var writes: [PushPayloadMode] = []
        init(_ value: PushPayloadMode) { self.value = value }
        func set(_ value: PushPayloadMode) { self.value = value; writes.append(value) }
    }

    @MainActor
    func testPrivacyContainsPushNotificationsSectionAndNotificationsDoesNot() throws {
        let privacy = makeController(mode: ModeStore(.summary))
        let title = L10n.text("settings_account__label_push_notifications", fallback: "Push notifications")
        let section = try XCTUnwrap(privacy.datasource.firstIndex { $0.title == title })
        XCTAssertEqual(privacy.tableView(privacy.tableView, numberOfRowsInSection: section), 2)
        XCTAssertEqual(
            privacy.tableView(privacy.tableView, titleForFooterInSection: section),
            L10n.text("notifications_settings__payload_mode__footer", fallback: "Choose preferred push content. Full can include the message; partial loads it when needed.")
        )
        XCTAssertEqual(privacy.datasource.count, 3)

        let notifications = NotificationsSettingsViewController(store: SoundStore())
        notifications.loadViewIfNeeded()
        let cells = (0..<notifications.numberOfSections(in: notifications.tableView)).flatMap { section in
            (0..<notifications.tableView(notifications.tableView, numberOfRowsInSection: section)).map { row in
                notifications.tableView(notifications.tableView, cellForRowAt: IndexPath(row: row, section: section))
            }
        }
        XCTAssertFalse(cells.contains { $0.accessibilityIdentifier?.hasPrefix("notifications.payloadMode.") == true })
        for identifier in ["notifications.messages", "notifications.invites", "notifications.subscriptionRequests", "notifications.inAppSounds", "notifications.bannersOnChats", "notifications.systemSettings"] {
            XCTAssertEqual(cells.filter { $0.accessibilityIdentifier == identifier }.count, 1)
        }
    }

    @MainActor
    func testExactlyOnePayloadChoiceIsSelectedAndVoiceOverIdentifiesBothChoices() throws {
        let controller = makeController(mode: ModeStore(.summary))
        let full = try choiceCell(in: controller, identifier: "notifications.payloadMode.full")
        let partial = try choiceCell(in: controller, identifier: "notifications.payloadMode.partial")
        XCTAssertEqual([full, partial].filter { $0.accessoryType == .checkmark }.count, 1)
        for cell in [full, partial] {
            XCTAssertTrue(cell.isAccessibilityElement)
            XCTAssertFalse(cell.accessibilityLabel?.isEmpty ?? true)
            XCTAssertTrue(cell.accessibilityTraits.contains(.button))
            XCTAssertEqual(cell.accessibilityTraits.contains(.selected), cell.accessoryType == .checkmark)
            let label = try XCTUnwrap(cell.textLabel)
            XCTAssertTrue(label.adjustsFontForContentSizeCategory)
            XCTAssertEqual(label.numberOfLines, 0)
        }
    }

    @MainActor
    func testSummaryPreferenceSelectsPartialAndFullPreferenceSelectsFull() throws {
        for mode in [PushPayloadMode.summary, .full] {
            let controller = makeController(mode: ModeStore(mode))
            let full = try choiceCell(in: controller, identifier: "notifications.payloadMode.full")
            let partial = try choiceCell(in: controller, identifier: "notifications.payloadMode.partial")
            XCTAssertEqual(full.accessoryType, mode == .full ? .checkmark : .none)
            XCTAssertEqual(partial.accessoryType, mode == .summary ? .checkmark : .none)
            XCTAssertEqual(full.textLabel?.text, L10n.text("notifications_settings__payload_mode__full", fallback: "Full"))
            XCTAssertEqual(partial.textLabel?.text, L10n.text("notifications_settings__payload_mode__partial", fallback: "Partial"))
        }
    }

    @MainActor
    func testSelectingPayloadModesPublishesTypedPreferenceOnce() throws {
        let modes = ModeStore(.summary)
        let controller = makeController(mode: modes)
        try select("notifications.payloadMode.full", in: controller)
        XCTAssertEqual(modes.writes, [.full])
        XCTAssertEqual(try choiceCell(in: controller, identifier: "notifications.payloadMode.full").accessoryType, .checkmark)
        XCTAssertEqual(try choiceCell(in: controller, identifier: "notifications.payloadMode.partial").accessoryType, .none)
        try select("notifications.payloadMode.partial", in: controller)
        XCTAssertEqual(modes.writes, [.full, .summary])
        XCTAssertEqual(try choiceCell(in: controller, identifier: "notifications.payloadMode.partial").accessoryType, .checkmark)
    }

    @MainActor
    func testSelectingCurrentPayloadModeDoesNotPublishAnotherPreferenceChange() throws {
        for (mode, identifier) in [(PushPayloadMode.full, "notifications.payloadMode.full"), (.summary, "notifications.payloadMode.partial")] {
            let modes = ModeStore(mode)
            let controller = makeController(mode: modes)
            try select(identifier, in: controller)
            try select(identifier, in: controller)
            XCTAssertTrue(modes.writes.isEmpty)
            XCTAssertEqual(try choiceCell(in: controller, identifier: identifier).accessoryType, .checkmark)
        }
    }

    @MainActor
    func testReturningToPrivacyReadsChangedPreference() throws {
        let modes = ModeStore(.summary)
        let controller = makeController(mode: modes)
        XCTAssertEqual(try choiceCell(in: controller, identifier: "notifications.payloadMode.partial").accessoryType, .checkmark)
        modes.value = .full
        controller.viewWillAppear(false)
        XCTAssertEqual(try choiceCell(in: controller, identifier: "notifications.payloadMode.full").accessoryType, .checkmark)
        XCTAssertEqual(try choiceCell(in: controller, identifier: "notifications.payloadMode.partial").accessoryType, .none)
    }

    @MainActor
    func testRecreatedPrivacyReadsDurablyStoredSummaryWireValueAsPartial() throws {
        let suiteName = "tests.privacy.payload-mode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "notification_push_payload_mode"
        defaults.set(PushPayloadMode.full.rawValue, forKey: key)
        func makeStoredController(_ defaults: UserDefaults) -> PrivacySettingsViewController {
            let controller = PrivacySettingsViewController()
            controller.payloadModeProvider = { PushPayloadMode(rawValue: defaults.string(forKey: key) ?? "") ?? .summary }
            controller.payloadModeSetter = { defaults.set($0.rawValue, forKey: key) }
            prepare(controller)
            return controller
        }
        let controller = makeStoredController(defaults)
        try select("notifications.payloadMode.partial", in: controller)
        XCTAssertEqual(defaults.string(forKey: key), "summary")
        let reopened = makeStoredController(try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        XCTAssertEqual(try choiceCell(in: reopened, identifier: "notifications.payloadMode.partial").accessoryType, .checkmark)
        XCTAssertEqual(try choiceCell(in: reopened, identifier: "notifications.payloadMode.full").accessoryType, .none)
    }

    @MainActor
    private func makeController(mode: ModeStore) -> PrivacySettingsViewController {
        let controller = PrivacySettingsViewController()
        controller.payloadModeProvider = { mode.value }
        controller.payloadModeSetter = { mode.set($0) }
        prepare(controller)
        return controller
    }

    @MainActor
    private func prepare(_ controller: PrivacySettingsViewController) {
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 2_000)
        controller.viewWillAppear(false)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
    }

    @MainActor
    private func choiceIndexPath(_ identifier: String, in controller: PrivacySettingsViewController) throws -> IndexPath {
        let section = try XCTUnwrap(controller.datasource.firstIndex { $0.section == .pushNotifications })
        let key = identifier == "notifications.payloadMode.full" ? PushPayloadMode.full.rawValue : PushPayloadMode.summary.rawValue
        let row = try XCTUnwrap(controller.datasource[section].childs.firstIndex { $0.key == key })
        return IndexPath(row: row, section: section)
    }

    @MainActor
    private func select(_ identifier: String, in controller: PrivacySettingsViewController) throws {
        let path = try choiceIndexPath(identifier, in: controller)
        controller.tableView(controller.tableView, didSelectRowAt: path)
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
    }

    @MainActor
    private func choiceCell(in controller: PrivacySettingsViewController, identifier: String) throws -> UITableViewCell {
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
        let path = try choiceIndexPath(identifier, in: controller)
        let cell = try XCTUnwrap(controller.tableView.cellForRow(at: path))
        XCTAssertEqual(cell.accessibilityIdentifier, identifier)
        return cell
    }
}
