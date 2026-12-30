//
//  InterfaceSettingsViewController.swift
//  xabber
//
//  Created by Codex on 04.09.2026.
//

import PhotosUI
import UIKit

final class InterfaceSettingsViewController: BaseViewController {
    private enum Section: Int, CaseIterable {
        case preview
        case chatAppearance
        case mode
    }

    private enum Row: Hashable {
        case wallpaper
        case accent
        case textSize
        case bubbles
        case avatars
    }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let subscribePremiumButton = PremiumGradientButton()
    private let appearanceCoordinator: AppearanceCoordinator
    private let entitlementProvider: AppearanceEntitlementProviding
    private let paywallPresenter: (UIViewController) -> Bool
    private var originalDocument: AppearanceSettingsDocument
    private var document: AppearanceSettingsDocument
    private var isApplyingInterfaceStyleImmediately = false
    private var cancelButton: UIBarButtonItem?
    private var saveButton: UIBarButtonItem?
    private var tableViewBaseContentInset: UIEdgeInsets?
    private var tableViewBaseScrollIndicatorInsets: UIEdgeInsets?

    private static let premiumSubscribeOverlayClearance: CGFloat = 74

    private static let defaultPaywallPresenter: (UIViewController) -> Bool = { parent in
        SubscribtionsPresenter().present(animated: true, parent: parent)
    }

    init(
        appearanceCoordinator: AppearanceCoordinator = .shared,
        entitlementProvider: AppearanceEntitlementProviding = LiveAppearanceEntitlementProvider(),
        paywallPresenter: @escaping (UIViewController) -> Bool = InterfaceSettingsViewController.defaultPaywallPresenter
    ) {
        let initialDocument = appearanceCoordinator.document
        self.appearanceCoordinator = appearanceCoordinator
        self.entitlementProvider = entitlementProvider
        self.paywallPresenter = paywallPresenter
        originalDocument = initialDocument
        document = initialDocument
        super.init(nibName: nil, bundle: nil)
    }

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let coordinator = AppearanceCoordinator.shared
        appearanceCoordinator = coordinator
        entitlementProvider = LiveAppearanceEntitlementProvider()
        paywallPresenter = Self.defaultPaywallPresenter
        let initialDocument = coordinator.document
        originalDocument = initialDocument
        document = initialDocument
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("category_interface", fallback: "Interface")
        view.backgroundColor = .systemGroupedBackground
        let cancelButton = UIBarButtonItem(
            image: UIImage(systemName: "xmark"),
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        cancelButton.accessibilityIdentifier = "interface.settings.cancel"
        cancelButton.accessibilityLabel = L10n.text("appearance__navigation__cancel_accessibility_label", fallback: "Cancel Interface changes")
        self.cancelButton = cancelButton
        let saveButton = UIBarButtonItem(
            image: UIImage(systemName: "checkmark"),
            style: .done,
            target: self,
            action: #selector(saveTapped)
        )
        saveButton.accessibilityIdentifier = "interface.settings.save"
        saveButton.accessibilityLabel = L10n.text("appearance__navigation__save_accessibility_label", fallback: "Save Interface changes")
        self.saveButton = saveButton
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(AppearanceOverviewCell.self, forCellReuseIdentifier: AppearanceOverviewCell.reuseIdentifier)
        tableView.register(AppearanceModeSelectionCell.self, forCellReuseIdentifier: AppearanceModeSelectionCell.reuseIdentifier)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppearanceValueCell")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.accessibilityIdentifier = "interface.settings.table"
        view.addSubview(tableView)

        subscribePremiumButton.setTitle(L10n.text("appearance__premium__unlock_style", fallback: "Unlock premium style"), for: .normal)
        subscribePremiumButton.accessibilityIdentifier = "interface.settings.subscribePremium"
        subscribePremiumButton.accessibilityLabel = L10n.text("appearance__premium__unlock_style", fallback: "Unlock premium style")
        subscribePremiumButton.addTarget(self, action: #selector(buyPremiumTapped), for: .touchUpInside)
        subscribePremiumButton.enableFloatingShadow()
        view.addSubview(subscribePremiumButton)

        subscribePremiumButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            subscribePremiumButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            subscribePremiumButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            subscribePremiumButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            subscribePremiumButton.heightAnchor.constraint(equalToConstant: 50)
        ])
        tableViewBaseContentInset = tableView.contentInset
        tableViewBaseScrollIndicatorInsets = tableView.verticalScrollIndicatorInsets
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appearanceChanged),
            name: .appearanceDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(entitlementChanged),
            name: .premiumEntitlementDidChange,
            object: nil
        )
        refreshNavigationActions()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if document == originalDocument {
            originalDocument = appearanceCoordinator.document
            document = originalDocument
        }
        refreshNavigationActions()
        tableView.reloadData()
    }

    @objc private func appearanceChanged() {
        guard !isApplyingInterfaceStyleImmediately else { return }
        guard document == originalDocument else { return }
        originalDocument = appearanceCoordinator.document
        document = originalDocument
        refreshNavigationActions()
        tableView.reloadData()
    }

    @objc private func entitlementChanged() {
        refreshNavigationActions()
        tableView.reloadData()
    }

    private var premiumPolicy: AppearancePremiumPolicy {
        AppearancePremiumPolicy(
            isEntitled: entitlementProvider.hasActiveAppearanceEntitlement,
            subscriptionsEnabled: entitlementProvider.areSubscriptionsEnabled
        )
    }

    private var needsPremiumPurchase: Bool {
        premiumPolicy.requiresPurchaseToCommit(
            document.profile.bubbleStyle,
            currentlyApplied: originalDocument.profile.bubbleStyle
        ) || premiumPolicy.requiresPurchaseToCommit(
            document.profile.avatarMask,
            currentlyApplied: originalDocument.profile.avatarMask
        )
    }

    private var visibleSections: [Section] {
        [.preview, .chatAppearance, .mode]
    }

    private func section(at index: Int) -> Section? {
        guard visibleSections.indices.contains(index) else { return nil }
        return visibleSections[index]
    }

    private func refreshNavigationActions() {
        let hasResettableDraft = document != originalDocument
        navigationItem.hidesBackButton = hasResettableDraft
        navigationItem.leftBarButtonItem = hasResettableDraft ? cancelButton : nil
        navigationItem.rightBarButtonItem = hasResettableDraft ? saveButton : nil
        refreshPremiumSubscribeAction()
    }

    private func refreshPremiumSubscribeAction() {
        guard isViewLoaded,
              let tableViewBaseContentInset,
              let tableViewBaseScrollIndicatorInsets else { return }
        let shouldShowPremiumSubscribeAction = needsPremiumPurchase
        subscribePremiumButton.isHidden = !shouldShowPremiumSubscribeAction

        var contentInset = tableViewBaseContentInset
        var scrollIndicatorInsets = tableViewBaseScrollIndicatorInsets
        if shouldShowPremiumSubscribeAction {
            contentInset.bottom += Self.premiumSubscribeOverlayClearance
            scrollIndicatorInsets.bottom += Self.premiumSubscribeOverlayClearance
            view.bringSubviewToFront(subscribePremiumButton)
        }
        tableView.contentInset = contentInset
        tableView.verticalScrollIndicatorInsets = scrollIndicatorInsets
    }

    private func acceptEditorDocument(_ updatedDocument: AppearanceSettingsDocument) {
        document = updatedDocument
        refreshNavigationActions()
        tableView.reloadData()
    }

    @objc func cancelTapped() {
        document = originalDocument
        if let navigationController,
           navigationController.topViewController === self,
           navigationController.viewControllers.count > 1 {
            navigationController.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc func saveTapped() {
        guard document != originalDocument else { return }
        guard !needsPremiumPurchase else {
            _ = paywallPresenter(self)
            return
        }
        do {
            _ = try appearanceCoordinator.commit(document)
            originalDocument = appearanceCoordinator.document
            document = originalDocument
            if let navigationController,
               navigationController.topViewController === self,
               navigationController.viewControllers.count > 1 {
                navigationController.popViewController(animated: true)
            } else {
                dismiss(animated: true)
            }
        } catch {
            let alert = UIAlertController(
                title: L10n.text("appearance__error__apply_title", fallback: "Couldn’t apply appearance"),
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
            present(alert, animated: true)
        }
    }

    @objc private func buyPremiumTapped() {
        _ = paywallPresenter(self)
    }

    private var chatAppearanceRows: [Row] {
        var rows: [Row] = []
        if CommonConfigManager.shared.config.locked_background.isEmpty {
            rows.append(.wallpaper)
        }
        rows.append(contentsOf: [.bubbles, .textSize, .accent, .avatars])
        return rows
    }

    private func row(at indexPath: IndexPath) -> Row? {
        guard let section = section(at: indexPath.section) else { return nil }
        switch section {
        case .preview: return nil
        case .chatAppearance: return chatAppearanceRows[indexPath.row]
        case .mode: return nil
        }
    }

    private func value(for row: Row) -> String? {
        let profile = document.profile
        switch row {
        case .wallpaper:
            switch profile.wallpaper {
            case .none: return L10n.text("appearance__wallpaper__none", fallback: "None")
            case .builtIn(let name): return AppearanceWallpaper.displayName(forAssetName: name)
            case .gradient: return L10n.text("appearance__wallpaper__custom_gradient", fallback: "Custom Gradient")
            case .cloud: return L10n.text("appearance__wallpaper__photo", fallback: "Photo")
            }
        case .accent: return nil
        case .textSize: return profile.textSize.displayName
        case .bubbles: return profile.bubbleStyle.displayName
        case .avatars: return profile.avatarMask.displayName
        }
    }

    private func title(for row: Row) -> String {
        switch row {
        case .wallpaper:
            return L10n.text("appearance__wallpaper__screen_title", fallback: "Chat Wallpaper")
        case .accent:
            return L10n.text("appearance__accent__screen_title", fallback: "Application Color")
        case .textSize:
            return L10n.text("appearance__text_size__screen_title", fallback: "Text Size")
        case .bubbles:
            return L10n.text("appearance__bubbles__screen_title", fallback: "Message Bubbles")
        case .avatars:
            return L10n.text("appearance__avatars__screen_title", fallback: "Avatars")
        }
    }

    private func accessibilityID(for row: Row) -> String {
        switch row {
        case .wallpaper: return "interface.settings.wallpaper"
        case .accent: return "interface.settings.applicationColor"
        case .textSize: return "interface.settings.textSize"
        case .bubbles: return "interface.settings.bubbles"
        case .avatars: return "interface.settings.avatars"
        }
    }

    private func pushEditor(_ controller: UIViewController) {
        navigationController?.pushViewController(controller, animated: true)
    }

    private func applyOverviewTheme(_ theme: AppearanceTheme) {
        var updated = document
        guard updated.profile.themeID != theme.id else {
            document = updated
            refreshNavigationActions()
            tableView.reloadData()
            return
        }
        updated.profile.apply(
            theme: theme,
            preserveWallpaper: CommonConfigManager.shared.config.locked_background.isNotEmpty
        )
        document = updated
        refreshNavigationActions()
        tableView.reloadData()
    }

    private func createTheme() {
        let alert = UIAlertController(
            title: L10n.text("appearance__theme__new_title", fallback: "New Theme"),
            message: L10n.text("appearance__theme__unique_name_message", fallback: "Choose a unique name."),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = L10n.text("appearance__theme__name_placeholder", fallback: "Theme name")
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("common__action__create", fallback: "Create"), style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do {
                let activeTheme = AppearanceThemeCatalog.theme(
                    id: self.document.profile.themeID,
                    customThemes: self.document.customThemes
                )
                let theme = try self.makeDraftCustomTheme(named: name, basedOn: activeTheme)
                self.pushEditor(
                    AppearanceThemeEditorViewController(
                        document: self.document,
                        theme: theme,
                        onDraftCommitted: { [weak self] in self?.acceptEditorDocument($0) }
                    )
                )
            } catch {
                let errorAlert = UIAlertController(
                    title: L10n.text("appearance__error__save_theme_title", fallback: "Couldn’t save theme"),
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                errorAlert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
                self.present(errorAlert, animated: true)
            }
        })
        present(alert, animated: true)
    }

    private func makeDraftCustomTheme(named name: String, basedOn source: AppearanceTheme) throws -> AppearanceTheme {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw AppearanceStoreError.emptyThemeName }
        let normalizedName = cleanName.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        let existingThemes = AppearanceThemeCatalog.builtInThemes + document.customThemes
        guard !existingThemes.contains(where: {
            $0.name.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            ).trimmingCharacters(in: .whitespacesAndNewlines) == normalizedName
        }) else {
            throw AppearanceStoreError.duplicateThemeName
        }

        var theme = source
        theme.id = "custom.\(UUID().uuidString.lowercased())"
        theme.name = cleanName
        theme.isBuiltIn = false
        document.customThemes.append(theme)
        refreshNavigationActions()
        tableView.reloadData()
        return theme
    }

    private func applyInterfaceStyle(_ style: AppearanceInterfaceStyle) {
        let pendingDocument = document
        let appliedDocument = appearanceCoordinator.document
        guard appliedDocument.profile.interfaceStyle != style else {
            originalDocument = appliedDocument
            document = pendingDocument
            document.profile.interfaceStyle = appliedDocument.profile.interfaceStyle
            refreshNavigationActions()
            tableView.reloadData()
            return
        }

        var styleOnlyDocument = appliedDocument
        styleOnlyDocument.profile.interfaceStyle = style
        do {
            isApplyingInterfaceStyleImmediately = true
            defer { isApplyingInterfaceStyleImmediately = false }
            _ = try appearanceCoordinator.commit(styleOnlyDocument)
            originalDocument = appearanceCoordinator.document
            document = pendingDocument
            document.profile.interfaceStyle = originalDocument.profile.interfaceStyle
            refreshNavigationActions()
            tableView.reloadData()
        } catch {
            let alert = UIAlertController(
                title: L10n.text("appearance__error__apply_title", fallback: "Couldn’t apply appearance"),
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
            present(alert, animated: true)
        }
    }
}

extension InterfaceSettingsViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int { visibleSections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch self.section(at: section) {
        case .preview: return 1
        case .chatAppearance: return chatAppearanceRows.count
        case .mode: return 1
        case .none: return 0
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch self.section(at: section) {
        case .chatAppearance: return L10n.text("interface_settings__table_section_title__customisation", fallback: "Customisation")
        case .mode: return L10n.text("settings__menu_item__appearance", fallback: "Appearance")
        default: return nil
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if section(at: indexPath.section) == .preview {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: AppearanceOverviewCell.reuseIdentifier,
                for: indexPath
            ) as? AppearanceOverviewCell else { return UITableViewCell() }
            cell.configure(document: document, traits: traitCollection)
            cell.onThemeTap = { [weak self] theme in
                self?.applyOverviewTheme(theme)
            }
            cell.onCreateTheme = { [weak self] in
                self?.createTheme()
            }
            return cell
        }
        if section(at: indexPath.section) == .mode {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: AppearanceModeSelectionCell.reuseIdentifier,
                for: indexPath
            ) as? AppearanceModeSelectionCell else { return UITableViewCell() }
            let snapshot = AppearanceResolver.resolve(
                document: document,
                traitStyle: traitCollection.userInterfaceStyle
            )
            cell.configure(
                selectedStyle: document.profile.interfaceStyle,
                accent: snapshot.accent.uiColor,
                traitStyle: traitCollection.userInterfaceStyle
            )
            cell.onSelection = { [weak self] style in
                self?.applyInterfaceStyle(style)
            }
            return cell
        }
        guard let row = row(at: indexPath) else { return UITableViewCell() }
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var configuration = cell.defaultContentConfiguration()
        configuration.text = title(for: row)
        configuration.secondaryText = value(for: row)
        configuration.textProperties.adjustsFontForContentSizeCategory = true
        configuration.secondaryTextProperties.adjustsFontForContentSizeCategory = true
        cell.contentConfiguration = configuration
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = accessibilityID(for: row)
        if row == .accent {
            let snapshot = AppearanceResolver.resolve(document: document, traitStyle: traitCollection.userInterfaceStyle)
            cell.accessoryView = AppearanceColorIndicator(color: snapshot.accent.uiColor)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let row = row(at: indexPath) else { return }
        switch row {
        case .wallpaper:
            pushEditor(
                AppearanceWallpaperViewController(
                    document: document,
                    onDraftCommitted: { [weak self] in self?.acceptEditorDocument($0) }
                )
            )
        case .accent:
            pushEditor(
                AppearanceAccentViewController(
                    document: document,
                    onDraftCommitted: { [weak self] in self?.acceptEditorDocument($0) }
                )
            )
        case .textSize:
            pushEditor(
                AppearanceTextSizeViewController(
                    document: document,
                    onDraftCommitted: { [weak self] in self?.acceptEditorDocument($0) }
                )
            )
        case .bubbles:
            pushEditor(
                AppearanceBubbleViewController(
                    document: document,
                    entitlementProvider: entitlementProvider,
                    onDraftCommitted: { [weak self] in self?.acceptEditorDocument($0) }
                )
            )
        case .avatars:
            pushEditor(
                AppearanceAvatarViewController(
                    document: document,
                    entitlementProvider: entitlementProvider,
                    onDraftCommitted: { [weak self] in self?.acceptEditorDocument($0) }
                )
            )
        }
    }
}

private final class AppearanceColorIndicator: UIView {
    init(color: UIColor) {
        super.init(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
        backgroundColor = color
        layer.cornerRadius = 13
        layer.borderWidth = 2
        layer.borderColor = UIColor.systemBackground.cgColor
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class AppearanceModeSelectionCell: UITableViewCell {
    static let reuseIdentifier = "AppearanceModeSelectionCell"

    var onSelection: ((AppearanceInterfaceStyle) -> Void)?

    private let optionsStack = UIStackView()
    private var controls: [AppearanceInterfaceStyle: AppearanceModeOptionControl] = [:]

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        isAccessibilityElement = false
        accessibilityIdentifier = "interface.settings.appearance"
        contentView.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 18,
            leading: 16,
            bottom: 16,
            trailing: 16
        )
        optionsStack.translatesAutoresizingMaskIntoConstraints = false
        optionsStack.axis = .horizontal
        optionsStack.alignment = .top
        optionsStack.distribution = .fillEqually
        optionsStack.spacing = 12
        contentView.addSubview(optionsStack)
        NSLayoutConstraint.activate([
            optionsStack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            optionsStack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            optionsStack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            optionsStack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor)
        ])

        for style in AppearanceInterfaceStyle.allCases {
            let control = AppearanceModeOptionControl()
            control.addAction(UIAction { [weak self] _ in
                self?.onSelection?(style)
            }, for: .touchUpInside)
            controls[style] = control
            optionsStack.addArrangedSubview(control)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        selectedStyle: AppearanceInterfaceStyle,
        accent: UIColor,
        traitStyle: UIUserInterfaceStyle
    ) {
        for style in AppearanceInterfaceStyle.allCases {
            controls[style]?.configure(
                style: style,
                selected: style == selectedStyle,
                accent: accent,
                traitStyle: traitStyle
            )
        }
    }
}

private final class AppearanceModeOptionControl: UIControl {
    private let contentStack = UIStackView()
    private let preview = AppearanceModePreviewCard()
    private let titleLabel = UILabel()
    private let selectionIndicator = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 8
        contentStack.isUserInteractionEnabled = false
        preview.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.minimumScaleFactor = 0.78
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.isAccessibilityElement = false
        selectionIndicator.translatesAutoresizingMaskIntoConstraints = false
        selectionIndicator.contentMode = .scaleAspectFit
        selectionIndicator.isAccessibilityElement = false
        preview.isAccessibilityElement = false
        contentStack.addArrangedSubview(preview)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(selectionIndicator)
        addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            preview.widthAnchor.constraint(equalTo: contentStack.widthAnchor, multiplier: 0.76),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 1.55),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: contentStack.widthAnchor),
            selectionIndicator.widthAnchor.constraint(equalToConstant: 30),
            selectionIndicator.heightAnchor.constraint(equalTo: selectionIndicator.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        style: AppearanceInterfaceStyle,
        selected: Bool,
        accent: UIColor,
        traitStyle: UIUserInterfaceStyle
    ) {
        preview.configure(style: style, traitStyle: traitStyle)
        titleLabel.text = style.displayName
        selectionIndicator.image = UIImage(
            systemName: selected ? "checkmark.circle.fill" : "circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
        )
        selectionIndicator.tintColor = selected ? accent : .tertiaryLabel
        accessibilityIdentifier = "interface.mode.\(style.rawValue)"
        accessibilityLabel = L10n.format("appearance__mode__accessibility_label_format", fallback: "%1$@ appearance", arguments: [String(describing: style.displayName)])
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : nil
        accessibilityHint = L10n.text("appearance__mode__accessibility_hint", fallback: "Applies this appearance to the app")
        accessibilityTraits = selected ? [.button, .selected] : .button
    }
}

private final class AppearanceModePreviewCard: UIView {
    private let gradientLayer = CAGradientLayer()
    private let notificationsStack = UIStackView()
    private let firstNotification = UIView()
    private let secondNotification = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        clipsToBounds = true
        gradientLayer.startPoint = CGPoint(x: 0, y: 0)
        gradientLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.insertSublayer(gradientLayer, at: 0)

        notificationsStack.translatesAutoresizingMaskIntoConstraints = false
        notificationsStack.axis = .vertical
        notificationsStack.spacing = 6
        notificationsStack.isAccessibilityElement = false
        [firstNotification, secondNotification].forEach { notification in
            notification.translatesAutoresizingMaskIntoConstraints = false
            notification.layer.cornerRadius = 8
            notification.layer.cornerCurve = .continuous
            notification.isAccessibilityElement = false
            notification.heightAnchor.constraint(equalToConstant: 20).isActive = true
            notificationsStack.addArrangedSubview(notification)
        }
        addSubview(notificationsStack)
        NSLayoutConstraint.activate([
            notificationsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            notificationsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            notificationsStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
    }

    func configure(style: AppearanceInterfaceStyle, traitStyle: UIUserInterfaceStyle) {
        let effectiveStyle: UIUserInterfaceStyle
        switch style {
        case .system:
            effectiveStyle = traitStyle == .dark ? .dark : .light
        case .light:
            effectiveStyle = .light
        case .dark:
            effectiveStyle = .dark
        }
        let palette: [UIColor]
        switch effectiveStyle {
        case .dark:
            palette = [
                UIColor(red: 0.04, green: 0.12, blue: 0.30, alpha: 1),
                UIColor(red: 0.04, green: 0.43, blue: 0.61, alpha: 1),
                UIColor(red: 0.01, green: 0.10, blue: 0.22, alpha: 1)
            ]
        default:
            palette = [
                UIColor(red: 0.69, green: 0.95, blue: 0.96, alpha: 1),
                UIColor(red: 0.12, green: 0.65, blue: 0.73, alpha: 1),
                UIColor(red: 0.06, green: 0.30, blue: 0.70, alpha: 1)
            ]
        }
        gradientLayer.colors = palette.map { $0.cgColor }
        let notificationColor = UIColor.white.withAlphaComponent(effectiveStyle == .dark ? 0.18 : 0.52)
        firstNotification.backgroundColor = notificationColor
        secondNotification.backgroundColor = notificationColor
        accessibilityIdentifier = "interface.mode.preview.\(style.rawValue)"
        firstNotification.accessibilityIdentifier = "interface.mode.preview.\(style.rawValue).message.0"
        secondNotification.accessibilityIdentifier = "interface.mode.preview.\(style.rawValue).message.1"
    }
}

private final class AppearanceOverviewCell: UITableViewCell {
    static let reuseIdentifier = "AppearanceOverviewCell"

    private enum Layout {
        static let previewContentHeight: CGFloat = 300
        static let themeRailSpacing: CGFloat = 12
        static let themeRailHeight: CGFloat = 105
        static let themeRailBottomInset: CGFloat = 12
    }

    var onThemeTap: ((AppearanceTheme) -> Void)?
    var onCreateTheme: (() -> Void)?
    private let preview = AppearancePreviewView()
    private let scrollView = UIScrollView()
    private let themesStack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        preview.presentation = .interfaceOverview
        preview.layer.cornerRadius = 0
        preview.layer.maskedCorners = []
        preview.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        themesStack.translatesAutoresizingMaskIntoConstraints = false
        themesStack.axis = .horizontal
        themesStack.spacing = 12
        themesStack.accessibilityIdentifier = "interface.theme.rail"
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.addSubview(themesStack)
        contentView.addSubview(preview)
        contentView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            preview.topAnchor.constraint(equalTo: contentView.topAnchor),
            preview.heightAnchor.constraint(equalToConstant: Layout.previewContentHeight),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: Layout.themeRailSpacing),
            scrollView.heightAnchor.constraint(equalToConstant: Layout.themeRailHeight),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Layout.themeRailBottomInset),
            themesStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 12),
            themesStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -12),
            themesStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            themesStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            themesStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])
        accessibilityIdentifier = "interface.settings.preview"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(document: AppearanceSettingsDocument, traits: UITraitCollection) {
        preview.configure(document: document, traits: traits, animated: false)
        themesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let themes = AppearanceThemeCatalog.builtInThemes + document.customThemes
        let snapshot = AppearanceResolver.resolve(document: document, traitStyle: traits.userInterfaceStyle)
        for theme in themes {
            let control = AppearanceThemeMiniControl()
            control.configure(
                theme: theme,
                selected: theme.id == document.profile.themeID,
                accent: snapshot.accent.uiColor,
                traits: traits,
                document: document
            )
            control.addAction(UIAction { [weak self] _ in self?.onThemeTap?(theme) }, for: .touchUpInside)
            themesStack.addArrangedSubview(control)
        }
        let createControl = AppearanceCreateThemeControl()
        createControl.addAction(UIAction { [weak self] _ in self?.onCreateTheme?() }, for: .touchUpInside)
        themesStack.addArrangedSubview(createControl)
    }
}

private final class AppearanceCreateThemeControl: UIControl {
    private let iconView = UIImageView(image: UIImage(systemName: "plus"))
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor.separator.cgColor
        backgroundColor = .secondarySystemGroupedBackground
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = tintColor
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        iconView.contentMode = .scaleAspectFit
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .preferredFont(forTextStyle: .caption2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.text = L10n.text("appearance__theme__new_title", fallback: "New Theme")
        titleLabel.numberOfLines = 2
        addSubview(iconView)
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 86),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -12),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalTo: iconView.widthAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
        accessibilityIdentifier = "interface.theme.create"
        accessibilityLabel = L10n.text("appearance__theme__create_accessibility_label", fallback: "Create New Theme")
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        iconView.tintColor = tintColor
    }
}

private final class AppearanceThemeMiniControl: UIControl {
    private let background = ChatBackgroundBackdropView()
    private let incoming = UIView()
    private let outgoing = UIView()
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        clipsToBounds = true
        background.translatesAutoresizingMaskIntoConstraints = false
        incoming.translatesAutoresizingMaskIntoConstraints = false
        outgoing.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        incoming.layer.cornerRadius = 9
        incoming.layer.cornerCurve = .continuous
        incoming.clipsToBounds = true
        outgoing.layer.cornerRadius = 9
        outgoing.layer.cornerCurve = .continuous
        outgoing.clipsToBounds = true
        background.isUserInteractionEnabled = false
        incoming.isUserInteractionEnabled = false
        outgoing.isUserInteractionEnabled = false
        nameLabel.isUserInteractionEnabled = false
        nameLabel.font = .preferredFont(forTextStyle: .caption2)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textAlignment = .center
        nameLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.88)
        addSubview(background)
        addSubview(incoming)
        addSubview(outgoing)
        addSubview(nameLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 86),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            incoming.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            incoming.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            incoming.widthAnchor.constraint(equalToConstant: 52),
            incoming.heightAnchor.constraint(equalToConstant: 18),
            outgoing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            outgoing.topAnchor.constraint(equalTo: incoming.bottomAnchor, constant: 8),
            outgoing.widthAnchor.constraint(equalToConstant: 52),
            outgoing.heightAnchor.constraint(equalToConstant: 18),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            nameLabel.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        theme: AppearanceTheme,
        selected: Bool,
        accent: UIColor,
        traits: UITraitCollection,
        document: AppearanceSettingsDocument
    ) {
        var themeDocument = document
        themeDocument.profile.apply(
            theme: theme,
            preserveWallpaper: CommonConfigManager.shared.config.locked_background.isNotEmpty
        )
        let snapshot = AppearanceResolver.resolve(
            document: themeDocument,
            traitStyle: traits.userInterfaceStyle
        )
        background.configure(document: themeDocument)
        background.accessibilityIdentifier = "interface.theme.wallpaper.\(theme.id)"
        incoming.backgroundColor = snapshot.palette.incomingBubble.uiColor
        incoming.accessibilityIdentifier = "interface.theme.bubble.incoming.\(theme.id)"
        outgoing.backgroundColor = snapshot.palette.outgoingBubble.uiColor
        outgoing.accessibilityIdentifier = "interface.theme.bubble.outgoing.\(theme.id)"
        nameLabel.text = theme.displayName
        layer.borderWidth = selected ? 3 : 0
        layer.borderColor = accent.cgColor
        accessibilityLabel = theme.displayName
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
        accessibilityIdentifier = "interface.theme.mini.\(theme.id)"
    }
}

final class AppearancePreviewView: UIView {
    enum Presentation {
        case standard
        case interfaceOverview
    }

    private let backgroundView = ChatBackgroundBackdropView()
    private let contentStack = UIStackView()
    private var currentDocument: AppearanceSettingsDocument?
    private var chatMessageHosts: [AppearanceChatMessagePreviewHostView] = []

    var presentation: Presentation = .standard
    var showsChatList = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        // Use the same inter-item gap as ChatViewController's message flow
        // layout. Individual bubble margins remain owned by the production
        // ChatMessageLayoutCalculator below.
        contentStack.spacing = MessagesCollectionViewFlowLayout().minimumLineSpacing
        addSubview(backgroundView)
        addSubview(contentStack)
        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isAccessibilityElement = true
        accessibilityIdentifier = "interface.preview"
        accessibilityLabel = L10n.text("appearance__preview__accessibility_label", fallback: "Appearance preview")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        document: AppearanceSettingsDocument,
        traits: UITraitCollection,
        animated: Bool = true,
        updatingTypographyInPlace: Bool = false
    ) {
        currentDocument = document
        let snapshot = AppearanceResolver.resolve(document: document, traitStyle: traits.userInterfaceStyle)
        if updatingTypographyInPlace,
           !showsChatList,
           chatMessageHosts.isNotEmpty {
            chatMessageHosts.forEach { $0.updateTypography(snapshot: snapshot) }
            setNeedsLayout()
            layoutIfNeeded()
            return
        }
        let changes = {
            self.backgroundView.configure(document: document)
            self.configureContent(snapshot: snapshot)
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: self, duration: 0.32, options: [.transitionCrossDissolve, .allowAnimatedContent], animations: changes)
        } else {
            changes()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection == nil || traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
              let currentDocument else { return }
        configure(document: currentDocument, traits: traitCollection, animated: true)
    }

    private func configureContent(snapshot: ResolvedAppearanceSnapshot) {
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        chatMessageHosts.removeAll(keepingCapacity: true)
        if showsChatList {
            for index in 0..<4 {
                contentStack.addArrangedSubview(makeChatRow(index: index, snapshot: snapshot))
            }
        } else if presentation == .interfaceOverview {
            configureInterfaceOverview(snapshot: snapshot)
        } else {
            let incoming = AppearanceChatMessagePreviewHostView()
            incoming.configure(
                text: L10n.text("appearance__overview_preview__message_incoming", fallback: "I found a quiet coffee shop near the park."),
                outgoing: false,
                snapshot: snapshot
            )
            let outgoing = AppearanceChatMessagePreviewHostView()
            outgoing.configure(
                text: L10n.text("appearance__overview_preview__message_outgoing", fallback: "That sounds perfect, I will meet you there soon."),
                outgoing: true,
                snapshot: snapshot
            )
            contentStack.addArrangedSubview(incoming)
            contentStack.addArrangedSubview(outgoing)
            chatMessageHosts = [incoming, outgoing]
        }
    }

    func contentFittingHeight(
        for width: CGFloat,
        verticalInset: CGFloat = 16,
        measuring document: AppearanceSettingsDocument? = nil
    ) -> CGFloat {
        guard width > 0, chatMessageHosts.isNotEmpty else { return 1 }
        let measurementSnapshot = document.map {
            AppearanceResolver.resolve(document: $0, traitStyle: traitCollection.userInterfaceStyle)
        }
        let messageHeight = chatMessageHosts.reduce(CGFloat.zero) { result, host in
            result + host.fittingHeight(for: width, snapshot: measurementSnapshot)
        }
        let spacing = contentStack.spacing * CGFloat(max(chatMessageHosts.count - 1, 0))
        return ceil(messageHeight + spacing + verticalInset * 2)
    }

    private func configureInterfaceOverview(snapshot: ResolvedAppearanceSnapshot) {
        contentStack.addArrangedSubview(makeInterfaceNavigationRow(snapshot: snapshot))
        let first = makeInterfaceMessageRow(
            text: L10n.text("appearance__interface_preview__message_morning", fallback: "How’s your morning going? I hope the weather is good today."),
            outgoing: false,
            avatarName: "interface_avatar_alicia",
            avatarIdentifier: "overview.0",
            identifier: "overview.0",
            snapshot: snapshot
        )
        let second = makeInterfaceMessageRow(
            text: L10n.text("appearance__interface_preview__message_tokyo", fallback: "Really good — Tokyo is beautiful. I found a quiet café near the park. 😎"),
            outgoing: true,
            avatarName: nil,
            avatarIdentifier: nil,
            identifier: "overview.1",
            snapshot: snapshot
        )
        let third = makeInterfaceMessageRow(
            text: L10n.text("appearance__interface_preview__message_lunch", fallback: "Let’s meet for lunch at two. I know a place you’ll love. ☕"),
            outgoing: false,
            avatarName: "interface_avatar_alicia",
            avatarIdentifier: "overview.2",
            identifier: "overview.2",
            snapshot: snapshot
        )
        let messagesStack = UIStackView(arrangedSubviews: [first.row, second.row, third.row])
        messagesStack.translatesAutoresizingMaskIntoConstraints = false
        messagesStack.axis = .vertical
        messagesStack.spacing = 0
        contentStack.addArrangedSubview(messagesStack)
        chatMessageHosts = [first.host, second.host, third.host]
        accessibilityLabel = L10n.text("appearance__preview__sample_chat_accessibility_label", fallback: "Alicia Torreaux chat preview with three messages")
    }

    private func makeInterfaceNavigationRow(snapshot: ResolvedAppearanceSnapshot) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let navigation = makeInterfaceNavigation(snapshot: snapshot)
        row.addSubview(navigation)
        NSLayoutConstraint.activate([
            navigation.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            navigation.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            navigation.topAnchor.constraint(equalTo: row.topAnchor),
            navigation.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return row
    }

    private func makeInterfaceNavigation(snapshot: ResolvedAppearanceSnapshot) -> UIView {
        let navigation = UIView()
        navigation.translatesAutoresizingMaskIntoConstraints = false
        navigation.backgroundColor = .clear
        navigation.accessibilityIdentifier = "interface.preview.navigation"

        let backGlass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        backGlass.translatesAutoresizingMaskIntoConstraints = false
        backGlass.clipsToBounds = true
        backGlass.layer.cornerRadius = 22
        backGlass.layer.cornerCurve = .continuous
        backGlass.layer.borderWidth = 1
        backGlass.layer.borderColor = UIColor.white.withAlphaComponent(0.75).cgColor
        backGlass.isUserInteractionEnabled = false
        backGlass.accessibilityIdentifier = "interface.preview.navigation.backGlass"

        let back = UIImageView(image: UIImage(systemName: "chevron.backward"))
        back.translatesAutoresizingMaskIntoConstraints = false
        back.tintColor = snapshot.palette.incomingText.uiColor
        back.contentMode = .scaleAspectFit
        back.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        back.accessibilityIdentifier = "interface.preview.navigation.back"

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "Alicia Torreaux"
        title.font = AppearanceTypography.font(
            textStyle: .headline,
            appearanceSize: snapshot.profile.textSize,
            weight: .semibold
        )
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.textColor = snapshot.palette.incomingText.uiColor
        title.accessibilityIdentifier = "interface.preview.navigation.title"

        let online = UILabel()
        online.translatesAutoresizingMaskIntoConstraints = false
        online.text = L10n.text("presence__status__online", fallback: "Online")
        online.font = AppearanceTypography.font(
            textStyle: .caption1,
            appearanceSize: snapshot.profile.textSize,
            weight: .medium
        )
        online.adjustsFontForContentSizeCategory = true
        online.textAlignment = .center
        online.textColor = snapshot.accent.uiColor
        online.accessibilityIdentifier = "interface.preview.navigation.online"

        let titleStack = UIStackView(arrangedSubviews: [title, online])
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        titleStack.axis = .vertical
        titleStack.alignment = .fill
        titleStack.spacing = 0

        let avatarSlot = UIView()
        avatarSlot.translatesAutoresizingMaskIntoConstraints = false
        avatarSlot.isUserInteractionEnabled = false
        avatarSlot.accessibilityIdentifier = "interface.preview.navigation.avatarSlot"

        let avatar = UIImageView(image: UIImage(named: "interface_avatar_alicia"))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.accessibilityIdentifier = "interface.preview.navigation.avatar"
        avatar.accessibilityLabel = L10n.text("appearance__preview__alicia_avatar_accessibility_label", fallback: "Alicia Torreaux avatar")
        AppearancePreviewAvatarMaskRenderer.apply(
            .circle,
            to: avatar,
            size: ChatNavigationAvatarItemFactory.imageSize
        )

        backGlass.contentView.addSubview(back)
        avatarSlot.addSubview(avatar)
        navigation.addSubview(backGlass)
        navigation.addSubview(titleStack)
        navigation.addSubview(avatarSlot)
        NSLayoutConstraint.activate([
            navigation.heightAnchor.constraint(equalToConstant: 52),
            backGlass.leadingAnchor.constraint(equalTo: navigation.leadingAnchor),
            backGlass.centerYAnchor.constraint(equalTo: navigation.centerYAnchor),
            backGlass.widthAnchor.constraint(equalToConstant: 44),
            backGlass.heightAnchor.constraint(equalTo: backGlass.widthAnchor),
            back.centerXAnchor.constraint(equalTo: backGlass.contentView.centerXAnchor),
            back.centerYAnchor.constraint(equalTo: backGlass.contentView.centerYAnchor),
            back.widthAnchor.constraint(equalToConstant: 22),
            back.heightAnchor.constraint(equalTo: back.widthAnchor),
            avatarSlot.trailingAnchor.constraint(equalTo: navigation.trailingAnchor),
            avatarSlot.centerYAnchor.constraint(equalTo: navigation.centerYAnchor),
            avatarSlot.widthAnchor.constraint(equalToConstant: ChatNavigationAvatarItemFactory.controlSize),
            avatarSlot.heightAnchor.constraint(equalTo: avatarSlot.widthAnchor),
            avatar.centerXAnchor.constraint(equalTo: avatarSlot.centerXAnchor),
            avatar.centerYAnchor.constraint(equalTo: avatarSlot.centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: ChatNavigationAvatarItemFactory.imageSize),
            avatar.heightAnchor.constraint(equalTo: avatar.widthAnchor),
            titleStack.leadingAnchor.constraint(equalTo: backGlass.trailingAnchor, constant: 8),
            titleStack.trailingAnchor.constraint(equalTo: avatarSlot.leadingAnchor, constant: -8),
            titleStack.centerYAnchor.constraint(equalTo: navigation.centerYAnchor)
        ])
        return navigation
    }

    private func makeInterfaceMessageRow(
        text: String,
        outgoing: Bool,
        avatarName: String?,
        avatarIdentifier: String?,
        identifier: String,
        snapshot: ResolvedAppearanceSnapshot
    ) -> (row: UIView, host: AppearanceChatMessagePreviewHostView) {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let host = AppearanceChatMessagePreviewHostView()
        host.translatesAutoresizingMaskIntoConstraints = false
        host.configure(
            text: text,
            outgoing: outgoing,
            snapshot: snapshot,
            identifier: identifier,
            fontTextStyle: .body,
            reservesAvatarSpace: avatarName != nil
        )
        row.addSubview(host)
        if let avatarName, let avatarIdentifier {
            let avatar = makePreviewAvatar(
                named: avatarName,
                snapshot: snapshot,
                identifier: "interface.preview.messageAvatar.\(avatarIdentifier)"
            )
            row.addSubview(avatar)
            var constraints = [
                avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: ChatMessageBubbleGeometry.avatarInset),
                avatar.widthAnchor.constraint(equalToConstant: ChatMessageBubbleGeometry.avatarSize.width),
                avatar.heightAnchor.constraint(equalTo: avatar.widthAnchor),
                host.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                host.topAnchor.constraint(equalTo: row.topAnchor),
                host.bottomAnchor.constraint(equalTo: row.bottomAnchor)
            ]
            if snapshot.profile.avatarPosition == .top {
                constraints.append(avatar.topAnchor.constraint(equalTo: row.topAnchor, constant: 2))
            } else {
                constraints.append(avatar.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -2))
            }
            NSLayoutConstraint.activate(constraints)
        } else {
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                host.topAnchor.constraint(equalTo: row.topAnchor),
                host.bottomAnchor.constraint(equalTo: row.bottomAnchor)
            ])
        }
        return (row, host)
    }

    private func makePreviewAvatar(
        named imageName: String,
        snapshot: ResolvedAppearanceSnapshot,
        identifier: String
    ) -> UIImageView {
        let avatar = UIImageView(image: UIImage(named: imageName))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.accessibilityIdentifier = identifier
        avatar.accessibilityLabel = L10n.text("appearance__preview__user_avatar_accessibility_label", fallback: "User avatar")
        AppearancePreviewAvatarMaskRenderer.apply(
            snapshot.profile.avatarMask,
            to: avatar,
            size: ChatMessageBubbleGeometry.avatarSize.width
        )
        return avatar
    }

    private func makeChatRow(index: Int, snapshot: ResolvedAppearanceSnapshot) -> UIView {
        let row = UIView()
        row.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.86)
        row.layer.cornerRadius = 14
        let avatar = UIImageView()
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.image = UIImage(named: [
            "interface_avatar_alicia",
            "interface_avatar_roberto",
            "interface_avatar_campus",
            "interface_avatar_veronica"
        ][index])
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.accessibilityIdentifier = "interface.preview.chatListAvatar.\(index)"
        avatar.accessibilityLabel = L10n.text("appearance__preview__chat_avatar_accessibility_label", fallback: "Chat avatar")
        AppearancePreviewAvatarMaskRenderer.apply(
            snapshot.profile.avatarMask,
            to: avatar,
            size: 36
        )
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = AppearanceTypography.font(
            textStyle: .body,
            appearanceSize: snapshot.profile.textSize,
            weight: .semibold
        )
        title.text = ["Alicia", "Roberto", L10n.text("interface_settings__text__public_chat", fallback: "Public Chat"), "Veronica"][index]
        title.textColor = .label
        let subtitle = UILabel()
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        subtitle.font = AppearanceTypography.font(textStyle: .caption1, appearanceSize: snapshot.profile.textSize)
        subtitle.text = L10n.text("appearance__preview__message_label", fallback: "Preview message")
        subtitle.textColor = .secondaryLabel
        row.addSubview(avatar)
        row.addSubview(title)
        row.addSubview(subtitle)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            avatar.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
            avatar.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: 36),
            avatar.heightAnchor.constraint(equalToConstant: 36),
            title.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
            title.topAnchor.constraint(equalTo: row.topAnchor, constant: 5),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor),
            subtitle.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -5)
        ])
        return row
    }
}

/// A fixed-size preview avatar renderer. Interface Appearance previews use
/// local photo fixtures, so their shape needs to come from the profile being
/// previewed rather than from the global runtime mask manager.
private enum AppearancePreviewAvatarMaskRenderer {
    static func apply(
        _ avatarMask: AppearanceAvatarMask,
        to view: UIView,
        size: CGFloat
    ) {
        view.mask = nil
        view.layer.cornerRadius = 0
        guard avatarMask != .square else { return }
        let assetSize = size > 32 ? 56 : 32
        guard let maskImage = UIImage(named: "\(avatarMask.rawValue)_\(assetSize)pt") else { return }

        let maskView = UIImageView(image: maskImage)
        maskView.frame = CGRect(origin: .zero, size: CGSize(width: size, height: size))
        maskView.contentMode = .scaleToFill
        maskView.accessibilityIdentifier = "interface.preview.avatarMask.\(avatarMask.rawValue)"
        view.mask = maskView
    }
}

/// A compact, UIKit-native sample of the surfaces driven by the global
/// application tint. Chat bubble colors belong to the selected chat theme and
/// intentionally are not represented here.
final class AppearanceTintColorPreviewView: UIView {
    private let backButton = UIButton(type: .system)
    private let actionButton = UIButton(type: .system)
    private let modeControl = UISegmentedControl(items: [L10n.text("appearance__content__chats", fallback: "Chats"), L10n.text("navigation__destination__contacts", fallback: "Contacts")])
    private let notificationSwitch = UISwitch()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let slider = UISlider()
    private let pageControl = UIPageControl()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let composeButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true
        accessibilityIdentifier = "interface.tint.preview"
        accessibilityLabel = L10n.text("appearance__accent__preview_accessibility_label", fallback: "Application color preview")

        backButton.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
        backButton.accessibilityIdentifier = "interface.tint.preview.back"
        actionButton.setTitle(L10n.text("common__action__edit", fallback: "Edit"), for: .normal)
        actionButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        actionButton.accessibilityIdentifier = "interface.tint.preview.navigationAction"
        let title = UILabel()
        title.text = L10n.text("appearance__content__chats", fallback: "Chats")
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center
        let navigationRow = UIStackView(arrangedSubviews: [backButton, title, actionButton])
        navigationRow.axis = .horizontal
        navigationRow.alignment = .center
        navigationRow.distribution = .equalCentering

        modeControl.selectedSegmentIndex = 0
        modeControl.accessibilityIdentifier = "interface.tint.preview.mode"

        let notificationTitle = UILabel()
        notificationTitle.text = L10n.text("appearance__content__notifications", fallback: "Notifications")
        notificationTitle.font = .preferredFont(forTextStyle: .body)
        notificationSwitch.isOn = true
        notificationSwitch.isUserInteractionEnabled = false
        notificationSwitch.accessibilityIdentifier = "interface.tint.preview.switch"
        let notificationRow = UIStackView(arrangedSubviews: [notificationTitle, notificationSwitch])
        notificationRow.axis = .horizontal
        notificationRow.alignment = .center
        notificationRow.distribution = .equalSpacing

        composeButton.setImage(UIImage(systemName: "plus.circle.fill"), for: .normal)
        composeButton.accessibilityIdentifier = "interface.tint.preview.compose"
        let status = UILabel()
        status.text = L10n.text("appearance__content__new_message", fallback: "New message")
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.textColor = .secondaryLabel
        activityIndicator.startAnimating()
        let statusRow = UIStackView(arrangedSubviews: [composeButton, status, activityIndicator])
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = 8

        progress.progress = 0.66
        progress.accessibilityIdentifier = "interface.tint.preview.progress"
        slider.value = 0.62
        slider.isUserInteractionEnabled = false
        slider.accessibilityIdentifier = "interface.tint.preview.slider"
        pageControl.numberOfPages = 3
        pageControl.currentPage = 1
        pageControl.isUserInteractionEnabled = false
        pageControl.accessibilityIdentifier = "interface.tint.preview.pages"

        let stack = UIStackView(arrangedSubviews: [
            navigationRow,
            modeControl,
            notificationRow,
            statusRow,
            progress,
            slider,
            pageControl
        ])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            backButton.widthAnchor.constraint(equalToConstant: 30),
            actionButton.widthAnchor.constraint(equalToConstant: 44),
            composeButton.widthAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(snapshot: ResolvedAppearanceSnapshot) {
        let accent = snapshot.accent.uiColor
        tintColor = accent
        backButton.tintColor = accent
        actionButton.tintColor = accent
        modeControl.tintColor = accent
        modeControl.selectedSegmentTintColor = accent
        notificationSwitch.onTintColor = accent
        composeButton.tintColor = accent
        activityIndicator.color = accent
        progress.progressTintColor = accent
        slider.minimumTrackTintColor = accent
        pageControl.currentPageIndicatorTintColor = accent
    }
}

private extension AppearanceBubbleStyle {
    var messageTailIdentifier: String {
        switch self {
        case .noTail:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.noTail.rawValue
        case .smooth:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.smooth.rawValue
        case .bubble:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.bubble.rawValue
        case .bubbles:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.bubbles.rawValue
        case .curvy:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.curvy.rawValue
        case .stripes:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.stripes.rawValue
        case .transparent:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.transparent.rawValue
        case .wedge:
            return MessageStyleConfig.MessageBubbleContainer.CodingKeys.wedge.rawValue
        }
    }
}

private func appearanceMessageRadius(
    style: AppearanceBubbleStyle,
    value: Int
) -> MessageStyleConfig.MessageRadius.Radius {
    let bubbles = CommonConfigManager.shared.messageStyleConfig.messageBubbles
    let index = String(value)
    switch style {
    case .noTail: return bubbles.noTail.message.bubble.getRadiusFor(index: index)
    case .smooth: return bubbles.smooth.message.bubble.getRadiusFor(index: index)
    case .bubble: return bubbles.bubble.message.bubble.getRadiusFor(index: index)
    case .bubbles: return bubbles.bubbles.message.bubble.getRadiusFor(index: index)
    case .curvy: return bubbles.curvy.message.bubble.getRadiusFor(index: index)
    case .stripes: return bubbles.stripes.message.bubble.getRadiusFor(index: index)
    case .transparent: return bubbles.transparent.message.bubble.getRadiusFor(index: index)
    case .wedge: return bubbles.wedge.message.bubble.getRadiusFor(index: index)
    }
}

private enum AppearancePreviewStatus {
    case none
    case delivery
    case premiumLock

    var indicator: IndicatorType {
        switch self {
        case .none: return .none
        case .delivery, .premiumLock: return .read
        }
    }
}

private struct AppearancePreviewMessage: MessageType {
    let primary: String
    let jid = "preview@example.invalid"
    let owner = "preview-owner@example.invalid"
    let sender: Sender
    let messageId: String
    let sentDate = Date(timeIntervalSince1970: 1_700_000_000)
    let editDate: Date? = nil
    let kind: MessageKind
    let withAuthor = false
    let withAvatar: Bool
    let error = false
    let errorType = ""
    let canPinMessage = false
    let canEditMessage = false
    let canDeleteMessage = false
    let forwards: [MessageAttachment]
    let isOutgoing: Bool
    let isEdited = false
    let groupchatAuthorNickname = ""
    let groupchatAuthorBadge = ""
    let groupchatAuthorId = ""
    let isHasAttachedMessages: Bool
    let afterburnInterval: Double = 0
    let tailed = true
    let images: [ImageAttachment] = []
    let videos: [VideoAttachment] = []
    let locations: [LocationAttachment] = []
    let contacts: [ContactAttachment] = []
    let files: [FileAttachment] = []
    let audios: [AudioAttachment]
    let messageWarningText: String? = nil
    let timeMarkerText: NSAttributedString
    let indicator: IndicatorType
    let avatarUrl: String? = nil
    let attributedAuthor: NSAttributedString? = nil

    init(
        text: String,
        outgoing: Bool,
        snapshot: ResolvedAppearanceSnapshot,
        identifier: String? = nil,
        fontTextStyle: UIFont.TextStyle = .body,
        reservesAvatarSpace: Bool = false,
        forwards: [MessageAttachment] = [],
        audios: [AudioAttachment] = [],
        status: AppearancePreviewStatus? = nil
    ) {
        primary = "appearance-preview-\(identifier ?? (outgoing ? "outgoing" : "incoming"))"
        sender = Sender(id: outgoing ? "me" : "contact", displayName: outgoing ? L10n.text("appearance__preview__sender_me", fallback: "Me") : L10n.text("appearance__preview__sender_contact", fallback: "Contact"))
        messageId = primary
        isOutgoing = outgoing
        withAvatar = reservesAvatarSpace
        self.forwards = forwards
        self.audios = audios
        isHasAttachedMessages = forwards.isNotEmpty || audios.isNotEmpty
        let resolvedStatus = status ?? (outgoing ? .delivery : .none)
        indicator = resolvedStatus.indicator
        let textColor = outgoing
            ? snapshot.palette.outgoingText.uiColor
            : snapshot.palette.incomingText.uiColor
        kind = .attributedText(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: AppearanceTypography.font(
                        textStyle: fontTextStyle,
                        appearanceSize: snapshot.profile.textSize
                    ),
                    .foregroundColor: textColor
                ]
            )
        )
        timeMarkerText = NSAttributedString(
            string: resolvedStatus == .premiumLock ? "Premium" : "23:20",
            attributes: [
                .font: UIFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: UIColor.secondaryLabel
            ]
        )
    }
}

/// Hosts the production text-message cell and production layout calculator,
/// so the settings preview cannot drift from real chat bubble geometry.
private final class AppearanceChatMessagePreviewHostView: UIView {
    private struct Configuration {
        let text: String
        let outgoing: Bool
        let identifier: String?
        let fontTextStyle: UIFont.TextStyle
        let reservesAvatarSpace: Bool
        let forwards: [MessageAttachment]
        let audios: [AudioAttachment]
        let status: AppearancePreviewStatus
        let premiumLockAccessibilityIdentifier: String?
    }

    private let messageCell = TextMessageCell(frame: .zero)
    private let premiumLockView = UIImageView(image: UIImage(systemName: "lock.fill"))
    private var message: AppearancePreviewMessage?
    private var snapshot: ResolvedAppearanceSnapshot?
    private var measuredHeightConstraint: NSLayoutConstraint!
    private var configuration: Configuration?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        isUserInteractionEnabled = false
        premiumLockView.tintColor = .systemPurple
        premiumLockView.contentMode = .scaleAspectFit
        premiumLockView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        premiumLockView.isHidden = true
        premiumLockView.isAccessibilityElement = true
        addSubview(messageCell)
        messageCell.timeMarker.addSubview(premiumLockView)
        measuredHeightConstraint = heightAnchor.constraint(equalToConstant: 1)
        measuredHeightConstraint.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        text: String,
        outgoing: Bool,
        snapshot: ResolvedAppearanceSnapshot,
        identifier: String? = nil,
        fontTextStyle: UIFont.TextStyle = .body,
        reservesAvatarSpace: Bool = false,
        forwards: [MessageAttachment] = [],
        audios: [AudioAttachment] = [],
        status: AppearancePreviewStatus? = nil,
        premiumLockAccessibilityIdentifier: String? = nil
    ) {
        configuration = Configuration(
            text: text,
            outgoing: outgoing,
            identifier: identifier,
            fontTextStyle: fontTextStyle,
            reservesAvatarSpace: reservesAvatarSpace,
            forwards: forwards,
            audios: audios,
            status: status ?? (outgoing ? .delivery : .none),
            premiumLockAccessibilityIdentifier: premiumLockAccessibilityIdentifier
        )
        applyConfiguration(snapshot: snapshot)
    }

    func updateTypography(snapshot: ResolvedAppearanceSnapshot) {
        updateAppearance(snapshot: snapshot)
    }

    func updateAppearance(snapshot: ResolvedAppearanceSnapshot) {
        guard configuration != nil else { return }
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyConfiguration(snapshot: snapshot)
            if bounds.width > 0 {
                updateLayoutWidth(bounds.width)
            }
            CATransaction.commit()
        }
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    var messageContainerCenterY: CGFloat {
        let frame = messageCell.messageContainerView.convert(
            messageCell.messageContainerView.bounds,
            to: self
        )
        return frame.isEmpty ? bounds.midY : frame.midY
    }

    var messageContainerFrame: CGRect {
        messageCell.messageContainerView.convert(
            messageCell.messageContainerView.bounds,
            to: self
        )
    }

    func fittingHeight(
        for width: CGFloat,
        snapshot: ResolvedAppearanceSnapshot? = nil
    ) -> CGFloat {
        measuredLayout(for: width, snapshot: snapshot)?.cellSize.height ?? 1
    }

    private func applyConfiguration(snapshot: ResolvedAppearanceSnapshot) {
        guard let message = makeMessage(snapshot: snapshot), let configuration else { return }
        self.message = message
        self.snapshot = snapshot
        if let identifier = configuration.identifier {
            messageCell.accessibilityIdentifier = "interface.themePreview.chat.message.\(identifier)"
            messageCell.imagesView.accessibilityIdentifier = "interface.themePreview.chat.message.\(identifier).images"
            messageCell.audiosView.accessibilityIdentifier = "interface.themePreview.chat.message.\(identifier).audios"
        } else {
            messageCell.accessibilityIdentifier = configuration.outgoing
                ? "interface.preview.message.outgoing"
                : "interface.preview.message.incoming"
            messageCell.imagesView.accessibilityIdentifier = nil
            messageCell.audiosView.accessibilityIdentifier = nil
        }
        messageCell.messageContainerView.appearancePaletteOverride = snapshot.palette
        messageCell.configureForAppearancePreview(with: message)
        applyAccentToAudioPreview(snapshot.accent.uiColor)
        let showsPremiumLock = configuration.status == .premiumLock
        messageCell.timeMarker.indicatorView.isHidden = showsPremiumLock
        premiumLockView.isHidden = !showsPremiumLock
        premiumLockView.accessibilityIdentifier = showsPremiumLock
            ? configuration.premiumLockAccessibilityIdentifier
            : nil
        premiumLockView.accessibilityLabel = showsPremiumLock ? L10n.text("settings__title__premium", fallback: "Premium") : nil
        if bounds.width > 0 {
            updateLayoutWidth(bounds.width)
        }
    }

    private func makeMessage(snapshot: ResolvedAppearanceSnapshot) -> AppearancePreviewMessage? {
        guard let configuration else { return nil }
        return AppearancePreviewMessage(
            text: configuration.text,
            outgoing: configuration.outgoing,
            snapshot: snapshot,
            identifier: configuration.identifier,
            fontTextStyle: configuration.fontTextStyle,
            reservesAvatarSpace: configuration.reservesAvatarSpace,
            forwards: configuration.forwards,
            audios: configuration.audios,
            status: configuration.status
        )
    }

    /// Inline audio normally inherits its account palette. Appearance previews
    /// have no account context, so use the edited theme Accent explicitly.
    private func applyAccentToAudioPreview(_ accent: UIColor) {
        messageCell.audiosView.views.forEach { audioView in
            audioView.iconButton.backgroundColor = accent
            audioView.waveform.gradientStartColor = accent
            audioView.waveform.gradientEndColor = accent
            audioView.waveform.barBackgroundFillColor = accent.withAlphaComponent(0.24)
            audioView.durationLabel.textColor = accent.withAlphaComponent(0.86)
        }
    }

    func updateLayoutWidth(_ width: CGFloat) {
        guard width > 0, let layout = measuredLayout(for: width) else { return }
        if abs(measuredHeightConstraint.constant - layout.cellSize.height) > 0.5 {
            measuredHeightConstraint.constant = layout.cellSize.height
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0,
              let layout = measuredLayout(for: bounds.width),
              let snapshot else { return }
        updateLayoutWidth(bounds.width)
        messageCell.frame = CGRect(origin: .zero, size: layout.cellSize)
        messageCell.contentView.frame = messageCell.bounds
        let attributes = MessagesCollectionViewLayoutAttributes(
            forCellWith: IndexPath(item: 0, section: 0)
        )
        layout.apply(to: attributes)
        attributes.frame = CGRect(origin: .zero, size: layout.cellSize)
        messageCell.messageContainerView.appearancePaletteOverride = snapshot.palette
        messageCell.apply(attributes)
        messageCell.setNeedsLayout()
        messageCell.layoutIfNeeded()
        premiumLockView.frame = messageCell.timeMarker.indicatorView.frame
    }

    private func measuredLayout(
        for width: CGFloat,
        snapshot measurementSnapshot: ResolvedAppearanceSnapshot? = nil
    ) -> ChatMessageLayout? {
        let resolvedSnapshot = measurementSnapshot ?? snapshot
        let layoutMessage = measurementSnapshot.flatMap { makeMessage(snapshot: $0) } ?? message
        guard let layoutMessage, let resolvedSnapshot else { return nil }
        let interfaceStyle: UIUserInterfaceStyle
        switch resolvedSnapshot.profile.interfaceStyle {
        case .system: interfaceStyle = traitCollection.userInterfaceStyle
        case .light: interfaceStyle = .light
        case .dark: interfaceStyle = .dark
        }
        let context = ChatMessageLayoutContext(
            width: width,
            contentSizeCategory: traitCollection.preferredContentSizeCategory.rawValue,
            localeIdentifier: Locale.current.identifier,
            interfaceStyleRawValue: interfaceStyle.rawValue,
            messageStyle: resolvedSnapshot.profile.bubbleStyle.messageTailIdentifier,
            cornerRadius: String(resolvedSnapshot.profile.bubbleRadius),
            avatarMode: resolvedSnapshot.profile.avatarPosition.rawValue,
            appearanceSignature: resolvedSnapshot.layoutSignature
        )
        return ChatMessageLayoutCalculator.measure(layoutMessage, context: context)
    }
}

private final class AppearanceGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var colors: [UIColor] = [.systemBackground, .secondarySystemBackground] {
        didSet { update() }
    }

    private var gradient: CAGradientLayer { layer as! CAGradientLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func update() {
        gradient.colors = colors.map(\.cgColor)
        gradient.locations = colors.enumerated().map { NSNumber(value: Double($0.offset) / Double(max(colors.count - 1, 1))) }
    }
}

class AppearanceDraftViewController: BaseViewController {
    var document: AppearanceSettingsDocument
    var draft: AppearanceDraft
    let preview = AppearancePreviewView()
    private let onDraftCommitted: ((AppearanceSettingsDocument) -> Void)?

    var usesExternalDraftCommit: Bool { onDraftCommitted != nil }

    init(
        document: AppearanceSettingsDocument,
        title: String,
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        self.document = document
        draft = AppearanceDraft(profile: document.profile)
        self.onDraftCommitted = onDraftCommitted
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        if !usesExternalDraftCommit {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "checkmark"),
                style: .done,
                target: self,
                action: #selector(setTapped)
            )
            navigationItem.rightBarButtonItem?.accessibilityIdentifier = "interface.editor.set"
        }
        refreshSetButton()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil {
            draft.reset()
        }
    }

    func updatePreview() {
        let updated = documentWithDraftProfile
        preview.configure(document: updated, traits: traitCollection)
        publishDraftChangesIfNeeded()
        refreshSetButton()
    }

    func refreshSetButton() {
        guard !usesExternalDraftCommit else {
            navigationItem.rightBarButtonItem = nil
            return
        }
        navigationItem.rightBarButtonItem?.isEnabled = draft.isDirty
    }

    var documentWithDraftProfile: AppearanceSettingsDocument {
        var updated = document
        updated.profile = draft.profile
        return updated
    }

    func publishDraftChangesIfNeeded() {
        guard let onDraftCommitted else { return }
        let updated = documentWithDraftProfile
        guard updated != document else { return }
        document = updated
        onDraftCommitted(updated)
    }

    @objc func setTapped() {
        commitAndPop()
    }

    func commitAndPop() {
        let updated = documentWithDraftProfile
        if let onDraftCommitted {
            onDraftCommitted(updated)
            draft.accept()
            navigationController?.popViewController(animated: true)
            return
        }
        document = updated
        do {
            _ = try AppearanceCoordinator.shared.commit(document)
            draft.accept()
            navigationController?.popViewController(animated: true)
        } catch {
            showError(error.localizedDescription)
        }
    }

    func showError(_ message: String) {
        let alert = UIAlertController(title: L10n.text("appearance__error__apply_title", fallback: "Couldn’t apply appearance"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
        present(alert, animated: true)
    }
}

final class AppearanceAccentViewController: AppearanceDraftViewController {
    private let stack = UIStackView()
    private let swatches = UIStackView()
    private let tintPreview = AppearanceTintColorPreviewView()
    private var swatchButtons: [AppearanceAccentSwatchButton] = []

    init(
        document: AppearanceSettingsDocument,
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        super.init(
            document: document,
            title: L10n.text("appearance__accent__screen_title", fallback: "Application Color"),
            onDraftCommitted: onDraftCommitted
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        swatches.axis = .vertical
        swatches.distribution = .fillEqually
        swatches.spacing = 10
        tintPreview.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(tintPreview)
        stack.addArrangedSubview(swatches)
        let resolvedAccent = draft.profile.accentOverride
            ?? AppearanceResolver.resolve(
                document: document,
                traitStyle: traitCollection.userInterfaceStyle
            ).accent
        let palette = ["#1687F8", "#35B85A", "#F28A18", "#D94B54", "#9656DD", "#19A7A0", "#D04D91"]
            .compactMap(AppearanceColor.init(hex:))
        let colors = [resolvedAccent] + palette.filter { $0 != resolvedAccent }
        for rowStart in stride(from: 0, to: colors.count, by: 4) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 10
            for index in rowStart..<min(rowStart + 4, colors.count) {
                let color = colors[index]
                let button = AppearanceAccentSwatchButton(color: color)
                button.heightAnchor.constraint(equalToConstant: 44).isActive = true
                button.accessibilityIdentifier = "interface.accent.swatch.\(index)"
                button.addAction(UIAction { [weak self] _ in
                    self?.selectAccent(color)
                }, for: .touchUpInside)
                row.addArrangedSubview(button)
                swatchButtons.append(button)
            }
            while row.arrangedSubviews.count < 4 {
                let spacer = UIView()
                spacer.isUserInteractionEnabled = false
                row.addArrangedSubview(spacer)
            }
            swatches.addArrangedSubview(row)
        }
        let custom = UIButton(type: .system)
        custom.configuration = .filled()
        custom.configuration?.title = L10n.text("appearance__accent__choose_custom_color", fallback: "Choose Custom Color")
        custom.configuration?.image = UIImage(systemName: "circle.grid.3x3.fill")
        custom.configuration?.imagePadding = 8
        custom.addTarget(self, action: #selector(showCustomColorGrid), for: .touchUpInside)
        custom.accessibilityIdentifier = "interface.accent.custom"
        stack.addArrangedSubview(custom)
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            tintPreview.heightAnchor.constraint(equalToConstant: 276)
        ])
        updatePreview()
    }

    override func updatePreview() {
        let updated = documentWithDraftProfile
        let snapshot = AppearanceResolver.resolve(
            document: updated,
            traitStyle: traitCollection.userInterfaceStyle
        )
        tintPreview.configure(snapshot: snapshot)
        publishDraftChangesIfNeeded()
        refreshSetButton()
        updateSwatchSelection()
    }

    private func selectAccent(_ color: AppearanceColor) {
        draft.profile.accentOverride = color
        updatePreview()
    }

    private func updateSwatchSelection() {
        guard isViewLoaded else { return }
        let selected = draft.profile.accentOverride
            ?? AppearanceResolver.resolve(
                document: document,
                traitStyle: traitCollection.userInterfaceStyle
            ).accent
        swatchButtons.forEach { button in
            button.setSelected(button.color == selected)
        }
    }

    @objc private func showCustomColorGrid() {
        let initialColor = draft.profile.accentOverride?.uiColor
            ?? AppearanceResolver.resolve(document: document, traitStyle: traitCollection.userInterfaceStyle).accent.uiColor
        let picker = AppearanceCustomAccentColorViewController(
            initialColor: initialColor,
            selectionMode: .immediate
        )
        picker.onColorSelected = { [weak self] color in
            self?.selectAccent(color)
        }
        navigationController?.pushViewController(picker, animated: true)
    }
}

private final class AppearanceAccentSwatchButton: UIControl {
    let color: AppearanceColor

    private let colorView = UIView()
    private let checkmarkView = UIImageView(image: UIImage(systemName: "checkmark"))

    init(color: AppearanceColor) {
        self.color = color
        super.init(frame: .zero)
        accessibilityLabel = L10n.text("appearance__accent__color_accessibility_label", fallback: "Application color")
        colorView.isUserInteractionEnabled = false
        colorView.backgroundColor = color.uiColor
        colorView.layer.cornerCurve = .continuous
        colorView.translatesAutoresizingMaskIntoConstraints = false
        checkmarkView.tintColor = .white
        checkmarkView.contentMode = .scaleAspectFit
        checkmarkView.isUserInteractionEnabled = false
        checkmarkView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(colorView)
        addSubview(checkmarkView)
        NSLayoutConstraint.activate([
            colorView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            colorView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            colorView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            colorView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            checkmarkView.centerXAnchor.constraint(equalTo: centerXAnchor),
            checkmarkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkmarkView.widthAnchor.constraint(equalToConstant: 18),
            checkmarkView.heightAnchor.constraint(equalToConstant: 18)
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        colorView.layer.cornerRadius = colorView.bounds.height / 2
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        layer.borderWidth = selected ? 2 : 0
        layer.borderColor = selected ? UIColor.label.withAlphaComponent(0.65).cgColor : nil
        checkmarkView.tintColor = color.uiColor.isLightAppearanceColor ? .black : .white
        checkmarkView.isHidden = !selected
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
    }
}

enum AppearanceCustomAccentColorSelectionMode: Equatable {
    case confirmation
    case immediate
}

final class AppearanceCustomAccentColorViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onSave: ((AppearanceColor) -> Void)?
    var onColorSelected: ((AppearanceColor) -> Void)?

    private static let columnCount = 12
    private static let rowCount = 10
    private static let gridColors = makeGridColors()
    private static let quickColors = [
        "#000000", "#0A84FF", "#30D158", "#FFCC00", "#FF453A", "#A3A500", "#BF5AF2"
    ].compactMap(AppearanceColor.init(hex:))

    private let collectionView: UICollectionView
    private let selectedColorPreview = UIView()
    private let quickColorsStack = UIStackView()
    private var selectedColor: AppearanceColor
    private let selectionMode: AppearanceCustomAccentColorSelectionMode

    init(
        initialColor: UIColor,
        selectionMode: AppearanceCustomAccentColorSelectionMode = .confirmation
    ) {
        let initial = AppearanceColor(uiColor: initialColor)
        selectedColor = initial
        self.selectionMode = selectionMode
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = .zero
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("interface__colors__title", fallback: "Colors")
        view.backgroundColor = .systemBackground
        if selectionMode == .confirmation {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "xmark"),
                style: .plain,
                target: self,
                action: #selector(cancel)
            )
            navigationItem.leftBarButtonItem?.accessibilityIdentifier = "interface.accent.custom.cancel"
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "checkmark"),
                style: .done,
                target: self,
                action: #selector(saveSelectedColor)
            )
            navigationItem.rightBarButtonItem?.accessibilityIdentifier = "interface.accent.custom.save"
        }

        let gridContainer = UIView()
        gridContainer.translatesAutoresizingMaskIntoConstraints = false
        gridContainer.layer.cornerRadius = 16
        gridContainer.layer.cornerCurve = .continuous
        gridContainer.clipsToBounds = true
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.isScrollEnabled = false
        collectionView.accessibilityIdentifier = "interface.accent.custom.grid"
        collectionView.accessibilityLabel = L10n.text("appearance__accent__grid_accessibility_label", fallback: "Color grid")
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(
            AppearanceCustomAccentColorCell.self,
            forCellWithReuseIdentifier: AppearanceCustomAccentColorCell.reuseIdentifier
        )
        gridContainer.addSubview(collectionView)

        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator

        selectedColorPreview.translatesAutoresizingMaskIntoConstraints = false
        selectedColorPreview.layer.cornerRadius = 16
        selectedColorPreview.layer.cornerCurve = .continuous
        selectedColorPreview.layer.borderWidth = 1
        selectedColorPreview.layer.borderColor = UIColor.label.withAlphaComponent(0.1).cgColor
        selectedColorPreview.accessibilityIdentifier = "interface.accent.custom.preview"
        selectedColorPreview.accessibilityLabel = L10n.text("appearance__accent__selected_color_accessibility_label", fallback: "Selected custom color")

        configureQuickColors()
        let colorSummary = UIStackView(arrangedSubviews: [selectedColorPreview, quickColorsStack])
        colorSummary.axis = .horizontal
        colorSummary.alignment = .top
        colorSummary.spacing = 36
        colorSummary.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(gridContainer)
        view.addSubview(separator)
        view.addSubview(colorSummary)
        NSLayoutConstraint.activate([
            gridContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            gridContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            gridContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            gridContainer.heightAnchor.constraint(
                equalTo: gridContainer.widthAnchor,
                multiplier: CGFloat(Self.rowCount) / CGFloat(Self.columnCount)
            ),
            collectionView.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: gridContainer.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: gridContainer.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: gridContainer.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: gridContainer.trailingAnchor),
            separator.topAnchor.constraint(equalTo: gridContainer.bottomAnchor, constant: 24),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            colorSummary.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor),
            colorSummary.trailingAnchor.constraint(lessThanOrEqualTo: gridContainer.trailingAnchor),
            colorSummary.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 24),
            selectedColorPreview.widthAnchor.constraint(equalToConstant: 78),
            selectedColorPreview.heightAnchor.constraint(equalTo: selectedColorPreview.widthAnchor)
        ])
        updateSelectionPreview()
    }

    func select(color: AppearanceColor) {
        selectedColor = color
        collectionView.reloadData()
        updateSelectionPreview()
        if selectionMode == .immediate {
            onColorSelected?(color)
        }
    }

    @objc func saveSelectedColor() {
        onSave?(selectedColor)
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        Self.gridColors.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: AppearanceCustomAccentColorCell.reuseIdentifier,
            for: indexPath
        ) as! AppearanceCustomAccentColorCell
        let color = Self.gridColors[indexPath.item]
        cell.configure(color: color, selected: color == selectedColor)
        cell.accessibilityIdentifier = "interface.accent.custom.color.\(indexPath.item)"
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        select(color: Self.gridColors[indexPath.item])
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let width = collectionView.bounds.width / CGFloat(Self.columnCount)
        return CGSize(width: width, height: width)
    }

    private func configureQuickColors() {
        quickColorsStack.axis = .vertical
        quickColorsStack.alignment = .leading
        quickColorsStack.spacing = 12
        for rowStart in stride(from: 0, to: Self.quickColors.count, by: 5) {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.distribution = .fill
            row.spacing = 18
            let rowEnd = min(rowStart + 5, Self.quickColors.count)
            for index in rowStart..<rowEnd {
                let color = Self.quickColors[index]
                let button = AppearanceCustomAccentQuickColorButton(color: color)
                button.widthAnchor.constraint(equalToConstant: 30).isActive = true
                button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
                button.accessibilityIdentifier = "interface.accent.custom.quickColor.\(index)"
                button.addAction(UIAction { [weak self] _ in
                    self?.select(color: color)
                }, for: .touchUpInside)
                row.addArrangedSubview(button)
            }
            let count = rowEnd - rowStart
            let rowWidth = CGFloat(count * 30 + max(count - 1, 0) * 18)
            row.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
            quickColorsStack.addArrangedSubview(row)
        }
    }

    private func updateSelectionPreview() {
        guard isViewLoaded else { return }
        selectedColorPreview.backgroundColor = selectedColor.uiColor
        selectedColorPreview.accessibilityValue = selectedColor.hexString
    }

    private static func makeGridColors() -> [AppearanceColor] {
        let grayscale: [CGFloat] = [1, 0.93, 0.84, 0.74, 0.63, 0.52, 0.42, 0.32, 0.23, 0.14, 0.07, 0]
        let hueColumns: [CGFloat] = [
            192, 219, 251, 280, 335, 5, 21, 37, 47, 61, 77, 100
        ].map { $0 / 360 }
        let variants: [(saturation: CGFloat, brightness: CGFloat)] = [
            (0.95, 0.25), (0.95, 0.38), (0.94, 0.52), (0.92, 0.68),
            (0.86, 0.84), (0.70, 0.98), (0.52, 0.99), (0.33, 1), (0.15, 1)
        ]
        let neutral = grayscale.map { AppearanceColor(uiColor: UIColor(white: $0, alpha: 1)) }
        let colorRows = variants.flatMap { variant in
            hueColumns.map { hue in
                AppearanceColor(
                    uiColor: UIColor(
                        hue: hue,
                        saturation: variant.saturation,
                        brightness: variant.brightness,
                        alpha: 1
                    )
                )
            }
        }
        return neutral + colorRows
    }
}

private final class AppearanceCustomAccentColorCell: UICollectionViewCell {
    static let reuseIdentifier = "AppearanceCustomAccentColorCell"

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: AppearanceColor, selected: Bool) {
        contentView.backgroundColor = color.uiColor
        contentView.layer.borderWidth = selected ? 2 : 0
        contentView.layer.borderColor = selected ? UIColor.label.withAlphaComponent(0.8).cgColor : nil
        accessibilityLabel = L10n.text("appearance__accent__color_accessibility_label", fallback: "Application color")
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
    }
}

private final class AppearanceCustomAccentQuickColorButton: UIControl {
    private let color: AppearanceColor

    init(color: AppearanceColor) {
        self.color = color
        super.init(frame: .zero)
        backgroundColor = color.uiColor
        layer.cornerCurve = .continuous
        accessibilityLabel = L10n.text("appearance__accent__quick_color_accessibility_label", fallback: "Quick application color")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

private final class AppearanceTextSizeViewController: AppearanceDraftViewController {
    private enum Row: Int, CaseIterable {
        case manualSize
        case systemFont
    }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let previewHeader = UIView()
    private var manualSliderIndex: Int

    init(
        document: AppearanceSettingsDocument,
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        manualSliderIndex = AppearanceTextSize.fixedCases.firstIndex(of: document.profile.textSize)
            ?? AppearanceTextSize.fixedCases.firstIndex(of: .points17)!
        super.init(
            document: document,
            title: L10n.text("appearance__text_size__screen_title", fallback: "Text Size"),
            onDraftCommitted: onDraftCommitted
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        tableView.accessibilityIdentifier = "interface.textSize.table"
        tableView.register(
            AppearanceTextSizeSliderCell.self,
            forCellReuseIdentifier: AppearanceTextSizeSliderCell.reuseIdentifier
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppearanceTextSizeSystemFontCell")
        tableView.tableHeaderView = previewHeader
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        refreshControls()
        updatePreview()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreviewHeaderLayout()
    }

    override func updatePreview() {
        let updated = documentWithDraftProfile
        preview.configure(document: updated, traits: traitCollection, animated: false)
        updatePreviewHeaderLayout()
        publishDraftChangesIfNeeded()
        refreshSetButton()
    }

    private func selectManualSize(at index: Int) {
        let clampedIndex = min(max(index, 0), AppearanceTextSize.fixedCases.count - 1)
        manualSliderIndex = clampedIndex
        let selectedSize = AppearanceTextSize.fixedCases[clampedIndex]
        guard draft.profile.textSize != selectedSize else { return }
        draft.profile.textSize = selectedSize
        updateTypographyPreview()
        refreshSectionHeader()
        refreshSystemFontCell()
        refreshSliderTint(animated: true)
    }

    private func selectSystemFont() {
        guard draft.profile.textSize != .system else { return }
        draft.profile.textSize = .system
        updateTypographyPreview()
        refreshSectionHeader()
        refreshSystemFontCell()
        refreshSliderTint(animated: true)
    }

    private func updateTypographyPreview() {
        let updated = documentWithDraftProfile
        preview.configure(
            document: updated,
            traits: traitCollection,
            animated: false,
            updatingTypographyInPlace: true
        )
        updatePreviewHeaderLayout()
        publishDraftChangesIfNeeded()
        refreshSetButton()
    }

    private func updatePreviewHeaderLayout() {
        let headerWidth = tableView.bounds.width
        guard headerWidth > 0 else { return }
        let horizontalInset: CGFloat = 20
        let verticalInset: CGFloat = 16
        let previewWidth = max(headerWidth - horizontalInset * 2, 1)
        var maximumTextSizeDocument = documentWithDraftProfile
        maximumTextSizeDocument.profile.textSize = .points21
        let previewHeight = preview.contentFittingHeight(
            for: previewWidth,
            measuring: maximumTextSizeDocument
        )
        let headerHeight = previewHeight + verticalInset * 2
        let newHeaderSize = CGSize(width: headerWidth, height: headerHeight)
        guard previewHeader.frame.size != newHeaderSize else {
            preview.frame = CGRect(
                x: horizontalInset,
                y: verticalInset,
                width: previewWidth,
                height: previewHeight
            )
            return
        }
        previewHeader.frame = CGRect(origin: .zero, size: newHeaderSize)
        preview.frame = CGRect(
            x: horizontalInset,
            y: verticalInset,
            width: previewWidth,
            height: previewHeight
        )
        previewHeader.addSubview(preview)
        tableView.tableHeaderView = previewHeader
        preview.setNeedsLayout()
        preview.layoutIfNeeded()
    }

    private func refreshControls() {
        guard isViewLoaded else { return }
        tableView.reloadData()
    }

    private var sectionTitle: String {
        if draft.profile.textSize == .system {
            return L10n.text("appearance__text_size__section_system", fallback: "Text size: system")
        }
        return L10n.format("appearance__text_size__section_points_format", fallback: "Text size: %1$@", arguments: [String(describing: draft.profile.textSize.points ?? 17)])
    }

    private func refreshSectionHeader() {
        tableView.headerView(forSection: 0)?.textLabel?.text = sectionTitle
    }

    private func refreshSystemFontCell() {
        guard let cell = tableView.cellForRow(at: IndexPath(row: Row.systemFont.rawValue, section: 0)) else {
            return
        }
        configureSystemFontCell(cell)
    }

    private func refreshSliderTint(animated: Bool) {
        guard let cell = tableView.cellForRow(at: IndexPath(row: Row.manualSize.rawValue, section: 0))
            as? AppearanceTextSizeSliderCell else {
            return
        }
        cell.setSystemFontSelected(
            draft.profile.textSize == .system,
            tintColor: view.tintColor,
            animated: animated
        )
    }

    private func configureSystemFontCell(_ cell: UITableViewCell) {
        cell.textLabel?.text = L10n.text("appearance__text_size__use_system", fallback: "Set System font size")
        cell.textLabel?.textColor = view.tintColor
        cell.tintColor = view.tintColor
        cell.accessoryType = .none
        cell.accessibilityIdentifier = "interface.textSize.useSystem"
        cell.accessibilityLabel = L10n.text("appearance__text_size__use_system", fallback: "Set System font size")
        cell.accessibilityValue = draft.profile.textSize == .system ? L10n.text("abuse_report__accessibility_value__selected", fallback: "Selected") : nil
        cell.accessibilityTraits = draft.profile.textSize == .system ? [.button, .selected] : .button
    }
}

extension AppearanceTextSizeViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        Row.allCases.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        return sectionTitle
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let row = Row(rawValue: indexPath.row) else { return UITableViewCell() }
        switch row {
        case .manualSize:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: AppearanceTextSizeSliderCell.reuseIdentifier,
                for: indexPath
            ) as! AppearanceTextSizeSliderCell
            cell.configure(
                value: Float(manualSliderIndex),
                maximumValue: Float(AppearanceTextSize.fixedCases.count - 1),
                systemFontSelected: draft.profile.textSize == .system,
                tintColor: view.tintColor
            )
            cell.onValueChanged = { [weak self] value in
                self?.selectManualSize(at: Int(value.rounded()))
            }
            return cell
        case .systemFont:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "AppearanceTextSizeSystemFontCell",
                for: indexPath
            )
            configureSystemFontCell(cell)
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard Row(rawValue: indexPath.row) == .systemFont else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        selectSystemFont()
    }
}

private final class AppearanceTextSizeSliderCell: UITableViewCell {
    static let reuseIdentifier = "AppearanceTextSizeSliderCell"
    private static let systemFontTintAlpha: CGFloat = 0.5
    private static let tintAnimationDuration: TimeInterval = 0.2

    let slider = UISlider()
    var onValueChanged: ((Float) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        slider.isContinuous = true
        slider.accessibilityIdentifier = "interface.textSize.slider"
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

        let small = UILabel()
        small.text = "A"
        small.font = .systemFont(ofSize: 14)
        let large = UILabel()
        large.text = "A"
        large.font = .systemFont(ofSize: 28)
        let stack = UIStackView(arrangedSubviews: [small, slider, large])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 12
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        value: Float,
        maximumValue: Float,
        systemFontSelected: Bool,
        tintColor: UIColor
    ) {
        slider.minimumValue = 0
        slider.maximumValue = maximumValue
        slider.setValue(value, animated: false)
        setSystemFontSelected(systemFontSelected, tintColor: tintColor, animated: false)
    }

    func setSystemFontSelected(_ systemFontSelected: Bool, tintColor: UIColor, animated: Bool) {
        let alpha = systemFontSelected ? Self.systemFontTintAlpha : 1
        let resolvedTintColor = tintColor.withAlphaComponent(alpha)
        let changes = {
            self.slider.tintColor = resolvedTintColor
            self.slider.minimumTrackTintColor = resolvedTintColor
            self.slider.thumbTintColor = resolvedTintColor
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            changes()
            return
        }
        UIView.transition(
            with: slider,
            duration: Self.tintAnimationDuration,
            options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction, .allowAnimatedContent],
            animations: changes
        )
    }

    @objc private func sliderChanged() {
        onValueChanged?(slider.value)
    }
}

final class AppearanceBubbleViewController: AppearanceDraftViewController {
    private enum Section: Int, CaseIterable {
        case preview
        case radius
    }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let entitlementProvider: AppearanceEntitlementProviding
    private let paywallPresenter: (UIViewController) -> Bool
    private weak var galleryCell: AppearanceBubbleGalleryCell?
    private var hasPendingGalleryHeightUpdate = false
    private var policy: AppearancePremiumPolicy {
        return AppearancePremiumPolicy(
            isEntitled: entitlementProvider.hasActiveAppearanceEntitlement,
            subscriptionsEnabled: entitlementProvider.areSubscriptionsEnabled
        )
    }

    init(
        document: AppearanceSettingsDocument,
        entitlementProvider: AppearanceEntitlementProviding = LiveAppearanceEntitlementProvider(),
        paywallPresenter: @escaping (UIViewController) -> Bool = { parent in
            SubscribtionsPresenter().present(animated: true, parent: parent)
        },
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        self.entitlementProvider = entitlementProvider
        self.paywallPresenter = paywallPresenter
        super.init(
            document: document,
            title: L10n.text("appearance__bubbles__screen_title", fallback: "Message Bubbles"),
            onDraftCommitted: onDraftCommitted
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(
            AppearanceBubbleGalleryCell.self,
            forCellReuseIdentifier: AppearanceBubbleGalleryCell.reuseIdentifier
        )
        tableView.register(
            AppearanceBubbleRadiusCell.self,
            forCellReuseIdentifier: AppearanceBubbleRadiusCell.reuseIdentifier
        )
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 560
        tableView.accessibilityIdentifier = "interface.bubbles.table"
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(entitlementChanged),
            name: .premiumEntitlementDidChange,
            object: nil
        )
        tableView.reloadData()
    }

    private func select(_ value: AppearanceBubbleStyle) {
        draft.profile.bubbleStyle = value
        publishDraftChangesIfNeeded()
        tableView.reloadData()
        refreshSetButton()
    }

    override func setTapped() {
        guard !usesExternalDraftCommit else {
            super.setTapped()
            return
        }
        guard !policy.requiresPurchaseToCommit(
            draft.profile.bubbleStyle,
            currentlyApplied: document.profile.bubbleStyle
        ) else {
            _ = paywallPresenter(self)
            return
        }
        super.setTapped()
    }

    private func radiusChanged(to rawValue: Int) {
        let value = min(max(rawValue, 0), 16)
        draft.profile.bubbleRadius = value
        publishDraftChangesIfNeeded()
        galleryCell?.updateRadius(document: galleryDocument, traits: traitCollection)
        tableView.beginUpdates()
        tableView.endUpdates()
        refreshRadiusSectionHeader()
        refreshSetButton()
    }

    private func scheduleGalleryHeightUpdate() {
        guard !hasPendingGalleryHeightUpdate else { return }
        hasPendingGalleryHeightUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            hasPendingGalleryHeightUpdate = false
            UIView.performWithoutAnimation {
                self.tableView.beginUpdates()
                self.tableView.endUpdates()
            }
        }
    }

    @objc private func entitlementChanged() {
        tableView.reloadData()
    }

    private var galleryDocument: AppearanceSettingsDocument {
        var updated = document
        updated.profile = draft.profile
        return updated
    }

    private var radiusSectionTitle: String {
        "Radius: \(draft.profile.bubbleRadius)"
    }

    private func refreshRadiusSectionHeader() {
        tableView.headerView(forSection: Section.radius.rawValue)?.textLabel?.text = radiusSectionTitle
    }
}

extension AppearanceBubbleViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        1
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section) == .radius ? radiusSectionTitle : nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let section = Section(rawValue: indexPath.section) else {
            return UITableViewCell()
        }

        switch section {
        case .preview:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: AppearanceBubbleGalleryCell.reuseIdentifier,
                for: indexPath
            ) as? AppearanceBubbleGalleryCell else {
                return UITableViewCell()
            }
            let lockedStyles: Set<AppearanceBubbleStyle> = policy.isEntitled
                ? []
                : Set(AppearanceBubbleStyle.premiumCases)
            cell.configure(
                document: galleryDocument,
                traits: traitCollection,
                styles: policy.visibleBubbleStyles,
                selectedStyle: draft.profile.bubbleStyle,
                lockedStyles: lockedStyles,
                onStyleSelected: { [weak self] style in
                    self?.select(style)
                },
                onPreferredHeightChanged: { [weak self] in
                    self?.scheduleGalleryHeightUpdate()
                }
            )
            galleryCell = cell
            return cell
        case .radius:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: AppearanceBubbleRadiusCell.reuseIdentifier,
                for: indexPath
            ) as? AppearanceBubbleRadiusCell else {
                return UITableViewCell()
            }
            cell.configure(radius: draft.profile.bubbleRadius) { [weak self] value in
                self?.radiusChanged(to: value)
            }
            return cell
        }
    }
}

private final class AppearanceBubbleGalleryCell: UITableViewCell {
    static let reuseIdentifier = "AppearanceBubbleGalleryCell"

    private let gallery = AppearanceBubbleStyleGalleryView()
    private var onPreferredHeightChanged: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        gallery.translatesAutoresizingMaskIntoConstraints = false
        gallery.layer.cornerRadius = 0
        gallery.layer.maskedCorners = []
        gallery.onPreferredHeightChanged = { [weak self] in
            self?.onPreferredHeightChanged?()
        }
        contentView.addSubview(gallery)
        NSLayoutConstraint.activate([
            gallery.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            gallery.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            gallery.topAnchor.constraint(equalTo: contentView.topAnchor),
            gallery.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
        accessibilityIdentifier = "interface.bubbles.previewSection"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        document: AppearanceSettingsDocument,
        traits: UITraitCollection,
        styles: [AppearanceBubbleStyle],
        selectedStyle: AppearanceBubbleStyle,
        lockedStyles: Set<AppearanceBubbleStyle>,
        onStyleSelected: @escaping (AppearanceBubbleStyle) -> Void,
        onPreferredHeightChanged: @escaping () -> Void
    ) {
        self.onPreferredHeightChanged = onPreferredHeightChanged
        gallery.onStyleSelected = onStyleSelected
        gallery.configure(
            document: document,
            traits: traits,
            styles: styles,
            selectedStyle: selectedStyle,
            lockedStyles: lockedStyles
        )
    }

    func updateRadius(document: AppearanceSettingsDocument, traits: UITraitCollection) {
        gallery.updateRadius(document: document, traits: traits)
    }
}

private final class AppearanceBubbleRadiusCell: UITableViewCell {
    static let reuseIdentifier = "AppearanceBubbleRadiusCell"

    private let slider = UISlider()
    private var onRadiusChanged: ((Int) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.minimumValue = 0
        slider.maximumValue = 16
        slider.accessibilityIdentifier = "interface.bubbles.radius"
        slider.accessibilityLabel = L10n.text("appearance__bubbles__radius_accessibility_label", fallback: "Radius")
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        contentView.addSubview(slider)
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            slider.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            slider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        ])
        accessibilityIdentifier = "interface.bubbles.radiusSection"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(radius: Int, onRadiusChanged: @escaping (Int) -> Void) {
        let value = min(max(radius, 0), 16)
        slider.setValue(Float(value), animated: false)
        slider.accessibilityValue = "\(value)"
        self.onRadiusChanged = onRadiusChanged
    }

    @objc private func sliderChanged() {
        let value = min(max(Int(slider.value.rounded()), 0), 16)
        slider.setValue(Float(value), animated: false)
        slider.accessibilityValue = "\(value)"
        onRadiusChanged?(value)
    }
}

/// A single, wallpaper-backed choice surface for every message bubble shape.
/// It uses the same message host as the rest of Interface Appearance, while
/// keeping the selection control adjacent to the message it changes.
final class AppearanceBubbleStyleGalleryView: UIView {
    private enum Metrics {
        static let messageSpacing: CGFloat = 8
        static let verticalInset: CGFloat = 16
        static let horizontalInset: CGFloat = 0
    }

    var onStyleSelected: ((AppearanceBubbleStyle) -> Void)?
    var onPreferredHeightChanged: (() -> Void)?
    var showsBackground = true {
        didSet {
            backgroundView.isHidden = !showsBackground
        }
    }

    private let backgroundView = ChatBackgroundBackdropView()
    private let rowsContainer = UIView()
    private var rows: [AppearanceBubbleStyle: AppearanceBubbleStyleRow] = [:]
    private var orderedStyles: [AppearanceBubbleStyle] = []
    private var minimumHeight: CGFloat = 0
    private var rowsContainerHeightConstraint: NSLayoutConstraint!

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: minimumHeight)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.accessibilityIdentifier = "interface.bubbles.background"
        rowsContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backgroundView)
        addSubview(rowsContainer)
        rowsContainerHeightConstraint = rowsContainer.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowsContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.horizontalInset),
            rowsContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.horizontalInset),
            rowsContainer.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.verticalInset),
            rowsContainer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Metrics.verticalInset),
            rowsContainerHeightConstraint
        ])
        accessibilityIdentifier = "interface.bubbles.gallery"
        accessibilityLabel = L10n.text("appearance__bubbles__styles_accessibility_label", fallback: "Message bubble styles")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        document: AppearanceSettingsDocument,
        traits: UITraitCollection,
        styles: [AppearanceBubbleStyle],
        selectedStyle: AppearanceBubbleStyle,
        lockedStyles: Set<AppearanceBubbleStyle>
    ) {
        backgroundView.configure(document: document)
        rebuildRowsIfNeeded(for: styles)
        for style in styles {
            guard let row = rows[style] else { continue }
            var styleDocument = document
            styleDocument.profile.bubbleStyle = style
            let snapshot = AppearanceResolver.resolve(document: styleDocument, traitStyle: traits.userInterfaceStyle)
            row.configure(
                style: style,
                text: Self.sampleText(for: style),
                outgoing: true,
                snapshot: snapshot,
                selected: style == selectedStyle,
                locked: lockedStyles.contains(style),
                accent: snapshot.accent.uiColor
            )
        }
        setNeedsLayout()
    }

    func updateRadius(
        document: AppearanceSettingsDocument,
        traits: UITraitCollection
    ) {
        guard orderedStyles.isNotEmpty else { return }
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for style in orderedStyles {
                guard let row = rows[style] else { continue }
                var styleDocument = document
                styleDocument.profile.bubbleStyle = style
                let snapshot = AppearanceResolver.resolve(
                    document: styleDocument,
                    traitStyle: traits.userInterfaceStyle
                )
                row.updateRadius(snapshot: snapshot)
            }
            CATransaction.commit()
        }
    }

    private func rebuildRowsIfNeeded(for styles: [AppearanceBubbleStyle]) {
        guard orderedStyles != styles else { return }
        rowsContainer.subviews.forEach { $0.removeFromSuperview() }
        rows.removeAll(keepingCapacity: true)
        orderedStyles = styles
        for style in styles {
            let row = AppearanceBubbleStyleRow()
            row.onSelect = { [weak self] style in
                self?.onStyleSelected?(style)
            }
            row.translatesAutoresizingMaskIntoConstraints = true
            rows[style] = row
            rowsContainer.addSubview(row)
        }
        minimumHeight = CGFloat(styles.count) * 64
            + CGFloat(max(styles.count - 1, 0)) * Metrics.messageSpacing
            + Metrics.verticalInset * 2
        rowsContainerHeightConstraint.constant = max(0, minimumHeight - Metrics.verticalInset * 2)
        invalidateIntrinsicContentSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutRows()
    }

    private func layoutRows() {
        let rowWidth = rowsContainer.bounds.width
        guard rowWidth > 0 else { return }

        var nextRowOriginY: CGFloat = 0
        var previousMessageBottom: CGFloat?
        for style in orderedStyles {
            guard let row = rows[style] else { continue }
            let rowHeight = row.fittingHeight(for: rowWidth)
            row.frame = CGRect(x: 0, y: nextRowOriginY, width: rowWidth, height: rowHeight)
            row.setNeedsLayout()
            row.layoutIfNeeded()

            let messageFrame = row.messageContainerFrame
            if let previousMessageBottom {
                row.frame.origin.y = previousMessageBottom
                    + Metrics.messageSpacing
                    - messageFrame.minY
                row.setNeedsLayout()
                row.layoutIfNeeded()
            }

            let positionedMessageFrame = row.messageContainerFrame
            previousMessageBottom = row.frame.minY + positionedMessageFrame.maxY
            nextRowOriginY = row.frame.maxY
        }

        let contentHeight = max(nextRowOriginY, previousMessageBottom ?? 0, 1)
        let updatedMinimumHeight = ceil(contentHeight + Metrics.verticalInset * 2)
        if abs(rowsContainerHeightConstraint.constant - contentHeight) > 0.5 {
            rowsContainerHeightConstraint.constant = contentHeight
        }
        if abs(minimumHeight - updatedMinimumHeight) > 0.5 {
            minimumHeight = updatedMinimumHeight
            invalidateIntrinsicContentSize()
            onPreferredHeightChanged?()
        }
    }

    private static func sampleText(for style: AppearanceBubbleStyle) -> String {
        switch style {
        case .noTail: return L10n.text("appearance__bubble_preview__no_tail_message", fallback: "Can we meet after lunch today?")
        case .smooth: return L10n.text("appearance__bubble_preview__smooth_message", fallback: "The train leaves in twenty minutes.")
        case .bubble: return L10n.text("appearance__bubble_preview__bubble_message", fallback: "I'll send the photo when I get home.")
        case .bubbles: return L10n.text("appearance__bubble_preview__bubbles_message", fallback: "The coffee place opens at eight.")
        case .curvy: return L10n.text("appearance__bubble_preview__curvy_message", fallback: "We can talk again tomorrow morning.")
        case .stripes: return L10n.text("appearance__bubble_preview__stripes_message", fallback: "I saved the address in the notes.")
        case .transparent: return L10n.text("appearance__bubble_preview__transparent_message", fallback: "Let me know when you arrive home.")
        case .wedge: return L10n.text("appearance__bubble_preview__wedge_message", fallback: "That works for me, thanks for checking.")
        }
    }
}

private final class AppearanceBubbleStyleRow: UIControl {
    private enum Metrics {
        static let selectionLeading: CGFloat = 4
        static let selectionWidth: CGFloat = 26
        static let verticalInset: CGFloat = 0
    }

    var onSelect: ((AppearanceBubbleStyle) -> Void)?

    private let selectionIndicator = AppearanceBubbleSelectionIndicatorView()
    private let messageHost = AppearanceChatMessagePreviewHostView()
    private var style: AppearanceBubbleStyle?
    private var selectionCenterYConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        selectionIndicator.translatesAutoresizingMaskIntoConstraints = false
        messageHost.translatesAutoresizingMaskIntoConstraints = false
        messageHost.isUserInteractionEnabled = false
        addSubview(messageHost)
        addSubview(selectionIndicator)
        selectionCenterYConstraint = selectionIndicator.centerYAnchor.constraint(
            equalTo: messageHost.topAnchor,
            constant: 32
        )
        NSLayoutConstraint.activate([
            selectionIndicator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.selectionLeading),
            selectionCenterYConstraint,
            selectionIndicator.widthAnchor.constraint(equalToConstant: Metrics.selectionWidth),
            selectionIndicator.heightAnchor.constraint(equalTo: selectionIndicator.widthAnchor),
            messageHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            messageHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            messageHost.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.verticalInset),
            messageHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.verticalInset)
        ])
        selectionIndicator.isUserInteractionEnabled = false
        addAction(UIAction { [weak self] _ in
            guard let self, let style = self.style else { return }
            self.onSelect?(style)
        }, for: .touchUpInside)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        messageHost.updateLayoutWidth(messageHost.bounds.width)
        messageHost.layoutIfNeeded()
        let centerY = messageHost.messageContainerCenterY
        if abs(selectionCenterYConstraint.constant - centerY) > 0.5 {
            selectionCenterYConstraint.constant = centerY
        }
    }

    func fittingHeight(for width: CGFloat) -> CGFloat {
        messageHost.fittingHeight(for: max(1, width)) + Metrics.verticalInset * 2
    }

    var messageContainerFrame: CGRect {
        messageHost.convert(messageHost.messageContainerFrame, to: self)
    }

    func configure(
        style: AppearanceBubbleStyle,
        text: String,
        outgoing: Bool,
        snapshot: ResolvedAppearanceSnapshot,
        selected: Bool,
        locked: Bool,
        accent: UIColor
    ) {
        self.style = style
        messageHost.configure(
            text: text,
            outgoing: outgoing,
            snapshot: snapshot,
            status: locked ? .premiumLock : .delivery,
            premiumLockAccessibilityIdentifier: locked
                ? "interface.bubble.lock.\(style.rawValue)"
                : nil
        )
        messageHost.accessibilityIdentifier = "interface.bubble.message.\(style.rawValue)"
        selectionIndicator.configure(selected: selected, accent: accent)
        selectionIndicator.accessibilityIdentifier = "interface.bubble.\(style.rawValue).selection"
        accessibilityIdentifier = "interface.bubble.\(style.rawValue)"
        accessibilityLabel = style.displayName
        accessibilityValue = locked
            ? L10n.text(
                "settings__passcode__premium_required_status",
                fallback: "Premium"
            )
            : (selected
                ? L10n.text(
                    "abuse_report__accessibility_value__selected",
                    fallback: "Selected"
                )
                : nil)
        accessibilityTraits = selected ? [.button, .selected] : .button
    }

    func updateRadius(snapshot: ResolvedAppearanceSnapshot) {
        messageHost.updateAppearance(snapshot: snapshot)
    }
}

private final class AppearanceBubbleSelectionIndicatorView: UIView {
    private let checkmarkView = UIImageView(image: UIImage(systemName: "checkmark"))

    convenience init(accessibilityLabel: String) {
        self.init(frame: .zero)
        self.accessibilityLabel = accessibilityLabel
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        checkmarkView.translatesAutoresizingMaskIntoConstraints = false
        checkmarkView.tintColor = .white
        checkmarkView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        addSubview(checkmarkView)
        NSLayoutConstraint.activate([
            checkmarkView.centerXAnchor.constraint(equalTo: centerXAnchor),
            checkmarkView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isAccessibilityElement = true
        accessibilityLabel = L10n.text("appearance__bubbles__selection_accessibility_label", fallback: "Bubble style selection")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.width / 2
        layer.cornerCurve = .continuous
    }

    func configure(selected: Bool, accent: UIColor) {
        backgroundColor = selected ? accent : UIColor.systemBackground.withAlphaComponent(0.86)
        layer.borderWidth = selected ? 0 : 2
        layer.borderColor = selected ? nil : UIColor.tertiaryLabel.cgColor
        checkmarkView.isHidden = !selected
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : L10n.text(
                "abuse_report__accessibility_value__not_selected",
                fallback: "Not selected"
            )
    }
}

final class AppearanceAvatarViewController: AppearanceDraftViewController {
    private let scrollView = UIScrollView()
    private let gallery = AppearanceAvatarMaskGalleryView()
    private let entitlementProvider: AppearanceEntitlementProviding
    private let paywallPresenter: (UIViewController) -> Bool
    private var policy: AppearancePremiumPolicy {
        return AppearancePremiumPolicy(
            isEntitled: entitlementProvider.hasActiveAppearanceEntitlement,
            subscriptionsEnabled: entitlementProvider.areSubscriptionsEnabled
        )
    }

    init(
        document: AppearanceSettingsDocument,
        entitlementProvider: AppearanceEntitlementProviding = LiveAppearanceEntitlementProvider(),
        paywallPresenter: @escaping (UIViewController) -> Bool = { parent in
            SubscribtionsPresenter().present(animated: true, parent: parent)
        },
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        self.entitlementProvider = entitlementProvider
        self.paywallPresenter = paywallPresenter
        super.init(
            document: document,
            title: L10n.text("appearance__avatars__screen_title", fallback: "Avatars"),
            onDraftCommitted: onDraftCommitted
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setTapped() {
        guard !usesExternalDraftCommit else {
            super.setTapped()
            return
        }
        guard !policy.requiresPurchaseToCommit(
            draft.profile.avatarMask,
            currentlyApplied: document.profile.avatarMask
        ) else {
            _ = paywallPresenter(self)
            return
        }
        super.setTapped()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.backgroundColor = .systemBackground
        scrollView.alwaysBounceVertical = true
        gallery.translatesAutoresizingMaskIntoConstraints = false
        gallery.showsBackground = false
        gallery.onMaskSelected = { [weak self] mask in
            self?.select(mask)
        }
        view.addSubview(scrollView)
        scrollView.addSubview(gallery)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            gallery.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            gallery.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            gallery.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            gallery.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            gallery.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
        updateGallery()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(entitlementChanged),
            name: .premiumEntitlementDidChange,
            object: nil
        )
    }

    private func select(_ value: AppearanceAvatarMask) {
        draft.profile.avatarMask = value
        publishDraftChangesIfNeeded()
        updateGallery()
        refreshSetButton()
    }

    @objc private func entitlementChanged() {
        updateGallery()
    }

    private func updateGallery() {
        var updated = document
        updated.profile = draft.profile
        let lockedMasks: Set<AppearanceAvatarMask> = policy.isEntitled
            ? []
            : Set(AppearanceAvatarMask.premiumCases)
        gallery.configure(
            document: updated,
            traits: traitCollection,
            masks: policy.visibleAvatarMasks,
            selectedMask: draft.profile.avatarMask,
            lockedMasks: lockedMasks
        )
    }
}

/// A chat-list choice surface for avatar masks. Each row uses the actual mask
/// asset that runtime avatar views use, making the selected form easy to see
/// in context instead of asking the user to infer it from a symbol grid.
final class AppearanceAvatarMaskGalleryView: UIView {
    private enum Metrics {
        static let rowHeight: CGFloat = 84
        static let verticalInset: CGFloat = 10
        static let horizontalInset: CGFloat = 0
    }

    /// This intentionally mirrors the fixture data used by the Chat Themes
    /// Chats-page preview.  The avatar chooser then has the same visual
    fileprivate struct Fixture {
        let name: String
        let message: String
        let time: String
        let avatarAssetName: String
        let status: ResourceStatus
        let entity: RosterItemEntity
        let conversationType: ClientSynchronizationManager.ConversationType
        let delivery: MessageStorageItem.MessageSendingState?
        let unread: Int
        let isPinned: Bool
        let author: String?
    }

    var onMaskSelected: ((AppearanceAvatarMask) -> Void)?
    var showsBackground = true {
        didSet {
            backgroundView.isHidden = !showsBackground
        }
    }

    private let backgroundView = ChatBackgroundBackdropView()
    private let rowsContainer = UIView()
    private var rows: [AppearanceAvatarMask: AppearanceAvatarMaskRow] = [:]
    private var orderedMasks: [AppearanceAvatarMask] = []
    private var minimumHeight: CGFloat = 0
    private var rowsContainerHeightConstraint: NSLayoutConstraint!

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: minimumHeight)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.accessibilityIdentifier = "interface.avatars.background"
        rowsContainer.translatesAutoresizingMaskIntoConstraints = false
        rowsContainer.backgroundColor = .systemBackground
        rowsContainer.accessibilityIdentifier = "interface.avatars.listBackground"
        rowsContainer.clipsToBounds = true
        addSubview(backgroundView)
        addSubview(rowsContainer)
        rowsContainerHeightConstraint = rowsContainer.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowsContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.horizontalInset),
            rowsContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.horizontalInset),
            rowsContainer.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.verticalInset),
            rowsContainer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Metrics.verticalInset),
            rowsContainerHeightConstraint
        ])
        accessibilityIdentifier = "interface.avatars.gallery"
        accessibilityLabel = L10n.text("appearance__avatars__shapes_accessibility_label", fallback: "Avatar shapes")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        document: AppearanceSettingsDocument,
        traits: UITraitCollection,
        masks: [AppearanceAvatarMask],
        selectedMask: AppearanceAvatarMask,
        lockedMasks: Set<AppearanceAvatarMask>
    ) {
        backgroundView.configure(document: document)
        rebuildRowsIfNeeded(for: masks)
        let snapshot = AppearanceResolver.resolve(document: document, traitStyle: traits.userInterfaceStyle)
        rowsContainer.backgroundColor = .systemBackground
        for (index, mask) in masks.enumerated() {
            rows[mask]?.configure(
                mask: mask,
                fixture: Self.fixtures[index % Self.fixtures.count],
                accent: snapshot.accent.uiColor,
                selected: mask == selectedMask,
                locked: lockedMasks.contains(mask),
                showsSeparator: index < masks.count - 1
            )
        }
        setNeedsLayout()
    }

    private func rebuildRowsIfNeeded(for masks: [AppearanceAvatarMask]) {
        guard orderedMasks != masks else { return }
        rowsContainer.subviews.forEach { $0.removeFromSuperview() }
        rows.removeAll(keepingCapacity: true)
        orderedMasks = masks
        for mask in masks {
            let row = AppearanceAvatarMaskRow()
            row.onSelect = { [weak self] mask in
                self?.onMaskSelected?(mask)
            }
            rows[mask] = row
            rowsContainer.addSubview(row)
        }
        let height = CGFloat(masks.count) * Metrics.rowHeight
        rowsContainerHeightConstraint.constant = height
        minimumHeight = height + Metrics.verticalInset * 2
        invalidateIntrinsicContentSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, mask) in orderedMasks.enumerated() {
            rows[mask]?.frame = CGRect(
                x: 0,
                y: CGFloat(index) * Metrics.rowHeight,
                width: rowsContainer.bounds.width,
                height: Metrics.rowHeight
            )
        }
    }

    private static var fixtures: [Fixture] { [
        Fixture(name: "Alicia Torreaux", message: L10n.text("appearance__chat_list_preview__message_alicia", fallback: "Bob says hi. 😊 ❤️ 😱"), time: "13:02", avatarAssetName: "interface_avatar_alicia", status: .offline, entity: .contact, conversationType: .regular, delivery: .read, unread: 0, isPinned: true, author: nil),
        Fixture(name: "Roberto", message: L10n.text("appearance__chat_list_preview__message_typing", fallback: "••• typing"), time: "14:01", avatarAssetName: "interface_avatar_roberto", status: .online, entity: .contact, conversationType: .regular, delivery: nil, unread: 0, isPinned: false, author: nil),
        Fixture(name: "Campus Public Chat", message: L10n.text("appearance__chat_list_preview__message_campus", fallback: "We just reached 2,500 members! WOO!"), time: "13:53", avatarAssetName: "interface_avatar_campus", status: .online, entity: .groupchat, conversationType: .group, delivery: nil, unread: 0, isPinned: false, author: "Jennie Alpha"),
        Fixture(name: "Veronica", message: L10n.text("appearance__chat_list_preview__message_veronica", fallback: "Table for four, 2PM. Be there."), time: "13:50", avatarAssetName: "interface_avatar_veronica", status: .offline, entity: .contact, conversationType: .regular, delivery: nil, unread: 0, isPinned: false, author: nil),
        Fixture(name: "Animal Videos", message: L10n.text("appearance__chat_list_preview__message_animal_videos", fallback: "Vote now! Moar cat videos in this channel?"), time: "13:16", avatarAssetName: "interface_avatar_animal_videos", status: .offline, entity: .groupchat, conversationType: .channel, delivery: nil, unread: 0, isPinned: false, author: nil),
        Fixture(name: "Little Sister", message: L10n.text("appearance__chat_list_preview__message_little_sister", fallback: "Don’t tell mom yet, but I got the job! I’m going to ROME!"), time: "12:54", avatarAssetName: "interface_avatar_little_sister", status: .offline, entity: .incognitoChat, conversationType: .omemo, delivery: nil, unread: 1, isPinned: false, author: nil),
        Fixture(name: "Jennie Alpha", message: L10n.text("appearance__chat_list_preview__message_jennie", fallback: "🖼️ Check these out"), time: "12:53", avatarAssetName: "interface_avatar_jennie", status: .offline, entity: .contact, conversationType: .regular, delivery: nil, unread: 0, isPinned: false, author: nil)
    ] }
}

private final class AppearanceAvatarMaskRow: UIControl {
    private enum Metrics {
        static let selectionLeading: CGFloat = 8
        static let selectionWidth: CGFloat = 26
        static let selectionToAvatarSpacing: CGFloat = 8
        static let chatCellAvatarLeadingInset: CGFloat = 16
        static let selectionToChatSpacing = selectionToAvatarSpacing - chatCellAvatarLeadingInset
        static let separatorLeadingInset: CGFloat = 96
    }

    var onSelect: ((AppearanceAvatarMask) -> Void)?

    private let selectionIndicator = AppearanceBubbleSelectionIndicatorView(
        accessibilityLabel: L10n.text("appearance__avatars__shape_accessibility_label", fallback: "Avatar shape selection")
    )
    private let chatCell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
    private let separator = UIView()
    private var selectedMask: AppearanceAvatarMask?

    override init(frame: CGRect) {
        super.init(frame: frame)
        selectionIndicator.translatesAutoresizingMaskIntoConstraints = false
        chatCell.translatesAutoresizingMaskIntoConstraints = false
        chatCell.selectionStyle = .none
        chatCell.isUserInteractionEnabled = false
        chatCell.isAccessibilityElement = false
        chatCell.backgroundColor = .clear
        chatCell.contentView.backgroundColor = .clear
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        addSubview(selectionIndicator)
        addSubview(chatCell)
        addSubview(separator)
        NSLayoutConstraint.activate([
            selectionIndicator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.selectionLeading),
            selectionIndicator.centerYAnchor.constraint(equalTo: chatCell.avatarView.centerYAnchor),
            selectionIndicator.widthAnchor.constraint(equalToConstant: Metrics.selectionWidth),
            selectionIndicator.heightAnchor.constraint(equalTo: selectionIndicator.widthAnchor),
            // The production cell reserves 16 pt before its avatar. Offset its
            // host so the visible photo, not its empty cell margin, is 8 pt
            // from the selection indicator.
            chatCell.leadingAnchor.constraint(equalTo: selectionIndicator.trailingAnchor, constant: Metrics.selectionToChatSpacing),
            chatCell.trailingAnchor.constraint(equalTo: trailingAnchor),
            chatCell.topAnchor.constraint(equalTo: topAnchor),
            chatCell.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: chatCell.leadingAnchor, constant: Metrics.separatorLeadingInset),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale)
        ])
        addAction(UIAction { [weak self] _ in
            guard let self, let mask = self.selectedMask else { return }
            self.onSelect?(mask)
        }, for: .touchUpInside)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // ChatListTableViewCell normally receives this from UITableView. The
        // picker hosts it directly so it needs the same content-view layout.
        chatCell.contentView.frame = chatCell.bounds
        chatCell.setNeedsLayout()
        chatCell.layoutIfNeeded()
    }

    func configure(
        mask: AppearanceAvatarMask,
        fixture: AppearanceAvatarMaskGalleryView.Fixture,
        accent: UIColor,
        selected: Bool,
        locked: Bool,
        showsSeparator: Bool
    ) {
        selectedMask = mask
        chatCell.configure(
            "avatar-mask-preview-\(mask.rawValue)@example.invalid",
            owner: "avatar-mask-preview@example.invalid",
            username: fixture.name,
            attributedUsername: nil,
            message: fixture.message,
            date: Date(),
            deliveryState: fixture.delivery,
            isMute: false,
            isSynced: true,
            isGroupchat: fixture.entity == .groupchat,
            status: fixture.status,
            entity: fixture.entity,
            conversationType: fixture.conversationType,
            unread: fixture.unread,
            unreadString: fixture.unread > 0 ? String(fixture.unread) : nil,
            indicator: .clear,
            isDraft: false,
            isAttachment: false,
            groupchatNickname: fixture.author,
            isSystem: false,
            isPinned: fixture.isPinned,
            subRequest: false,
            avatarUrl: nil,
            hasErrorInChat: false,
            verAction: false
        )
        chatCell.dateLabel.text = locked ? L10n.text("settings__title__premium", fallback: "Premium") : fixture.time
        chatCell.accountIndicator.isHidden = true
        // These photos are local preview fixtures. Runtime chat rows keep using
        // their own avatar request/cache pipeline.
        chatCell.avatarView.image = UIImage(named: fixture.avatarAssetName)
        chatCell.avatarView.mask = nil
        if mask != .square,
           let image = UIImage(named: mask.rawValue + "_56pt")?.upscale(dimension: 64) {
            chatCell.avatarView.mask = UIImageView(image: image)
        }
        if locked {
            chatCell.deliveryIndicator.image = UIImage(systemName: "lock.fill")
            chatCell.deliveryIndicator.tintColor = .systemPurple
            chatCell.deliveryIndicator.isHidden = false
        }
        selectionIndicator.configure(selected: selected, accent: accent)
        selectionIndicator.accessibilityIdentifier = "interface.avatar.\(mask.rawValue).selection"
        chatCell.avatarView.accessibilityIdentifier = "interface.avatar.\(mask.rawValue).preview"
        chatCell.accessibilityIdentifier = "interface.avatar.\(mask.rawValue).chat"
        accessibilityIdentifier = "interface.avatar.\(mask.rawValue)"
        accessibilityLabel = L10n.format("appearance__avatars__shape_accessibility_label_format", fallback: "%1$@ avatar shape", arguments: [String(describing: mask.displayName)])
        accessibilityValue = locked
            ? L10n.text(
                "settings__passcode__premium_required_status",
                fallback: "Premium"
            )
            : (selected
                ? L10n.text(
                    "abuse_report__accessibility_value__selected",
                    fallback: "Selected"
                )
                : L10n.text(
                    "abuse_report__accessibility_value__not_selected",
                    fallback: "Not selected"
                ))
        accessibilityTraits = selected ? [.button, .selected] : .button
        separator.isHidden = !showsSeparator
    }
}

final class AppearanceThemesViewController: BaseViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let collectionView: UICollectionView
    private var document: AppearanceSettingsDocument

    init(document: AppearanceSettingsDocument) {
        self.document = document
        let layout = UICollectionViewFlowLayout()
        layout.sectionInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 12
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("interface__chat_themes__title", fallback: "Chat Themes")
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(createTheme)
        )
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "interface.themes.add"
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(AppearanceThemeCell.self, forCellWithReuseIdentifier: AppearanceThemeCell.reuseIdentifier)
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        document = AppearanceCoordinator.shared.document
        collectionView.reloadData()
    }

    private var themes: [AppearanceTheme] { AppearanceThemeCatalog.builtInThemes + document.customThemes }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { themes.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let theme = themes[indexPath.item]
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: AppearanceThemeCell.reuseIdentifier, for: indexPath) as! AppearanceThemeCell
        let accent = AppearanceResolver.resolve(document: document, traitStyle: traitCollection.userInterfaceStyle).accent.uiColor
        cell.configure(
            theme: theme,
            selected: theme.id == document.profile.themeID,
            accent: accent,
            traits: traitCollection,
            document: document
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        navigationController?.pushViewController(
            AppearanceThemePreviewViewController(document: document, theme: themes[indexPath.item]),
            animated: true
        )
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = floor((collectionView.bounds.width - 52) / 3)
        return CGSize(width: width, height: width * 1.35)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let theme = themes[indexPath.item]
        return UIContextMenuConfiguration(identifier: theme.id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return UIMenu() }
            if theme.isBuiltIn {
                return UIMenu(children: [
                    UIAction(title: L10n.text("appearance__theme__create_editable_copy", fallback: "Create Editable Copy"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                        self.copyForEditing(theme)
                    }
                ])
            }
            return UIMenu(children: [
                UIAction(title: L10n.text("common__action__edit", fallback: "Edit"), image: UIImage(systemName: "paintbrush")) { _ in self.edit(theme) },
                UIAction(title: L10n.text("appearance__theme__rename_action", fallback: "Rename"), image: UIImage(systemName: "pencil")) { _ in self.rename(theme) },
                UIAction(title: L10n.text("common__action__delete", fallback: "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self.delete(theme) }
            ])
        }
    }

    @objc private func createTheme() {
        let alert = UIAlertController(title: L10n.text("appearance__theme__new_title", fallback: "New Theme"), message: L10n.text("appearance__theme__unique_name_message", fallback: "Choose a unique name."), preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = L10n.text("appearance__theme__name_placeholder", fallback: "Theme name")
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("common__action__create", fallback: "Create"), style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do {
                let store = AppearanceSettingsStore() ?? AppearanceSettingsStore(defaults: .standard, defaultAccentHex: "#007AFF")
                let theme = try store.createCustomTheme(named: name, basedOn: AppearanceThemeCatalog.theme(id: self.document.profile.themeID, customThemes: self.document.customThemes))
                AppearanceCoordinator.shared.reloadAndApply()
                self.document = AppearanceCoordinator.shared.document
                self.edit(theme)
            } catch {
                self.presentError(error)
            }
        })
        present(alert, animated: true)
    }

    private func copyForEditing(_ source: AppearanceTheme) {
        let alert = UIAlertController(title: L10n.text("appearance__theme__new_title", fallback: "New Theme"), message: L10n.text("appearance__theme__builtin_copy_message", fallback: "Editing a built-in theme creates a copy."), preferredStyle: .alert)
        alert.addTextField { $0.text = L10n.format("interface_settings__text__value_copy", fallback: "%@ Copy", arguments: [String(describing: source.name)]) }
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("common__action__create", fallback: "Create"), style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do {
                let store = AppearanceSettingsStore() ?? AppearanceSettingsStore(defaults: .standard, defaultAccentHex: "#007AFF")
                let copy = try store.createCustomTheme(named: name, basedOn: source)
                AppearanceCoordinator.shared.reloadAndApply()
                self.document = AppearanceCoordinator.shared.document
                self.edit(copy)
            } catch {
                self.presentError(error)
            }
        })
        present(alert, animated: true)
    }

    private func edit(_ theme: AppearanceTheme) {
        let editor = AppearanceThemeEditorViewController(document: document, theme: theme)
        navigationController?.pushViewController(editor, animated: true)
    }

    private func rename(_ theme: AppearanceTheme) {
        let alert = UIAlertController(title: L10n.text("appearance__theme__rename_title", fallback: "Rename Theme"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = theme.name }
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("appearance__theme__rename_action", fallback: "Rename"), style: .default) { [weak self, weak alert] _ in
            guard let self, let name = alert?.textFields?.first?.text else { return }
            do {
                let store = AppearanceSettingsStore() ?? AppearanceSettingsStore(defaults: .standard, defaultAccentHex: "#007AFF")
                _ = try store.renameCustomTheme(id: theme.id, to: name)
                AppearanceCoordinator.shared.reloadAndApply()
                self.document = AppearanceCoordinator.shared.document
                self.collectionView.reloadData()
            } catch { self.presentError(error) }
        })
        present(alert, animated: true)
    }

    private func delete(_ theme: AppearanceTheme) {
        let alert = UIAlertController(title: L10n.format("appearance__theme__delete_title_format", fallback: "Delete “%@”?", arguments: [String(describing: theme.name)]), message: L10n.text("appearance__theme__delete_cloud_photo_message", fallback: "The cloud photo, if any, will remain in Cloud Storage."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("common__action__delete", fallback: "Delete"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            do {
                let store = AppearanceSettingsStore() ?? AppearanceSettingsStore(defaults: .standard, defaultAccentHex: "#007AFF")
                try store.deleteCustomTheme(id: theme.id)
                AppearanceCoordinator.shared.reloadAndApply()
                self.document = AppearanceCoordinator.shared.document
                self.collectionView.reloadData()
            } catch { self.presentError(error) }
        })
        present(alert, animated: true)
    }

    private func presentError(_ error: Error) {
        let alert = UIAlertController(title: L10n.text("appearance__error__save_theme_title", fallback: "Couldn’t save theme"), message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
        present(alert, animated: true)
    }
}

private final class AppearanceThemeCell: UICollectionViewCell {
    static let reuseIdentifier = "AppearanceThemeCell"
    private let gradient = AppearanceGradientView()
    private let incoming = UIView()
    private let outgoing = UIView()
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 18
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        gradient.translatesAutoresizingMaskIntoConstraints = false
        incoming.translatesAutoresizingMaskIntoConstraints = false
        outgoing.translatesAutoresizingMaskIntoConstraints = false
        incoming.layer.cornerRadius = 12
        outgoing.layer.cornerRadius = 12
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .preferredFont(forTextStyle: .caption1)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textAlignment = .center
        nameLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.9)
        contentView.addSubview(gradient)
        contentView.addSubview(incoming)
        contentView.addSubview(outgoing)
        contentView.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            gradient.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            gradient.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            gradient.topAnchor.constraint(equalTo: contentView.topAnchor),
            gradient.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            incoming.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            incoming.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
            incoming.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 18),
            incoming.heightAnchor.constraint(equalToConstant: 32),
            outgoing.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
            outgoing.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            outgoing.topAnchor.constraint(equalTo: incoming.bottomAnchor, constant: 10),
            outgoing.heightAnchor.constraint(equalToConstant: 32),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            nameLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            nameLabel.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        theme: AppearanceTheme,
        selected: Bool,
        accent: UIColor,
        traits: UITraitCollection,
        document: AppearanceSettingsDocument
    ) {
        var themeDocument = document
        themeDocument.profile.apply(
            theme: theme,
            preserveWallpaper: CommonConfigManager.shared.config.locked_background.isNotEmpty
        )
        let palette = AppearanceResolver.resolve(
            document: themeDocument,
            traitStyle: traits.userInterfaceStyle
        ).palette
        gradient.colors = palette.backgroundStops.map(\.uiColor)
        incoming.backgroundColor = palette.incomingBubble.uiColor
        outgoing.backgroundColor = palette.outgoingBubble.uiColor
        nameLabel.text = theme.displayName
        contentView.layer.borderWidth = selected ? 3 : 0
        contentView.layer.borderColor = accent.cgColor
        accessibilityLabel = theme.displayName
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
        accessibilityIdentifier = "interface.theme.\(theme.id)"
    }
}

private final class AppearanceThemeEditorNavigationPreview: UIView {
    private let backGlass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let backImage = UIImageView(image: UIImage(systemName: "chevron.backward"))
    private let titleLabel = UILabel()
    private let presenceLabel = UILabel()
    private let avatar = UIImageView(image: UIImage(named: "interface_avatar_alicia"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        accessibilityIdentifier = "interface.themeEditor.preview.navigation"

        backGlass.translatesAutoresizingMaskIntoConstraints = false
        backGlass.clipsToBounds = true
        backGlass.layer.cornerRadius = 22
        backGlass.layer.cornerCurve = .continuous
        backGlass.layer.borderWidth = 1
        backGlass.layer.borderColor = UIColor.white.withAlphaComponent(0.75).cgColor
        backImage.translatesAutoresizingMaskIntoConstraints = false
        backImage.contentMode = .scaleAspectFit
        backImage.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        backImage.accessibilityIdentifier = "interface.themeEditor.preview.navigation.back"
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "Alicia Torreaux"
        titleLabel.textAlignment = .center
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.accessibilityIdentifier = "interface.themeEditor.preview.navigation.title"
        presenceLabel.translatesAutoresizingMaskIntoConstraints = false
        presenceLabel.text = L10n.text("presence__status__online", fallback: "Online")
        presenceLabel.textAlignment = .center
        presenceLabel.adjustsFontForContentSizeCategory = true
        presenceLabel.accessibilityIdentifier = "interface.themeEditor.preview.navigation.online"
        avatar.translatesAutoresizingMaskIntoConstraints = false
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = ChatNavigationAvatarItemFactory.imageSize / 2
        avatar.accessibilityIdentifier = "interface.themeEditor.preview.navigation.avatar"

        let labels = UIStackView(arrangedSubviews: [titleLabel, presenceLabel])
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.axis = .vertical
        labels.spacing = 0
        labels.alignment = .fill

        backGlass.contentView.addSubview(backImage)
        addSubview(backGlass)
        addSubview(labels)
        addSubview(avatar)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),
            backGlass.leadingAnchor.constraint(equalTo: leadingAnchor),
            backGlass.centerYAnchor.constraint(equalTo: centerYAnchor),
            backGlass.widthAnchor.constraint(equalToConstant: ChatNavigationAvatarItemFactory.controlSize),
            backGlass.heightAnchor.constraint(equalTo: backGlass.widthAnchor),
            backImage.centerXAnchor.constraint(equalTo: backGlass.contentView.centerXAnchor),
            backImage.centerYAnchor.constraint(equalTo: backGlass.contentView.centerYAnchor),
            backImage.widthAnchor.constraint(equalToConstant: 22),
            backImage.heightAnchor.constraint(equalTo: backImage.widthAnchor),
            avatar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: ChatNavigationAvatarItemFactory.imageSize),
            avatar.heightAnchor.constraint(equalTo: avatar.widthAnchor),
            labels.leadingAnchor.constraint(equalTo: backGlass.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: avatar.leadingAnchor, constant: -8),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(snapshot: ResolvedAppearanceSnapshot) {
        let appearanceSize = snapshot.profile.textSize
        titleLabel.font = AppearanceTypography.font(
            textStyle: .headline,
            appearanceSize: appearanceSize,
            weight: .semibold
        )
        presenceLabel.font = AppearanceTypography.font(
            textStyle: .caption1,
            appearanceSize: appearanceSize,
            weight: .medium
        )
        titleLabel.textColor = snapshot.palette.incomingText.uiColor
        presenceLabel.textColor = snapshot.accent.uiColor
        backImage.tintColor = snapshot.accent.uiColor
    }
}

private final class AppearanceThemeConversationPreviewPage: UIView {
    private let isEditorPreview: Bool
    private let baseTopContentInset: CGFloat = 12
    private let backgroundView = ChatBackgroundBackdropView()
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let navigationPreview = AppearanceThemeEditorNavigationPreview()
    private var messageHosts: [AppearanceChatMessagePreviewHostView] = []

    init(editorPreview: Bool = false) {
        isEditorPreview = editorPreview
        super.init(frame: .zero)
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        addSubview(backgroundView)
        if editorPreview {
            addSubview(contentStack)
            addSubview(navigationPreview)
            layer.cornerRadius = 22
            layer.cornerCurve = .continuous
            clipsToBounds = true
            accessibilityIdentifier = "interface.themeEditor.preview"
            backgroundView.accessibilityIdentifier = "interface.themeEditor.preview.background"
        } else {
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.alwaysBounceVertical = true
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.contentInset = UIEdgeInsets(
                top: baseTopContentInset,
                left: 0,
                bottom: 112,
                right: 0
            )
            addSubview(scrollView)
            scrollView.addSubview(contentStack)
        }

        var constraints = [
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]
        if editorPreview {
            constraints += [
                navigationPreview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                navigationPreview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                navigationPreview.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8),
                contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentStack.topAnchor.constraint(equalTo: navigationPreview.bottomAnchor, constant: 8),
                contentStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
            ]
        } else {
            let horizontalInset: CGFloat = 8
            constraints += [
                scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
                scrollView.topAnchor.constraint(equalTo: topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
                contentStack.leadingAnchor.constraint(
                    equalTo: scrollView.contentLayoutGuide.leadingAnchor,
                    constant: horizontalInset
                ),
                contentStack.trailingAnchor.constraint(
                    equalTo: scrollView.contentLayoutGuide.trailingAnchor,
                    constant: -horizontalInset
                ),
                contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                contentStack.widthAnchor.constraint(
                    equalTo: scrollView.frameLayoutGuide.widthAnchor,
                    constant: -2 * horizontalInset
                )
            ]
        }
        NSLayoutConstraint.activate(constraints)
        accessibilityLabel = L10n.text("appearance__preview__chat_accessibility_label", fallback: "Chat preview")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if !isEditorPreview {
            let topInset = safeAreaInsets.top + baseTopContentInset
            if abs(scrollView.contentInset.top - topInset) > 0.5 {
                scrollView.contentInset.top = topInset
                scrollView.verticalScrollIndicatorInsets.top = topInset
            }
        }
        let horizontalInset: CGFloat = isEditorPreview ? 0 : 8
        let messageWidth = max(1, bounds.width - 2 * horizontalInset)
        messageHosts.forEach { $0.updateLayoutWidth(messageWidth) }
    }

    func configure(document: AppearanceSettingsDocument, snapshot: ResolvedAppearanceSnapshot) {
        backgroundView.configure(document: document)
        if isEditorPreview {
            navigationPreview.configure(snapshot: snapshot)
        }
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        messageHosts.removeAll(keepingCapacity: true)
        contentStack.addArrangedSubview(makeDateMarker(snapshot: snapshot))
        if isEditorPreview {
            configureEditorConversation(snapshot: snapshot)
        } else {
            configureThemeBrowserConversation(snapshot: snapshot)
        }
    }

    private func configureEditorConversation(snapshot: ResolvedAppearanceSnapshot) {
        addMessage(
            id: "editor.text.0",
            text: L10n.text("appearance__editor_preview__message_incoming", fallback: "I found a quiet coffee bar by the river."),
            outgoing: false,
            snapshot: snapshot
        )
        addMessage(
            id: "editor.text.1",
            text: L10n.text("appearance__editor_preview__message_outgoing", fallback: "Perfect, I’ll meet you there after work."),
            outgoing: true,
            snapshot: snapshot
        )
        addMessage(
            id: "editor.text.2",
            text: L10n.text("appearance__editor_preview__message_followup", fallback: "Great, I’ll save a table by the window."),
            outgoing: false,
            snapshot: snapshot
        )

        let waveform: [Float] = [
            0.20, 0.55, 0.35, 0.78, 0.45, 0.85, 0.32, 0.62,
            0.90, 0.48, 0.72, 0.30, 0.82, 0.58, 0.95, 0.40,
            0.66, 0.28, 0.76, 0.52, 0.88, 0.36, 0.70, 0.44
        ]
        let voice = AudioAttachment(
            primary: "appearance-preview-editor-voice",
            url: nil,
            size: 42_000,
            name: "Voice message.m4a",
            duration: 23,
            downloaded: true,
            pcm: waveform
        )
        addMessage(
            id: "editor.voice",
            text: "",
            outgoing: true,
            snapshot: snapshot,
            audios: [voice]
        )
    }

    private func configureThemeBrowserConversation(snapshot: ResolvedAppearanceSnapshot) {
        addMessage(
            id: "opening",
            text: L10n.text("appearance__theme_preview__message_opening", fallback: "For relaxing times, make it Suntory time. 😎"),
            outgoing: true,
            snapshot: snapshot
        )
        addMessage(
            id: "answer",
            text: L10n.text("appearance__theme_preview__message_answer", fallback: "Turn toward the camera, please."),
            outgoing: false,
            snapshot: snapshot
        )
        addMessage(
            id: "question",
            text: L10n.text("appearance__theme_preview__message_question", fallback: "That’s all?"),
            outgoing: true,
            snapshot: snapshot
        )
        addMessage(
            id: "confirmation",
            text: L10n.text("appearance__theme_preview__message_confirmation", fallback: "Yes, look at the camera."),
            outgoing: false,
            snapshot: snapshot
        )

        let reply = MessageAttachment(
            primary: "appearance-preview-reply",
            author: "Bob Harris",
            jid: "bob@example.invalid",
            outgoing: false,
            textMessage: NSAttributedString(string: L10n.text("appearance__theme_preview__message_confirmation", fallback: "Yes, look at the camera.")),
            images: [],
            videos: [],
            files: [],
            audios: [],
            timeMarker: NSAttributedString(string: ""),
            subforwards: []
        )
        addMessage(
            id: "reply",
            text: L10n.text("appearance__theme_preview__message_reply", fallback: "Does he want me to turn from the right or the left? 🤔"),
            outgoing: true,
            snapshot: snapshot
        )

        let waveform: [Float] = [
            0.20, 0.55, 0.35, 0.78, 0.45, 0.85, 0.32, 0.62,
            0.90, 0.48, 0.72, 0.30, 0.82, 0.58, 0.95, 0.40,
            0.66, 0.28, 0.76, 0.52, 0.88, 0.36, 0.70, 0.44
        ]
        let voice = AudioAttachment(
            primary: "appearance-preview-voice",
            url: nil,
            size: 42_000,
            name: "Voice message.m4a",
            duration: 23,
            downloaded: true,
            pcm: waveform
        )
        addMessage(
            id: "voice",
            text: "",
            outgoing: false,
            snapshot: snapshot,
            audios: [voice]
        )
        addMessage(
            id: "quoted",
            text: L10n.text("appearance__theme_preview__message_quote", fallback: "Right side. And, uh, with intensity."),
            outgoing: false,
            snapshot: snapshot,
            forwards: [reply]
        )
        addMessage(
            id: "closing",
            text: L10n.text("appearance__theme_preview__message_closing", fallback: "Is that everything? It seemed like he said quite a bit more than that. 😮"),
            outgoing: true,
            snapshot: snapshot
        )
    }

    private func addMessage(
        id: String,
        text: String,
        outgoing: Bool,
        snapshot: ResolvedAppearanceSnapshot,
        forwards: [MessageAttachment] = [],
        audios: [AudioAttachment] = []
    ) {
        let host = AppearanceChatMessagePreviewHostView()
        host.configure(
            text: text,
            outgoing: outgoing,
            snapshot: snapshot,
            identifier: id,
            forwards: forwards,
            audios: audios
        )
        messageHosts.append(host)
        contentStack.addArrangedSubview(host)
        let horizontalInset: CGFloat = isEditorPreview ? 0 : 8
        if bounds.width > 2 * horizontalInset {
            host.updateLayoutWidth(bounds.width - 2 * horizontalInset)
        }
    }

    private func makeDateMarker(snapshot: ResolvedAppearanceSnapshot) -> UIView {
        let container = UIView()
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = L10n.text("appearance__preview__today", fallback: "Today")
        label.textColor = .white
        label.font = AppearanceTypography.font(
            textStyle: .caption1,
            appearanceSize: snapshot.profile.textSize,
            weight: .semibold
        )
        label.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        label.layer.cornerRadius = 14
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.textAlignment = .center
        label.accessibilityIdentifier = isEditorPreview
            ? "interface.themeEditor.preview.date"
            : "interface.themePreview.chat.date"
        container.addSubview(label)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 38),
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            label.heightAnchor.constraint(equalToConstant: 28),
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
        ])
        return container
    }
}

private final class AppearanceThemeChatsPreviewPage: UIView {
    private let baseTopContentInset: CGFloat = 4
    private struct Fixture {
        let name: String
        let message: String
        let time: String
        let status: ResourceStatus
        let entity: RosterItemEntity
        let conversationType: ClientSynchronizationManager.ConversationType
        let delivery: MessageStorageItem.MessageSendingState?
        let unread: Int
        let isPinned: Bool
        let author: String?
    }

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let fixtures: [Fixture] = [
        Fixture(name: "Alicia Torreaux", message: L10n.text("appearance__chat_list_preview__message_alicia", fallback: "Bob says hi. 😊 ❤️ 😱"), time: "13:02", status: .offline, entity: .contact, conversationType: .regular, delivery: .read, unread: 0, isPinned: true, author: nil),
        Fixture(name: "Roberto", message: L10n.text("appearance__chat_list_preview__message_typing", fallback: "••• typing"), time: "14:01", status: .online, entity: .contact, conversationType: .regular, delivery: nil, unread: 0, isPinned: false, author: nil),
        Fixture(name: "Campus Public Chat", message: L10n.text("appearance__chat_list_preview__message_campus", fallback: "We just reached 2,500 members! WOO!"), time: "13:53", status: .online, entity: .groupchat, conversationType: .group, delivery: nil, unread: 0, isPinned: false, author: "Jennie Alpha"),
        Fixture(name: "Veronica", message: L10n.text("appearance__chat_list_preview__message_veronica", fallback: "Table for four, 2PM. Be there."), time: "13:50", status: .offline, entity: .contact, conversationType: .regular, delivery: nil, unread: 0, isPinned: false, author: nil),
        Fixture(name: "Animal Videos", message: L10n.text("appearance__chat_list_preview__message_animal_videos", fallback: "Vote now! Moar cat videos in this channel?"), time: "13:16", status: .offline, entity: .groupchat, conversationType: .channel, delivery: nil, unread: 0, isPinned: false, author: nil),
        Fixture(name: "Little Sister", message: L10n.text("appearance__chat_list_preview__message_little_sister", fallback: "Don’t tell mom yet, but I got the job! I’m going to ROME!"), time: "12:54", status: .offline, entity: .incognitoChat, conversationType: .omemo, delivery: nil, unread: 1, isPinned: false, author: nil),
        Fixture(name: "Jennie Alpha", message: L10n.text("appearance__chat_list_preview__message_jennie", fallback: "🖼️ Check these out"), time: "12:53", status: .offline, entity: .contact, conversationType: .regular, delivery: nil, unread: 0, isPinned: false, author: nil)
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.contentInset = UIEdgeInsets(top: baseTopContentInset, left: 0, bottom: 112, right: 0)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        addSubview(scrollView)
        scrollView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
        accessibilityLabel = L10n.text("appearance__preview__chats_accessibility_label", fallback: "Chats preview")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let topInset = safeAreaInsets.top + baseTopContentInset
        if abs(scrollView.contentInset.top - topInset) > 0.5 {
            scrollView.contentInset.top = topInset
            scrollView.verticalScrollIndicatorInsets.top = topInset
        }
    }

    func configure(snapshot: ResolvedAppearanceSnapshot) {
        backgroundColor = snapshot.profile.interfaceStyle == .dark
            ? .black
            : .systemBackground
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, fixture) in fixtures.enumerated() {
            let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.isUserInteractionEnabled = false
            cell.backgroundColor = .clear
            cell.contentView.backgroundColor = .clear
            cell.configure(
                "preview-\(index)@example.invalid",
                owner: "preview-owner@example.invalid",
                username: fixture.name,
                attributedUsername: nil,
                message: fixture.message,
                date: Date(),
                deliveryState: fixture.delivery,
                isMute: false,
                isSynced: true,
                isGroupchat: fixture.entity == .groupchat,
                status: fixture.status,
                entity: fixture.entity,
                conversationType: fixture.conversationType,
                unread: fixture.unread,
                unreadString: fixture.unread > 0 ? String(fixture.unread) : nil,
                indicator: .clear,
                isDraft: false,
                isAttachment: false,
                groupchatNickname: fixture.author,
                isSystem: false,
                isPinned: fixture.isPinned,
                subRequest: false,
                avatarUrl: nil,
                hasErrorInChat: false,
                verAction: false
            )
            cell.dateLabel.text = fixture.time
            cell.accountIndicator.isHidden = true
            cell.accessibilityIdentifier = "interface.themePreview.chats.row.\(index)"
            cell.accessibilityLabel = "\(fixture.name), \(fixture.message), \(fixture.time)"
            contentStack.addArrangedSubview(AppearanceThemeChatListPreviewRow(cell: cell))
            if index < fixtures.count - 1 {
                contentStack.addArrangedSubview(makeSeparator())
            }
        }
    }

    private func makeSeparator() -> UIView {
        let container = UIView()
        let separator = UIView()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.backgroundColor = .separator
        container.addSubview(separator)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 0.5),
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 96),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            separator.topAnchor.constraint(equalTo: container.topAnchor),
            separator.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }
}

private final class AppearanceThemeChatListPreviewRow: UIView {
    private let cell: ChatListTableViewCell

    init(cell: ChatListTableViewCell) {
        self.cell = cell
        super.init(frame: .zero)
        addSubview(cell)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 84)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cell.frame = bounds
        cell.contentView.frame = cell.bounds
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
    }
}

private final class AppearanceThemePagedPreviewView: UIView, UIScrollViewDelegate {
    private let pagesScrollView = UIScrollView()
    private let pagesStack = UIStackView()
    private let conversationPage = AppearanceThemeConversationPreviewPage()
    private let chatsPage = AppearanceThemeChatsPreviewPage()
    private let pageControl = UIPageControl()
    private var currentDocument: AppearanceSettingsDocument?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        pagesScrollView.translatesAutoresizingMaskIntoConstraints = false
        pagesScrollView.isPagingEnabled = true
        pagesScrollView.showsHorizontalScrollIndicator = false
        pagesScrollView.bounces = true
        pagesScrollView.contentInsetAdjustmentBehavior = .never
        pagesScrollView.delegate = self
        pagesScrollView.accessibilityIdentifier = "interface.themePreview.pages"
        pagesStack.translatesAutoresizingMaskIntoConstraints = false
        pagesStack.axis = .horizontal
        pagesStack.spacing = 0
        pageControl.translatesAutoresizingMaskIntoConstraints = false
        pageControl.numberOfPages = 2
        pageControl.currentPage = 0
        pageControl.hidesForSinglePage = true
        pageControl.backgroundStyle = .prominent
        pageControl.accessibilityIdentifier = "interface.themePreview.pageControl"
        pageControl.addTarget(self, action: #selector(pageChanged), for: .valueChanged)
        addSubview(pagesScrollView)
        pagesScrollView.addSubview(pagesStack)
        pagesStack.addArrangedSubview(conversationPage)
        pagesStack.addArrangedSubview(chatsPage)
        addSubview(pageControl)
        NSLayoutConstraint.activate([
            pagesScrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pagesScrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pagesScrollView.topAnchor.constraint(equalTo: topAnchor),
            pagesScrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            pagesStack.leadingAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.leadingAnchor),
            pagesStack.trailingAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.trailingAnchor),
            pagesStack.topAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.topAnchor),
            pagesStack.bottomAnchor.constraint(equalTo: pagesScrollView.contentLayoutGuide.bottomAnchor),
            pagesStack.heightAnchor.constraint(equalTo: pagesScrollView.frameLayoutGuide.heightAnchor),
            conversationPage.widthAnchor.constraint(equalTo: pagesScrollView.frameLayoutGuide.widthAnchor),
            chatsPage.widthAnchor.constraint(equalTo: pagesScrollView.frameLayoutGuide.widthAnchor),
            pageControl.centerXAnchor.constraint(equalTo: centerXAnchor),
            pageControl.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -84)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(document: AppearanceSettingsDocument, traits: UITraitCollection) {
        currentDocument = document
        let snapshot = AppearanceResolver.resolve(
            document: document,
            traitStyle: traits.userInterfaceStyle
        )
        conversationPage.configure(document: document, snapshot: snapshot)
        chatsPage.configure(snapshot: snapshot)
        tintColor = snapshot.accent.uiColor
        pageControl.currentPageIndicatorTintColor = snapshot.accent.uiColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection == nil || traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
              let currentDocument else { return }
        configure(document: currentDocument, traits: traitCollection)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.bounds.width > 0 else { return }
        pageControl.currentPage = min(
            max(Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded()), 0),
            pageControl.numberOfPages - 1
        )
    }

    @objc private func pageChanged() {
        let offset = CGPoint(
            x: CGFloat(pageControl.currentPage) * pagesScrollView.bounds.width,
            y: 0
        )
        pagesScrollView.setContentOffset(offset, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

final class AppearanceThemePreviewViewController: BaseViewController {
    private var document: AppearanceSettingsDocument
    private let theme: AppearanceTheme
    private let preview = AppearanceThemePagedPreviewView()
    private let applyGlass = UIVisualEffectView()
    private let applyButton = UIButton(type: .system)

    init(document: AppearanceSettingsDocument, theme: AppearanceTheme) {
        self.document = document
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = theme.displayName
        view.backgroundColor = .systemBackground
        let navigationAppearance = UINavigationBarAppearance()
        navigationAppearance.configureWithTransparentBackground()
        navigationAppearance.shadowColor = .clear
        navigationItem.standardAppearance = navigationAppearance
        navigationItem.scrollEdgeAppearance = navigationAppearance
        navigationItem.compactAppearance = navigationAppearance
        preview.translatesAutoresizingMaskIntoConstraints = false
        applyGlass.translatesAutoresizingMaskIntoConstraints = false
        applyGlass.isUserInteractionEnabled = false
        applyGlass.accessibilityIdentifier = "interface.themePreview.applyGlass"
        XabberGlassStyle.applySurface(
            to: applyGlass,
            role: .sheet,
            cornerStyle: .capsule,
            interactive: true
        )
        applyButton.configuration = makeApplyButtonConfiguration()
        applyButton.tintColor = .label
        applyButton.backgroundColor = .clear
        applyButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        applyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        applyButton.addTarget(self, action: #selector(applyTheme), for: .touchUpInside)
        applyButton.accessibilityIdentifier = "interface.themePreview.apply"
        applyButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(preview)
        view.addSubview(applyGlass)
        view.addSubview(applyButton)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            preview.topAnchor.constraint(equalTo: view.topAnchor),
            preview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            applyButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            applyButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            applyButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            applyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            applyGlass.leadingAnchor.constraint(equalTo: applyButton.leadingAnchor),
            applyGlass.trailingAnchor.constraint(equalTo: applyButton.trailingAnchor),
            applyGlass.topAnchor.constraint(equalTo: applyButton.topAnchor),
            applyGlass.bottomAnchor.constraint(equalTo: applyButton.bottomAnchor)
        ])
        refreshPreview()
    }

    private func makeApplyButtonConfiguration() -> UIButton.Configuration {
        var configuration = UIButton.Configuration.plain()
        configuration.title = L10n.text("appearance__theme__apply_all_chats", fallback: "Apply for All Chats")
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 15,
            leading: 20,
            bottom: 15,
            trailing: 20
        )
        return configuration
    }

    private func refreshPreview() {
        var profile = document.profile
        profile.apply(
            theme: theme,
            preserveWallpaper: CommonConfigManager.shared.config.locked_background.isNotEmpty
        )
        var previewDocument = document
        previewDocument.profile = profile
        preview.configure(document: previewDocument, traits: traitCollection)
    }

    @objc private func applyTheme() {
        document.profile.apply(
            theme: theme,
            preserveWallpaper: CommonConfigManager.shared.config.locked_background.isNotEmpty
        )
        do {
            _ = try AppearanceCoordinator.shared.commit(document)
            navigationController?.popToViewController(
                navigationController?.viewControllers.first(where: { $0 is InterfaceSettingsViewController }) ?? self,
                animated: true
            )
        } catch {
            let alert = UIAlertController(title: L10n.text("appearance__error__apply_theme_title", fallback: "Couldn’t apply theme"), message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
            present(alert, animated: true)
        }
    }
}

final class AppearanceThemeEditorViewController: BaseViewController {
    private enum EditorTab: String {
        case background = "Background"
        case accent = "Accent"
        case messages = "Messages"
    }

    private var document: AppearanceSettingsDocument
    private var theme: AppearanceTheme
    private let original: AppearanceTheme
    private let onDraftCommitted: ((AppearanceSettingsDocument) -> Void)?
    private let preview = AppearanceThemeConversationPreviewPage(editorPreview: true)
    private let tabKinds: [EditorTab]
    private let tabs: UISegmentedControl
    private let changeButton = UIButton(type: .system)
    private let wallpaperButton = UIButton(type: .system)

    init(
        document: AppearanceSettingsDocument,
        theme: AppearanceTheme,
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        self.document = document
        self.theme = theme
        original = theme
        self.onDraftCommitted = onDraftCommitted
        tabKinds = CommonConfigManager.shared.config.locked_background.isEmpty
            ? [.background, .accent, .messages]
            : [.accent, .messages]
        tabs = UISegmentedControl(items: tabKinds.map(\.rawValue))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil {
            theme = original
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.format("interface__chat_theme__edit_title_format", fallback: "Edit %@", arguments: [String(describing: theme.name)])
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "checkmark"),
            style: .done,
            target: self,
            action: #selector(save)
        )
        tabs.selectedSegmentIndex = 0
        tabs.addTarget(self, action: #selector(tabChanged), for: .valueChanged)
        preview.translatesAutoresizingMaskIntoConstraints = false
        changeButton.configuration = .filled()
        changeButton.addTarget(self, action: #selector(changeCurrentValue), for: .touchUpInside)
        changeButton.accessibilityIdentifier = "interface.themeEditor.change"
        wallpaperButton.configuration = .bordered()
        wallpaperButton.configuration?.title = L10n.text("appearance__editor__choose_wallpaper", fallback: "Choose Wallpaper")
        wallpaperButton.configuration?.image = UIImage(systemName: "photo.on.rectangle")
        wallpaperButton.configuration?.imagePadding = 6
        wallpaperButton.addTarget(self, action: #selector(chooseWallpaper), for: .touchUpInside)
        wallpaperButton.accessibilityIdentifier = "interface.themeEditor.wallpaper"
        let controls = UIStackView(arrangedSubviews: [changeButton, wallpaperButton])
        controls.axis = .vertical
        controls.spacing = 12
        let stack = UIStackView(arrangedSubviews: [tabs, preview, controls])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            preview.heightAnchor.constraint(equalToConstant: 390)
        ])
        updateControls()
        refreshPreview()
    }

    @objc private func tabChanged() { updateControls() }

    private func updateControls() {
        switch tabKinds[tabs.selectedSegmentIndex] {
        case .background:
            changeButton.configuration?.title = L10n.text("appearance__editor__choose_gradient", fallback: "Choose Gradient")
            wallpaperButton.isHidden = false
        case .accent:
            changeButton.configuration?.title = L10n.text("appearance__editor__choose_accent", fallback: "Choose Accent")
            wallpaperButton.isHidden = true
        case .messages:
            changeButton.configuration?.title = L10n.text("appearance__editor__choose_message_colors", fallback: "Choose Message Colors")
            wallpaperButton.isHidden = true
        }
    }

    @objc private func changeCurrentValue() {
        let style: UIUserInterfaceStyle
        switch document.profile.interfaceStyle {
        case .system:
            style = traitCollection.userInterfaceStyle
        case .light:
            style = .light
        case .dark:
            style = .dark
        }
        let palette = theme.palette(for: style)
        let tab = tabKinds[tabs.selectedSegmentIndex]
        let initialColor: UIColor
        switch tab {
        case .background: initialColor = palette.backgroundStops.first?.uiColor ?? .systemBackground
        case .accent: initialColor = palette.accent.uiColor
        case .messages: initialColor = palette.outgoingBubble.uiColor
        }
        let picker = AppearanceCustomAccentColorViewController(initialColor: initialColor)
        picker.onSave = { [weak self] color in
            guard let self else { return }
            self.apply(color, to: tab)
            self.dismiss(animated: true)
        }
        let navigationController = UINavigationController(rootViewController: picker)
        navigationController.modalPresentationStyle = .pageSheet
        present(navigationController, animated: true)
    }

    @objc private func chooseWallpaper() {
        guard tabKinds[tabs.selectedSegmentIndex] == .background else { return }
        let picker = AppearanceThemeWallpaperPickerViewController(
            document: document,
            theme: theme
        ) { [weak self] wallpaper in
            guard let self else { return }
            self.theme.wallpaper = wallpaper
            self.refreshPreview()
        }
        let navigationController = UINavigationController(rootViewController: picker)
        navigationController.modalPresentationStyle = .pageSheet
        present(navigationController, animated: true)
    }

    private func apply(_ color: AppearanceColor, to tab: EditorTab) {
        switch tab {
        case .background:
            theme.lightPalette.backgroundStops = [color, theme.lightPalette.backgroundStops.last ?? color]
            theme.darkPalette.backgroundStops = [color.darken(0.58), color.darken(0.32)]
            if case .gradient(_, let pattern, let intensity) = theme.wallpaper {
                theme.wallpaper = .gradient(
                    stops: theme.lightPalette.backgroundStops,
                    pattern: pattern,
                    intensity: intensity
                )
            }
        case .accent:
            theme.lightPalette.accent = color
            theme.darkPalette.accent = color
            theme.lightPalette.replyAccent = color
            theme.darkPalette.replyAccent = color
        case .messages:
            theme.lightPalette.outgoingBubble = color
            theme.darkPalette.outgoingBubble = color.darken(0.55)
        }
        refreshPreview()
    }

    private func refreshPreview() {
        var profile = document.profile
        profile.apply(
            theme: theme,
            preserveWallpaper: CommonConfigManager.shared.config.locked_background.isNotEmpty
        )
        var updated = document
        updated.profile = profile
        if let index = updated.customThemes.firstIndex(where: { $0.id == theme.id }) {
            updated.customThemes[index] = theme
        } else {
            updated.customThemes.append(theme)
        }
        preview.configure(
            document: updated,
            snapshot: AppearanceResolver.resolve(
                document: updated,
                traitStyle: traitCollection.userInterfaceStyle
            )
        )
        navigationItem.rightBarButtonItem?.isEnabled = theme != original
    }

    @objc private func save() { persist(theme) }

    private func persist(_ value: AppearanceTheme) {
        if let onDraftCommitted {
            var updated = document
            if let index = updated.customThemes.firstIndex(where: { $0.id == value.id }) {
                updated.customThemes[index] = value
            } else {
                updated.customThemes.append(value)
            }
            onDraftCommitted(updated)
            navigationController?.popViewController(animated: true)
            return
        }
        do {
            let store = AppearanceSettingsStore() ?? AppearanceSettingsStore(defaults: .standard, defaultAccentHex: "#007AFF")
            _ = try store.updateCustomTheme(value)
            AppearanceCoordinator.shared.reloadAndApply()
            navigationController?.popViewController(animated: true)
        } catch {
            let alert = UIAlertController(title: L10n.text("appearance__error__save_theme_title", fallback: "Couldn’t save theme"), message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L10n.text("common__action__ok", fallback: "OK"), style: .default))
            present(alert, animated: true)
        }
    }
}

final class AppearanceThemeWallpaperPickerViewController: BaseViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let names = ["None", "Honeycomb", "Aliens", "Summer", "Cats", "Flowers", "Flowers-daisy", "Hearts"]
    private let document: AppearanceSettingsDocument
    private let theme: AppearanceTheme
    private let onSelection: (AppearanceWallpaper) -> Void
    private let collectionView: UICollectionView

    init(
        document: AppearanceSettingsDocument,
        theme: AppearanceTheme,
        onSelection: @escaping (AppearanceWallpaper) -> Void
    ) {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 10
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        self.document = document
        self.theme = theme
        self.onSelection = onSelection
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("interface__wallpaper__title", fallback: "Wallpaper")
        view.backgroundColor = .systemGroupedBackground
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "interface.themeEditor.wallpaperPicker.grid"
        collectionView.register(
            AppearanceWallpaperCell.self,
            forCellWithReuseIdentifier: AppearanceWallpaperCell.reuseIdentifier
        )
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            collectionView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            collectionView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        names.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let name = names[indexPath.item]
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: AppearanceWallpaperCell.reuseIdentifier,
            for: indexPath
        ) as! AppearanceWallpaperCell
        cell.configure(
            name: name,
            selected: isSelected(name: name),
            accent: theme.palette(for: traitCollection.userInterfaceStyle).accent.uiColor,
            document: previewDocument(for: name)
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let name = names[indexPath.item]
        onSelection(name == "None" ? .none : .builtIn(name: name))
        dismiss(animated: true)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let width = floor(max(0, collectionView.bounds.width - 20) / 3)
        return CGSize(width: width, height: width * 1.25)
    }

    private func isSelected(name: String) -> Bool {
        switch theme.wallpaper {
        case .none:
            return name == "None"
        case .builtIn(let current):
            return current == name
        case .gradient, .cloud:
            return false
        }
    }

    private func previewDocument(for name: String) -> AppearanceSettingsDocument {
        var previewDocument = document
        if let index = previewDocument.customThemes.firstIndex(where: { $0.id == theme.id }) {
            previewDocument.customThemes[index] = theme
        } else {
            previewDocument.customThemes.append(theme)
        }
        var profile = previewDocument.profile
        profile.apply(theme: theme)
        profile.wallpaper = name == "None" ? .none : .builtIn(name: name)
        previewDocument.profile = profile
        return previewDocument
    }
}

final class AppearanceWallpaperViewController: AppearanceDraftViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, PHPickerViewControllerDelegate {
    private let scrollView = UIScrollView()
    private let collectionView: UICollectionView
    private let activity = UIActivityIndicatorView(style: .medium)
    private let uploader: AppearanceCloudWallpaperClient
    private var pendingUploadAsset: AppearanceProcessedWallpaperAsset?
    private var builtInGridHeightConstraint: NSLayoutConstraint?
    private let builtIns = ["None", "Honeycomb", "Aliens", "Summer", "Cats", "Flowers", "Flowers-daisy", "Hearts"]

    init(
        document: AppearanceSettingsDocument,
        uploader: AppearanceCloudWallpaperClient = XabberAppearanceCloudWallpaperClient(),
        onDraftCommitted: ((AppearanceSettingsDocument) -> Void)? = nil
    ) {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 10
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        self.uploader = uploader
        super.init(
            document: document,
            title: L10n.text("appearance__wallpaper__screen_title", fallback: "Chat Wallpaper"),
            onDraftCommitted: onDraftCommitted
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        preview.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.isScrollEnabled = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "interface.wallpaper.builtInGrid"
        collectionView.register(AppearanceWallpaperCell.self, forCellWithReuseIdentifier: AppearanceWallpaperCell.reuseIdentifier)
        let colorButton = makeAction(
            title: L10n.text("appearance__wallpaper__color", fallback: "Color"),
            symbol: "paintpalette.fill",
            accessibilityIdentifier: "interface.wallpaper.setColor",
            selector: #selector(setColor)
        )
        let photoButton = makeAction(
            title: L10n.text("appearance__wallpaper__gallery", fallback: "Gallery"),
            symbol: "photo.on.rectangle",
            accessibilityIdentifier: "interface.wallpaper.chooseFromIPhone",
            selector: #selector(choosePhoto)
        )
        activity.hidesWhenStopped = true
        let actions = UIStackView(arrangedSubviews: [colorButton, photoButton])
        actions.axis = .horizontal
        actions.spacing = 12
        actions.alignment = .center
        actions.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [preview, collectionView, actions, activity])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        let gridHeight = collectionView.heightAnchor.constraint(equalToConstant: 0)
        builtInGridHeightConstraint = gridHeight
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
            preview.heightAnchor.constraint(equalToConstant: 250),
            gridHeight
        ])
        updatePreview()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateBuiltInGridHeightIfNeeded()
    }

    private func makeAction(
        title: String,
        symbol: String,
        accessibilityIdentifier: String,
        selector: Selector
    ) -> UIButton {
        let button = UIButton(type: .system)
        button.configuration = .bordered()
        button.configuration?.title = title
        button.configuration?.image = UIImage(systemName: symbol)
        button.configuration?.imagePadding = 6
        button.addTarget(self, action: selector, for: .touchUpInside)
        button.accessibilityIdentifier = accessibilityIdentifier
        return button
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { builtIns.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let name = builtIns[indexPath.item]
        let selected: Bool
        if name == "None", case .none = draft.profile.wallpaper { selected = true }
        else if case .builtIn(let current) = draft.profile.wallpaper { selected = current == name }
        else { selected = false }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: AppearanceWallpaperCell.reuseIdentifier, for: indexPath) as! AppearanceWallpaperCell
        cell.configure(
            name: name,
            selected: selected,
            accent: view.tintColor,
            document: builtInPreviewDocument(for: name)
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let name = builtIns[indexPath.item]
        draft.profile.wallpaper = name == "None" ? .none : .builtIn(name: name)
        collectionView.reloadData()
        updatePreview()
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = wallpaperTileWidth(for: collectionView.bounds.width)
        return CGSize(width: width, height: width * 1.25)
    }

    private func wallpaperTileWidth(for availableWidth: CGFloat) -> CGFloat {
        floor(max(0, availableWidth - 20) / 3)
    }

    private func updateBuiltInGridHeightIfNeeded() {
        let tileWidth = wallpaperTileWidth(for: collectionView.bounds.width)
        guard tileWidth > 0 else { return }
        let rows = ceil(CGFloat(builtIns.count) / 3)
        let height = rows * tileWidth * 1.25 + max(0, rows - 1) * 10
        guard abs((builtInGridHeightConstraint?.constant ?? 0) - height) > 0.5 else { return }
        builtInGridHeightConstraint?.constant = height
        collectionView.collectionViewLayout.invalidateLayout()
    }

    @objc private func setColor() {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.delegate = self
        present(picker, animated: true)
    }

    @objc private func choosePhoto() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = 1
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else { return }
        activity.startAnimating()
        navigationItem.rightBarButtonItem?.isEnabled = false
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, error in
            guard let self else { return }
            guard error == nil, let image = object as? UIImage else {
                DispatchQueue.main.async { self.uploadFailed(error ?? AppearanceWallpaperProcessingError.invalidImage) }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let asset = try AppearanceWallpaperPhotoProcessor.process(image)
                    DispatchQueue.main.async { self.upload(asset) }
                } catch {
                    DispatchQueue.main.async { self.uploadFailed(error) }
                }
            }
        }
    }

    private func upload(_ asset: AppearanceProcessedWallpaperAsset) {
        pendingUploadAsset = asset
        guard let owner = selectCloudOwner() else {
            uploadFailed(AppearanceCloudWallpaperError.galleryUnavailable)
            return
        }
        let request = AppearanceCloudWallpaperUploadRequest(
            owner: owner.owner,
            galleryIdentity: owner.galleryIdentity,
            data: asset.data,
            filename: asset.filename,
            mimeType: asset.mimeType,
            metadata: ["purpose": "chat_wallpaper", "schema": "1", "context": "file"]
        )
        uploader.upload(request: request) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let reference):
                self.pendingUploadAsset = nil
                self.activity.stopAnimating()
                self.draft.profile.wallpaper = .cloud(reference: reference, blurred: false, motion: false)
                self.collectionView.reloadData()
                self.updatePreview()
            case .failure(let error):
                self.uploadFailed(error)
            }
        }
    }

    private func selectCloudOwner() -> AppearanceCloudOwnerCandidate? {
        let candidates = AccountManager.shared.users.map { account -> AppearanceCloudOwnerCandidate in
            AppearanceCloudOwnerCandidate.fromLoadedEnabledAccount(
                owner: account.jid,
                isPremium: SubscribtionsManager.shared.hasActiveSubsription(for: account.jid),
                requestContext: CloudStorageGalleryRequestContext.resolve(owner: account.jid)
            )
        }
        return AppearanceCloudOwnerSelector.select(from: candidates)
    }

    /// Built-in artwork is transparent. Render it through the same backdrop as
    /// a chat, while retaining a manually selected color/gradient underneath.
    func builtInPreviewDocument(for name: String) -> AppearanceSettingsDocument {
        var tileDocument = document
        tileDocument.profile = draft.profile
        let snapshot = AppearanceResolver.resolve(
            document: tileDocument,
            traitStyle: traitCollection.userInterfaceStyle
        )
        let backgroundStops: [AppearanceColor]
        if case .gradient(let stops, _, _) = draft.profile.wallpaper,
           !stops.isEmpty {
            backgroundStops = stops
        } else {
            backgroundStops = snapshot.palette.backgroundStops
        }
        tileDocument.profile.wallpaper = .gradient(
            stops: backgroundStops,
            pattern: name == "None" ? nil : name.lowercased(),
            intensity: 10
        )
        return tileDocument
    }

    private func uploadFailed(_ error: Error) {
        activity.stopAnimating()
        refreshSetButton()
        let alert = UIAlertController(title: L10n.text("appearance__error__upload_wallpaper_title", fallback: "Couldn’t upload wallpaper"), message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("common__action__cancel", fallback: "Cancel"), style: .cancel) { [weak self] _ in
            self?.pendingUploadAsset = nil
        })
        alert.addAction(UIAlertAction(title: L10n.text("common__action__retry", fallback: "Retry"), style: .default) { [weak self] _ in
            guard let self else { return }
            if let asset = self.pendingUploadAsset {
                self.activity.startAnimating()
                self.upload(asset)
            } else {
                self.choosePhoto()
            }
        })
        present(alert, animated: true)
    }

}

extension AppearanceWallpaperViewController: UIColorPickerViewControllerDelegate {
    func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
        let color = AppearanceColor(uiColor: viewController.selectedColor)
        draft.profile.wallpaper = .gradient(
            stops: [color, color.lighten(0.28)],
            pattern: nil,
            intensity: 100
        )
        updatePreview()
        collectionView.reloadData()
    }
}

final class AppearanceWallpaperCell: UICollectionViewCell {
    static let reuseIdentifier = "AppearanceWallpaperCell"
    private let backdrop = ChatBackgroundBackdropView()
    private let nameLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 16
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.isUserInteractionEnabled = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .preferredFont(forTextStyle: .caption1)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textAlignment = .center
        nameLabel.textColor = .white
        nameLabel.shadowColor = UIColor.black.withAlphaComponent(0.6)
        nameLabel.shadowOffset = CGSize(width: 0, height: 1)
        contentView.addSubview(backdrop)
        contentView.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: contentView.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            nameLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            nameLabel.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        name: String,
        selected: Bool,
        accent: UIColor,
        document: AppearanceSettingsDocument
    ) {
        backdrop.configure(document: document)
        backdrop.accessibilityIdentifier = "interface.wallpaper.backdrop.\(name)"
        let displayName = AppearanceWallpaper.displayName(forAssetName: name)
        nameLabel.text = displayName
        contentView.layer.borderWidth = selected ? 3 : 0
        contentView.layer.borderColor = accent.cgColor
        accessibilityLabel = displayName
        accessibilityValue = selected
            ? L10n.text(
                "abuse_report__accessibility_value__selected",
                fallback: "Selected"
            )
            : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
        accessibilityIdentifier = "interface.wallpaper.\(name)"
    }
}

private extension UIColor {
    var isLightAppearanceColor: Bool {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return false }
        return (red * 0.299) + (green * 0.587) + (blue * 0.114) > 0.65
    }
}

private extension AppearanceColor {
    var hexString: String {
        String(
            format: "#%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded())
        )
    }

    init(uiColor: UIColor) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        if !uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            var white: CGFloat = 0
            uiColor.getWhite(&white, alpha: &alpha)
            red = white
            green = white
            blue = white
        }
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }

    func darken(_ amount: Double) -> AppearanceColor {
        AppearanceColor(red: red * amount, green: green * amount, blue: blue * amount, alpha: alpha)
    }

    func lighten(_ amount: Double) -> AppearanceColor {
        AppearanceColor(
            red: red + (1 - red) * amount,
            green: green + (1 - green) * amount,
            blue: blue + (1 - blue) * amount,
            alpha: alpha
        )
    }
}

private extension AppearanceAvatarMask {
    var systemSymbolName: String {
        switch self {
        case .circle: return "circle.fill"
        case .rounded: return "app.fill"
        case .square: return "square.fill"
        case .roundedSquare: return "squareshape.fill"
        case .star: return "star.fill"
        case .pentagon: return "pentagon.fill"
        case .octagon: return "octagon.fill"
        }
    }
}
