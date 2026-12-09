import XCTest
@testable import xabber

final class DataStorageSettingsTests: XCTestCase {
    func testDefaultsAndPersistenceForEachChatKind() throws {
        let suite = "DataStorageSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DataStoragePreferences(defaults: defaults)
        XCTAssertEqual(settings.keepDays, 30)
        XCTAssertEqual(settings.maximumBytes, 5_000_000_000)
        XCTAssertTrue(settings.photos(.privateChat))
        XCTAssertEqual(settings.preloadMegabytes(.privateChat), 10)
        XCTAssertEqual(settings.preloadMegabytes(.group), 0)
        XCTAssertEqual(settings.preloadMegabytes(.encrypted), 10)
        settings.setPhotos(false, for: .group)
        settings.setPreloadMegabytes(100, for: .group)
        let reloaded = DataStoragePreferences(defaults: defaults)
        XCTAssertFalse(reloaded.photos(.group))
        XCTAssertTrue(reloaded.photos(.privateChat))
        XCTAssertEqual(reloaded.preloadMegabytes(.group), 100)
    }

    func testCacheLimitUsesHalfGigabyteStepsAndMigratesLegacyUnlimitedSafely() throws {
        let suite = "DataStorageLimitsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0, forKey: "data-storage.v1.maximumMB")
        let settings = DataStoragePreferences(defaults: defaults)
        XCTAssertEqual(settings.maximumBytes, 10_000_000_000)
        settings.maximumBytes = 500_000_000
        XCTAssertEqual(DataStoragePreferences(defaults: defaults).maximumBytes, 500_000_000)
        settings.maximumBytes = 750_000_000
        XCTAssertEqual(settings.maximumBytes, 500_000_000)
        settings.maximumBytes = 0
        XCTAssertEqual(DataStoragePreferences(defaults: defaults).maximumBytes, 0)
        settings.maximumBytes = 10_500_000_000
        XCTAssertEqual(settings.maximumBytes, 0)
    }

    func testDisabledCachePrunesAllManagedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = String(repeating: "a", count: 64)
        try Data("file".utf8).write(to: root.appendingPathComponent(identity + ".jpg"))
        try Data("{}".utf8).write(to: root.appendingPathComponent(identity + ".json"))
        let cache = DataStorageFileCache(directory: root)
        try cache.prune(keepDays: 0, maximumBytes: 0)
        XCTAssertEqual(try cache.inventory().totalBytes, 0)
    }

    func testDisablingCacheDefersDeletingAnOpenFileUntilItCloses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = String(repeating: "d", count: 64)
        let file = root.appendingPathComponent(id + ".mp4")
        let record = root.appendingPathComponent(id + ".json")
        try Data("video".utf8).write(to: file)
        try Data("{}".utf8).write(to: record)
        var lease: DataStorageFileLease? = DataStorageFileLease(fileURL: file)
        XCTAssertNotNil(lease)
        try DataStorageFileCache(directory: root).prune(keepDays: 0, maximumBytes: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        lease = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
    }

    func testMediaTypeTakesPriorityOverFilenameExtension() {
        XCTAssertEqual(DataStorageFileKind(mimeType: "image/jpeg", pathExtension: "bin"), .photo)
        XCTAssertEqual(DataStorageFileKind(mimeType: "image", pathExtension: "bin"), .photo)
        XCTAssertEqual(DataStorageFileKind(mimeType: "video/mp4", pathExtension: "txt"), .video)
        XCTAssertEqual(DataStorageFileKind(mimeType: nil, pathExtension: "mp3"), .audio)
    }

    func testInventoryAndClearOnlyRemoveMatchingCachePairs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id1 = String(repeating: "a", count: 64)
        let id2 = String(repeating: "b", count: 64)
        try Data(repeating: 1, count: 4).write(to: root.appendingPathComponent(id1 + ".jpg"))
        try Data("{}".utf8).write(to: root.appendingPathComponent(id1 + ".json"))
        try Data(repeating: 2, count: 8).write(to: root.appendingPathComponent(id2 + ".mp4"))
        try Data("{}".utf8).write(to: root.appendingPathComponent(id2 + ".json"))
        try Data("keep".utf8).write(to: root.appendingPathComponent("unrelated.txt"))
        let cache = DataStorageFileCache(directory: root)
        XCTAssertEqual(try cache.inventory().totalBytes, 12)
        XCTAssertEqual(try cache.inventory().bytes[.photo], 4)
        try cache.clear(.photo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(id1 + ".jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(id1 + ".json").path))
        XCTAssertEqual(try cache.inventory().totalBytes, 8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("unrelated.txt").path))
    }

    func testInventoryUsesStoredMediaKindForNewEntries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = String(repeating: "c", count: 64)
        try Data(repeating: 1, count: 12).write(to: root.appendingPathComponent(identity + ".bin"))
        try Data("{\"mediaKind\":\"photo\"}".utf8).write(to: root.appendingPathComponent(identity + ".json"))
        let inventory = try DataStorageFileCache(directory: root).inventory()
        XCTAssertEqual(inventory.bytes[.photo], 12)
        XCTAssertNil(inventory.bytes[.document])
    }

    func testExpirationAndSizePruningPreferOldestAndPreserveExclusion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        for (index, age) in [40, 4, 1].enumerated() {
            let id = String(repeating: String(index + 1), count: 64)
            let file = root.appendingPathComponent(id + ".jpg")
            let record = root.appendingPathComponent(id + ".json")
            try Data(repeating: 1, count: 10).write(to: file)
            try Data("{}".utf8).write(to: record)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-Double(age) * 86400)], ofItemAtPath: record.path)
        }
        let cache = DataStorageFileCache(directory: root)
        try cache.prune(keepDays: 30, maximumBytes: 10, excluding: String(repeating: "2", count: 64), now: now)
        XCTAssertEqual(try cache.inventory().totalBytes, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(String(repeating: "2", count: 64) + ".jpg").path))
    }
}
