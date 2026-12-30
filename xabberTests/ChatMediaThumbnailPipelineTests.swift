import Kingfisher
import UIKit
import XCTest
@testable import xabber

final class ChatMediaThumbnailPipelineTests: XCTestCase {
    private func enableProxyForConsentTest(owner: String) -> () -> Void {
        let manager = SettingManager.shared
        let key = SettingManager.privacyProxyEnabledKey
        let previous = manager.getKeyBool(for: owner, scope: .security, key: key)
        manager.saveItem(for: owner, scope: .security, key: key, value: true)
        return {
            if let previous { manager.saveItem(for: owner, scope: .security, key: key, value: previous) }
            else { manager.removeItem(for: owner, scope: .security, key: key) }
        }
    }

    @MainActor
    func testStickerPackWarmupWritesThePickersImageToDiskCache() async throws {
        let owner = "owner@example.com"
        let profile = ChatStickerImageProfile(scale: 2, traitStyle: .dark)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("sticker.png")
        let manifest = URL(string: "https://cdn.example.com/pack.xml")!
        let imageSize = CGSize(width: 96, height: 96)
        let image = UIGraphicsImageRenderer(size: imageSize).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: imageSize))
        }
        try XCTUnwrap(image.pngData()).write(to: source)
        let sticker = ChatStickerEntry(
            packURL: manifest, id: "sticker", name: "Sticker", description: "",
            imageURL: source, filename: "sticker.png", mediaType: "image/png",
            width: 96, height: 96, emojis: []
        )
        let pack = ChatStickerPack(manifestURL: manifest, name: "Pack", version: 1, coverURL: nil, stickers: [sticker])
        let requests = [ChatStickerImageProfile.gridSize, ChatStickerImageProfile.packCoverSize].map {
            profile.request(url: source, owner: owner, size: $0)
        }
        let cache = ImageCache.default
        let paths = requests.map {
            cache.cachePath(forKey: $0.cacheKey, processorIdentifier: $0.processorIdentifier)
        }
        let preloader = ChatStickerPackImagePreloader()
        defer {
            preloader.cancel(manifestURL: manifest, owner: owner)
            for request in requests {
                cache.removeImage(forKey: request.cacheKey, processorIdentifier: request.processorIdentifier)
            }
        }

        preloader.preload(pack, owner: owner, profile: profile)

        let cached = expectation(for: NSPredicate { _, _ in
            paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
        }, evaluatedWith: nil)
        await fulfillment(of: [cached], timeout: 3)
        try FileManager.default.removeItem(at: source)
        for path in paths {
            XCTAssertNotNil(UIImage(data: try Data(contentsOf: URL(fileURLWithPath: path))))
        }
    }

    @MainActor
    func testStickerPackWarmupLoadsUniqueImagesAndCoverInOrder() async {
        let owner = "owner@example.com"
        let profile = ChatStickerImageProfile(scale: 3, traitStyle: .dark)
        let pack = stickerPack(named: "owls", filenames: ["first.webp", "first.webp", "second.webp", "third.webp"])
        let loader = FakeChatThumbnailLoader()
        let preloader = ChatStickerPackImagePreloader(loader: loader, maxConcurrentLoads: 2)
        let stickers = [pack.stickers[0], pack.stickers[2], pack.stickers[3]]
        let gridRequests = stickers.map {
            profile.request(url: $0.imageURL, owner: owner, size: ChatStickerImageProfile.gridSize)
        }
        let cover = profile.request(url: stickers[0].imageURL, owner: owner, size: ChatStickerImageProfile.packCoverSize)

        preloader.preload(pack, owner: owner, profile: profile)
        preloader.preload(pack, owner: owner, profile: profile)
        XCTAssertEqual(loader.startedRequests, Array(gridRequests.prefix(2)))

        let thirdLoad = expectation(description: "Failure releases a slot for the next sticker")
        loader.didStart = { _ in thirdLoad.fulfill() }
        loader.completeFirst(with: .failure(.loadFailed))
        await fulfillment(of: [thirdLoad], timeout: 2)
        XCTAssertEqual(loader.startedRequests, gridRequests)

        preloader.preload(pack, owner: owner, profile: profile)
        let coverLoad = expectation(description: "The first sticker also warms the fallback cover")
        loader.didStart = { _ in coverLoad.fulfill() }
        loader.completeFirst(with: .success(payload(pixelWidth: 256, pixelHeight: 256)))
        await fulfillment(of: [coverLoad], timeout: 2)
        XCTAssertEqual(loader.startedRequests, gridRequests + [cover])
        XCTAssertTrue(loader.startedRequests.allSatisfy(\.isSticker))
    }

    @MainActor
    func testNewStickerPackStartsWhileEarlierPackStillHasPendingImages() async {
        let owner = "owner@example.com"
        let profile = ChatStickerImageProfile(scale: 2, traitStyle: .light)
        let first = stickerPack(named: "first", filenames: ["one.webp", "two.webp", "three.webp", "four.webp"])
        let second = stickerPack(named: "second", filenames: ["other.webp"])
        let loader = FakeChatThumbnailLoader()
        let preloader = ChatStickerPackImagePreloader(loader: loader, maxConcurrentLoads: 1)

        preloader.preload(first, owner: owner, profile: profile)
        preloader.preload(second, owner: owner, profile: profile)
        for _ in 0..<2 {
            let next = expectation(description: "A completed request releases a slot")
            loader.didStart = { _ in next.fulfill() }
            loader.completeFirst(with: .failure(.loadFailed))
            await fulfillment(of: [next], timeout: 2)
        }

        XCTAssertEqual(loader.startedRequests.map(\.url),
                       [first.stickers[0].imageURL, first.stickers[1].imageURL, second.stickers[0].imageURL])
    }

    @MainActor
    func testStickerPackWarmupCancellationRespectsPackAndAccountBoundaries() async {
        let firstOwner = "first@example.com"
        let otherOwner = "other@example.com"
        let profile = ChatStickerImageProfile(scale: 2, traitStyle: .light)
        let pack = stickerPack(named: "first", filenames: ["one.webp", "two.webp"])
        let otherPack = stickerPack(named: "second", filenames: ["three.webp"])
        let loader = FakeChatThumbnailLoader()
        let preloader = ChatStickerPackImagePreloader(loader: loader, maxConcurrentLoads: 1)

        preloader.preload(pack, owner: firstOwner, profile: profile)
        preloader.preload(otherPack, owner: firstOwner, profile: profile)
        preloader.preload(pack, owner: otherOwner, profile: profile)

        preloader.cancel(manifestURL: pack.manifestURL, owner: firstOwner)
        XCTAssertEqual(loader.startedRequests.map(\.url), [pack.stickers[0].imageURL, otherPack.stickers[0].imageURL])
        preloader.cancel(owner: firstOwner)
        XCTAssertEqual(loader.startedRequests.map(\.owner), [firstOwner, firstOwner, otherOwner])
        XCTAssertEqual(loader.tasks.map(\.cancelCount), [1, 1, 0])

        let nextLoad = expectation(description: "The other account continues after its current image")
        loader.didStart = { _ in nextLoad.fulfill() }
        loader.completeFirst(with: .failure(.loadFailed))
        loader.completeFirst(with: .failure(.loadFailed))
        loader.completeFirst(with: .failure(.loadFailed))
        await fulfillment(of: [nextLoad], timeout: 2)
        XCTAssertEqual(loader.startedRequests.map(\.owner), [firstOwner, firstOwner, otherOwner, otherOwner])
        XCTAssertEqual(loader.startedRequests.last?.url, pack.stickers[1].imageURL)
    }

    func testPrefetchAndVisibleRequestsHaveIdenticalProcessedIdentity() throws {
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/photo.jpg"))
        let renderedSize = ChatCollectionPrefetchSize(width: 180, height: 120)
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: item(imageURL: url),
            indexPath: IndexPath(item: 0, section: 0),
            context: .empty(
                mediaContainerSize: renderedSize,
                screenScale: 3,
                traitStyle: .dark
            )
        )
        let prefetched = try XCTUnwrap(resources.compactMap { resource -> ChatThumbnailRequest? in
            guard case .image(_, let request) = resource else { return nil }
            return request
        }.first)
        let visible = ChatThumbnailRequest(
            url: url,
            displaySize: renderedSize,
            scale: 3,
            traitStyle: .dark,
            owner: "owner@example.com"
        )

        XCTAssertEqual(prefetched, visible)
        XCTAssertEqual(prefetched.pixelSize, ChatCollectionPrefetchSize(width: 540, height: 360))
        XCTAssertEqual(prefetched.cacheKey, visible.cacheKey)
        XCTAssertEqual(prefetched.processorIdentifier, visible.processorIdentifier)
    }

    func testVideoPrefetchUsesSameRenderedFrameAsVisibleGrid() throws {
        let previewURL = try XCTUnwrap(URL(string: "https://cdn.example.com/video-preview.jpg"))
        let grid = InlineVideosGridView(frame: CGRect(x: 0, y: 0, width: 96, height: 80))
        let serving = RecordingChatThumbnailServing()
        grid.thumbnailPipeline = serving
        let video = VideoAttachment(
            primary: "video",
            url: URL(string: "https://cdn.example.com/video.mp4"),
            size: CGSize(width: 1200, height: 1000),
            previewUrl: previewURL,
            duration: 4,
            downloaded: true
        )
        grid.configure([video], representedBy: "message", owner: "owner@example.com")
        let visible = try XCTUnwrap(serving.requests.first)
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: ChatCollectionPrefetchItem(
                messagePrimary: "message",
                owner: "owner@example.com",
                jid: "chat@example.com",
                avatarURL: nil,
                images: [],
                videos: [.init(
                    primary: "video",
                    url: video.url,
                    previewURL: previewURL,
                    size: .init(width: 1200, height: 1000)
                )],
                locations: [],
                contacts: []
            ),
            indexPath: IndexPath(item: 0, section: 0),
            context: .empty(
                mediaContainerSize: .init(width: 96, height: 96),
                screenScale: Double(UIScreen.main.scale),
                traitStyle: ChatThumbnailTraitStyle(grid.traitCollection.userInterfaceStyle)
            )
        )
        let prefetched = try XCTUnwrap(resources.compactMap { resource -> ChatThumbnailRequest? in
            guard case .videoPreview(_, let request) = resource else { return nil }
            return request
        }.first)

        XCTAssertEqual(prefetched, visible)
        XCTAssertEqual(prefetched.displaySize, .init(width: 96, height: 80))
    }

    func testBlockedVideoPosterOffersConsentWithoutOpeningVideo() throws {
        let restoreProxy = enableProxyForConsentTest(owner: "owner@example.com")
        defer { restoreProxy() }
        let poster = try XCTUnwrap(URL(string: "https://remote.example.net/poster.jpg"))
        let serving = RecordingChatThumbnailServing()
        let grid = InlineVideosGridView(frame: CGRect(x: 0, y: 0, width: 160, height: 120))
        grid.thumbnailPipeline = serving
        grid.configure([VideoAttachment(primary: "video", url: URL(string: "https://remote.example.net/video.mp4"),
                                        size: CGSize(width: 160, height: 120), previewUrl: poster, duration: 4, downloaded: false)],
                       representedBy: "message", owner: "owner@example.com")

        serving.complete(at: 0, with: .failure(.loadFailed))

        let item = try XCTUnwrap(grid.views.first)
        XCTAssertFalse(item.showExternalImageButton.isHidden)
        XCTAssertTrue(grid.handleTouch(at: CGPoint(x: 80, y: 60)) { _, _, _, _ in XCTFail("Opened video instead of asking about the poster") })
        grid.resetState()
        XCTAssertTrue(item.showExternalImageButton.isHidden)
    }

    func testProcessedPrefetchIsConsumedByVisibleBindingWithoutSecondLoadOrDecode() {
        let loader = FakeChatThumbnailLoader()
        let cache = FakeChatThumbnailCache()
        let pipeline = ChatMediaThumbnailPipeline(loader: loader, cache: cache, maxConcurrentWork: 2)
        let request = thumbnailRequest(path: "shared.jpg")
        var prefetchDelivery: ChatThumbnailDelivery?
        var visibleDelivery: ChatThumbnailDelivery?

        let prefetch = pipeline.acquire(request, consumer: consumer("message", "image", role: .prefetch)) {
            prefetchDelivery = try? $0.get()
        }
        XCTAssertEqual(loader.startedRequests, [request])
        withExtendedLifetime(prefetch) {
            loader.completeFirst(with: .success(payload(pixelWidth: 440, pixelHeight: 440)))
        }
        XCTAssertEqual(prefetchDelivery?.source, .loader)

        let visible = pipeline.acquire(request, consumer: consumer("message", "image", role: .visible(UUID()))) {
            visibleDelivery = try? $0.get()
        }
        withExtendedLifetime(visible) {}

        XCTAssertEqual(loader.startedRequests, [request])
        XCTAssertEqual(loader.decodeCount, 1)
        XCTAssertEqual(visibleDelivery?.source, .processedMemoryCache)
        XCTAssertEqual(pipeline.metrics.processedMemoryCacheHitCount, 1)
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 0)
        XCTAssertEqual(pipeline.metrics.queuedWorkCount, 0)
    }

    func testSameURLWithDifferentSizeScaleOrStyleUsesDistinctProcessedIdentity() {
        let url = URL(string: "https://cdn.example.com/shared.jpg")!
        let base = ChatThumbnailRequest(
            url: url,
            displaySize: .init(width: 120, height: 80),
            scale: 2,
            traitStyle: .light
        )
        let resized = ChatThumbnailRequest(
            url: url,
            displaySize: .init(width: 240, height: 160),
            scale: 2,
            traitStyle: .light
        )
        let rescaled = ChatThumbnailRequest(
            url: url,
            displaySize: .init(width: 120, height: 80),
            scale: 3,
            traitStyle: .light
        )
        let restyled = ChatThumbnailRequest(
            url: url,
            displaySize: .init(width: 120, height: 80),
            scale: 2,
            traitStyle: .dark
        )

        XCTAssertEqual(Set([base, resized, rescaled, restyled]).count, 4)
        XCTAssertEqual(Set([base.cacheKey, resized.cacheKey, rescaled.cacheKey, restyled.cacheKey]).count, 4)
        XCTAssertEqual(Set([base.processorIdentifier, resized.processorIdentifier, rescaled.processorIdentifier]).count, 3)
    }

    func testSharedWorkLivesUntilFinalConsumerReleasesIt() {
        let loader = FakeChatThumbnailLoader()
        let pipeline = ChatMediaThumbnailPipeline(
            loader: loader,
            cache: FakeChatThumbnailCache(),
            maxConcurrentWork: 2
        )
        let request = thumbnailRequest(path: "shared.jpg")
        let first = pipeline.acquire(request, consumer: consumer("m1", "r1", role: .prefetch), completion: nil)
        let second = pipeline.acquire(request, consumer: consumer("m2", "r2", role: .prefetch), completion: nil)

        XCTAssertEqual(loader.startedRequests.count, 1)
        XCTAssertEqual(pipeline.metrics.deduplicatedAcquireCount, 1)
        first.cancel()
        XCTAssertEqual(loader.tasks.first?.cancelCount, 0)
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 1)

        second.cancel()
        XCTAssertEqual(loader.tasks.first?.cancelCount, 1)
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 0)
        XCTAssertEqual(pipeline.metrics.queuedWorkCount, 0)
    }

    func testCancelledConsumerDoesNotReceiveDelayedResultAfterReuse() {
        let loader = FakeChatThumbnailLoader()
        let pipeline = ChatMediaThumbnailPipeline(
            loader: loader,
            cache: FakeChatThumbnailCache(),
            maxConcurrentWork: 1
        )
        var deliveries = 0
        let subscription = pipeline.acquire(
            thumbnailRequest(path: "old.jpg"),
            consumer: consumer("message", "reference", role: .visible(UUID()))
        ) { _ in
            deliveries += 1
        }

        subscription.cancel()
        loader.completeFirst(with: .success(payload(pixelWidth: 440, pixelHeight: 440)))

        XCTAssertEqual(deliveries, 0)
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 0)
    }

    func testOversizedLoaderResultIsRejectedAndNeverCached() {
        let loader = FakeChatThumbnailLoader()
        let cache = FakeChatThumbnailCache()
        let pipeline = ChatMediaThumbnailPipeline(loader: loader, cache: cache, maxConcurrentWork: 1)
        let request = thumbnailRequest(path: "8k.jpg", width: 220, height: 220, scale: 3)
        var result: Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>?

        let subscription = pipeline.acquire(
            request,
            consumer: consumer("message", "8k", role: .visible(UUID()))
        ) { result = $0 }
        withExtendedLifetime(subscription) {
            loader.completeFirst(with: .success(payload(pixelWidth: 8_000, pixelHeight: 8_000)))
        }

        XCTAssertEqual(try? result?.get().pixelSize, nil)
        XCTAssertEqual(result?.failure, .oversizedResult)
        XCTAssertNil(cache.image(for: request))
        XCTAssertEqual(pipeline.metrics.rejectedOversizedResultCount, 1)
    }

    func testRapidFlingKeepsConcurrencyAndQueuedMemoryBounded() {
        let loader = FakeChatThumbnailLoader()
        let pipeline = ChatMediaThumbnailPipeline(
            loader: loader,
            cache: FakeChatThumbnailCache(),
            maxConcurrentWork: 3,
            maxQueuedWork: 24
        )
        let subscriptions = (0..<100).map { index in
            pipeline.acquire(
                thumbnailRequest(path: "image-\(index).jpg"),
                consumer: consumer("message-\(index)", "reference-\(index)", role: .prefetch),
                completion: nil
            )
        }

        XCTAssertEqual(loader.startedRequests.count, 3)
        XCTAssertEqual(pipeline.metrics.peakConcurrentWorkCount, 3)
        XCTAssertLessThanOrEqual(pipeline.metrics.queuedWorkCount, 24)
        XCTAssertEqual(pipeline.metrics.droppedQueuedWorkCount, 73)

        subscriptions.forEach { $0.cancel() }
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 0)
        XCTAssertEqual(pipeline.metrics.queuedWorkCount, 0)
    }

    func testVisibleBindingPreemptsQueuedPrefetchAtQueueLimit() {
        let loader = FakeChatThumbnailLoader()
        let pipeline = ChatMediaThumbnailPipeline(
            loader: loader,
            cache: FakeChatThumbnailCache(),
            maxConcurrentWork: 1,
            maxQueuedWork: 1
        )
        let running = thumbnailRequest(path: "running.jpg")
        let queuedPrefetch = thumbnailRequest(path: "queued-prefetch.jpg")
        let visible = thumbnailRequest(path: "visible.jpg")
        let runningSubscription = pipeline.acquire(running, consumer: consumer("m1", "r1", role: .prefetch), completion: nil)
        let queuedSubscription = pipeline.acquire(queuedPrefetch, consumer: consumer("m2", "r2", role: .prefetch), completion: nil)

        let visibleSubscription = pipeline.acquire(visible, consumer: consumer("m3", "r3", role: .visible(UUID())), completion: nil)
        withExtendedLifetime([runningSubscription, queuedSubscription, visibleSubscription]) {
            loader.completeFirst(with: .success(payload(pixelWidth: 440, pixelHeight: 440)))
        }

        XCTAssertEqual(loader.startedRequests, [running, visible])
        XCTAssertEqual(pipeline.metrics.droppedQueuedWorkCount, 1)
        XCTAssertEqual(pipeline.metrics.queuedWorkCount, 0)
    }

    func testVisibleBindingPreemptsRunningPrefetchWhenAllSlotsAreBusy() {
        let loader = FakeChatThumbnailLoader()
        let pipeline = ChatMediaThumbnailPipeline(
            loader: loader,
            cache: FakeChatThumbnailCache(),
            maxConcurrentWork: 1,
            maxQueuedWork: 1
        )
        let prefetch = thumbnailRequest(path: "slow-prefetch.jpg")
        let visible = thumbnailRequest(path: "visible-now.jpg")
        let prefetchSubscription = pipeline.acquire(
            prefetch,
            consumer: consumer("m1", "r1", role: .prefetch),
            completion: nil
        )

        let visibleSubscription = pipeline.acquire(
            visible,
            consumer: consumer("m2", "r2", role: .visible(UUID())),
            completion: nil
        )

        XCTAssertEqual(loader.startedRequests, [prefetch, visible])
        XCTAssertEqual(loader.tasks.first?.cancelCount, 1)
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 1)
        XCTAssertEqual(pipeline.metrics.droppedQueuedWorkCount, 1)
        withExtendedLifetime([prefetchSubscription, visibleSubscription]) {}
    }

    func testUnchangedVideoPreviewAndSensitiveRevealDoNotRebindThumbnail() {
        let serving = RecordingChatThumbnailServing()
        let grid = InlineVideosGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        let preview = URL(string: "https://cdn.example.com/preview.jpg")!
        let video = VideoAttachment(
            primary: "video",
            url: URL(string: "https://cdn.example.com/video.mp4"),
            size: CGSize(width: 1_920, height: 1_080),
            previewUrl: preview,
            duration: 3,
            downloaded: true,
            isSensitive: true
        )

        grid.configure([video], representedBy: "message")
        XCTAssertEqual(serving.requests.count, 1)
        XCTAssertTrue(grid.views[0].hasSensitiveOverlay)

        grid.updateContent([video], representedBy: "message")
        XCTAssertEqual(serving.requests.count, 1)

        video.isSensitiveRevealed = true
        grid.updateContent([video], representedBy: "message")
        XCTAssertEqual(serving.requests.count, 1)
        XCTAssertFalse(grid.views[0].hasSensitiveOverlay)

        video.previewUrl = URL(string: "https://cdn.example.com/changed-preview.jpg")!
        grid.updateContent([video], representedBy: "message")
        XCTAssertEqual(serving.requests.count, 2)
        XCTAssertEqual(serving.subscriptions.first?.cancelCount, 1)
    }

    func testSensitiveOverlayIsLazyAndRevealAffectsOnlyTargetReference() {
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        let first = imageAttachment(primary: "first", path: "first.jpg", sensitive: false)
        let second = imageAttachment(primary: "second", path: "second.jpg", sensitive: true)

        grid.configure([first, second], representedBy: "message")
        XCTAssertFalse(grid.views[0].hasSensitiveOverlay)
        XCTAssertTrue(grid.views[1].hasSensitiveOverlay)

        second.isSensitiveRevealed = true
        grid.updateContent([first, second], representedBy: "message")

        XCTAssertFalse(grid.views[0].hasSensitiveOverlay)
        XCTAssertFalse(grid.views[1].hasSensitiveOverlay)
        XCTAssertEqual(serving.requests.count, 2)
    }

    func testOpeningPhotoDoesNotIncludeUnrevealedNeighbourInGallery() throws {
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = RecordingChatThumbnailServing()
        let first = imageAttachment(primary: "first", path: "first.jpg", sensitive: false)
        let second = imageAttachment(primary: "second", path: "second.jpg", sensitive: true)
        grid.configure([first, second], representedBy: "message")
        let tile = try XCTUnwrap(grid.views.first).frame
        var gallery: [URL] = []
        XCTAssertTrue(grid.handleTouch(at: CGPoint(x: tile.midX, y: tile.midY)) { urls, _, _, _ in
            gallery = urls
        })
        XCTAssertEqual(gallery, [try XCTUnwrap(first.url)])
    }

    func testImageGridLoadsPreviewButTapReturnsFullSourceIdentity() throws {
        let sourceURL = try XCTUnwrap(
            URL(string: "https://cdn.example.com/full-resolution.jpg")
        )
        let previewURL = try XCTUnwrap(
            URL(string: "https://cdn.example.com/bounded-preview.jpg")
        )
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(
            frame: CGRect(x: 0, y: 0, width: 220, height: 220)
        )
        grid.thumbnailPipeline = serving
        let attachment = ImageAttachment(
            primary: "image",
            url: sourceURL,
            previewUrl: previewURL,
            size: CGSize(width: 1_000, height: 1_000)
        )

        grid.configure([attachment], representedBy: "message")

        XCTAssertEqual(serving.requests.first?.url, previewURL)
        XCTAssertEqual(grid.views.first?.url, previewURL)
        XCTAssertEqual(grid.views.first?.sourceURL, sourceURL)

        var openedURLs: [URL] = []
        var selectedURL: URL?
        XCTAssertTrue(
            grid.handleTouch(
                at: CGPoint(x: 110, y: 110),
                callback: { urls, selected, _, _ in
                    openedURLs = urls
                    selectedURL = selected
                }
            )
        )
        XCTAssertEqual(openedURLs, [sourceURL])
        XCTAssertEqual(selectedURL, sourceURL)
    }

    func testMissingHistoricalImageURLRendersExplicitUnavailableState() {
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        let attachment = ImageAttachment(
            primary: "missing-image",
            url: nil,
            size: CGSize(width: 1_000, height: 1_000)
        )

        grid.configure([attachment], representedBy: "historical-message")

        XCTAssertEqual(grid.views.count, 1)
        XCTAssertEqual(grid.views[0].thumbnailPresentationState, .unavailable)
        XCTAssertNotNil(grid.views[0].image)
    }

    func testThumbnailFailureReplacesLoadingStateWithUnavailablePlaceholder() {
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving

        grid.configure([
            imageAttachment(primary: "failed-image", path: "failed.jpg", sensitive: false)
        ], representedBy: "historical-message")

        XCTAssertEqual(grid.views[0].thumbnailPresentationState, .loading)
        serving.complete(at: 0, with: .failure(.loadFailed))
        XCTAssertEqual(grid.views[0].thumbnailPresentationState, .unavailable)
        XCTAssertNotNil(grid.views[0].image)
    }

    func testBlockedExternalImageTapRequestsConsentBeforeOpeningTheGallery() throws {
        let restoreProxy = enableProxyForConsentTest(owner: "owner@example.com")
        defer { restoreProxy() }
        let owner = "owner@example.com"
        let attachment = ImageAttachment(
            primary: "external",
            url: URL(string: "https://outside.example.org/photo.jpg"),
            size: CGSize(width: 1_000, height: 1_000)
        )
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure([attachment], representedBy: "message", owner: owner)
        serving.complete(at: 0, with: .failure(.loadFailed))

        let placeholder = try XCTUnwrap(grid.views.first)
        XCTAssertEqual(placeholder.accessibilityLabel, L10n.text("external_image__show", fallback: "Show image"))
        XCTAssertTrue(placeholder.accessibilityTraits.contains(.button))
        XCTAssertTrue(grid.handleTouch(at: CGPoint(x: 110, y: 110)) { _, _, _, _ in
            XCTFail("The gallery must wait for consent")
        })
        XCTAssertEqual(serving.requests.count, 1)
    }

    func testImageAuthenticationFailureDoesNotOfferDirectDownload() throws {
        let attachment = ImageAttachment(
            primary: "external",
            url: URL(string: "https://outside.example.org/photo.jpg"),
            size: CGSize(width: 1_000, height: 1_000)
        )
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure([attachment], representedBy: "message", owner: "owner@example.com")

        serving.complete(at: 0, with: .failure(.authenticationFailed))

        let image = try XCTUnwrap(grid.views.first)
        XCTAssertEqual(image.thumbnailPresentationState, .unavailable)
        XCTAssertNil(image.consentURL)
    }

    func testRemoteThumbnailFailureFallsBackToFullSourceExactlyOnce() throws {
        let previewURL = try XCTUnwrap(
            URL(string: "https://cdn.example.com/bounded-preview.jpg")
        )
        let sourceURL = try XCTUnwrap(
            URL(string: "https://cdn.example.com/full-resolution.jpg")
        )
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(
            frame: CGRect(x: 0, y: 0, width: 220, height: 220)
        )
        grid.thumbnailPipeline = serving
        grid.configure([
            ImageAttachment(
                primary: "fallback-image",
                url: sourceURL,
                previewUrl: previewURL,
                size: CGSize(width: 1_000, height: 1_000)
            )
        ], representedBy: "historical-message")

        XCTAssertEqual(serving.requests.map(\.url), [previewURL])
        serving.complete(at: 0, with: .failure(.loadFailed))
        XCTAssertEqual(serving.requests.map(\.url), [previewURL, sourceURL])
        XCTAssertEqual(grid.views[0].thumbnailPresentationState, .loading)

        serving.complete(at: 1, with: .failure(.loadFailed))
        grid.refreshThumbnailBindings()

        XCTAssertEqual(serving.requests.map(\.url), [previewURL, sourceURL])
        XCTAssertEqual(grid.views[0].thumbnailPresentationState, .unavailable)
        XCTAssertNotNil(grid.views[0].image)
    }

    func testOutgoingImageRetainsLocalThumbnailAfterUploadAndAcrossCellReuse() throws {
        let localURL = URL(fileURLWithPath: "/tmp/outgoing-preview.jpg")
        let sourceURL = try XCTUnwrap(URL(string: "https://cdn.example.com/uploaded.jpg"))
        let reference = MessageReferenceStorageItem()
        reference.primary = "outgoing-image"
        reference.kind = .media
        reference.mimeType = "image"
        reference.metadata = ["media-type": "image/jpeg", "width": 1_170, "height": 2_532]
        reference.localFileUrl = localURL
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure(ChatViewController.mapReferenceAttachments([reference]).images, representedBy: "message")
        let localImage = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: localImage, pixelSize: .init(width: 180, height: 220), source: .loader
        )))

        reference.downloadUrl = sourceURL
        reference.isUploaded = true
        reference.metadata?["thumbnail-uri"] = "data:image/png;base64,iVBORw0KGgo="
        let uploaded = ChatViewController.mapReferenceAttachments([reference]).images
        grid.updateContent(uploaded, representedBy: "message")

        XCTAssertEqual(serving.requests.map(\.url), [localURL])
        XCTAssertTrue(grid.views.first?.image === localImage)
        XCTAssertEqual(grid.views.first?.sourceURL, sourceURL)

        let recreatedGrid = InlineImagesGridView(frame: grid.frame)
        recreatedGrid.thumbnailPipeline = serving
        recreatedGrid.configure(uploaded, representedBy: "message")
        XCTAssertEqual(serving.requests.map(\.url), [localURL, localURL])
    }

    func testLocalPreviewRemainsVisibleAndTapRequiresExternalConsent() throws {
        let restoreProxy = enableProxyForConsentTest(owner: "owner@example.com")
        defer { restoreProxy() }
        let owner = "owner@example.com"
        let local = URL(fileURLWithPath: "/tmp/outgoing-preview.jpg")
        let remote = try XCTUnwrap(URL(string: "https://outside.example.org/uploaded.jpg"))
        let attachment = ImageAttachment(primary: "image", url: remote, previewUrl: local,
                                         size: CGSize(width: 1000, height: 1000))
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure([attachment], representedBy: "message", owner: owner)
        let localImage = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: localImage, pixelSize: .init(width: 220, height: 220), source: .loader
        )))
        let view = try XCTUnwrap(grid.views.first)
        XCTAssertTrue(view.image === localImage)
        XCTAssertEqual(view.thumbnailPresentationState, .ready)
        XCTAssertNil(view.consentURL)
        XCTAssertTrue(grid.handleTouch(at: CGPoint(x: 110, y: 110)) { _, _, _, _ in
            XCTFail("The external original must wait for consent")
        })
    }

    func testLocalPreviewClearsOldConsentWhenSourceChanges() throws {
        let local = URL(fileURLWithPath: "/tmp/outgoing-preview.jpg")
        let oldSource = try XCTUnwrap(URL(string: "https://outside.example.org/old.jpg"))
        let newSource = try XCTUnwrap(URL(string: "https://outside.example.org/new.jpg"))
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        func attachment(_ source: URL) -> ImageAttachment {
            ImageAttachment(primary: "image", url: source, previewUrl: local,
                            size: CGSize(width: 1000, height: 1000))
        }
        grid.configure([attachment(oldSource)], representedBy: "message")
        let image = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: image, pixelSize: .init(width: 220, height: 220), source: .loader
        )))
        let view = try XCTUnwrap(grid.views.first)
        view.showConsentPlaceholder(for: oldSource)
        grid.updateContent([attachment(newSource)], representedBy: "message")
        XCTAssertNil(view.consentURL)
        XCTAssertEqual(view.thumbnailPresentationState, .ready)
        XCTAssertTrue(view.image === image)
        XCTAssertEqual(serving.requests.count, 1)
    }

    func testRemotePreviewRebindsWhenSourceChanges() throws {
        let preview = try XCTUnwrap(URL(string: "https://outside.example.org/preview.jpg"))
        let oldSource = try XCTUnwrap(URL(string: "https://outside.example.org/old.jpg"))
        let newSource = try XCTUnwrap(URL(string: "https://outside.example.org/new.jpg"))
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        func attachment(_ source: URL) -> ImageAttachment {
            ImageAttachment(primary: "image", url: source, previewUrl: preview,
                            size: CGSize(width: 1000, height: 1000))
        }
        grid.configure([attachment(oldSource)], representedBy: "message")
        let view = try XCTUnwrap(grid.views.first)
        view.showConsentPlaceholder(for: oldSource)
        grid.updateContent([attachment(newSource)], representedBy: "message")
        XCTAssertNil(view.consentURL)
        XCTAssertEqual(serving.requests.count, 2)
        XCTAssertEqual(serving.subscriptions[0].cancelCount, 1)
        let stale = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: stale, pixelSize: .init(width: 220, height: 220), source: .loader
        )))
        XCTAssertFalse(view.image === stale)
    }

    func testMissingLocalUploadPreviewLoadsFullRemoteSourceAndIgnoresPriorCellCompletion() throws {
        let localURL = URL(fileURLWithPath: "/tmp/missing-preview.jpg")
        let sourceURL = try XCTUnwrap(URL(string: "https://cdn.example.com/uploaded.jpg"))
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        let upload = ImageAttachment(
            primary: "image", url: sourceURL, previewUrl: localURL, size: CGSize(width: 1_000, height: 1_000)
        )
        grid.configure([upload], representedBy: "first-message")

        serving.complete(at: 0, with: .failure(.loadFailed))
        XCTAssertEqual(serving.requests.map(\.url), [localURL, sourceURL])
        XCTAssertEqual(grid.views[0].thumbnailPresentationState, .loading)

        let nextImage = imageAttachment(primary: "image", path: "other.jpg", sensitive: false)
        grid.updateContent([nextImage], representedBy: "other-message")
        let staleImage = UIImage()
        serving.complete(at: 1, with: .success(.init(
            image: staleImage, pixelSize: .init(width: 180, height: 220), source: .loader
        )))

        XCTAssertEqual(serving.subscriptions[1].cancelCount, 1)
        XCTAssertEqual(grid.views[0].sourceURL, nextImage.url)
        XCTAssertFalse(grid.views[0].image === staleImage)
    }

    func testHistoricalEmbeddedThumbnailStaysVisibleUntilSharperSourceArrives() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 180))
        grid.thumbnailPipeline = serving

        grid.configure([attachment], representedBy: "historical-message")
        let previewRequest = try XCTUnwrap(serving.requests.first)
        XCTAssertEqual(previewRequest.url, attachment.previewUrl)

        let tinyImage = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 25)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 25))
        }
        serving.complete(at: 0, with: .success(.init(
            image: tinyImage, pixelSize: .init(width: 12, height: 25), source: .processedMemoryCache
        )))

        XCTAssertEqual(serving.requests.map(\.url), [attachment.previewUrl, attachment.url])
        XCTAssertTrue(grid.views.first?.image === tinyImage)
        let sourceRequest = try XCTUnwrap(serving.requests.dropFirst().first)
        XCTAssertEqual(sourceRequest.pixelSize, previewRequest.pixelSize)

        let sharpImage = UIGraphicsImageRenderer(size: sourceRequest.displaySize.cgSize).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: sourceRequest.displaySize.cgSize))
        }
        serving.complete(at: 1, with: .success(.init(
            image: sharpImage, pixelSize: sourceRequest.pixelSize, source: .loader
        )))
        grid.refreshThumbnailBindings()

        XCTAssertTrue(grid.views.first?.image === sharpImage)
        XCTAssertEqual(serving.requests.count, 2)
    }

    func testUnavailableHistoricalOriginalLeavesEmbeddedThumbnailVisible() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving

        grid.configure([attachment], representedBy: "historical-message")
        let tinyImage = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: tinyImage, pixelSize: .init(width: 12, height: 25), source: .loader
        )))
        XCTAssertEqual(serving.requests.count, 2)
        guard serving.requests.count == 2 else { return }

        serving.complete(at: 1, with: .failure(.loadFailed))
        grid.updateContent([attachment], representedBy: "historical-message")

        XCTAssertTrue(grid.views.first?.image === tinyImage)
        XCTAssertEqual(grid.views.first?.thumbnailPresentationState, .ready)
        XCTAssertEqual(serving.requests.count, 2)
    }

    func testUndecodableEmbeddedThumbnailCanStillShowHistoricalOriginal() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving

        grid.configure([attachment], representedBy: "historical-message")
        serving.complete(at: 0, with: .failure(.loadFailed))

        XCTAssertEqual(serving.requests.map(\.url), [attachment.previewUrl, attachment.url])
        let original = try XCTUnwrap(serving.requests.dropFirst().first)
        let sharpImage = UIImage()
        serving.complete(at: 1, with: .success(.init(
            image: sharpImage, pixelSize: original.pixelSize, source: .loader
        )))
        XCTAssertTrue(grid.views.first?.image === sharpImage)
    }

    func testSufficientlySharpEmbeddedPreviewDoesNotDownloadOriginal() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 180))
        grid.thumbnailPipeline = serving

        grid.configure([attachment], representedBy: "historical-message")
        let preview = try XCTUnwrap(serving.requests.first)
        let sharpPreview = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: sharpPreview, pixelSize: preview.pixelSize, source: .loader
        )))

        XCTAssertTrue(grid.views.first?.image === sharpPreview)
        XCTAssertEqual(serving.requests.map(\.url), [attachment.previewUrl])
    }

    func testEmbeddedPreviewUpgradePreservesProtectedOriginalTransport() throws {
        let attachment = try historicalEmbeddedImage()
        let descriptor = ChatEncryptedAttachmentDescriptor(
            metadata: ["encryption-key": "malformed"],
            url: attachment.url,
            owner: "owner@example.com",
            referenceIdentity: attachment.primary
        )
        let protectedAttachment = ImageAttachment(
            primary: attachment.primary, url: attachment.url, previewUrl: attachment.previewUrl,
            size: attachment.size, encryptedAttachment: descriptor
        )
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 180))
        grid.thumbnailPipeline = serving

        grid.configure([protectedAttachment], representedBy: "historical-message")
        serving.complete(at: 0, with: .success(.init(
            image: UIImage(), pixelSize: .init(width: 12, height: 25), source: .loader
        )))

        XCTAssertNil(serving.requests.first?.encryptedAttachment)
        let original = try XCTUnwrap(serving.requests.dropFirst().first)
        XCTAssertEqual(original.url, attachment.url)
        XCTAssertEqual(original.encryptedAttachment, descriptor)
        XCTAssertTrue(original.encryptedAttachment?.requiresAuthentication == true)
    }

    func testEmbeddedUpgradeIgnoresStaleCompletionAfterReuse() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure([attachment], representedBy: "first")
        serving.complete(at: 0, with: .success(.init(
            image: UIImage(), pixelSize: .init(width: 12, height: 25), source: .loader
        )))
        XCTAssertEqual(serving.requests.count, 2)
        guard serving.requests.count == 2 else { return }
        let next = imageAttachment(primary: attachment.primary, path: "next.jpg", sensitive: false)
        grid.updateContent([next], representedBy: "second")
        let stale = UIImage()
        serving.complete(at: 1, with: .success(.init(
            image: stale, pixelSize: .init(width: 220, height: 220), source: .loader
        )))
        XCTAssertEqual(serving.subscriptions[1].cancelCount, 1)
        XCTAssertEqual(grid.views.first?.sourceURL, next.url)
        XCTAssertFalse(grid.views.first?.image === stale)
    }

    func testEmbeddedUpgradeAuthenticationFailureUsesUnavailableState() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure([attachment], representedBy: "message")
        serving.complete(at: 0, with: .success(.init(
            image: UIImage(), pixelSize: .init(width: 12, height: 25), source: .loader
        )))
        XCTAssertEqual(serving.requests.count, 2)
        guard serving.requests.count == 2 else { return }
        serving.complete(at: 1, with: .failure(.authenticationFailed))
        XCTAssertEqual(grid.views.first?.thumbnailPresentationState, .unavailable)
        XCTAssertEqual(grid.views.first?.lastThumbnailError, .authenticationFailed)
    }

    func testEmbeddedUpgradeKeepsSharperPreviewWhenOriginalIsSmaller() throws {
        let attachment = try historicalEmbeddedImage()
        let serving = RecordingChatThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = serving
        grid.configure([attachment], representedBy: "message")
        let preview = UIImage()
        serving.complete(at: 0, with: .success(.init(
            image: preview, pixelSize: .init(width: 40, height: 40), source: .loader
        )))
        XCTAssertEqual(serving.requests.count, 2)
        guard serving.requests.count == 2 else { return }
        serving.complete(at: 1, with: .success(.init(
            image: UIImage(), pixelSize: .init(width: 20, height: 20), source: .loader
        )))
        XCTAssertTrue(grid.views.first?.image === preview)
    }

    func testMemoryWarningCancelsPrefetchWorkButKeepsVisibleConsumerAlive() {
        let loader = FakeChatThumbnailLoader()
        let cache = FakeChatThumbnailCache()
        let pipeline = ChatMediaThumbnailPipeline(loader: loader, cache: cache, maxConcurrentWork: 2)
        let request = thumbnailRequest(path: "shared.jpg")
        let prefetch = pipeline.acquire(request, consumer: consumer("m", "r", role: .prefetch), completion: nil)
        let visible = pipeline.acquire(request, consumer: consumer("m", "r", role: .visible(UUID())), completion: nil)

        pipeline.handleMemoryWarning()

        XCTAssertEqual(cache.removeAllCount, 1)
        XCTAssertEqual(loader.tasks.first?.cancelCount, 0)
        XCTAssertEqual(pipeline.metrics.activeWorkCount, 1)
        prefetch.cancel()
        visible.cancel()
        XCTAssertEqual(loader.tasks.first?.cancelCount, 1)
    }

    private func historicalEmbeddedImage() throws -> ImageAttachment {
        let preview = try XCTUnwrap(URL(string: "data:image/png;base64,iVBORw0KGgo="))
        let source = try XCTUnwrap(URL(string: "https://cdn.example.com/archived-original.jpg"))
        return ImageAttachment(
            primary: "archived-image", url: source, previewUrl: preview,
            size: CGSize(width: 1_170, height: 2_532)
        )
    }

    private func item(imageURL: URL) -> ChatCollectionPrefetchItem {
        ChatCollectionPrefetchItem(
            messagePrimary: "message",
            owner: "owner@example.com",
            jid: "chat@example.com",
            avatarURL: nil,
            images: [.init(primary: "image", url: imageURL, size: .init(width: 1800, height: 1200))],
            videos: [],
            locations: [],
            contacts: []
        )
    }

    private func stickerPack(named name: String, filenames: [String]) -> ChatStickerPack {
        let base = URL(string: "https://cdn.example.com/stickers")!.appendingPathComponent(name)
        let manifest = base.appendingPathComponent("pack.xml")
        let stickers = filenames.enumerated().map { index, filename in
            ChatStickerEntry(
                packURL: manifest, id: String(index), name: filename, description: "",
                imageURL: base.appendingPathComponent(filename), filename: filename, mediaType: "image/webp",
                width: 256, height: 256, emojis: []
            )
        }
        return ChatStickerPack(manifestURL: manifest, name: name, version: 1, coverURL: nil, stickers: stickers)
    }

    private func thumbnailRequest(
        path: String,
        width: Double = 220,
        height: Double = 220,
        scale: Double = 2
    ) -> ChatThumbnailRequest {
        ChatThumbnailRequest(
            url: URL(string: "https://cdn.example.com/\(path)")!,
            displaySize: .init(width: width, height: height),
            scale: scale,
            traitStyle: .light
        )
    }

    private func consumer(
        _ message: String,
        _ reference: String,
        role: ChatThumbnailConsumer.Role
    ) -> ChatThumbnailConsumer {
        ChatThumbnailConsumer(
            identity: .init(kind: .image, messagePrimary: message, referencePrimary: reference),
            role: role
        )
    }

    private func payload(pixelWidth: Int, pixelHeight: Int) -> ChatThumbnailImage {
        ChatThumbnailImage(
            image: UIImage(),
            pixelSize: .init(width: Double(pixelWidth), height: Double(pixelHeight))
        )
    }

    private func imageAttachment(primary: String, path: String, sensitive: Bool) -> ImageAttachment {
        ImageAttachment(
            primary: primary,
            url: URL(string: "https://cdn.example.com/\(path)"),
            size: CGSize(width: 1_000, height: 1_000),
            isSensitive: sensitive
        )
    }
}

private final class FakeChatThumbnailLoader: ChatThumbnailLoading {
    final class Task: ChatThumbnailLoadTask {
        private(set) var cancelCount = 0

        func cancel() {
            cancelCount += 1
        }
    }

    struct Operation {
        let request: ChatThumbnailRequest
        let task: Task
        let completion: (Result<ChatThumbnailImage, ChatThumbnailPipelineError>) -> Void
    }

    private(set) var operations: [Operation] = []
    private(set) var startedRequests: [ChatThumbnailRequest] = []
    private(set) var tasks: [Task] = []
    private(set) var decodeCount = 0
    var didStart: ((ChatThumbnailRequest) -> Void)?

    func load(
        _ request: ChatThumbnailRequest,
        completion: @escaping (Result<ChatThumbnailImage, ChatThumbnailPipelineError>) -> Void
    ) -> ChatThumbnailLoadTask {
        let task = Task()
        startedRequests.append(request)
        tasks.append(task)
        operations.append(Operation(request: request, task: task, completion: completion))
        didStart?(request)
        return task
    }

    func completeFirst(with result: Result<ChatThumbnailImage, ChatThumbnailPipelineError>) {
        guard operations.isNotEmpty else { return }
        let operation = operations.removeFirst()
        if case .success = result {
            decodeCount += 1
        }
        operation.completion(result)
    }
}

private final class FakeChatThumbnailCache: ChatThumbnailCaching {
    private var storage: [ChatThumbnailRequest: ChatThumbnailImage] = [:]
    private(set) var removeAllCount = 0

    func image(for request: ChatThumbnailRequest) -> ChatThumbnailImage? {
        storage[request]
    }

    func store(_ image: ChatThumbnailImage, for request: ChatThumbnailRequest) {
        storage[request] = image
    }

    func removeAll() {
        removeAllCount += 1
        storage.removeAll()
    }
}

private final class RecordingChatThumbnailServing: ChatThumbnailServing {
    private(set) var requests: [ChatThumbnailRequest] = []
    private(set) var subscriptions: [FakeChatThumbnailSubscription] = []
    private var completions: [((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?] = []

    func acquire(
        _ request: ChatThumbnailRequest,
        consumer: ChatThumbnailConsumer,
        completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
    ) -> ChatThumbnailSubscription {
        let subscription = FakeChatThumbnailSubscription()
        requests.append(request)
        subscriptions.append(subscription)
        completions.append(completion)
        return subscription
    }

    func complete(
        at index: Int,
        with result: Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>
    ) {
        completions[index]?(result)
    }
}

private final class FakeChatThumbnailSubscription: ChatThumbnailSubscription {
    private(set) var cancelCount = 0

    func cancel() {
        cancelCount += 1
    }
}

private extension Result where Failure == ChatThumbnailPipelineError {
    var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
