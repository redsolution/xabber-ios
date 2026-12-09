import UIKit

private extension DataStorageDownloadKind {
    var title: String {
        switch self {
        case .voice: return L10n.text("voice", fallback: "Voice messages")
        case .audio: return L10n.text("settings__data_storage__audio_files", fallback: "Audio files")
        case .video: return L10n.text("settings__data_storage__videos", fallback: "Videos")
        case .file: return L10n.text("files", fallback: "Files")
        }
    }
}

final class DataStorageSettingsViewController: UITableViewController {
    private let preferences: DataStoragePreferences
    private let receiver: ChatEncryptedAttachmentReceiver
    private var inventory: DataStorageCacheInventory?
    private var working = false

    init(preferences: DataStoragePreferences = .shared, receiver: ChatEncryptedAttachmentReceiver = .shared) {
        self.preferences = preferences
        self.receiver = receiver
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("settings__title__data_and_storage", fallback: "Data and storage")
        tableView.accessibilityIdentifier = "dataStorage.settings.table"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        refresh()
    }
    override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); tableView.reloadData(); refresh() }
    private func refresh() {
        receiver.cacheInventory { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let value): self.inventory = value
            case .failure: self.inventory = nil
            }
            self.tableView.reloadData()
        }
    }
    override func numberOfSections(in tableView: UITableView) -> Int { 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { [6, 2, 3][section] }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return L10n.text("settings__data_storage__storage_usage", fallback: "Storage usage")
        case 1: return L10n.text("settings__data_storage__files_on_device", fallback: "Files on this device")
        default: return L10n.text("settings__data_storage__automatic_download", fallback: "Automatic download")
        }
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 { return L10n.text("settings__data_storage__cache_explanation_v2", fallback: "File copies on this device. Messages, keys and files on the server are not removed. Image thumbnails and other system caches are not included.") }
        if section == 1 { return L10n.text("settings__data_storage__ios_cache_explanation", fallback: "iOS may also remove cached files when storage is low.") }
        return nil
    }
    private let kinds: [DataStorageFileKind] = [.photo, .video, .audio, .document]
    private let chats: [DataStorageChatKind] = [.privateChat, .group, .encrypted]
    private func kindTitle(_ kind: DataStorageFileKind) -> String {
        switch kind {
        case .photo: return L10n.text("settings__data_storage__photos", fallback: "Photos")
        case .video: return L10n.text("settings__data_storage__videos", fallback: "Videos")
        case .audio: return L10n.text("settings__data_storage__audio", fallback: "Voice and audio")
        case .document: return L10n.text("settings__data_storage__documents", fallback: "Documents")
        }
    }
    private func chatTitle(_ kind: DataStorageChatKind) -> String {
        switch kind {
        case .privateChat: return L10n.text("settings__data_storage__private_chats", fallback: "Private chats")
        case .group: return L10n.text("settings__data_storage__groups", fallback: "Groups")
        case .encrypted: return L10n.text("settings__data_storage__encrypted_chats", fallback: "Encrypted chats")
        }
    }
    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary) }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 && indexPath.row == 0 {
            let cell = DataStorageUsageCell()
            cell.configure(inventory: inventory, maximumBytes: preferences.maximumBytes)
            return cell
        }
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.numberOfLines = 0
        if indexPath.section == 0 {
            if indexPath.row == 0 {
                cell.textLabel?.text = L10n.text("settings__data_storage__encrypted_files", fallback: "Encrypted files")
                cell.detailTextLabel?.text = inventory.map { size($0.totalBytes) } ?? "—"
                cell.selectionStyle = .none
            } else if indexPath.row <= 4 {
                let kind = kinds[indexPath.row - 1]
                cell.textLabel?.text = kindTitle(kind)
                let icon: String
                let color: UIColor
                switch kind {
                case .photo: icon = "photo.fill"; color = .systemOrange
                case .video: icon = "film.fill"; color = .systemIndigo
                case .audio: icon = "music.note"; color = .systemBlue
                case .document: icon = "doc.fill"; color = .systemGreen
                }
                cell.imageView?.image = UIImage(systemName: icon)
                cell.imageView?.tintColor = color
                cell.detailTextLabel?.text = inventory.map { size($0.bytes[kind] ?? 0) } ?? "—"
                let button = UIButton(type: .system)
                button.setTitle(L10n.text("settings__data_storage__clear", fallback: "Clear"), for: .normal)
                button.setImage(UIImage(systemName: "trash"), for: .normal)
                button.tintColor = .systemRed
                button.titleLabel?.font = .preferredFont(forTextStyle: .body)
                button.titleLabel?.adjustsFontForContentSizeCategory = true
                button.accessibilityLabel = "\(L10n.text("settings__data_storage__clear", fallback: "Clear")) \(kindTitle(kind))"
                button.accessibilityIdentifier = "dataStorage.cache.clear.\(indexPath.row)"
                button.tag = indexPath.row
                button.isEnabled = !working && (inventory?.bytes[kind] ?? 0) > 0
                button.addTarget(self, action: #selector(clearCategory(_:)), for: .touchUpInside)
                button.sizeToFit()
                cell.accessoryView = button
                cell.selectionStyle = .none
                cell.accessibilityIdentifier = "dataStorage.cache.\(indexPath.row)"
            } else {
                cell.textLabel?.text = L10n.text("settings__data_storage__clear_file_cache", fallback: "Clear file cache")
                cell.textLabel?.textColor = .systemRed
                cell.accessibilityIdentifier = "dataStorage.cache.clearAll"
            }
        } else if indexPath.section == 1 {
            cell.accessoryType = .disclosureIndicator
            if indexPath.row == 0 {
                cell.textLabel?.text = L10n.text("settings__data_storage__keep_media", fallback: "Keep media")
                cell.detailTextLabel?.text = keepTitle(preferences.keepDays)
                cell.accessibilityIdentifier = "dataStorage.keep"
            } else {
                cell.textLabel?.text = L10n.text("settings__data_storage__maximum_cache", fallback: "Maximum cache size")
                cell.detailTextLabel?.text = preferences.maximumBytes == 0 ? L10n.text("settings__data_storage__off", fallback: "Off") : ByteCountFormatter.string(fromByteCount: preferences.maximumBytes, countStyle: .decimal)
                cell.accessibilityIdentifier = "dataStorage.maximum"
            }
        } else {
            let chat = chats[indexPath.row]
            cell.textLabel?.text = chatTitle(chat)
            var enabled = preferences.photos(chat) ? [kindTitle(.photo)] : []
            if preferences.preloadMegabytes(chat) > 0 {
                enabled += DataStorageDownloadKind.allCases.filter { preferences.enabled($0, for: chat) }.map(\.title)
            }
            cell.detailTextLabel?.text = enabled.isEmpty ? L10n.text("settings__data_storage__off", fallback: "Off") : enabled.joined(separator: ", ")
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "dataStorage.chat.\(chat.rawValue)"
        }
        return cell
    }
    private func keepTitle(_ days: Int) -> String {
        switch days {
        case 7: return L10n.text("settings__data_storage__one_week", fallback: "1 week")
        case 30: return L10n.text("settings__data_storage__one_month", fallback: "1 month")
        default: return L10n.text("settings__data_storage__forever", fallback: "Forever")
        }
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0, indexPath.row == 5 {
            confirmClear(nil)
        } else if indexPath.section == 1 {
            if indexPath.row == 0 {
                let values = [7, 30, 0]
                let vc = DataStorageChoiceViewController(title: L10n.text("settings__data_storage__keep_media", fallback: "Keep media"), labels: values.map(keepTitle), selected: values.firstIndex(of: preferences.keepDays) ?? 0) { [weak self] index in
                    guard let self else { return }
                    self.preferences.keepDays = values[index]
                    self.receiver.applyCachePolicy { [weak self] in self?.refresh() }
                }
                navigationController?.pushViewController(vc, animated: true)
            } else {
                let vc = DataStorageCacheSizeViewController(preferences: preferences) { [weak self] in
                    guard let self else { return }
                    self.receiver.applyCachePolicy { [weak self] in self?.refresh() }
                }
                navigationController?.pushViewController(vc, animated: true)
            }
        } else if indexPath.section == 2 {
            let kind = chats[indexPath.row]
            navigationController?.pushViewController(DataStorageAutomaticDownloadViewController(title: chatTitle(kind), kind: kind, preferences: preferences), animated: true)
        }
    }
    @objc private func clearCategory(_ button: UIButton) {
        guard (1...kinds.count).contains(button.tag) else { return }
        confirmClear(kinds[button.tag - 1])
    }
    private func confirmClear(_ kind: DataStorageFileKind?) {
        guard !working else { return }
        let alert = UIAlertController(title: kind.map(kindTitle) ?? L10n.text("settings__data_storage__clear_file_cache", fallback: "Clear file cache"), message: L10n.text("settings__data_storage__clear_confirmation", fallback: "Remove the cached copies from this device?"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.text("cancel", fallback: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.text("settings__data_storage__clear", fallback: "Clear"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.working = true
            self.receiver.clearCache(kind: kind) { [weak self] result in
                guard let self else { return }
                self.working = false
                if case .failure = result {
                    let failure = UIAlertController(title: L10n.text("settings__data_storage__clear_failed", fallback: "Could not clear the cache"), message: nil, preferredStyle: .alert)
                    failure.addAction(UIAlertAction(title: L10n.text("ok", fallback: "OK"), style: .default))
                    self.present(failure, animated: true)
                }
                self.refresh()
            }
        })
        present(alert, animated: true)
    }
}

private final class DataStorageChoiceViewController: UITableViewController {
    private let labels: [String]
    private var selected: Int
    private let onSelect: (Int) -> Void
    init(title: String, labels: [String], selected: Int, onSelect: @escaping (Int) -> Void) {
        self.labels = labels; self.selected = selected; self.onSelect = onSelect
        super.init(style: .insetGrouped); self.title = title
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { labels.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = labels[indexPath.row]; cell.accessoryType = selected == indexPath.row ? .checkmark : .none
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        selected = indexPath.row; onSelect(selected); tableView.reloadData(); tableView.deselectRow(at: indexPath, animated: true)
    }
}

private final class DataStorageAutomaticDownloadViewController: UITableViewController {
    private let kind: DataStorageChatKind
    private let preferences: DataStoragePreferences
    private let values = [0, 10, 100, DataStoragePreferences.anySizeMegabytes]
    private let media = DataStorageDownloadKind.allCases
    init(title: String, kind: DataStorageChatKind, preferences: DataStoragePreferences) {
        self.kind = kind; self.preferences = preferences
        super.init(style: .insetGrouped); self.title = title
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 + media.count : values.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? L10n.text("settings__data_storage__maximum_file_size", fallback: "Maximum file size") : nil
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? L10n.text("settings__data_storage__preload_limit_note_v2", fallback: "Files with unknown size are downloaded when opened. Automatic downloads are limited to 512 MB.") : nil
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath.section == 0 {
            let isPhoto = indexPath.row == 0
            let mediaKind = isPhoto ? nil : media[indexPath.row - 1]
            cell.textLabel?.text = mediaKind.map(\.title) ?? L10n.text("settings__data_storage__photos", fallback: "Photos")
            let toggle = UISwitch()
            toggle.isOn = mediaKind.map { preferences.enabled($0, for: kind) } ?? preferences.photos(kind)
            toggle.accessibilityLabel = cell.textLabel?.text
            toggle.accessibilityIdentifier = isPhoto ? "dataStorage.photos.\(kind.rawValue)" : "dataStorage.\(mediaKind!.rawValue).\(kind.rawValue)"
            toggle.tag = indexPath.row
            toggle.addTarget(self, action: #selector(changeMedia(_:)), for: .valueChanged)
            cell.accessoryView = toggle; cell.selectionStyle = .none
        } else {
            let labels = [L10n.text("settings__data_storage__off", fallback: "Off"), L10n.text("settings__data_storage__up_to_10_mb", fallback: "Up to 10 MB"), L10n.text("settings__data_storage__up_to_100_mb", fallback: "Up to 100 MB"), L10n.text("settings__data_storage__any_size", fallback: "Any size")]
            cell.textLabel?.text = labels[indexPath.row]
            cell.accessoryType = preferences.preloadMegabytes(kind) == values[indexPath.row] ? .checkmark : .none
        }
        return cell
    }
    @objc private func changeMedia(_ sender: UISwitch) {
        if sender.tag == 0 { preferences.setPhotos(sender.isOn, for: kind) }
        else if media.indices.contains(sender.tag - 1) { preferences.setEnabled(sender.isOn, media[sender.tag - 1], for: kind) }
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 1 { preferences.setPreloadMegabytes(values[indexPath.row], for: kind); tableView.reloadData() }
        tableView.deselectRow(at: indexPath, animated: true)
    }
}

private final class DataStorageUsageCell: UITableViewCell {
    private let amount = UILabel()
    private let bar = CloudStorageQuotaBarView()
    init() {
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        amount.font = .preferredFont(forTextStyle: .body)
        amount.adjustsFontForContentSizeCategory = true
        amount.numberOfLines = 0
        bar.accessibilityIdentifier = "dataStorage.cache.usageChart"
        bar.accessibilityLabel = L10n.text("settings__data_storage__storage_usage", fallback: "Storage usage")
        bar.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let stack = UIStackView(arrangedSubviews: [amount, bar])
        stack.axis = .vertical; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(inventory: DataStorageCacheInventory?, maximumBytes: Int64) {
        guard let inventory else { amount.text = "—"; bar.configure(usage: [:], quotaBytes: 0); return }
        let used = ByteCountFormatter.string(fromByteCount: inventory.totalBytes, countStyle: .binary)
        if maximumBytes > 0 {
            amount.text = QuotaInfoCellPresentation.quotaText(used: used, quotaBytes: Int(clamping: maximumBytes), quotaFormatter: { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .decimal) })
        } else { amount.text = used }
        let values = inventory.bytes
        let usage: [CloudStorageOverviewCategory: Int] = [
            .images: Int(clamping: values[.photo] ?? 0), .videos: Int(clamping: values[.video] ?? 0),
            .voice: Int(clamping: values[.audio] ?? 0), .files: Int(clamping: values[.document] ?? 0)
        ]
        bar.configure(usage: usage, quotaBytes: maximumBytes == 0 ? -1 : Int(clamping: maximumBytes))
        bar.accessibilityValue = amount.text
    }
}


private final class DataStorageCacheSlider: UISlider {
    override func accessibilityIncrement() {
        setValue(min(maximumValue, value.rounded() + 1), animated: true)
        sendActions(for: .valueChanged)
        sendActions(for: .touchUpInside)
    }
    override func accessibilityDecrement() {
        setValue(max(minimumValue, value.rounded() - 1), animated: true)
        sendActions(for: .valueChanged)
        sendActions(for: .touchUpInside)
    }
}

private final class DataStorageCacheSizeViewController: UIViewController {
    private let preferences: DataStoragePreferences
    private let onCommit: () -> Void
    private let slider = DataStorageCacheSlider()
    private let valueLabel = UILabel()
    init(preferences: DataStoragePreferences, onCommit: @escaping () -> Void) {
        self.preferences = preferences; self.onCommit = onCommit
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("settings__data_storage__maximum_cache", fallback: "Maximum cache size")
        view.backgroundColor = .systemGroupedBackground
        valueLabel.font = .preferredFont(forTextStyle: .headline)
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.textAlignment = .center
        slider.minimumValue = 0
        slider.maximumValue = Float(DataStoragePreferences.maximumCacheSteps)
        slider.value = Float(preferences.maximumBytes / DataStoragePreferences.cacheStepBytes)
        slider.isContinuous = true
        slider.accessibilityIdentifier = "dataStorage.maximum.slider"
        slider.accessibilityLabel = title
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(commitSlider), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(self, action: #selector(cancelSlider), for: .touchCancel)
        let low = UILabel(); low.text = L10n.text("settings__data_storage__off", fallback: "Off")
        let high = UILabel(); high.text = ByteCountFormatter.string(fromByteCount: DataStoragePreferences.cacheStepBytes * Int64(DataStoragePreferences.maximumCacheSteps), countStyle: .decimal)
        [low, high].forEach { $0.font = .preferredFont(forTextStyle: .footnote); $0.adjustsFontForContentSizeCategory = true; $0.textColor = .secondaryLabel }
        let row = UIStackView(arrangedSubviews: [low, slider, high]); row.axis = .horizontal; row.alignment = .center; row.spacing = 12
        let content = UIStackView(arrangedSubviews: [valueLabel, row]); content.axis = .vertical; content.spacing = 16
        content.isLayoutMarginsRelativeArrangement = true; content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 18, trailing: 16)
        content.backgroundColor = .secondarySystemGroupedBackground; content.layer.cornerRadius = 12; content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20)
        ])
        sliderChanged()
    }
    @objc private func sliderChanged() {
        let steps = min(DataStoragePreferences.maximumCacheSteps, max(0, Int(slider.value.rounded())))
        slider.setValue(Float(steps), animated: false)
        let value = Int64(steps) * DataStoragePreferences.cacheStepBytes
        let label = value == 0 ? L10n.text("settings__data_storage__off", fallback: "Off") : ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
        valueLabel.text = label; slider.accessibilityValue = label
    }
    @objc private func commitSlider() {
        let value = Int64(slider.value.rounded()) * DataStoragePreferences.cacheStepBytes
        guard value != preferences.maximumBytes else { return }
        preferences.maximumBytes = value
        onCommit()
    }
    @objc private func cancelSlider() {
        slider.value = Float(preferences.maximumBytes / DataStoragePreferences.cacheStepBytes)
        sliderChanged()
    }
}
