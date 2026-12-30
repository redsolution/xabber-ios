import UIKit
import XCTest
@testable import xabber

final class NotificationsSettingsViewControllerTests: XCTestCase {
    @MainActor
    private final class RootSettingsIconDataSource: NSObject, UITableViewDataSource {
        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            1
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "RootSettingsIcon", for: indexPath)
            cell.textLabel?.text = L10n.text("account_settings_notificaions", fallback: "Notifications")
            cell.imageView?.image = imageLiteral(
                "custom.bell.square.fill",
                dimension: SettingsMenuIconMetrics.dimension
            )
            cell.tintColor = .systemGreen
            cell.accessoryType = .disclosureIndicator
            return cell
        }
    }

    private final class Store: NotificationsSettingsStoring {
        var boolValues: [String: Bool]
        private(set) var boolWrites: [(key: String, value: Bool)] = []

        init(boolValues: [String: Bool] = [
            "notification_in_app_sound": true,
            "notification_in_app_alert_last_chats": false
        ]) {
            self.boolValues = boolValues
        }

        func bool(for key: String, default defaultValue: Bool) -> Bool {
            boolValues[key] ?? defaultValue
        }

        func setBool(_ value: Bool, for key: String) {
            boolValues[key] = value
            boolWrites.append((key: key, value: value))
        }
    }

    @MainActor
    func testNotificationsSettingsShowsTypeInAppAndSystemActionSections() throws {
        let controller = NotificationsSettingsViewController(store: Store())
        controller.loadViewIfNeeded()

        XCTAssertEqual(controller.tableView.numberOfSections, 3)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 0), 3)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 1), 2)
        XCTAssertEqual(controller.tableView.numberOfRows(inSection: 2), 1)

        let messagesCell = cell(from: controller, row: 0, section: 0)
        let invitesCell = cell(from: controller, row: 1, section: 0)
        let subscriptionRequestsCell = cell(from: controller, row: 2, section: 0)
        let inAppSoundCell = cell(from: controller, row: 0, section: 1)
        let systemSettingsCell = cell(from: controller, row: 0, section: 2)

        XCTAssertEqual(messagesCell.accessibilityIdentifier, "notifications.messages")
        XCTAssertEqual(invitesCell.accessibilityIdentifier, "notifications.invites")
        XCTAssertEqual(subscriptionRequestsCell.accessibilityIdentifier, "notifications.subscriptionRequests")
        XCTAssertEqual(inAppSoundCell.accessibilityIdentifier, "notifications.inAppSounds")
        XCTAssertEqual(controller.tableView.accessibilityIdentifier, "notifications.settings.table")
        let banners = cell(from: controller, row: 1, section: 1)
        XCTAssertEqual(banners.accessibilityIdentifier, "notifications.bannersOnChats")
        for (row, title) in [
            (inAppSoundCell, L10n.text("notification_settings__title__in_app_sounds", fallback: "In-App Sounds")),
            (banners, L10n.text("notification_settings__title__show_banners_in_chats", fallback: "Show Banners in Chats"))
        ] {
            let switchID = try XCTUnwrap(row.accessibilityIdentifier) + ".switch"
            let control = try XCTUnwrap(descendant(in: row, accessibilityIdentifier: switchID) as? UISwitch)
            let label = try XCTUnwrap(row.contentView.subviews.compactMap { $0 as? UILabel }.first)
            XCTAssertFalse(row.isAccessibilityElement)
            XCTAssertFalse(label.isAccessibilityElement)
            XCTAssertEqual(label.text, title)
            XCTAssertTrue(control.isAccessibilityElement && control.isEnabled)
            XCTAssertEqual(control.accessibilityLabel, title)
        }
        XCTAssertEqual(systemSettingsCell.accessibilityIdentifier, "notifications.systemSettings")
        XCTAssertEqual(
            controller.tableView(controller.tableView, titleForHeaderInSection: 0),
            L10n.text("notifications_settings__sounds__title", fallback: "Notification Sounds")
        )
        XCTAssertEqual(
            controller.tableView(controller.tableView, titleForFooterInSection: 0),
            L10n.text("notifications_settings__sounds__footer", fallback: "Turn sounds on or off independently for each notification type.")
        )
    }

    @MainActor
    func testNotificationTypeSwitchesDefaultOnAndUseSettingsSizedIcons() throws {
        let runtime = LocalizationRuntime.shared
        let previous = runtime.context
        defer { runtime.replaceContext(previous) }
        for language in [SupportedLanguage.english, .russian] {
            runtime.replaceContext(selection: .fixed(language), locale: Locale(identifier: language.rawValue))
            XCTAssertEqual(runtime.context.resolvedLanguage, language)
            for size in [UIContentSizeCategory.large, .extraExtraExtraLarge] {
                try checkNotificationRows(language: language, size: size)
            }
        }
    }

    @MainActor
    private func checkNotificationRows(language: SupportedLanguage, size: UIContentSizeCategory) throws {
        let scene = try requireHostedForegroundWindowScene()
        let window = UIWindow(windowScene: scene)
        let host = HostedTestWindowRootController()
        window.rootViewController = host
        let controller = NotificationsSettingsViewController(store: Store())
        host.addChild(controller)
        if #available(iOS 17.0, *) {
            controller.traitOverrides.preferredContentSizeCategory = size
        } else {
            host.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: size), forChild: controller)
        }
        let rootSource = RootSettingsIconDataSource()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            withExtendedLifetime(rootSource) {}
        }
        controller.view.frame = host.view.bounds
        host.view.addSubview(controller.view)
        controller.didMove(toParent: host)
        let table = controller.tableView
        let root = UITableView(frame: CGRect(x: 0, y: 0, width: host.view.bounds.width, height: 130), style: .insetGrouped)
        root.register(UITableViewCell.self, forCellReuseIdentifier: "RootSettingsIcon")
        root.dataSource = rootSource
        table.tableHeaderView = root
        window.isHidden = false
        host.waitForAppearance()
        window.layoutIfNeeded()
        table.reloadData()
        table.layoutIfNeeded()
        root.layoutIfNeeded()

        let scale = window.screen.scale
        let rootCell = try XCTUnwrap(root.cellForRow(at: IndexPath(row: 0, section: 0)))
        let reference = try XCTUnwrap(rootCell.imageView)
        XCTAssertTrue(reference.window === window)
        XCTAssertEqual(root.bounds.width, table.bounds.width, accuracy: 1 / scale)
        XCTAssertEqual(reference.traitCollection.preferredContentSizeCategory, size)
        let target = try visibleIconPixels(reference, scale: scale)

        let rows = [
            ("notifications.messages", L10n.text("notification_settings__title__messages", fallback: "Messages")),
            ("notifications.invites", L10n.text("notification_settings__title__invites", fallback: "Invites")),
            ("notifications.subscriptionRequests", L10n.text("notification_settings__title__subscription_requests", fallback: "Subscription Requests"))
        ]
        XCTAssertEqual(SettingsMenuIconMetrics.dimension, 24)
        var initialCells = Set<ObjectIdentifier>()
        var reused = false
        for pass in 0...1 {
            if pass == 1 {
                table.reloadData()
                table.layoutIfNeeded()
            }
            for (index, row) in rows.enumerated() {
                let cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: index, section: 0)))
                if pass == 0 { initialCells.insert(ObjectIdentifier(cell)) }
                else if initialCells.contains(ObjectIdentifier(cell)) { reused = true }
                let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
                let icon = try XCTUnwrap(cell.imageView)
                let label = try XCTUnwrap(cell.textLabel)
                XCTAssertEqual(cell.accessibilityIdentifier, row.0)
                XCTAssertEqual(label.text, row.1)
                XCTAssertEqual(toggle.accessibilityIdentifier, row.0 + ".switch")
                XCTAssertEqual(icon.accessibilityIdentifier, row.0 + ".icon")
                XCTAssertFalse(cell.isAccessibilityElement)
                XCTAssertFalse(icon.isAccessibilityElement)
                XCTAssertFalse(label.isAccessibilityElement)
                XCTAssertTrue(toggle.isAccessibilityElement && toggle.isEnabled)
                XCTAssertEqual(toggle.accessibilityLabel, L10n.format(
                    "notifications_settings__accessibility_label__value_notification_sound",
                    fallback: "%@ Notification Sound", arguments: [row.1]
                ))
                XCTAssertEqual(toggle.isOn, pass == 0 || index != 1)
                XCTAssertTrue(icon.window === window)
                XCTAssertEqual(icon.traitCollection.displayScale, scale)
                XCTAssertEqual(icon.traitCollection.preferredContentSizeCategory, size)
                XCTAssertEqual(icon.contentMode, reference.contentMode)
                let pixels = try visibleIconPixels(icon, scale: scale)
                let textFrame = label.convert(label.bounds, to: cell)
                let switchFrame = toggle.convert(toggle.bounds, to: cell)
                let imageFrame = icon.convert(icon.bounds, to: cell)
                let untruncated = UILabel()
                untruncated.font = label.font
                untruncated.numberOfLines = 0
                untruncated.text = row.1
                let limit = CGSize(width: textFrame.width, height: CGFloat.greatestFiniteMagnitude)
                let required = untruncated.sizeThatFits(limit)
                let fitted = label.sizeThatFits(limit)
                let context = "\(row.0) \(language.rawValue) \(size.rawValue) at \(scale)x, frame \(textFrame.size), needed \(required)"
                XCTAssertGreaterThanOrEqual(fitted.height + 1 / scale, required.height, context)
                XCTAssertGreaterThanOrEqual(textFrame.height + 1 / scale, required.height, context)
                XCTAssertLessThanOrEqual(fitted.width, textFrame.width + 1 / scale, context)
                XCTAssertEqual(pixels.width, target.width, accuracy: 1, context)
                XCTAssertEqual(pixels.height, target.height, accuracy: 1, context)
                XCTAssertGreaterThan(textFrame.width, 0)
                XCTAssertFalse(textFrame.intersects(switchFrame))
                XCTAssertFalse(textFrame.intersects(imageFrame))
                XCTAssertTrue(cell.bounds.contains(switchFrame))
                XCTAssertEqual(label.font.pointSize, UIFont.preferredFont(forTextStyle: .body, compatibleWith: label.traitCollection).pointSize)
                if pass == 0 && index == 1 {
                    toggle.setOn(false, animated: false)
                    toggle.sendActions(for: .valueChanged)
                }
            }
        }
        XCTAssertTrue(reused)
    }

    @MainActor
    private func visibleIconPixels(_ icon: UIImageView, scale: CGFloat) throws -> CGSize {
        icon.layer.displayIfNeeded()
        let width = Int(ceil(icon.bounds.width * scale))
        let height = Int(ceil(icon.bounds.height * scale))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.scaleBy(x: scale, y: scale)
        icon.layer.render(in: context)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var bounds = CGRect.null
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                // Ignore transparent padding and the antialiased fringe of the tinted tile.
                guard pixels[p + 3] >= 128,
                      max(pixels[p], pixels[p + 1], pixels[p + 2]) - min(pixels[p], pixels[p + 1], pixels[p + 2]) > 16 else { continue }
                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        XCTAssertFalse(bounds.isEmpty, "A settings icon must draw a coloured tile")
        return bounds.size
    }

    @MainActor
    func testSystemSettingsIsLeftAlignedButtonSectionWithoutHeaderIconOrDisclosureIndicator() throws {
        let controller = NotificationsSettingsViewController(store: Store())
        controller.loadViewIfNeeded()
        let systemCell = cell(from: controller, row: 0, section: 2)
        systemCell.bounds = CGRect(x: 0, y: 0, width: 390, height: 60)
        systemCell.setNeedsLayout()
        systemCell.layoutIfNeeded()

        XCTAssertNil(
            controller.tableView(controller.tableView, titleForHeaderInSection: 2)
        )
        let title = L10n.text("notification_settings__title__open_ios_notification_settings", fallback: "Open iOS Notification Settings")
        XCTAssertEqual(systemCell.textLabel?.text, title)
        XCTAssertEqual(systemCell.accessibilityLabel, title)
        XCTAssertEqual(systemCell.textLabel?.textAlignment, .left)
        XCTAssertEqual(systemCell.accessoryType, .none)
        XCTAssertNil(systemCell.accessoryView)
        XCTAssertNil(systemCell.imageView?.image)
        XCTAssertNil(
            descendant(
                in: systemCell,
                accessibilityIdentifier: "notifications.systemSettings.icon"
            )
        )
        XCTAssertTrue(systemCell.accessibilityTraits.contains(.button))
    }

    @MainActor
    func testChangingNotificationTypesPersistsEachIndependentPreference() throws {
        let store = Store(boolValues: [
            "notification_message_enabled": true,
            "notification_invite_enabled": false,
            "notification_subscription_request_enabled": true
        ])
        let controller = NotificationsSettingsViewController(store: store)
        controller.loadViewIfNeeded()

        let changes: [(row: Int, identifier: String, value: Bool, key: String)] = [
            (0, "notifications.messages", false, "notification_message_enabled"),
            (1, "notifications.invites", true, "notification_invite_enabled"),
            (2, "notifications.subscriptionRequests", false, "notification_subscription_request_enabled")
        ]

        for change in changes {
            let cell = cell(from: controller, row: change.row, section: 0)
            let typeSwitch = try XCTUnwrap(cell.accessoryView as? UISwitch)
            XCTAssertEqual(
                typeSwitch.accessibilityIdentifier,
                change.identifier + ".switch"
            )
            XCTAssertEqual(
                typeSwitch.isOn,
                store.boolValues[change.key],
                "The switch must render its independently persisted initial value"
            )
            typeSwitch.setOn(change.value, animated: false)
            typeSwitch.sendActions(for: .valueChanged)
        }

        XCTAssertEqual(store.boolWrites.count, 3)
        for (index, change) in changes.enumerated() {
            XCTAssertEqual(store.boolWrites[index].key, change.key)
            XCTAssertEqual(store.boolWrites[index].value, change.value)
            XCTAssertEqual(store.boolValues[change.key], change.value)
        }
    }

    func testNotificationSoundPreferencesMapRoutesAndCategoriesIndependently() {
        let values = [
            NotificationSoundPreference.messages.rawValue: false,
            NotificationSoundPreference.invites.rawValue: true,
            NotificationSoundPreference.subscriptionRequests.rawValue: false
        ]
        let preferences = NotificationSoundPreferences { values[$0] }

        XCTAssertFalse(preferences.isEnabled(for: .message))
        XCTAssertTrue(preferences.isEnabled(for: .groupInvite))
        XCTAssertFalse(preferences.isEnabled(for: .subscriptionRequest))
        XCTAssertTrue(preferences.isEnabled(for: .verificationRequest))
        XCTAssertFalse(
            preferences.isEnabled(
                forCategoryIdentifier: PushNotificationCategory.message
            )
        )
        XCTAssertFalse(
            preferences.isEnabled(
                forCategoryIdentifier: PushNotificationCategory.pushMessage
            )
        )
        XCTAssertTrue(
            preferences.isEnabled(
                forCategoryIdentifier: PushNotificationCategory.invite
            )
        )
        XCTAssertFalse(
            preferences.isEnabled(
                forCategoryIdentifier: PushNotificationCategory.subscription
            )
        )
        XCTAssertTrue(
            preferences.isEnabled(
                forCategoryIdentifier: PushNotificationCategory.verification
            )
        )
        XCTAssertTrue(
            preferences.isEnabled(
                routeKind: .message,
                categoryIdentifier: PushNotificationCategory.invite
            ),
            "A known category must win over legacy route inference"
        )
        XCTAssertTrue(
            preferences.isEnabled(
                routeKind: .message,
                categoryIdentifier: PushNotificationCategory.verification
            ),
            "Verification alerts are outside the user-controlled types"
        )
    }

    func testMissingNotificationSoundPreferencesDefaultToEnabled() {
        let preferences = NotificationSoundPreferences { _ in nil }

        XCTAssertTrue(preferences.isEnabled(for: .message))
        XCTAssertTrue(preferences.isEnabled(for: .groupInvite))
        XCTAssertTrue(preferences.isEnabled(for: .subscriptionRequest))
    }

    func testForegroundPresentationKeepsBannerWhenTypeSoundIsDisabled() {
        XCTAssertEqual(
            NotificationForegroundPresentationPolicy.options(
                showsBanner: true,
                playsSound: false
            ),
            [.banner]
        )
        XCTAssertEqual(
            NotificationForegroundPresentationPolicy.options(
                showsBanner: true,
                playsSound: true
            ),
            [.banner, .sound]
        )
        XCTAssertEqual(
            NotificationForegroundPresentationPolicy.options(
                showsBanner: false,
                playsSound: true
            ),
            []
        )
    }

    @MainActor
    func testChangingInAppSoundPersistsExistingNotificationPreference() throws {
        let store = Store()
        let controller = NotificationsSettingsViewController(store: store)
        controller.loadViewIfNeeded()
        let cell = cell(from: controller, row: 0, section: 1)
        let soundSwitch = try XCTUnwrap(
            descendant(in: cell, accessibilityIdentifier: "notifications.inAppSounds.switch") as? UISwitch
        )

        soundSwitch.setOn(false, animated: false)
        soundSwitch.sendActions(for: .valueChanged)

        XCTAssertEqual(store.boolValues["notification_in_app_sound"], false)
    }

    @MainActor
    private func cell(
        from controller: NotificationsSettingsViewController,
        row: Int,
        section: Int
    ) -> UITableViewCell {
        controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: row, section: section)
        )
    }

    private func descendant(in root: UIView, accessibilityIdentifier: String) -> UIView? {
        if root.accessibilityIdentifier == accessibilityIdentifier {
            return root
        }
        for subview in root.subviews {
            if let match = descendant(in: subview, accessibilityIdentifier: accessibilityIdentifier) {
                return match
            }
        }
        return nil
    }
}
