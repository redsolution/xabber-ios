import UIKit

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
        if section == 0 { return L10n.text("settings__data_storage__cache_explanation", fallback: "Encrypted file copies on this device. Messages, keys and files on the server are not removed. Image thumbnails and other system caches are not included.") }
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
                cell.detailTextLabel?.text = inventory.map { size($0.bytes[kind] ?? 0) } ?? "—"
                cell.accessoryType = .disclosureIndicator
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
                cell.detailTextLabel?.text = preferences.maximumBytes == 0 ? L10n.text("settings__data_storage__no_limit", fallback: "No limit") : size(preferences.maximumBytes)
                cell.accessibilityIdentifier = "dataStorage.maximum"
            }
        } else {
            let chat = chats[indexPath.row]
            cell.textLabel?.text = chatTitle(chat)
            let photos = preferences.photos(chat) ? kindTitle(.photo) : ""
            let preload = preloadTitle(preferences.preloadMegabytes(chat))
            cell.detailTextLabel?.text = photos.isEmpty ? preload : "\(photos), \(preload)"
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
    private func preloadTitle(_ mb: Int) -> String {
        switch mb {
        case 0: return L10n.text("settings__data_storage__off", fallback: "Off")
        case 10: return L10n.text("settings__data_storage__up_to_10_mb", fallback: "Up to 10 MB")
        case 100: return L10n.text("settings__data_storage__up_to_100_mb", fallback: "Up to 100 MB")
        default: return L10n.text("settings__data_storage__any_size", fallback: "Any size")
        }
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0, indexPath.row > 0 {
            let kind = indexPath.row <= 4 ? kinds[indexPath.row - 1] : nil
            confirmClear(kind)
        } else if indexPath.section == 1 {
            let keep = indexPath.row == 0
            let values: [Int] = keep ? [7, 30, 0] : [1024, 5120, 20480, 0]
            let labels = keep ? values.map(keepTitle) : values.map { $0 == 0 ? L10n.text("settings__data_storage__no_limit", fallback: "No limit") : size(Int64($0) * 1_048_576) }
            let selected = keep ? preferences.keepDays : Int(preferences.maximumBytes / 1_048_576)
            let vc = DataStorageChoiceViewController(title: keep ? L10n.text("settings__data_storage__keep_media", fallback: "Keep media") : L10n.text("settings__data_storage__maximum_cache", fallback: "Maximum cache size"), labels: labels, selected: values.firstIndex(of: selected) ?? 0) { [weak self] index in
                guard let self else { return }
                if keep { self.preferences.keepDays = values[index] } else { self.preferences.maximumBytes = Int64(values[index]) * 1_048_576 }
                self.receiver.applyCachePolicy { [weak self] in self?.refresh() }
            }
            navigationController?.pushViewController(vc, animated: true)
        } else if indexPath.section == 2 {
            let kind = chats[indexPath.row]
            navigationController?.pushViewController(DataStorageAutomaticDownloadViewController(title: chatTitle(kind), kind: kind, preferences: preferences), animated: true)
        }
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
    init(title: String, kind: DataStorageChatKind, preferences: DataStoragePreferences) {
        self.kind = kind; self.preferences = preferences
        super.init(style: .insetGrouped); self.title = title
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : values.count }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? L10n.text("settings__data_storage__encrypted_videos_files", fallback: "Encrypted videos and files") : nil
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? L10n.text("settings__data_storage__preload_limit_note", fallback: "Encrypted files are subject to the app's 512 MB download limit.") : nil
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        if indexPath.section == 0 {
            cell.textLabel?.text = L10n.text("settings__data_storage__photos", fallback: "Photos")
            let toggle = UISwitch(); toggle.isOn = preferences.photos(kind); toggle.accessibilityLabel = cell.textLabel?.text
            toggle.accessibilityIdentifier = "dataStorage.photos.\(kind.rawValue)"; toggle.addTarget(self, action: #selector(changePhotos(_:)), for: .valueChanged)
            cell.accessoryView = toggle; cell.selectionStyle = .none
        } else {
            let labels = [L10n.text("settings__data_storage__off", fallback: "Off"), L10n.text("settings__data_storage__up_to_10_mb", fallback: "Up to 10 MB"), L10n.text("settings__data_storage__up_to_100_mb", fallback: "Up to 100 MB"), L10n.text("settings__data_storage__any_size", fallback: "Any size")]
            cell.textLabel?.text = labels[indexPath.row]
            cell.accessoryType = preferences.preloadMegabytes(kind) == values[indexPath.row] ? .checkmark : .none
        }
        return cell
    }
    @objc private func changePhotos(_ sender: UISwitch) { preferences.setPhotos(sender.isOn, for: kind) }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 1 { preferences.setPreloadMegabytes(values[indexPath.row], for: kind); tableView.reloadData() }
        tableView.deselectRow(at: indexPath, animated: true)
    }
}
