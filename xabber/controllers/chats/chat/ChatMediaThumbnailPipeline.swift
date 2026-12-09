import Foundation
import Kingfisher
import UIKit

enum ChatThumbnailTraitStyle: String, Hashable {
    case unspecified
    case light
    case dark

    init(_ style: UIUserInterfaceStyle) {
        switch style {
        case .light:
            self = .light
        case .dark:
            self = .dark
        default:
            self = .unspecified
        }
    }
}

struct ChatStickerImageProfile: Hashable {
    static let gridSize: CGFloat = 128
    static let packCoverSize: CGFloat = 36

    let scale: Double
    let traitStyle: ChatThumbnailTraitStyle

    init(scale: Double, traitStyle: ChatThumbnailTraitStyle) {
        self.scale = scale
        self.traitStyle = traitStyle
    }

    @MainActor
    init(view: UIView) {
        self.init(
            scale: Double(view.window?.screen.scale ?? UIScreen.main.scale),
            traitStyle: ChatThumbnailTraitStyle(view.traitCollection.userInterfaceStyle)
        )
    }

    func request(url: URL, owner: String, size: CGFloat) -> ChatThumbnailRequest {
        ChatThumbnailRequest(
            url: url,
            displaySize: ChatCollectionPrefetchSize(width: Double(size), height: Double(size)),
            scale: scale,
            traitStyle: traitStyle,
            owner: owner,
            isSticker: true
        )
    }
}

struct ChatThumbnailRequest: Hashable {
    let url: URL
    let displaySize: ChatCollectionPrefetchSize
    let scale: Double
    let traitStyle: ChatThumbnailTraitStyle
    let encryptedAttachment: ChatEncryptedAttachmentDescriptor?
    let owner: String
    let allowsImageConsent: Bool
    let isSticker: Bool
    let cacheOnly: Bool

    init(
        url: URL,
        displaySize: ChatCollectionPrefetchSize,
        scale: Double,
        traitStyle: ChatThumbnailTraitStyle = .unspecified,
        encryptedAttachment: ChatEncryptedAttachmentDescriptor? = nil,
        owner: String = "",
        allowsImageConsent: Bool = true,
        isSticker: Bool = false,
        cacheOnly: Bool = false
    ) {
        self.url = url
        self.displaySize = ChatCollectionPrefetchSize(
            width: max(1, displaySize.width),
            height: max(1, displaySize.height)
        )
        self.scale = max(1, scale)
        self.traitStyle = traitStyle
        self.encryptedAttachment = encryptedAttachment
        self.owner = owner
        self.allowsImageConsent = allowsImageConsent
        self.isSticker = isSticker
        self.cacheOnly = cacheOnly
    }

    var pixelSize: ChatCollectionPrefetchSize {
        displaySize.scaled(by: scale)
    }

    var processorIdentifier: String {
        [
            "com.xabber.chat.thumbnail.downsample",
            displaySize.cacheComponent,
            "scale-\(scale.chatThumbnailCacheComponent)",
            "style-\(traitStyle.rawValue)"
        ].joined(separator: ":")
    }

    var cacheKey: String {
        let resource: String
        if let descriptor = encryptedAttachment, descriptor.requiresAuthentication {
            resource = "\(descriptor.state):\(descriptor.cacheIdentity)"
        } else if isSticker {
            resource = "sticker:\(owner.utf8.count):\(owner):\(url.absoluteString)"
        } else {
            resource = url.absoluteString
        }
        return "\(resource)#chat-thumbnail:\(pixelSize.cacheComponent)@\(scale.chatThumbnailCacheComponent):\(traitStyle.rawValue)"
    }

    func accepts(pixelSize result: ChatCollectionPrefetchSize) -> Bool {
        let requestedMaximum = max(pixelSize.width, pixelSize.height)
        let resultMaximum = max(result.width, result.height)
        return resultMaximum <= requestedMaximum + 1
    }
}

private extension Double {
    var chatThumbnailCacheComponent: String {
        rounded() == self ? "\(Int(self))" : String(format: "%.2f", self)
    }
}

struct ChatThumbnailConsumer: Hashable {
    enum Role: Hashable {
        case prefetch
        case visible(UUID)
    }

    let identity: ChatCollectionPrefetchIdentity
    let role: Role
}

struct ChatThumbnailImage {
    let image: UIImage
    let pixelSize: ChatCollectionPrefetchSize
}

struct ChatThumbnailDelivery {
    enum Source: Equatable {
        case loader
        case processedMemoryCache
    }

    let image: UIImage
    let pixelSize: ChatCollectionPrefetchSize
    let source: Source
}

enum ChatThumbnailPipelineError: Error, Equatable {
    case loadFailed
    case authenticationFailed
    case oversizedResult
    case queueOverflow
}

protocol ChatThumbnailLoadTask: AnyObject {
    func cancel()
}

protocol ChatThumbnailLoading: AnyObject {
    func load(
        _ request: ChatThumbnailRequest,
        completion: @escaping (Result<ChatThumbnailImage, ChatThumbnailPipelineError>) -> Void
    ) -> ChatThumbnailLoadTask
}

protocol ChatThumbnailCaching: AnyObject {
    func image(for request: ChatThumbnailRequest) -> ChatThumbnailImage?
    func store(_ image: ChatThumbnailImage, for request: ChatThumbnailRequest)
    func removeAll()
}

protocol ChatThumbnailSubscription: AnyObject {
    func cancel()
}

protocol ChatThumbnailServing: AnyObject {
    @discardableResult
    func acquire(
        _ request: ChatThumbnailRequest,
        consumer: ChatThumbnailConsumer,
        completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
    ) -> ChatThumbnailSubscription
}

struct ChatThumbnailPipelineMetrics {
    let underlyingLoadCount: Int
    let processedMemoryCacheHitCount: Int
    let deduplicatedAcquireCount: Int
    let rejectedOversizedResultCount: Int
    let droppedQueuedWorkCount: Int
    let activeWorkCount: Int
    let queuedWorkCount: Int
    let peakConcurrentWorkCount: Int
}

final class ChatMediaThumbnailPipeline: ChatThumbnailServing {
    static let shared = ChatMediaThumbnailPipeline(
        loader: KingfisherChatThumbnailLoader(),
        cache: ChatThumbnailMemoryCache(
            countLimit: ChatPerformanceResourceBudgets.thumbnailCount,
            totalCostLimit: ChatPerformanceResourceBudgets.thumbnailMemoryBytes
        ),
        maxConcurrentWork: ChatPerformanceResourceBudgets.thumbnailConcurrentWork,
        maxQueuedWork: ChatPerformanceResourceBudgets.thumbnailQueuedWork
    )

    private struct ConsumerEntry {
        let consumer: ChatThumbnailConsumer
        let completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
    }

    private enum WorkState: Equatable {
        case queued
        case running
    }

    private final class Work {
        let request: ChatThumbnailRequest
        var state: WorkState = .queued
        var consumers: [UUID: ConsumerEntry]
        var task: ChatThumbnailLoadTask?

        init(request: ChatThumbnailRequest, subscriptionID: UUID, entry: ConsumerEntry) {
            self.request = request
            self.consumers = [subscriptionID: entry]
        }
    }

    private let loader: ChatThumbnailLoading
    private let cache: ChatThumbnailCaching
    private let maxConcurrentWork: Int
    private let maxQueuedWork: Int
    private let lock = NSRecursiveLock()
    private var workByRequest: [ChatThumbnailRequest: Work] = [:]
    private var queuedRequests: [ChatThumbnailRequest] = []
    private var activeWorkCount = 0
    private var underlyingLoadCount = 0
    private var processedMemoryCacheHitCount = 0
    private var deduplicatedAcquireCount = 0
    private var rejectedOversizedResultCount = 0
    private var droppedQueuedWorkCount = 0
    private var peakConcurrentWorkCount = 0

    init(
        loader: ChatThumbnailLoading,
        cache: ChatThumbnailCaching,
        maxConcurrentWork: Int,
        maxQueuedWork: Int = ChatPerformanceResourceBudgets.thumbnailQueuedWork
    ) {
        self.loader = loader
        self.cache = cache
        self.maxConcurrentWork = max(1, maxConcurrentWork)
        self.maxQueuedWork = max(0, maxQueuedWork)
    }

    var metrics: ChatThumbnailPipelineMetrics {
        lock.lock()
        defer { lock.unlock() }
        return ChatThumbnailPipelineMetrics(
            underlyingLoadCount: underlyingLoadCount,
            processedMemoryCacheHitCount: processedMemoryCacheHitCount,
            deduplicatedAcquireCount: deduplicatedAcquireCount,
            rejectedOversizedResultCount: rejectedOversizedResultCount,
            droppedQueuedWorkCount: droppedQueuedWorkCount,
            activeWorkCount: activeWorkCount,
            queuedWorkCount: queuedRequests.count,
            peakConcurrentWorkCount: peakConcurrentWorkCount
        )
    }

    @discardableResult
    func acquire(
        _ request: ChatThumbnailRequest,
        consumer: ChatThumbnailConsumer,
        completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
    ) -> ChatThumbnailSubscription {
        lock.lock()
        defer { lock.unlock() }

        if let cached = cache.image(for: request), request.accepts(pixelSize: cached.pixelSize) {
            processedMemoryCacheHitCount += 1
            completion?(.success(ChatThumbnailDelivery(
                image: cached.image,
                pixelSize: cached.pixelSize,
                source: .processedMemoryCache
            )))
            return ChatThumbnailSubscriptionToken(cancel: {})
        }

        let subscriptionID = UUID()
        let entry = ConsumerEntry(consumer: consumer, completion: completion)
        if let work = workByRequest[request] {
            work.consumers[subscriptionID] = entry
            deduplicatedAcquireCount += 1
            if consumer.role.isVisible, work.state == .queued {
                queuedRequests.removeAll { $0 == request }
                queuedRequests.insert(request, at: 0)
            }
            return subscription(for: request, id: subscriptionID)
        }

        if consumer.role.isVisible, activeWorkCount >= maxConcurrentWork {
            let evictedQueuedPrefetch = queuedRequests.count >= maxQueuedWork &&
                evictOneQueuedPrefetchLocked()
            if !evictedQueuedPrefetch {
                _ = preemptOneRunningPrefetchLocked()
            }
        }

        if activeWorkCount >= maxConcurrentWork, queuedRequests.count >= maxQueuedWork {
            if consumer.role.isVisible, evictOneQueuedPrefetchLocked() {
                // The visible request takes the released bounded queue slot.
            } else {
                droppedQueuedWorkCount += 1
                completion?(.failure(.queueOverflow))
                return ChatThumbnailSubscriptionToken(cancel: {})
            }
        }

        let work = Work(request: request, subscriptionID: subscriptionID, entry: entry)
        workByRequest[request] = work
        if consumer.role.isVisible {
            queuedRequests.insert(request, at: 0)
        } else {
            queuedRequests.append(request)
        }
        drainQueueLocked()
        return subscription(for: request, id: subscriptionID)
    }

    func handleMemoryWarning() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()

        let prefetchSubscriptions = workByRequest.flatMap { request, work in
            work.consumers.compactMap { id, entry in
                entry.consumer.role == .prefetch ? (request, id) : nil
            }
        }
        prefetchSubscriptions.forEach { request, id in
            cancelLocked(request: request, subscriptionID: id)
        }
    }

    private func subscription(for request: ChatThumbnailRequest, id: UUID) -> ChatThumbnailSubscription {
        ChatThumbnailSubscriptionToken { [weak self] in
            self?.cancel(request: request, subscriptionID: id)
        }
    }

    private func cancel(request: ChatThumbnailRequest, subscriptionID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        cancelLocked(request: request, subscriptionID: subscriptionID)
    }

    private func cancelLocked(request: ChatThumbnailRequest, subscriptionID: UUID) {
        guard let work = workByRequest[request],
              work.consumers.removeValue(forKey: subscriptionID) != nil,
              work.consumers.isEmpty else {
            return
        }

        workByRequest.removeValue(forKey: request)
        switch work.state {
        case .queued:
            queuedRequests.removeAll { $0 == request }
        case .running:
            activeWorkCount = max(0, activeWorkCount - 1)
            work.task?.cancel()
        }
        drainQueueLocked()
    }

    private func drainQueueLocked() {
        while activeWorkCount < maxConcurrentWork, queuedRequests.isNotEmpty {
            let request = queuedRequests.removeFirst()
            guard let work = workByRequest[request], work.state == .queued else {
                continue
            }
            work.state = .running
            activeWorkCount += 1
            underlyingLoadCount += 1
            peakConcurrentWorkCount = max(peakConcurrentWorkCount, activeWorkCount)
            let task = loader.load(request) { [weak self, weak work] result in
                self?.finish(request: request, work: work, result: result)
            }
            if workByRequest[request] === work {
                work.task = task
            }
        }
    }

    private func evictOneQueuedPrefetchLocked() -> Bool {
        guard let queueIndex = queuedRequests.lastIndex(where: { request in
            guard let work = workByRequest[request] else { return false }
            return work.consumers.values.allSatisfy { !$0.consumer.role.isVisible }
        }) else {
            return false
        }
        let request = queuedRequests.remove(at: queueIndex)
        guard let work = workByRequest.removeValue(forKey: request) else {
            return false
        }
        droppedQueuedWorkCount += 1
        work.consumers.values.compactMap(\.completion).forEach {
            $0(.failure(.queueOverflow))
        }
        return true
    }

    private func preemptOneRunningPrefetchLocked() -> Bool {
        guard let (request, work) = workByRequest.first(where: { _, work in
            work.state == .running &&
                work.consumers.values.allSatisfy { !$0.consumer.role.isVisible }
        }) else {
            return false
        }

        workByRequest.removeValue(forKey: request)
        activeWorkCount = max(0, activeWorkCount - 1)
        droppedQueuedWorkCount += 1
        work.task?.cancel()
        work.consumers.values.compactMap(\.completion).forEach {
            $0(.failure(.queueOverflow))
        }
        return true
    }

    private func finish(
        request: ChatThumbnailRequest,
        work: Work?,
        result: Result<ChatThumbnailImage, ChatThumbnailPipelineError>
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let work, workByRequest[request] === work, work.state == .running else {
            return
        }

        workByRequest.removeValue(forKey: request)
        activeWorkCount = max(0, activeWorkCount - 1)
        let callbacks = work.consumers.values.compactMap(\.completion)
        let deliveryResult: Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>
        switch result {
        case .success(let image):
            guard request.accepts(pixelSize: image.pixelSize) else {
                rejectedOversizedResultCount += 1
                deliveryResult = .failure(.oversizedResult)
                callbacks.forEach { $0(deliveryResult) }
                drainQueueLocked()
                return
            }
            cache.store(image, for: request)
            deliveryResult = .success(ChatThumbnailDelivery(
                image: image.image,
                pixelSize: image.pixelSize,
                source: .loader
            ))
        case .failure(let error):
            deliveryResult = .failure(error)
        }
        callbacks.forEach { $0(deliveryResult) }
        drainQueueLocked()
    }
}

private extension ChatThumbnailConsumer.Role {
    var isVisible: Bool {
        if case .visible = self {
            return true
        }
        return false
    }
}

private final class ChatThumbnailSubscriptionToken: ChatThumbnailSubscription {
    private let lock = NSLock()
    private var cancellation: (() -> Void)?

    init(cancel: @escaping () -> Void) {
        cancellation = cancel
    }

    func cancel() {
        lock.lock()
        let cancellation = cancellation
        self.cancellation = nil
        lock.unlock()
        cancellation?()
    }

    deinit {
        cancel()
    }
}

private final class ChatThumbnailMemoryCache: ChatThumbnailCaching {
    private final class Box {
        let value: ChatThumbnailImage

        init(_ value: ChatThumbnailImage) {
            self.value = value
        }
    }

    private let cache = NSCache<NSString, Box>()

    init(
        countLimit: Int = ChatPerformanceResourceBudgets.thumbnailCount,
        totalCostLimit: Int = ChatPerformanceResourceBudgets.thumbnailMemoryBytes
    ) {
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func image(for request: ChatThumbnailRequest) -> ChatThumbnailImage? {
        cache.object(forKey: request.cacheKey as NSString)?.value
    }

    func store(_ image: ChatThumbnailImage, for request: ChatThumbnailRequest) {
        let cost = max(1, Int(image.pixelSize.width * image.pixelSize.height * 4))
        cache.setObject(Box(image), forKey: request.cacheKey as NSString, cost: cost)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

private struct ChatThumbnailDownsamplingProcessor: ImageProcessor {
    let request: ChatThumbnailRequest

    var identifier: String {
        request.processorIdentifier
    }

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        DownsamplingImageProcessor(size: request.displaySize.cgSize).process(item: item, options: options)
    }
}

final class KingfisherChatThumbnailLoadTask: ChatThumbnailLoadTask {
    private let lock = NSLock()
    private var task: DownloadTask?
    private var attachmentTask: ChatEncryptedAttachmentReceiveTask?
    private var resolution: Task<Void, Never>?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func update(_ task: DownloadTask?) {
        lock.lock()
        if cancelled {
            lock.unlock()
            task?.cancel()
            return
        }
        self.task = task
        lock.unlock()
    }

    func updateAttachmentTask(_ task: ChatEncryptedAttachmentReceiveTask) {
        lock.lock()
        if cancelled {
            lock.unlock()
            task.cancel()
            return
        }
        attachmentTask = task
        lock.unlock()
    }

    func updateResolution(_ task: Task<Void, Never>) {
        lock.lock()
        let shouldCancel = cancelled
        if !shouldCancel { resolution = task }
        lock.unlock()
        if shouldCancel { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = task
        let attachmentTask = attachmentTask
        self.task = nil
        self.attachmentTask = nil
        let resolution = resolution
        self.resolution = nil
        lock.unlock()
        resolution?.cancel()
        task?.cancel()
        attachmentTask?.cancel()
    }
}

final class KingfisherChatThumbnailLoader: ChatThumbnailLoading {
    private static let memoryExpiration: StorageExpiration = .seconds(20 * 60)
    private let attachmentReceiver: ChatEncryptedAttachmentReceiver

    init(attachmentReceiver: ChatEncryptedAttachmentReceiver = .shared) {
        self.attachmentReceiver = attachmentReceiver
    }

    func load(
        _ request: ChatThumbnailRequest,
        completion: @escaping (Result<ChatThumbnailImage, ChatThumbnailPipelineError>) -> Void
    ) -> ChatThumbnailLoadTask {
        let token = KingfisherChatThumbnailLoadTask()
        if let descriptor = request.encryptedAttachment, descriptor.requiresAuthentication {
            guard descriptor.sourceURL == request.url else {
                completion(.failure(.authenticationFailed))
                return token
            }
            let completionHandler: (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void = { [weak self] result in
                guard let self, !token.isCancelled else { return }
                switch result {
                case .success(let file):
                    self.decode(
                        .provider(Kingfisher.LocalFileImageDataProvider(fileURL: file.fileURL, cacheKey: request.cacheKey)),
                        request: request,
                        token: token,
                        completion: { result in
                            withExtendedLifetime(file) { completion(result) }
                        }
                    )
                case .failure(.downloadFailed):
                    completion(.failure(.loadFailed))
                case .failure:
                    completion(.failure(.authenticationFailed))
                }
            }
            let task = request.cacheOnly
                ? attachmentReceiver.receiveCachedImage(descriptor, completion: completionHandler)
                : attachmentReceiver.receiveImage(descriptor, allowsConsent: request.allowsImageConsent, completion: completionHandler)
            token.updateAttachmentTask(task)
            return token
        }
        let source: Kingfisher.Source
        if request.url.scheme?.lowercased() == "data" {
            guard let data = MessageMediaThumbnailDataURLPolicy.decodedData(
                from: request.url
            ) else {
                completion(.failure(.loadFailed))
                return token
            }
            source = .provider(
                Kingfisher.RawImageDataProvider(
                    data: data,
                    cacheKey: request.cacheKey
                )
            )
        } else if request.url.isFileURL {
            source = .provider(Kingfisher.LocalFileImageDataProvider(fileURL: request.url, cacheKey: request.cacheKey))
        } else {
            source = .network(
                Kingfisher.ImageResource(
                    downloadURL: request.url,
                    cacheKey: request.cacheKey
                )
            )
        }
        decode(source, request: request, token: token, completion: completion)
        return token
    }

    private func decode(
        _ source: Kingfisher.Source,
        request: ChatThumbnailRequest,
        token: KingfisherChatThumbnailLoadTask,
        completion: @escaping (Result<ChatThumbnailImage, ChatThumbnailPipelineError>) -> Void
    ) {
        guard !token.isCancelled else { return }
        var options: KingfisherOptionsInfo = [
            .backgroundDecode,
            .callbackQueue(.mainCurrentOrAsync),
            .memoryCacheExpiration(Self.memoryExpiration),
            .processor(ChatThumbnailDownsamplingProcessor(request: request)),
            .scaleFactor(CGFloat(request.scale)),
            .waitForCache
        ]
        if DataStoragePreferences.shared.maximumBytes == 0 { options.append(.cacheMemoryOnly) }
        if case .network = source {
            if request.cacheOnly { options.append(.onlyFromCache) }
            let modifier = PrivacyProxyImageRequestModifier(
                owner: request.owner,
                allowsConsent: request.allowsImageConsent,
                isSticker: request.isSticker,
                onResolution: token.updateResolution,
                onDownloadTaskStarted: token.update
            )
            options += modifier.options
        }
        let task = KingfisherManager.shared.retrieveImage(
            with: source,
            options: options,
            downloadTaskUpdated: { if let task = $0 { token.update(task) } }
        ) { result in
            guard !token.isCancelled else { return }
            switch result {
            case .success(let value):
                let image = value.image
                let pixelSize: ChatCollectionPrefetchSize
                if let cgImage = image.cgImage {
                    pixelSize = ChatCollectionPrefetchSize(
                        width: Double(cgImage.width),
                        height: Double(cgImage.height)
                    )
                } else {
                    pixelSize = ChatCollectionPrefetchSize(
                        width: Double(image.size.width * image.scale),
                        height: Double(image.size.height * image.scale)
                    )
                }
                completion(.success(ChatThumbnailImage(image: image, pixelSize: pixelSize)))
            case .failure:
                completion(.failure(.loadFailed))
            }
        }
        if let task { token.update(task) }
    }
}

/// Resolves only when Kingfisher needs a network request, preserving its cache key.
final class PrivacyProxyImageRequestModifier: AsyncImageDownloadRequestModifier {
    private let owner: String
    private let allowsConsent: Bool
    private let isSticker: Bool
    private let onResolution: ((Task<Void, Never>) -> Void)?
    let onDownloadTaskStarted: ((DownloadTask?) -> Void)?

    init(
        owner: String,
        allowsConsent: Bool = true,
        isSticker: Bool = false,
        onResolution: ((Task<Void, Never>) -> Void)? = nil,
        onDownloadTaskStarted: ((DownloadTask?) -> Void)? = nil
    ) {
        self.owner = owner
        self.allowsConsent = allowsConsent
        self.isSticker = isSticker
        self.onResolution = onResolution
        self.onDownloadTaskStarted = onDownloadTaskStarted
    }

    var options: KingfisherOptionsInfo {
        [
            .requestModifier(self),
            .downloader(PrivacyProxyMediaRouter.protectedImageDownloader),
            .redirectHandler(AnyRedirectHandler { _, response, request, completion in
                guard let from = response.url, let to = request.url,
                      PrivacyProxyMediaRouter.allowsRedirect(from: from, to: to) else {
                    completion(nil)
                    return
                }
                completion(request)
            })
        ]
    }

    func modified(for request: URLRequest, reportModified: @escaping (URLRequest?) -> Void) {
        guard let url = request.url else { reportModified(nil); return }
        let resolution = Task { [owner, allowsConsent, isSticker] in
            do {
                let router = PrivacyProxyMediaRouter.shared
                let resolved: URL
                if isSticker {
                    resolved = try await router.resolveSticker(url, owner: owner)
                } else if allowsConsent {
                    resolved = try await router.resolveImage(url, owner: owner)
                } else {
                    resolved = try await router.resolveAutomaticImage(url, owner: owner)
                }
                try Task.checkCancellation()
                var routedRequest = request
                routedRequest.url = resolved
                routedRequest.httpShouldHandleCookies = false
                reportModified(routedRequest)
            } catch {
                reportModified(nil)
            }
        }
        onResolution?(resolution)
    }
}
