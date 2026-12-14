import CoreFoundation
import CryptoKit
import Foundation

/// Protected file metadata stays attached to its authenticated message reference.
/// Invalid protected metadata retains its protected state and cannot become a raw URL fallback.
struct ChatEncryptedAttachmentDescriptor: Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    enum State: Hashable { case plaintext, encrypted, invalid }
    let sourceURL: URL?
    let owner: String
    let referenceIdentity: String
    let state: State
    let cacheIdentity: String
    fileprivate let key: Data?
    fileprivate let iv: Data?
    fileprivate let ciphertextHash: Data?
    fileprivate let originalSize: Int?
    fileprivate let fileExtension: String
    fileprivate let mediaKind: DataStorageFileKind

    var sizeInBytes: Int? { originalSize }
    var requiresAuthentication: Bool { state != .plaintext }
    var description: String { "ChatEncryptedAttachmentDescriptor(\(state))" }
    var debugDescription: String { description }

    init(metadata: [String: Any]?, url: URL?, owner: String, referenceIdentity: String) {
        sourceURL = url; self.owner = owner; self.referenceIdentity = referenceIdentity
        let protected = metadata?.keys.contains("encryption-key") == true || metadata?.keys.contains("iv") == true
        let encodedKey = metadata?["encryption-key"] as? String
        let encodedIV = metadata?["iv"] as? String
        key = Self.base64(encodedKey, lengths: [16, 32])
        iv = Self.base64(encodedIV, lengths: [16])
        let hashAdvertised = metadata?.keys.contains("hash") == true
        ciphertextHash = Self.hex(metadata?["hash"] as? String)
        originalSize = Self.size(metadata?["size"])
        let name = (metadata?["name"] as? String) ?? (metadata?["filename"] as? String) ?? ""
        let suffix = URL(fileURLWithPath: name).pathExtension.lowercased()
        let mime = (metadata?["media-type"] as? String)?.lowercased() ?? ""
        let fallback = ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "video/mp4": "mp4", "video/quicktime": "mov", "audio/ogg": "ogg", "audio/opus": "ogg", "audio/wav": "wav", "audio/x-wav": "wav", "audio/mpeg": "mp3", "application/pdf": "pdf", "text/plain": "txt"][mime] ?? "bin"
        fileExtension = !suffix.isEmpty && suffix.count <= 12 && suffix.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) ? suffix : fallback
        mediaKind = DataStorageFileKind(mimeType: mime, pathExtension: fileExtension)
        let validURL = url.map { ["https", "http"].contains($0.scheme?.lowercased() ?? "") && $0.host?.isEmpty == false && $0.user == nil && $0.password == nil && $0.fragment == nil } ?? false
        let validOwner = !owner.isEmpty && owner.contains("@") && !owner.contains("/") && !owner.contains(where: { $0.isWhitespace })
        state = !protected ? .plaintext : (key != nil && iv != nil && (!hashAdvertised || ciphertextHash != nil) && originalSize != nil && validURL && validOwner && !referenceIdentity.isEmpty ? .encrypted : .invalid)
        if !protected {
            cacheIdentity = url?.absoluteString ?? ""
        } else {
            let hashIdentity = hashAdvertised ? ((metadata?["hash"] as? String) ?? "invalid-hash").lowercased() : "absent-ciphertext-hash"
            let material = Self.framed([Data("xabber-authenticated-file-v1".utf8), Data(owner.utf8), Data((url?.absoluteString ?? "").utf8), Data((encodedKey ?? "invalid-key").utf8), Data((encodedIV ?? "invalid-iv").utf8), Data(hashIdentity.utf8), Data(String(originalSize ?? -1).utf8)])
            cacheIdentity = Self.sha256(material)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.state == rhs.state && lhs.cacheIdentity == rhs.cacheIdentity }
    func hash(into hasher: inout Hasher) { hasher.combine(state); hasher.combine(cacheIdentity) }

    private static func base64(_ text: String?, lengths: [Int]) -> Data? {
        guard let text, let bytes = Data(base64Encoded: text), bytes.base64EncodedString() == text, lengths.contains(bytes.count) else { return nil }
        return bytes
    }
    private static func hex(_ text: String?) -> Data? {
        guard let text, text.utf8.count == 64, text.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        var result = Data(); var position = text.startIndex
        while position < text.endIndex { let end = text.index(position, offsetBy: 2); result.append(UInt8(text[position..<end], radix: 16)!); position = end }
        return result
    }
    private static func size(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            let value = number.doubleValue
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), value.isFinite, value >= 0, value < Double(Int.max), value.rounded(.towardZero) == value else { return nil }
            return Int(value)
        }
        if let text = value as? String, let value = Int(text), value >= 0, String(value) == text { return value }
        return nil
    }
    fileprivate static func framed(_ values: [Data]) -> Data {
        var result = Data()
        for value in values { var length = UInt64(value.count).bigEndian; withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }; result.append(value) }
        return result
    }
    fileprivate static func sha256(_ data: Data) -> String { CryptoKit.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

enum ChatEncryptedAttachmentReceiveError: Error, Equatable {
    case invalidMetadata, downloadFailed, ciphertextHashMismatch, authenticationFailed, plaintextSizeMismatch, cacheFailure, tooLarge
}
struct ChatAuthenticatedAttachmentFile {
    let fileURL: URL
    let byteCount: Int
    let plaintextSHA256: String
    let cacheIdentity: String
    fileprivate let lease: DataStorageFileLease?
    init(fileURL: URL, byteCount: Int, plaintextSHA256: String, cacheIdentity: String, lease: DataStorageFileLease? = nil) {
        self.fileURL = fileURL; self.byteCount = byteCount; self.plaintextSHA256 = plaintextSHA256; self.cacheIdentity = cacheIdentity; self.lease = lease
    }
    fileprivate func leased() -> Self {
        Self(fileURL: fileURL, byteCount: byteCount, plaintextSHA256: plaintextSHA256, cacheIdentity: cacheIdentity, lease: DataStorageFileLease(fileURL: fileURL))
    }
}
struct DataStoragePlainCachedFile {
    let fileURL: URL
    let byteCount: Int
    fileprivate let lease: DataStorageFileLease?
    init(fileURL: URL, byteCount: Int, lease: DataStorageFileLease? = nil) {
        self.fileURL = fileURL; self.byteCount = byteCount; self.lease = lease
    }
    fileprivate func leased() -> Self { Self(fileURL: fileURL, byteCount: byteCount, lease: DataStorageFileLease(fileURL: fileURL)) }
}
protocol ChatEncryptedAttachmentReceiveTask: AnyObject { func cancel() }
private final class ChatEncryptedAttachmentToken: ChatEncryptedAttachmentReceiveTask {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelHandler: (() -> Void)?
    init(cancel: @escaping () -> Void) { cancelHandler = cancel }
    func cancel() {
        lock.lock(); guard !cancelled else { lock.unlock(); return }; cancelled = true
        let handler = cancelHandler; cancelHandler = nil; lock.unlock(); handler?()
    }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Enforces the receive bound while data arrives, including a response which
/// never finishes. Per-task delegation retains the injected session's policy.
private final class ChatBoundedAttachmentTransfer: NSObject, URLSessionDataDelegate {
    private let maximumBytes: Int
    private let restrictsRedirects: Bool
    private let completion: (Result<Data, ChatEncryptedAttachmentReceiveError>) -> Void
    private let lock = NSLock()
    private var data = Data()
    private var acceptedResponse = false
    private var finished = false

    init(maximumBytes: Int, restrictsRedirects: Bool, completion: @escaping (Result<Data, ChatEncryptedAttachmentReceiveError>) -> Void) {
        self.maximumBytes = maximumBytes
        self.restrictsRedirects = restrictsRedirects
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard restrictsRedirects else { completionHandler(request); return }
        guard let from = response.url, let to = request.url,
              PrivacyProxyMediaRouter.allowsRedirect(from: from, to: to) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            reject(dataTask, error: .downloadFailed); completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= Int64(maximumBytes) else {
            reject(dataTask, error: .tooLarge); completionHandler(.cancel); return
        }
        lock.lock()
        let allow = !finished
        if allow { acceptedResponse = true }
        lock.unlock()
        completionHandler(allow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard acceptedResponse, chunk.count <= maximumBytes - data.count else {
            let error: ChatEncryptedAttachmentReceiveError = acceptedResponse ? .tooLarge : .downloadFailed
            finished = true; data = Data(); lock.unlock()
            dataTask.cancel(); completion(.failure(error)); return
        }
        data.append(chunk)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let result: Result<Data, ChatEncryptedAttachmentReceiveError> = error == nil && acceptedResponse ? .success(data) : .failure(.downloadFailed)
        data = Data()
        lock.unlock()
        completion(result)
    }

    private func reject(_ task: URLSessionTask, error: ChatEncryptedAttachmentReceiveError) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true; data = Data(); lock.unlock()
        task.cancel(); completion(.failure(error))
    }
}

/// The sole encrypted-file receive path for thumbnails, opening, playback and saving.
/// It never returns a remote ciphertext URL or unauthenticated bytes.
final class ChatEncryptedAttachmentReceiver {
    static let shared = ChatEncryptedAttachmentReceiver()
    private struct Delivery {
        let token: ChatEncryptedAttachmentToken
        let completion: (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void
    }
    private final class Work {
        let descriptor: ChatEncryptedAttachmentDescriptor
        let identity: WorkIdentity
        var subscribers: [UUID: Delivery]
        var task: URLSessionDataTask?
        var resolution: Task<Void, Never>?
        init(descriptor: ChatEncryptedAttachmentDescriptor, identity: WorkIdentity, subscriber: UUID, delivery: Delivery) {
            self.descriptor = descriptor
            self.identity = identity
            subscribers = [subscriber: delivery]
        }
        var hasActiveSubscribers: Bool { subscribers.values.contains { !$0.token.isCancelled } }
    }
    private struct PlainDelivery {
        let token: ChatEncryptedAttachmentToken
        let completion: (Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>) -> Void
    }
    private final class PlainWork {
        let descriptor: ChatEncryptedAttachmentDescriptor
        let identity: WorkIdentity
        var subscribers: [UUID: PlainDelivery]
        var task: URLSessionDataTask?
        var resolution: Task<Void, Never>?
        init(descriptor: ChatEncryptedAttachmentDescriptor, identity: WorkIdentity, subscriber: UUID, delivery: PlainDelivery) {
            self.descriptor = descriptor; self.identity = identity; self.subscribers = [subscriber: delivery]
        }
        var hasActiveSubscribers: Bool { subscribers.values.contains { !$0.token.isCancelled } }
    }
    private struct PlainCacheRecord: Codable {
        let version: Int
        let identity: String
        let bytes: Int
        let sha256: String
        let mediaKind: DataStorageFileKind
    }
    private struct WorkIdentity: Hashable {
        let cacheKey: String
        let route: Route
    }
    private enum Route: Hashable {
        case media, image, automaticImage, automaticFile, cacheOnly
    }
    private struct CacheRecord: Codable {
        let version: Int
        let identity: String
        let bytes: Int
        let plaintextSHA256: String
        let authentication: String
        let mediaKind: DataStorageFileKind?
    }
    private let session: URLSession
    private let cacheDirectory: URL
    private let temporaryDirectory: URL
    private let cachePreferences: DataStoragePreferences?
    private let libraryCaches: DataStorageLibraryCaches?
    private let maximumCiphertextBytes: Int
    private let resolveMediaURL: (URL, String) async throws -> URL
    private let resolveImageURL: (URL, String) async throws -> URL
    private let resolveAutomaticImageURL: (URL, String) async throws -> URL
    private let resolveAutomaticFileURL: (URL, String) async throws -> URL
    private let queue = DispatchQueue(label: "com.xabber.authenticated-attachment-receiver", qos: .userInitiated)
    private var workByIdentity: [WorkIdentity: Work] = [:]
    private var plainWorkByIdentity: [WorkIdentity: PlainWork] = [:]
    private var lastCachePrune = Date.distantPast
    private var lastLibraryPrune = Date.distantPast
    private var managedCache: DataStorageFileCache { DataStorageFileCache(directory: cacheDirectory) }

    // Drain queued writes before the cleanup worker removes the cache directory.
    func cancelForPasscodeWipe() {
        queue.sync {
            for work in workByIdentity.values {
                work.resolution?.cancel()
                work.task?.cancel()
            }
            for work in plainWorkByIdentity.values {
                work.resolution?.cancel()
                work.task?.cancel()
            }
            workByIdentity.removeAll()
            plainWorkByIdentity.removeAll()
        }
    }

    func cacheInventory(completion: @escaping (Result<DataStorageCacheInventory, Error>) -> Void) {
        queue.async {
            let result = Result {
                var inventory = try self.managedCache.inventory()
                if let libraries = self.libraryCaches {
                    for (kind, size) in try libraries.inventory().bytes { inventory.bytes[kind, default: 0] += size }
                }
                return inventory
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func clearCache(kind: DataStorageFileKind? = nil, completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async {
            let result = Result {
                try self.managedCache.clear(kind)
                try self.libraryCaches?.clear(kind)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func applyCachePolicy(completion: (() -> Void)? = nil) {
        queue.async {
            self.pruneCache(force: true, updateLibraries: false)
            let prefs = self.cachePreferences ?? DataStoragePreferences.shared
            self.applyLibraryPolicy(prefs)
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    private func pruneCache(force: Bool = false, excluding: String? = nil, updateLibraries: Bool = true) {
        guard force || Date().timeIntervalSince(lastCachePrune) > 60 else { return }
        lastCachePrune = Date()
        let prefs = cachePreferences ?? DataStoragePreferences.shared
        try? managedCache.prune(keepDays: prefs.keepDays, maximumBytes: prefs.maximumBytes, excluding: excluding)
        if updateLibraries && Date().timeIntervalSince(lastLibraryPrune) > 60 { applyLibraryPolicy(prefs) }
    }

    private func applyLibraryPolicy(_ prefs: DataStoragePreferences) {
        guard let libraryCaches else { return }
        lastLibraryPrune = Date()
        let reserved = (try? managedCache.inventory().totalBytes) ?? 0
        try? libraryCaches.applyPolicy(keepDays: prefs.keepDays, maximumBytes: prefs.maximumBytes, reservedBytes: reserved)
    }

    private var cacheEnabled: Bool {
        if let cachePreferences { return cachePreferences.maximumBytes > 0 }
        return self === Self.shared ? DataStoragePreferences.shared.maximumBytes > 0 : true
    }

    init(session: URLSession? = nil, cacheDirectory: URL? = nil, maximumCiphertextBytes: Int = 512 * 1_024 * 1_024,
         cachePreferences: DataStoragePreferences? = nil, temporaryDirectory: URL? = nil, libraryCaches: DataStorageLibraryCaches? = nil,
         resolveMediaURL: @escaping (URL, String) async throws -> URL = { url, owner in
             try await PrivacyProxyMediaRouter.shared.resolve(url, owner: owner)
         }, resolveImageURL: @escaping (URL, String) async throws -> URL = { url, owner in
             try await PrivacyProxyMediaRouter.shared.resolveImage(url, owner: owner)
         }, resolveAutomaticImageURL: @escaping (URL, String) async throws -> URL = { url, owner in
             try await PrivacyProxyMediaRouter.shared.resolveAutomaticImage(url, owner: owner)
         }, resolveAutomaticFileURL: @escaping (URL, String) async throws -> URL = { url, owner in
             try await PrivacyProxyMediaRouter.shared.resolveAutomaticFile(url, owner: owner)
         }) {
        self.resolveMediaURL = resolveMediaURL
        self.resolveImageURL = resolveImageURL
        self.resolveAutomaticImageURL = resolveAutomaticImageURL
        self.resolveAutomaticFileURL = resolveAutomaticFileURL
        if let session { self.session = session } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData; configuration.httpMaximumConnectionsPerHost = 2
            self.session = URLSession(configuration: configuration)
        }
        self.cacheDirectory = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ChatAuthenticatedMedia-v1", isDirectory: true)
        self.cachePreferences = cachePreferences
        self.libraryCaches = libraryCaches ?? (cacheDirectory == nil ? DataStorageLibraryCaches.shared : nil)
        self.temporaryDirectory = temporaryDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("xabber-transient-media", isDirectory: true)
        if cacheDirectory == nil && temporaryDirectory == nil { try? FileManager.default.removeItem(at: self.temporaryDirectory) }
        self.maximumCiphertextBytes = max(16, maximumCiphertextBytes)
    }

    @discardableResult
    func receive(_ descriptor: ChatEncryptedAttachmentDescriptor, completion: @escaping (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        receive(descriptor, route: .media, completion: completion)
    }

    @discardableResult
    func receiveImage(_ descriptor: ChatEncryptedAttachmentDescriptor, allowsConsent: Bool = true, completion: @escaping (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        receive(descriptor, route: allowsConsent ? .image : .automaticImage, completion: completion)
    }

    @discardableResult
    func receiveAutomaticFile(_ descriptor: ChatEncryptedAttachmentDescriptor, completion: @escaping (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        receive(descriptor, route: .automaticFile, completion: completion)
    }

    @discardableResult
    func receiveCachedImage(_ descriptor: ChatEncryptedAttachmentDescriptor, completion: @escaping (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        receive(descriptor, route: .cacheOnly, completion: completion)
    }

    @discardableResult
    func receiveAutomaticPlainFile(_ descriptor: ChatEncryptedAttachmentDescriptor, completion: @escaping (Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        receivePlain(descriptor, cacheOnly: false, completion: completion)
    }

    @discardableResult
    func receiveCachedPlainFile(_ descriptor: ChatEncryptedAttachmentDescriptor, completion: @escaping (Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        receivePlain(descriptor, cacheOnly: true, completion: completion)
    }

    private func plainIdentity(_ descriptor: ChatEncryptedAttachmentDescriptor) -> String {
        ChatEncryptedAttachmentDescriptor.sha256(ChatEncryptedAttachmentDescriptor.framed([
            Data("xabber-plain-file-v1".utf8), Data(descriptor.owner.utf8), Data((descriptor.sourceURL?.absoluteString ?? "").utf8),
            Data(descriptor.referenceIdentity.utf8), Data(String(descriptor.originalSize ?? -1).utf8)
        ]))
    }
    private func plainPaths(_ descriptor: ChatEncryptedAttachmentDescriptor) -> (file: URL, record: URL) {
        let id = plainIdentity(descriptor)
        let suffix = descriptor.fileExtension == "json" ? ".payload.json" : "." + descriptor.fileExtension
        return (cacheDirectory.appendingPathComponent(id + suffix), cacheDirectory.appendingPathComponent(id + ".json"))
    }
    private func receivePlain(_ descriptor: ChatEncryptedAttachmentDescriptor, cacheOnly: Bool, completion: @escaping (Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        let subscriber = UUID()
        let identity = WorkIdentity(cacheKey: plainIdentity(descriptor), route: cacheOnly ? .cacheOnly : .automaticFile)
        let token = ChatEncryptedAttachmentToken { [weak self] in
            self?.queue.async { [weak self] in self?.cancelPlain(identity: identity, subscriber: subscriber) }
        }
        let delivery = PlainDelivery(token: token, completion: completion)
        queue.async { [weak self] in
            guard let self, !token.isCancelled else { return }
            if self === Self.shared && PasscodeWipeCoordinator.shared.isPending { return }
            guard descriptor.state == .plaintext, let url = descriptor.sourceURL, let size = descriptor.originalSize,
                  size >= 0, size <= self.maximumCiphertextBytes, !descriptor.owner.isEmpty,
                  !descriptor.referenceIdentity.isEmpty else {
                self.deliverPlain(.failure(.invalidMetadata), to: delivery); return
            }
            if let existing = self.plainWorkByIdentity[identity] { existing.subscribers[subscriber] = delivery; return }
            let work = PlainWork(descriptor: descriptor, identity: identity, subscriber: subscriber, delivery: delivery)
            self.plainWorkByIdentity[identity] = work
            if self === Self.shared || self.cachePreferences != nil { self.pruneCache() }
            guard self.cacheEnabled else { self.finishPlain(work, result: .failure(.downloadFailed)); return }
            if let cached = self.readPlainCache(descriptor) { self.finishPlain(work, result: .success(cached)); return }
            if cacheOnly { self.finishPlain(work, result: .failure(.downloadFailed)); return }
            work.resolution = Task { [weak self, weak work] in
                guard let self, let work else { return }
                let resolved = try? await self.resolveAutomaticFileURL(url, descriptor.owner)
                guard !Task.isCancelled else { return }
                self.queue.async {
                    guard self.plainWorkByIdentity[identity] === work, work.hasActiveSubscribers else { return }
                    work.resolution = nil
                    guard let resolved else { self.finishPlain(work, result: .failure(.downloadFailed)); return }
                    self.transferPlain(work, url: resolved, maximumBytes: size)
                }
            }
        }
        return token
    }
    private func transferPlain(_ work: PlainWork, url: URL, maximumBytes: Int) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        let transfer = ChatBoundedAttachmentTransfer(maximumBytes: maximumBytes, restrictsRedirects: true) { [weak self, weak work] result in
            guard let self, let work else { return }
            self.queue.async {
                guard self.plainWorkByIdentity[work.identity] === work, work.hasActiveSubscribers else { return }
                switch result {
                case .failure(let error): self.finishPlain(work, result: .failure(error))
                case .success(let data):
                    guard data.count == maximumBytes else { self.finishPlain(work, result: .failure(.plaintextSizeMismatch)); return }
                    do {
                        guard self.cacheEnabled else { self.finishPlain(work, result: .failure(.downloadFailed)); return }
                        let file = try self.writePlainCache(data, descriptor: work.descriptor)
                        if self === Self.shared { self.pruneCache(force: true, excluding: work.identity.cacheKey) }
                        self.finishPlain(work, result: .success(file))
                    } catch { self.finishPlain(work, result: .failure(.cacheFailure)) }
                }
            }
        }
        work.task = session.dataTask(with: request)
        work.task?.delegate = transfer
        work.task?.resume()
    }
    private func readPlainCache(_ descriptor: ChatEncryptedAttachmentDescriptor) -> DataStoragePlainCachedFile? {
        let paths = plainPaths(descriptor), id = plainIdentity(descriptor)
        do {
            let record = try JSONDecoder().decode(PlainCacheRecord.self, from: Data(contentsOf: paths.record))
            let attributes = try FileManager.default.attributesOfItem(atPath: paths.file.path)
            guard record.version == 1, record.identity == id, record.bytes == descriptor.originalSize,
                  (attributes[.size] as? NSNumber)?.intValue == record.bytes else { throw ChatEncryptedAttachmentReceiveError.cacheFailure }
            let data = try Data(contentsOf: paths.file, options: .mappedIfSafe)
            guard ChatEncryptedAttachmentDescriptor.sha256(data) == record.sha256 else { throw ChatEncryptedAttachmentReceiveError.cacheFailure }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: paths.record.path)
            return DataStoragePlainCachedFile(fileURL: paths.file, byteCount: record.bytes)
        } catch {
            try? FileManager.default.removeItem(at: paths.file)
            try? FileManager.default.removeItem(at: paths.record)
            return nil
        }
    }
    private func writePlainCache(_ data: Data, descriptor: ChatEncryptedAttachmentDescriptor) throws -> DataStoragePlainCachedFile {
        let paths = plainPaths(descriptor)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var directory = cacheDirectory; var values = URLResourceValues(); values.isExcludedFromBackup = true; try directory.setResourceValues(values)
        let record = PlainCacheRecord(version: 1, identity: plainIdentity(descriptor), bytes: data.count, sha256: ChatEncryptedAttachmentDescriptor.sha256(data), mediaKind: descriptor.mediaKind)
        do {
            try data.write(to: paths.file, options: .atomic)
            try JSONEncoder().encode(record).write(to: paths.record, options: .atomic)
            for url in [paths.file, paths.record] { try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path) }
            return DataStoragePlainCachedFile(fileURL: paths.file, byteCount: data.count)
        } catch {
            try? FileManager.default.removeItem(at: paths.file); try? FileManager.default.removeItem(at: paths.record)
            throw error
        }
    }
    private func cancelPlain(identity: WorkIdentity, subscriber: UUID) {
        guard let work = plainWorkByIdentity[identity] else { return }
        work.subscribers.removeValue(forKey: subscriber)
        if !work.hasActiveSubscribers { work.resolution?.cancel(); work.task?.cancel(); plainWorkByIdentity.removeValue(forKey: identity) }
    }
    private func deliverPlain(_ result: Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>, to delivery: PlainDelivery) {
        DispatchQueue.main.async { guard !delivery.token.isCancelled else { return }; delivery.completion(result) }
    }
    private func finishPlain(_ work: PlainWork, result: Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>) {
        guard plainWorkByIdentity[work.identity] === work else { return }
        plainWorkByIdentity.removeValue(forKey: work.identity)
        let delivered: Result<DataStoragePlainCachedFile, ChatEncryptedAttachmentReceiveError>
        if work.identity.route == .cacheOnly, case .success(let file) = result { delivered = .success(file.leased()) }
        else { delivered = result }
        work.subscribers.values.forEach { deliverPlain(delivered, to: $0) }
    }

    private func receive(_ descriptor: ChatEncryptedAttachmentDescriptor, route: Route, completion: @escaping (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void) -> ChatEncryptedAttachmentReceiveTask {
        let subscriber = UUID()
        let identity = WorkIdentity(cacheKey: descriptor.cacheIdentity, route: route)
        let token = ChatEncryptedAttachmentToken { [weak self] in self?.queue.async { [weak self] in self?.cancel(identity: identity, subscriber: subscriber) } }
        let delivery = Delivery(token: token, completion: completion)
        queue.async { [weak self] in
            guard let self, !token.isCancelled else { return }
            if self === Self.shared && PasscodeWipeCoordinator.shared.isPending { return }
            guard descriptor.state == .encrypted, let url = descriptor.sourceURL, let size = descriptor.originalSize else { return self.deliver(.failure(.invalidMetadata), to: delivery) }
            guard size <= self.maximumCiphertextBytes - 16 else { return self.deliver(.failure(.tooLarge), to: delivery) }
            if let existing = self.workByIdentity[identity] { existing.subscribers[subscriber] = delivery; return }
            let work = Work(descriptor: descriptor, identity: identity, subscriber: subscriber, delivery: delivery)
            self.workByIdentity[identity] = work
            if self === Self.shared || self.cachePreferences != nil { self.pruneCache() }
            if self.cacheEnabled, let file = self.readCache(descriptor) { self.finish(work, result: .success(file)); return }
            if !self.cacheEnabled && route == .automaticFile { self.finish(work, result: .failure(.downloadFailed)); return }
            if route == .cacheOnly { self.finish(work, result: .failure(.downloadFailed)); return }
            work.resolution = Task { [weak self, weak work] in
                guard let self, let work else { return }
                let restrictsRedirects = route != .media || PrivacyProxyMediaRouter.shared.restrictsRedirects(owner: descriptor.owner)
                let resolve: (URL, String) async throws -> URL
                switch route {
                case .media: resolve = self.resolveMediaURL
                case .image: resolve = self.resolveImageURL
                case .automaticImage: resolve = self.resolveAutomaticImageURL
                case .automaticFile: resolve = self.resolveAutomaticFileURL
                case .cacheOnly: return
                }
                let resolved = try? await resolve(url, descriptor.owner)
                guard !Task.isCancelled else { return }
                self.queue.async {
                    guard self.workByIdentity[identity] === work, work.hasActiveSubscribers else { return }
                    work.resolution = nil
                    guard let resolved else { self.finish(work, result: .failure(.downloadFailed)); return }
                    self.transfer(work, url: resolved, restrictsRedirects: restrictsRedirects || url != resolved)
                }
            }
        }
        return token
    }

    private func transfer(_ work: Work, url: URL, restrictsRedirects: Bool) {
        let descriptor = work.descriptor
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        let transfer = ChatBoundedAttachmentTransfer(
            maximumBytes: self.maximumCiphertextBytes,
            restrictsRedirects: restrictsRedirects
        ) { [weak self, weak work] result in
            guard let self, let work else { return }
            self.queue.async {
                guard self.workByIdentity[work.identity] === work else { return }
                guard work.hasActiveSubscribers else { self.workByIdentity.removeValue(forKey: work.identity); return }
                let data: Data
                switch result {
                case .success(let value): data = value
                case .failure(let error): self.finish(work, result: .failure(error)); return
                }
                do {
                    let plaintext = try self.authenticate(data, descriptor: descriptor)
                    guard work.hasActiveSubscribers else { self.workByIdentity.removeValue(forKey: work.identity); return }
                    let persistent = self.cacheEnabled
                    let file = try persistent ? self.writeCache(plaintext, descriptor: descriptor) : self.writeTransient(plaintext, descriptor: descriptor)
                    if persistent && (self === Self.shared || self.cachePreferences != nil) { self.pruneCache(force: true, excluding: descriptor.cacheIdentity) }
                    guard work.hasActiveSubscribers else {
                        if persistent { self.removeCache(descriptor) } else { try? FileManager.default.removeItem(at: file.fileURL) }
                        self.workByIdentity.removeValue(forKey: work.identity); return
                    }
                    self.finish(work, result: .success(file))
                } catch let error as ChatEncryptedAttachmentReceiveError { self.finish(work, result: .failure(error)) }
                catch { self.finish(work, result: .failure(.cacheFailure)) }
            }
        }
        work.task = self.session.dataTask(with: request)
        work.task?.delegate = transfer
        work.task?.resume()
    }

    private func authenticate(_ ciphertext: Data, descriptor: ChatEncryptedAttachmentDescriptor) throws -> Data {
        guard let key = descriptor.key, let iv = descriptor.iv, let originalSize = descriptor.originalSize else { throw ChatEncryptedAttachmentReceiveError.invalidMetadata }
        if let expectedHash = descriptor.ciphertextHash {
            guard Data(CryptoKit.SHA256.hash(data: ciphertext)) == expectedHash else { throw ChatEncryptedAttachmentReceiveError.ciphertextHashMismatch }
        }
        let plaintext: Data
        do { guard ciphertext.count >= 16, let value = try Data.decrypt(ciphertext, key: Array(key), iv: Array(iv)) else { throw ChatEncryptedAttachmentReceiveError.authenticationFailed }; plaintext = value }
        catch { throw ChatEncryptedAttachmentReceiveError.authenticationFailed }
        guard plaintext.count == originalSize else { throw ChatEncryptedAttachmentReceiveError.plaintextSizeMismatch }
        return plaintext
    }
    private func cancel(identity: WorkIdentity, subscriber: UUID) {
        guard let work = workByIdentity[identity] else { return }
        work.subscribers.removeValue(forKey: subscriber)
        if !work.hasActiveSubscribers {
            work.resolution?.cancel()
            work.task?.cancel()
            workByIdentity.removeValue(forKey: identity)
        }
    }
    private func deliver(_ result: Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>, to delivery: Delivery) {
        DispatchQueue.main.async { guard !delivery.token.isCancelled else { return }; delivery.completion(result) }
    }
    private func finish(_ work: Work, result: Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) {
        guard workByIdentity[work.identity] === work else { return }
        workByIdentity.removeValue(forKey: work.identity)
        let delivered: Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>
        if work.identity.route != .automaticFile, case .success(let file) = result { delivered = .success(file.leased()) }
        else { delivered = result }
        work.subscribers.values.forEach { deliver(delivered, to: $0) }
    }
    private func paths(_ descriptor: ChatEncryptedAttachmentDescriptor) -> (file: URL, record: URL) {
        let suffix = descriptor.fileExtension == "json" ? ".payload.json" : "." + descriptor.fileExtension
        return (cacheDirectory.appendingPathComponent(descriptor.cacheIdentity + suffix), cacheDirectory.appendingPathComponent(descriptor.cacheIdentity + ".json"))
    }
    private func cacheAuthentication(_ descriptor: ChatEncryptedAttachmentDescriptor, bytes: Int, digest: String) -> Data {
        let material = ChatEncryptedAttachmentDescriptor.framed([Data("xabber-authenticated-file-cache-v1".utf8), Data(descriptor.cacheIdentity.utf8), Data(String(bytes).utf8), Data(digest.utf8)])
        let key = CryptoKit.HKDF<CryptoKit.SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: descriptor.key!), salt: Data(), info: Data("xabber-authenticated-file-cache-key-v1".utf8), outputByteCount: 32)
        return Data(CryptoKit.HMAC<CryptoKit.SHA256>.authenticationCode(for: material, using: key))
    }
    private func readCache(_ descriptor: ChatEncryptedAttachmentDescriptor) -> ChatAuthenticatedAttachmentFile? {
        let path = paths(descriptor)
        guard FileManager.default.fileExists(atPath: path.file.path) || FileManager.default.fileExists(atPath: path.record.path) else { return nil }
        do {
            let record = try JSONDecoder().decode(CacheRecord.self, from: Data(contentsOf: path.record))
            let attributes = try FileManager.default.attributesOfItem(atPath: path.file.path)
            guard record.version == 1, record.identity == descriptor.cacheIdentity, record.bytes == descriptor.originalSize, record.bytes <= maximumCiphertextBytes, (attributes[.size] as? NSNumber)?.intValue == record.bytes else { removeCache(descriptor); return nil }
            let plaintext = try Data(contentsOf: path.file, options: .mappedIfSafe)
            let digest = ChatEncryptedAttachmentDescriptor.sha256(plaintext)
            guard digest == record.plaintextSHA256, let authentication = Data(base64Encoded: record.authentication), authentication == cacheAuthentication(descriptor, bytes: record.bytes, digest: digest) else { removeCache(descriptor); return nil }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.record.path)
            return ChatAuthenticatedAttachmentFile(fileURL: path.file, byteCount: record.bytes, plaintextSHA256: digest, cacheIdentity: descriptor.cacheIdentity)
        } catch { removeCache(descriptor); return nil }
    }
    private func writeTransient(_ plaintext: Data, descriptor: ChatEncryptedAttachmentDescriptor) throws -> ChatAuthenticatedAttachmentFile {
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var directory = temporaryDirectory; var values = URLResourceValues(); values.isExcludedFromBackup = true; try directory.setResourceValues(values)
        let file = temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(descriptor.fileExtension)
        try plaintext.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return ChatAuthenticatedAttachmentFile(fileURL: file, byteCount: plaintext.count, plaintextSHA256: ChatEncryptedAttachmentDescriptor.sha256(plaintext), cacheIdentity: descriptor.cacheIdentity)
    }
    private func writeCache(_ plaintext: Data, descriptor: ChatEncryptedAttachmentDescriptor) throws -> ChatAuthenticatedAttachmentFile {
        let path = paths(descriptor)
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var directory = cacheDirectory; var values = URLResourceValues(); values.isExcludedFromBackup = true; try directory.setResourceValues(values)
            let digest = ChatEncryptedAttachmentDescriptor.sha256(plaintext)
            let record = CacheRecord(version: 1, identity: descriptor.cacheIdentity, bytes: plaintext.count, plaintextSHA256: digest, authentication: cacheAuthentication(descriptor, bytes: plaintext.count, digest: digest).base64EncodedString(), mediaKind: descriptor.mediaKind)
            try plaintext.write(to: path.file, options: .atomic)
            try JSONEncoder().encode(record).write(to: path.record, options: .atomic)
            for url in [path.file, path.record] { try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path) }
            return ChatAuthenticatedAttachmentFile(fileURL: path.file, byteCount: plaintext.count, plaintextSHA256: digest, cacheIdentity: descriptor.cacheIdentity)
        } catch { removeCache(descriptor); throw ChatEncryptedAttachmentReceiveError.cacheFailure }
    }
    private func removeCache(_ descriptor: ChatEncryptedAttachmentDescriptor) { let path = paths(descriptor); try? FileManager.default.removeItem(at: path.file); try? FileManager.default.removeItem(at: path.record) }
}
