import Foundation

extension Notification.Name {
    static let dataStorageDownloadPolicyDidChange = Notification.Name("dataStorageDownloadPolicyDidChange")
}

enum DataStorageChatKind: String, CaseIterable {
    case privateChat, group, encrypted

    init(conversationType: ClientSynchronizationManager.ConversationType) {
        if conversationType.isEncrypted { self = .encrypted }
        else if conversationType == .group || conversationType == .channel { self = .group }
        else { self = .privateChat }
    }
}

final class DataStoragePreferences {
    static let shared = DataStoragePreferences(defaults: .standard)
    static let anySizeMegabytes = 1_048_576
    private let defaults: UserDefaults
    private let prefix = "data-storage.v1."
    init(defaults: UserDefaults) { self.defaults = defaults }

    private func number(_ key: String, default fallback: Int, choices: [Int]) -> Int {
        guard let value = defaults.object(forKey: prefix + key) as? Int, choices.contains(value) else { return fallback }
        return value
    }
    var keepDays: Int {
        get { number("keep", default: 30, choices: [0, 7, 30]) }
        set { if [0, 7, 30].contains(newValue) { defaults.set(newValue, forKey: prefix + "keep") } }
    }
    var maximumBytes: Int64 {
        get { Int64(number("maximumMB", default: 5120, choices: [0, 1024, 5120, 20480])) * 1_048_576 }
        set {
            let mb = newValue / 1_048_576
            if newValue >= 0, newValue % 1_048_576 == 0, [0, 1024, 5120, 20480].contains(mb) {
                defaults.set(Int(mb), forKey: prefix + "maximumMB")
            }
        }
    }
    func photos(_ kind: DataStorageChatKind) -> Bool {
        let key = prefix + "photos." + kind.rawValue
        return defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }
    func setPhotos(_ value: Bool, for kind: DataStorageChatKind) {
        defaults.set(value, forKey: prefix + "photos." + kind.rawValue)
        notifyDownloadPolicyChanged()
    }
    func preloadMegabytes(_ kind: DataStorageChatKind) -> Int {
        number("preload." + kind.rawValue, default: kind == .group ? 0 : 10, choices: [0, 10, 100, Self.anySizeMegabytes])
    }
    func setPreloadMegabytes(_ value: Int, for kind: DataStorageChatKind) {
        if [0, 10, 100, Self.anySizeMegabytes].contains(value) {
            defaults.set(value, forKey: prefix + "preload." + kind.rawValue)
            notifyDownloadPolicyChanged()
        }
    }
    private func notifyDownloadPolicyChanged() {
        guard self === Self.shared else { return }
        let post = { NotificationCenter.default.post(name: .dataStorageDownloadPolicyDidChange, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}

enum DataStorageFileKind: String, CaseIterable, Codable {
    case photo, video, audio, document
    init(mimeType: String? = nil, pathExtension: String) {
        if let mime = mimeType?.lowercased() {
            if mime == "image" || mime.hasPrefix("image/") { self = .photo; return }
            if mime == "video" || mime.hasPrefix("video/") { self = .video; return }
            if mime == "audio" || mime.hasPrefix("audio/") { self = .audio; return }
            if mime.contains("/") { self = .document; return }
        }
        switch pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp": self = .photo
        case "mp4", "mov", "m4v", "webm", "avi": self = .video
        case "ogg", "opus", "wav", "mp3", "m4a", "aac", "flac": self = .audio
        default: self = .document
        }
    }
}

struct DataStorageCacheInventory {
    var bytes: [DataStorageFileKind: Int64] = [:]
    var totalBytes: Int64 { bytes.values.reduce(0, +) }
}

/// Must be used on the receiver's serial queue. Only paired, regular files
/// inside its dedicated cache directory are ever counted or removed.
struct DataStorageFileCache {
    private struct KindRecord: Decodable { let mediaKind: DataStorageFileKind? }
    private struct Entry {
        let identity: String
        let file: URL
        let record: URL
        let size: Int64
        let lastUse: Date
        let kind: DataStorageFileKind
    }
    let directory: URL
    private let manager = FileManager.default

    private func entries() throws -> [Entry] {
        guard manager.fileExists(atPath: directory.path) else { return [] }
        let urls = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles])
        var records: [String: URL] = [:]
        for url in urls where url.pathExtension == "json" {
            let id = url.deletingPathExtension().lastPathComponent
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard id.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            records[id] = url
        }
        return try urls.compactMap { url in
            let base = url.deletingPathExtension().lastPathComponent
            let id: String
            if url.pathExtension == "json" {
                guard base.hasSuffix(".payload") else { return nil }
                id = String(base.dropLast(".payload".count))
            } else {
                id = base
            }
            guard let record = records[id] else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            let date = try record.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
            let kind = (try? JSONDecoder().decode(KindRecord.self, from: Data(contentsOf: record)).mediaKind) ?? DataStorageFileKind(pathExtension: url.pathExtension)
            return Entry(identity: id, file: url, record: record, size: Int64(values.fileSize ?? 0), lastUse: date, kind: kind)
        }
    }
    func inventory() throws -> DataStorageCacheInventory {
        var result = DataStorageCacheInventory()
        for entry in try entries() { result.bytes[entry.kind, default: 0] += entry.size }
        return result
    }
    func clear(_ kind: DataStorageFileKind? = nil) throws {
        for entry in try entries() where kind == nil || entry.kind == kind { try remove(entry) }
    }
    func prune(keepDays: Int, maximumBytes: Int64, excluding identity: String? = nil, now: Date = Date()) throws {
        var remaining = try entries().sorted { $0.lastUse < $1.lastUse }
        if keepDays > 0 {
            let cutoff = now.addingTimeInterval(-Double(keepDays) * 86400)
            for entry in remaining where entry.identity != identity && entry.lastUse < cutoff { try remove(entry) }
            remaining.removeAll { $0.identity != identity && $0.lastUse < cutoff }
        }
        var total = remaining.reduce(Int64(0)) { $0 + $1.size }
        if maximumBytes > 0 {
            for entry in remaining where total > maximumBytes && entry.identity != identity {
                try remove(entry)
                total -= entry.size
            }
        }
    }
    private func remove(_ entry: Entry) throws {
        try manager.removeItem(at: entry.file)
        try manager.removeItem(at: entry.record)
    }
}

enum DataStorageMediaPolicy {
    static func automaticallyLoadPhotos(enabled: Bool, outgoing: Bool, local: Bool) -> Bool {
        enabled || outgoing || local
    }
    static func shouldPreload(encrypted: Bool, bytes: Int?, limitMB: Int) -> Bool {
        guard encrypted, let bytes, bytes >= 0, limitMB > 0 else { return false }
        if limitMB == DataStoragePreferences.anySizeMegabytes { return true }
        return Int64(bytes) <= Int64(limitMB) * 1_048_576
    }
}

/// A small, bounded queue prevents a fast scroll from starting unbounded downloads.
final class DataStorageFilePreloader {
    private var queued: [ChatEncryptedAttachmentDescriptor] = []
    private var active: [String: ChatEncryptedAttachmentReceiveTask] = [:]
    private var finished: Set<String> = []
    private let receiver: ChatEncryptedAttachmentReceiver
    init(receiver: ChatEncryptedAttachmentReceiver = .shared) { self.receiver = receiver }
    func enqueue(_ descriptors: [ChatEncryptedAttachmentDescriptor], limitMB: Int) {
        for descriptor in descriptors where DataStorageMediaPolicy.shouldPreload(encrypted: descriptor.state == .encrypted, bytes: descriptor.sizeInBytes, limitMB: limitMB) {
            let id = descriptor.cacheIdentity
            guard !finished.contains(id), active[id] == nil, !queued.contains(where: { $0.cacheIdentity == id }), queued.count < 32 else { continue }
            queued.append(descriptor)
        }
        drain()
    }
    func cancelAll() {
        queued.removeAll()
        finished.removeAll()
        active.values.forEach { $0.cancel() }
        active.removeAll()
    }
    private func drain() {
        while active.count < 2, !queued.isEmpty {
            let descriptor = queued.removeFirst()
            let id = descriptor.cacheIdentity
            let task = receiver.receiveAutomaticFile(descriptor) { [weak self] result in
                guard let self, self.active.removeValue(forKey: id) != nil else { return }
                if case .success = result {
                    if self.finished.count >= 512 { self.finished.removeAll() }
                    self.finished.insert(id)
                }
                self.drain()
            }
            active[id] = task
        }
    }
}

/// The background sensitive-media scanner may fetch the original photo too.
/// Remember explicit taps only for this process so it follows the same policy.
final class DataStorageManualPhotoPermissions {
    static let shared = DataStorageManualPhotoPermissions()
    private let lock = NSLock()
    private var references: [String] = []
    func allow(_ reference: String) {
        guard !reference.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        references.removeAll { $0 == reference }
        references.append(reference)
        if references.count > 512 { references.removeFirst(references.count - 512) }
    }
    func contains(_ reference: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return references.contains(reference)
    }
}
