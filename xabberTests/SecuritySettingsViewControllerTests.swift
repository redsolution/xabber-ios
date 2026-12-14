import UIKit
import RealmSwift
import XCTest
@testable import xabber

final class SecuritySettingsViewControllerTests: XCTestCase {
    @MainActor
    func testGeneralSettingsFollowRequestedOrder() {
        let rows = SettingsViewController.makeSettingsRows()
        XCTAssertEqual(rows.map { $0.title ?? "" }, [
            L10n.text("category_interface", fallback: "Interface"),
            L10n.text("account_settings_notificaions", fallback: "Notifications"),
            SettingsViewController.Datasource.Section.privacy.description(),
            SettingsViewController.Datasource.Section.security.description(),
            L10n.text("settings__title__data_and_storage", fallback: "Data and storage"),
            L10n.text("settings__menu_item__interface_language", fallback: "Interface language"),
            L10n.text("account_settings_developer", fallback: "Developer")
        ])
    }

    @MainActor
    func testStorageAndSafetySymbolsAreAvailableAndStorageUsesItsSymbol() throws {
        let storage = try XCTUnwrap(SettingsViewController.makeSettingsRows().first { $0.key == .dataStorage })
        XCTAssertEqual(storage.icon, "custom.opticaldiscdrive.square.fill")
        XCTAssertNotNil(imageLiteral("custom.opticaldiscdrive.square.fill", dimension: SettingsMenuIconMetrics.dimension))
        XCTAssertNotNil(imageLiteral("custom.exclamationmark.bubble.square.fill", dimension: SettingsMenuIconMetrics.dimension))
    }

    @MainActor
    func testSettingsRowsUseStorageAndSafetySymbols() throws {
        let realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: UUID().uuidString))
        let account = AccountStorageItem()
        account.jid = "icons@example.test"
        account.username = "Icons"
        try realm.write { realm.add(account) }
        let controller = SettingsViewController()
        controller.accounts = realm.objects(AccountStorageItem.self)
        controller.load()
        let rows = controller.datasource.flatMap(\.childs)
        XCTAssertEqual(rows.first { $0.key == .dataStorage }?.icon, "custom.opticaldiscdrive.square.fill")
        XCTAssertEqual(rows.first { $0.key == .safetyReporting }?.icon, "custom.exclamationmark.bubble.square.fill")
    }

    @MainActor
    func testAccountRowsKeepProfileCloudProxyAndDevicesInOrder() {
        let rows = SettingsViewController.makeAccountRows(accountColorLocked: false)
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows[0].viewController == SimpleTableViewController.self)
        XCTAssertEqual(rows[1].key, .manageStorage)
        XCTAssertEqual(rows[2].key, .privacyProxy)
        XCTAssertEqual(rows[3].key, .accountSessions)
    }

    @MainActor
    func testSecurityDoesNotContainPrivacyProxy() {
        let controller = SecuritySettingsViewController(owners: ["alice@example.com"], proxyPolicy: .manual) { _ in
            self.makeSettings(availability: .notAdvertised)
        }
        controller.loadViewIfNeeded()
        let sectionTitles = (0..<controller.numberOfSections(in: controller.tableView)).compactMap {
            controller.tableView(controller.tableView, titleForHeaderInSection: $0)
        }
        XCTAssertFalse(sectionTitles.contains(L10n.text("settings__proxy__title", fallback: "Privacy proxy")))
    }

    @MainActor
    func testYubikeyAppearsInSecurityOnlyWhenEnabledInCommonConfig() {
        let previous = CommonConfigManager.shared.config.use_yubikey
        defer { CommonConfigManager.shared.config.use_yubikey = previous }

        CommonConfigManager.shared.config.use_yubikey = false
        let disabled = SecuritySettingsViewController(owners: ["alice@example.com"])
        disabled.loadViewIfNeeded()
        XCTAssertEqual(disabled.numberOfSections(in: disabled.tableView), 4)

        CommonConfigManager.shared.config.use_yubikey = true
        let enabled = SecuritySettingsViewController(owners: ["alice@example.com"])
        enabled.loadViewIfNeeded()
        XCTAssertEqual(enabled.numberOfSections(in: enabled.tableView), 5)
        guard enabled.numberOfSections(in: enabled.tableView) == 5 else { return }
        let cell = enabled.tableView(enabled.tableView, cellForRowAt: IndexPath(row: 0, section: 4))
        XCTAssertEqual(cell.accessibilityIdentifier, "settings.security.yubikey")
        XCTAssertEqual(cell.textLabel?.text, L10n.text("settings__title__yubikey_signature", fallback: "YubiKey signature"))
        XCTAssertEqual(cell.accessoryType, .disclosureIndicator)
        var tappedYubikey = false
        enabled.onYubikeyPressed = { tappedYubikey = true }
        enabled.tableView(enabled.tableView, didSelectRowAt: IndexPath(row: 0, section: 4))
        XCTAssertTrue(tappedYubikey)

        let proxy = SecuritySettingsViewController(owners: ["alice@example.com"], mode: .privacyProxy)
        proxy.loadViewIfNeeded()
        for section in 0..<proxy.numberOfSections(in: proxy.tableView) {
            for row in 0..<proxy.tableView(proxy.tableView, numberOfRowsInSection: section) {
                let cell = proxy.tableView(proxy.tableView, cellForRowAt: IndexPath(row: row, section: section))
                XCTAssertNotEqual(cell.accessibilityIdentifier, "settings.security.yubikey")
            }
        }
    }

    @MainActor
    func testPremiumScreenLockOpensCabinetFeatureForSelectedOwner() throws {
        let manager = CommonConfigManager.shared
        let previous = manager.config
        defer { manager.config = previous }
        manager.config.show_screen_lock_option = true
        manager.config.required_touch_id_or_password = false
        manager.config.premium_features = ["screen_lock"]
        manager.config.support_xabber_account = true
        manager.config.xabber_account_url = "https://account.example.test:8443/cabinet?theme=dark#/billing/"
        for subscriptions in [false, true] {
            manager.config.support_subscribtions = subscriptions
            let security = SecuritySettingsViewController(owners: ["alice@example.com", "bob@example.com"])
            security.jid = "bob@example.com"
            let navigation = ScreenLockNavigationSpy(rootViewController: security)
            security.tableView(security.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))

            let cabinet = try XCTUnwrap(navigation.cabinet)
            XCTAssertEqual(cabinet.owner, security.jid)
            XCTAssertEqual(cabinet.jid, security.jid)
            XCTAssertEqual(cabinet.initialURL?.absoluteString,
                           "https://account.example.test:8443/cabinet/?theme=dark&platform=ios#/feature/screen-lock/")
        }
    }

    @MainActor
    func testFreeScreenLockOpensDirectlyWithSubscriptionsEnabled() {
        let previous = CommonConfigManager.shared.config
        defer { CommonConfigManager.shared.config = previous }
        var config = previous
        config.show_screen_lock_option = true
        config.required_touch_id_or_password = false
        config.support_subscribtions = true
        config.premium_features = ["auto_delete_messages", "media_upload_quota", "appearance"]
        CommonConfigManager.shared.config = config
        XCTAssertEqual(PasscodeLockPolicy.access(config: config, hasActiveSubscription: false), .available)

        let security = SecuritySettingsViewController(owners: ["alice@example.com"])
        let navigation = UINavigationController(rootViewController: security)
        security.loadViewIfNeeded()
        let row = IndexPath(row: 0, section: 0)
        let cell = security.tableView(security.tableView, cellForRowAt: row)
        XCTAssertEqual(cell.accessibilityIdentifier, "settings.security.screenLock")
        security.tableView(security.tableView, didSelectRowAt: row)

        XCTAssertTrue(navigation.topViewController is ScreenLockViewController)
    }

    @MainActor
    func testSecurityShowsScreenLockFileEncryptionAndPhotoMetadata() {
        let previous = CommonConfigManager.shared.config.use_yubikey
        CommonConfigManager.shared.config.use_yubikey = false
        defer { CommonConfigManager.shared.config.use_yubikey = previous }
        let controller = SecuritySettingsViewController(owners: ["alice@example.com"], proxyPolicy: .never) { _ in
            XCTFail("Security must not create proxy settings")
            return self.makeSettings(availability: .notAdvertised)
        }
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.numberOfSections(in: controller.tableView), 4)
        let lock = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let file = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 1))
        let metadata = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 2))
        XCTAssertEqual(lock.accessibilityIdentifier, "settings.security.screenLock")
        XCTAssertTrue(file.accessoryView is UISwitch)
        XCTAssertEqual(controller.tableView(controller.tableView, titleForHeaderInSection: 1), L10n.text("settings__file_encryption__title", fallback: "File encryption"))
        XCTAssertEqual(metadata.accessibilityIdentifier, "settings.security.photoMetadata")
        XCTAssertTrue(metadata.accessoryView is UISwitch)
        XCTAssertNil(metadata.detailTextLabel?.text)
        XCTAssertEqual(
            controller.tableView(controller.tableView, titleForHeaderInSection: 2),
            L10n.text("settings__photo_metadata__title", fallback: "Photo metadata")
        )
    }

    @MainActor
    func testPhotoMetadataSectionHasToggleFooterAndPersistsChoice() throws {
        let defaults = UserDefaults(suiteName: CredentialsManager.uniqueAccessGroup())
        let key = SettingManager.photoMetadataRemovalKey
        let previous = defaults?.object(forKey: key)
        defer {
            if let previous { defaults?.set(previous, forKey: key) } else { defaults?.removeObject(forKey: key) }
        }
        defaults?.removeObject(forKey: key)

        let controller = SecuritySettingsViewController(owners: ["alice@example.com"])
        controller.loadViewIfNeeded()
        let indexPath = IndexPath(row: 0, section: 2)
        let cell = controller.tableView(controller.tableView, cellForRowAt: indexPath)
        let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
        XCTAssertEqual(toggle.accessibilityIdentifier, "settings.security.photoMetadata.enabled")
        XCTAssertTrue(toggle.isOn, "Removal is enabled by default")
        XCTAssertEqual(
            (cell.contentConfiguration as? UIListContentConfiguration)?.text,
            L10n.text("settings__photo_metadata__toggle", fallback: "Remove location and camera details from photos")
        )

        toggle.setOn(false, animated: false)
        toggle.sendActions(for: .valueChanged)
        XCTAssertFalse(SettingManager.shared.isPhotoMetadataRemovalEnabled)
        let reopened = SecuritySettingsViewController(owners: ["alice@example.com"])
        reopened.loadViewIfNeeded()
        let reopenedCell = reopened.tableView(reopened.tableView, cellForRowAt: indexPath)
        XCTAssertEqual((reopenedCell.accessoryView as? UISwitch)?.isOn, false)

        let footer = try XCTUnwrap(controller.tableView(controller.tableView, titleForFooterInSection: 2))
        XCTAssertTrue(footer.contains(L10n.text(
            "settings__photo_metadata__explanation",
            fallback: "A photo from a phone or camera usually records where and when it was taken"
        )))
        XCTAssertTrue(footer.contains(L10n.text(
            "settings__photo_metadata__explanation_formats",
            fallback: "JPEG, PNG and WebP photos are cleaned."
        )))
    }

    @MainActor
    func testLinksAndFilesSectionHasTwoTogglesAndPersistsChoices() throws {
        let defaults = UserDefaults(suiteName: CredentialsManager.uniqueAccessGroup())
        let keys = [SettingManager.linkTrackingRemovalKey, SettingManager.linkMismatchWarningKey]
        let previous = keys.map { defaults?.object(forKey: $0) }
        defer {
            for (index, key) in keys.enumerated() {
                if let value = previous[index] { defaults?.set(value, forKey: key) } else { defaults?.removeObject(forKey: key) }
            }
        }
        keys.forEach { defaults?.removeObject(forKey: $0) }

        let controller = SecuritySettingsViewController(owners: ["alice@example.com"])
        controller.loadViewIfNeeded()
        let section = 3
        XCTAssertEqual(
            controller.tableView(controller.tableView, titleForHeaderInSection: section),
            L10n.text("settings__links_and_files__title", fallback: "Links and files")
        )
        XCTAssertEqual(
            controller.tableView(controller.tableView, titleForFooterInSection: section),
            L10n.format(
                "settings__links_and_files__explanation",
                fallback: "%1$@ always asks before opening a link, because the site learns your IP address. These checks add to that.",
                arguments: [CommonConfigManager.shared.config.app_name]
            )
        )
        XCTAssertEqual(controller.tableView(controller.tableView, numberOfRowsInSection: section), 2)

        let trackingCell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: section))
        let trackingToggle = try XCTUnwrap(trackingCell.accessoryView as? UISwitch)
        XCTAssertEqual(trackingToggle.accessibilityIdentifier, "settings.security.linkTracking.enabled")
        XCTAssertTrue(trackingToggle.isOn)
        let trackingContent = try XCTUnwrap(trackingCell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertEqual(trackingContent.text, L10n.text("settings__link_tracking__toggle", fallback: "Remove tracking from links"))
        XCTAssertFalse(trackingContent.secondaryText?.isEmpty ?? true)

        trackingToggle.setOn(false, animated: false)
        trackingToggle.sendActions(for: .valueChanged)
        XCTAssertFalse(SettingManager.shared.isLinkTrackingRemovalEnabled)
        XCTAssertTrue(SettingManager.shared.isLinkMismatchWarningEnabled)

        let mismatchCell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 1, section: section))
        let mismatchToggle = try XCTUnwrap(mismatchCell.accessoryView as? UISwitch)
        XCTAssertEqual(mismatchToggle.accessibilityIdentifier, "settings.security.linkMismatch.enabled")
        mismatchToggle.setOn(false, animated: false)
        mismatchToggle.sendActions(for: .valueChanged)
        XCTAssertFalse(SettingManager.shared.isLinkMismatchWarningEnabled)

        let reopened = SecuritySettingsViewController(owners: ["alice@example.com"])
        reopened.loadViewIfNeeded()
        for row in 0..<2 {
            let cell = reopened.tableView(reopened.tableView, cellForRowAt: IndexPath(row: row, section: section))
            XCTAssertEqual((cell.accessoryView as? UISwitch)?.isOn, false)
        }
    }

    @MainActor
    func testAboutUsesProjectWebsite() {
        XCTAssertEqual(SettingsAboutWebViewController.pageURL.absoluteString, "https://www.xabber.com/")
    }

    @MainActor
    func testFileEncryptionCanChangeWithoutPremiumAcrossProxyPolicies() throws {
        let previous = CommonConfigManager.shared.config.use_yubikey
        CommonConfigManager.shared.config.use_yubikey = false
        defer { CommonConfigManager.shared.config.use_yubikey = previous }
        let owners = ["alice-\(UUID().uuidString)@example.org", "bob-\(UUID().uuidString)@example.org"]
        let originalDefault = CommonConfigManager.shared.config.use_file_enryption_by_default
        CommonConfigManager.shared.config.use_file_enryption_by_default = true
        defer {
            CommonConfigManager.shared.config.use_file_enryption_by_default = originalDefault
            owners.forEach {
                SettingManager.shared.removeItem(for: $0, scope: .security, key: SettingManager.regularChatAttachmentEncryptionKey)
            }
        }

        func makeController(_ policy: CommonConfigManager.PrivacyProxyPolicy) -> SecuritySettingsViewController {
            SecuritySettingsViewController(owners: owners, proxyPolicy: policy) { _ in
                XCTAssertNotEqual(policy, .never)
                return makeSettings(availability: .notAdvertised)
            }
        }
        func fileSwitch(_ controller: SecuritySettingsViewController, row: Int) throws -> UISwitch {
            let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: row, section: 1))
            let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
            XCTAssertEqual(toggle.accessibilityIdentifier, "settings.security.fileEncryption.enabled")
            XCTAssertTrue(toggle.accessibilityLabel?.contains(owners[row]) == true)
            return toggle
        }

        let controller = makeController(.payed)
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.tableView(controller.tableView, numberOfRowsInSection: 1), 2)
        let first = try fileSwitch(controller, row: 0)
        XCTAssertTrue(first.isOn)
        XCTAssertTrue(first.isEnabled)
        first.setOn(false, animated: false)
        first.sendActions(for: .valueChanged)
        XCTAssertFalse(SettingManager.shared.encryptRegularChatAttachments(for: owners[0]))
        XCTAssertTrue(SettingManager.shared.encryptRegularChatAttachments(for: owners[1]))

        let reopened = makeController(.never)
        reopened.loadViewIfNeeded()
        XCTAssertEqual(reopened.numberOfSections(in: reopened.tableView), 4)
        XCTAssertFalse(try fileSwitch(reopened, row: 0).isOn)
        XCTAssertTrue(try fileSwitch(reopened, row: 1).isOn)
        CommonConfigManager.shared.config.use_file_enryption_by_default = false
        XCTAssertFalse(SettingManager.shared.encryptRegularChatAttachments(for: owners[1]))
    }

    @MainActor
    func testMissingProxyShowsStatusWithoutSwitch() {
        let settings = makeSettings(availability: .notAdvertised)
        let controller = SecuritySettingsViewController(owners: ["alice@example.com"], proxyPolicy: .manual, mode: .privacyProxy) { _ in settings }
        controller.loadViewIfNeeded()
        settings.refresh()

        let cell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        )
        XCTAssertEqual(cell.accessibilityIdentifier, "settings.security.proxy.status")
        XCTAssertNil(cell.accessoryView)
    }

    @MainActor
    func testRouteCardsRemainReadableAtCompactAndWideWidths() throws {
        let controller = SecuritySettingsViewController(owners: [], proxyPolicy: .manual, mode: .privacyProxy) { _ in
            XCTFail("The illustration does not require an account")
            return makeSettings(availability: .notAdvertised)
        }
        controller.loadViewIfNeeded()
        let indexPath = IndexPath(row: 1, section: controller.numberOfSections(in: controller.tableView) - 1)
        let cell = controller.tableView(controller.tableView, cellForRowAt: indexPath)
        let direct = try XCTUnwrap(descendant(in: cell, identifiedBy: "settings.security.proxy.route.direct"))
        let proxied = try XCTUnwrap(descendant(in: cell, identifiedBy: "settings.security.proxy.route.proxied"))
        XCTAssertTrue(direct.isAccessibilityElement)
        XCTAssertTrue(proxied.isAccessibilityElement)
        XCTAssertFalse(direct.accessibilityValue?.isEmpty ?? true)
        XCTAssertFalse(proxied.accessibilityValue?.isEmpty ?? true)

        layout(cell, atWidth: 300)
        XCTAssertGreaterThan(direct.bounds.width, 0)
        XCTAssertGreaterThanOrEqual(proxied.convert(proxied.bounds, to: cell).minY,
                                    direct.convert(direct.bounds, to: cell).maxY)

        layout(cell, atWidth: 600)
        let directFrame = direct.convert(direct.bounds, to: cell)
        let proxiedFrame = proxied.convert(proxied.bounds, to: cell)
        XCTAssertEqual(directFrame.minY, proxiedFrame.minY, accuracy: 1)
        XCTAssertFalse(directFrame.intersects(proxiedFrame))
    }

    @MainActor
    func testWideRouteCardsAlignContentWithRussianWrappedHeading() throws {
        let localization = LocalizationRuntime.shared
        let previous = localization.context
        localization.replaceContext(
            selection: .fixed(.russian), preferredLanguages: ["ru"],
            locale: previous.locale, calendar: previous.calendar, timeZone: previous.timeZone
        )
        defer { localization.replaceContext(previous) }

        let controller = SecuritySettingsViewController(owners: [], proxyPolicy: .manual, mode: .privacyProxy) { _ in self.makeSettings(availability: .notAdvertised) }
        controller.loadViewIfNeeded()
        let row = IndexPath(row: 1, section: controller.numberOfSections(in: controller.tableView) - 1)
        let cell = controller.tableView(controller.tableView, cellForRowAt: row)
        let direct = try XCTUnwrap(descendant(in: cell, identifiedBy: "settings.security.proxy.route.direct"))
        let proxied = try XCTUnwrap(descendant(in: cell, identifiedBy: "settings.security.proxy.route.proxied"))

        func content(in card: UIView) throws -> (title: UILabel, flow: UIView, caption: UILabel) {
            let stack = try XCTUnwrap(card.subviews.compactMap { $0 as? UIStackView }.first)
            let heading = stack.arrangedSubviews[0]
            let title = try XCTUnwrap(heading as? UILabel ?? heading.subviews.compactMap { $0 as? UILabel }.first)
            return (title, stack.arrangedSubviews[1], try XCTUnwrap(stack.arrangedSubviews[2] as? UILabel))
        }

        let directContent = try content(in: direct)
        let proxiedContent = try content(in: proxied)
        layout(cell, atWidth: 548)

        XCTAssertGreaterThan(proxiedContent.title.bounds.height, directContent.title.bounds.height)
        XCTAssertEqual(directContent.title.convert(.zero, to: cell).y, proxiedContent.title.convert(.zero, to: cell).y, accuracy: 1)
        XCTAssertEqual(directContent.flow.convert(.zero, to: cell).y, proxiedContent.flow.convert(.zero, to: cell).y, accuracy: 1)
        XCTAssertEqual(directContent.caption.convert(.zero, to: cell).y, proxiedContent.caption.convert(.zero, to: cell).y, accuracy: 1)

        layout(cell, atWidth: 350)
        let directTitleGap = directContent.flow.convert(.zero, to: direct).y
            - directContent.title.convert(directContent.title.bounds, to: direct).maxY
        let proxiedTitleGap = proxiedContent.flow.convert(.zero, to: proxied).y
            - proxiedContent.title.convert(proxiedContent.title.bounds, to: proxied).maxY
        // Account for coordinate conversion rounding at the one-point boundary.
        XCTAssertEqual(directTitleGap, proxiedTitleGap, accuracy: 1 + 1e-9)
    }

    @MainActor
    private func layout(_ cell: UITableViewCell, atWidth width: CGFloat) {
        let size = cell.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        cell.frame = CGRect(origin: .zero, size: CGSize(width: width, height: size.height))
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
    }

    @MainActor
    private func descendant(in view: UIView, identifiedBy identifier: String) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let match = descendant(in: child, identifiedBy: identifier) { return match }
        }
        return nil
    }

    @MainActor
    func testReachableProxyShowsOneSwitchAndSavesTheLocalChoice() throws {
        var preference = false
        let settings = makeSettings(
            availability: .reachable(host: "proxy.example.com"),
            readPreference: { preference },
            writePreference: { preference = $0 }
        )
        let controller = SecuritySettingsViewController(owners: ["alice@example.com"], proxyPolicy: .manual, mode: .privacyProxy) { _ in settings }
        controller.loadViewIfNeeded()
        settings.refresh()

        XCTAssertEqual(controller.tableView(controller.tableView, numberOfRowsInSection: 0), 1)
        let cell = controller.tableView(
            controller.tableView,
            cellForRowAt: IndexPath(row: 0, section: 0)
        )
        let toggle = try XCTUnwrap(cell.accessoryView as? UISwitch)
        XCTAssertEqual(toggle.accessibilityIdentifier, "settings.security.proxy.enabled")
        XCTAssertTrue(toggle.isEnabled)
        XCTAssertFalse(toggle.isOn)

        toggle.setOn(true, animated: false)
        toggle.sendActions(for: .valueChanged)

        XCTAssertTrue(preference)
    }

    @MainActor
    private func makeSettings(
        availability: PrivacyProxySettings.Availability,
        readPreference: @escaping () -> Bool = { false },
        writePreference: @escaping (Bool) -> Void = { _ in }
    ) -> PrivacyProxySettings {
        PrivacyProxySettings(
            policy: .manual,
            availability: { availability },
            hasActivePremium: { false },
            readPreference: readPreference,
            writePreference: writePreference
        )
    }
}

private final class ScreenLockNavigationSpy: UINavigationController {
    private(set) var cabinet: XabberAccountWebViewController?

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        if let account = viewController as? XabberAccountWebViewController {
            cabinet = account
        } else {
            super.pushViewController(viewController, animated: animated)
        }
    }
}
