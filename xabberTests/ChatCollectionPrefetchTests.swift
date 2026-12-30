import XCTest
@testable import xabber

final class ChatCollectionPrefetchTests: XCTestCase {
    func testPrefetchGroupsSupportedResourcesByMessageAndReferenceIdentity() {
        let imageURL = URL(string: "https://cdn.example.com/shared.jpg")!
        let videoPreviewURL = URL(string: "https://cdn.example.com/video-preview.jpg")!
        let avatarURL = URL(string: "https://cdn.example.com/avatar.png")!
        let contactAvatarURL = URL(string: "https://cdn.example.com/contact-avatar.png")!
        let mediaSize = ChatCollectionPrefetchSize(width: 240, height: 240)
        let avatarSize = ChatCollectionPrefetchSize(width: 32, height: 32)
        let contactAvatarSize = ChatCollectionPrefetchSize(width: 40, height: 40)
        let screenScale = 3.0
        let prefetcher = FakeChatCollectionContentPrefetcher()
        let coordinator = ChatCollectionPrefetchCoordinator(
            itemProvider: { indexPath in
                switch indexPath.section {
                case 0:
                    return self.item(
                        primary: "m1",
                        avatarURL: avatarURL,
                        images: [.init(primary: "img1", url: imageURL)],
                        videos: [.init(primary: "vid1", url: URL(string: "https://cdn.example.com/video.mov")!, previewURL: videoPreviewURL)],
                        locations: [.init(primary: "loc1", latitude: 51.5, longitude: -0.12, address: "London", geoURI: "geo:51.5,-0.12", snapshotURL: nil)],
                        contacts: [.init(primary: "contact1", owner: "owner@example.com", jid: "friend@example.com", avatarURL: contactAvatarURL)]
                    )
                case 1:
                    return self.item(
                        primary: "m2",
                        images: [.init(primary: "img2", url: imageURL)]
                    )
                default:
                    return nil
                }
            },
            contextProvider: {
                ChatCollectionPrefetchContext(
                    locationSnapshotSize: ChatCollectionPrefetchSize(width: 220, height: 220),
                    mediaContainerSize: mediaSize,
                    avatarSize: avatarSize,
                    contactAvatarSize: contactAvatarSize,
                    screenScale: screenScale
                )
            },
            prefetcher: prefetcher
        )

        coordinator.prefetchItems(at: [
            IndexPath(item: 0, section: 0),
            IndexPath(item: 0, section: 1)
        ])

        let resources = prefetcher.prefetchedResources()
        let pair = ChatMediaGridLayoutCalculator.layout(sizes: [.zero, .zero], maxWidth: 240)
        let sizes = pair.frames.map { ChatCollectionPrefetchSize(width: $0.width, height: $0.height) }
        XCTAssertTrue(resources.contains(.image(identity: identity(.image, message: "m1", reference: "img1"), request: mediaRequest(url: imageURL, size: sizes[0], scale: screenScale))))
        XCTAssertTrue(resources.contains(.image(identity: identity(.image, message: "m2", reference: "img2"), request: mediaRequest(url: imageURL, size: mediaSize, scale: screenScale))))
        XCTAssertTrue(resources.contains(.videoPreview(identity: identity(.videoPreview, message: "m1", reference: "vid1"), request: mediaRequest(url: videoPreviewURL, size: sizes[1], scale: screenScale))))
        XCTAssertTrue(resources.contains(.avatar(
            identity: identity(.avatar, message: "m1", reference: "m1"),
            request: ChatAvatarRequest(
                entityIdentity: "",
                remoteURL: avatarURL,
                displayName: "chat@example.com",
                colorKey: "owner@example.com",
                displaySize: avatarSize,
                scale: screenScale,
                traitStyle: .unspecified,
                owner: "owner@example.com"
            )
        )))
        XCTAssertTrue(resources.contains(.avatar(
            identity: identity(.contactAvatar, message: "m1", reference: "contact1"),
            request: ChatAvatarRequest(
                entityIdentity: "friend@example.com",
                remoteURL: contactAvatarURL,
                displayName: "friend@example.com",
                colorKey: "friend@example.com",
                displaySize: contactAvatarSize,
                scale: screenScale,
                traitStyle: .unspecified,
                owner: "owner@example.com"
            )
        )))
        XCTAssertTrue(resources.contains(.locationSnapshot(
            identity: identity(.locationSnapshot, message: "m1", reference: "loc1"),
            request: ChatLocationSnapshotRequest(
                latitude: 51.5,
                longitude: -0.12,
                displaySize: ChatCollectionPrefetchSize(width: 220, height: 220),
                scale: screenScale,
                mapStyle: .standard,
                traitStyle: .unspecified
            )
        )))
    }

    func testPrefetchKeepsMixedOrderAndSkipsMissingPostersAndOverflowWithoutShiftingFrames() {
        let portrait = CGSize(width: 900, height: 1600)
        let wide = CGSize(width: 1600, height: 900)
        let sizes = [portrait, wide, wide, portrait, portrait, wide, wide]
        let images = [1, 3, 5, 6].map { index in
            ImageAttachment(primary: "m\(index)", url: URL(fileURLWithPath: "/photo\(index)"),
                            size: sizes[index], mediaIndex: index)
        }
        let videos = [0, 2, 4].map { index in
            VideoAttachment(primary: "m\(index)", url: nil, size: sizes[index],
                            previewUrl: index == 2 ? nil : URL(fileURLWithPath: "/poster\(index)"),
                            duration: 1, downloaded: true, mediaIndex: index)
        }
        let value = ChatCollectionPrefetchItem(
            messagePrimary: "message", owner: "owner@example.com", jid: "chat@example.com", avatarURL: nil,
            media: ChatMediaGridItem.ordered(images: images, videos: videos), locations: [], contacts: []
        )
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: value, indexPath: IndexPath(item: 0, section: 0), context: .empty()
        )

        let frames = ChatMediaGridLayoutCalculator.layout(sizes: sizes, maxWidth: 220).frames
        XCTAssertEqual(resources.count, 5)
        for resource in resources {
            switch resource {
            case .image(let identity, let request), .videoPreview(let identity, let request):
                let index = Int(identity.referencePrimary.dropFirst()) ?? -1
                guard [0, 1, 3, 4, 5].contains(index) else {
                    return XCTFail("Unexpected media request for \(identity)")
                }
                XCTAssertEqual(request.displaySize.cgSize, frames[index].size)
                XCTAssertEqual(identity.kind, index.isMultiple(of: 2) ? .videoPreview : .image)
            default:
                XCTFail("Unexpected non-media resource")
            }
        }
    }

    func testPrefetchDiscardsFramesWhenTheAspectOrAvailableWidthChanged() {
        let wide = CGSize(width: 800, height: 400)
        let grid = ChatMediaGridLayoutCalculator.layout(sizes: [wide], maxWidth: 288)
        func sizes(_ size: CGSize, width: CGFloat) -> [ChatCollectionPrefetchSize] {
            ChatCollectionPrefetchItem(
                messagePrimary: "message", owner: "owner@example.com", jid: "chat@example.com", avatarURL: nil,
                media: [.image(ImageAttachment(primary: "image", size: size))],
                measuredGrid: grid, mediaMaxWidth: width, locations: [], contacts: []
            ).measuredSizes
        }
        XCTAssertEqual(sizes(wide, width: 288).count, 1)
        XCTAssertTrue(sizes(wide, width: 220).isEmpty)
        XCTAssertTrue(sizes(CGSize(width: 400, height: 800), width: 288).isEmpty)
    }

    func testCaptionChangeInvalidatesPreviousPortraitSizeAndPrefetchMatchesNewFrame() throws {
        let screen = CGSize(width: 1170, height: 2532)
        let plain = ChatMediaGridLayoutCalculator.layout(sizes: [screen], maxWidth: 310)
        let expected = ChatMediaGridLayoutCalculator.layout(sizes: [screen], maxWidth: 310, hasCaption: true)
        let image = ImageAttachment(primary: "screen", url: URL(fileURLWithPath: "/screen.jpg"), size: screen)
        let value = ChatCollectionPrefetchItem(
            messagePrimary: "message", owner: "owner@example.com", jid: "chat@example.com", avatarURL: nil,
            media: [.image(image)], measuredGrid: plain, mediaMaxWidth: 310, hasCaption: true,
            locations: [], contacts: []
        )
        XCTAssertTrue(value.measuredSizes.isEmpty)
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: value, indexPath: IndexPath(item: 0, section: 0), context: .empty()
        )
        guard case .image(_, let request) = try XCTUnwrap(resources.first) else { return XCTFail("Missing photo") }
        XCTAssertEqual(request.displaySize.cgSize, expected.size)
    }

    func testPrefetchUsesMeasuredMediaFramesBeforeFallbackContainerSize() throws {
        let url = URL(fileURLWithPath: "/photo")
        let grid = ChatMediaGridLayoutCalculator.layout(sizes: [CGSize(width: 800, height: 400)], maxWidth: 288)
        let value = ChatCollectionPrefetchItem(
            messagePrimary: "message", owner: "owner@example.com", jid: "chat@example.com", avatarURL: nil,
            media: [.image(ImageAttachment(primary: "image", url: url, size: CGSize(width: 800, height: 400)))],
            measuredGrid: grid, locations: [], contacts: []
        )
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: value, indexPath: IndexPath(item: 0, section: 0), context: .empty()
        )

        guard case .image(_, let request) = try XCTUnwrap(resources.first) else {
            return XCTFail("Missing image")
        }
        XCTAssertEqual(request.displaySize.cgSize, grid.frames[0].size)
    }

    func testCancellationUsesStoredIdentitiesInsteadOfCurrentIndexPathItem() {
        let oldURL = URL(string: "https://cdn.example.com/old.jpg")!
        let newURL = URL(string: "https://cdn.example.com/new.jpg")!
        var currentItem = item(primary: "old-message", images: [.init(primary: "old-image", url: oldURL)])
        let prefetcher = FakeChatCollectionContentPrefetcher()
        let coordinator = ChatCollectionPrefetchCoordinator(
            itemProvider: { _ in currentItem },
            contextProvider: { .empty() },
            prefetcher: prefetcher
        )
        let indexPath = IndexPath(item: 0, section: 0)

        coordinator.prefetchItems(at: [indexPath])
        currentItem = item(primary: "new-message", images: [.init(primary: "new-image", url: newURL)])
        coordinator.cancelPrefetchingForItems(at: [indexPath])

        let cancelled = prefetcher.cancelledResources()
        XCTAssertTrue(cancelled.contains(.image(identity: identity(.image, message: "old-message", reference: "old-image"), request: mediaRequest(url: oldURL))))
        XCTAssertFalse(cancelled.contains(.image(identity: identity(.image, message: "new-message", reference: "new-image"), request: mediaRequest(url: newURL))))
    }

    func testIndexPathShiftKeepsStableResourceUntilItsFinalOwnerCancels() {
        let url = URL(string: "https://cdn.example.com/stable.jpg")!
        let stableItem = item(primary: "stable-message", images: [.init(primary: "stable-image", url: url)])
        var currentSection = 0
        let prefetcher = FakeChatCollectionContentPrefetcher()
        let coordinator = ChatCollectionPrefetchCoordinator(
            itemProvider: { indexPath in
                indexPath.section == currentSection ? stableItem : nil
            },
            contextProvider: { .empty() },
            prefetcher: prefetcher
        )
        let oldIndexPath = IndexPath(item: 0, section: 0)
        let shiftedIndexPath = IndexPath(item: 0, section: 1)
        let resource = ChatCollectionPrefetchResource.image(
            identity: identity(.image, message: "stable-message", reference: "stable-image"),
            request: mediaRequest(url: url)
        )

        coordinator.prefetchItems(at: [oldIndexPath])
        currentSection = 1
        coordinator.prefetchItems(at: [shiftedIndexPath])
        coordinator.cancelPrefetchingForItems(at: [oldIndexPath])

        XCTAssertFalse(prefetcher.cancelledResources().contains(resource))

        coordinator.cancelPrefetchingForItems(at: [shiftedIndexPath])
        XCTAssertTrue(prefetcher.cancelledResources().contains(resource))
    }

    func testDisabledPhotoPreloadDoesNotRequestRemoteImages() throws {
        let remote = try XCTUnwrap(URL(string: "https://example.test/photo.jpg"))
        let local = URL(fileURLWithPath: "/tmp/outgoing-preview.jpg")
        var value = item(primary: "message", images: [.init(primary: "remote", url: remote), .init(primary: "local", url: local)])
        value.allowsAutomaticPhotos = false
        let resources = ChatCollectionPrefetchPlanner.resources(for: value, indexPath: IndexPath(item: 0, section: 0), context: .empty())
        let urls = resources.compactMap { resource -> URL? in
            guard case .image(_, let request) = resource else { return nil }
            return request.url
        }
        XCTAssertFalse(urls.contains(remote))
        XCTAssertTrue(urls.contains(local))
    }

    func testPrefetchRequestsIncludeDownsamplingCacheKeysForRenderedSize() throws {
        let imageURL = URL(string: "https://cdn.example.com/full-resolution.jpg")!
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: item(
                primary: "message",
                images: [.init(primary: "image", url: imageURL, size: .init(width: 1800, height: 1200))]
            ),
            indexPath: IndexPath(item: 0, section: 0),
            context: .empty(
                mediaContainerSize: ChatCollectionPrefetchSize(width: 180, height: 120),
                screenScale: 3
            )
        )

        let request = try XCTUnwrap(resources.compactMap { resource -> ChatCollectionPrefetchImageRequest? in
            if case .image(_, let request) = resource {
                return request
            }
            return nil
        }.first)
        XCTAssertEqual(request.displaySize, ChatCollectionPrefetchSize(width: 180, height: 120))
        XCTAssertEqual(request.pixelSize, ChatCollectionPrefetchSize(width: 540, height: 360))
        XCTAssertEqual(request.scale, 3)
        XCTAssertTrue(request.cacheKey.contains("540x360@3"))
    }

    func testImagePrefetchUsesPreviewURLWhileRetainingFullSourceIdentity() throws {
        let sourceURL = try XCTUnwrap(
            URL(string: "https://cdn.example.com/full-resolution.jpg")
        )
        let previewURL = try XCTUnwrap(
            URL(string: "https://cdn.example.com/bounded-preview.jpg")
        )
        let image = ChatCollectionPrefetchImageReference(
            primary: "image",
            url: sourceURL,
            previewURL: previewURL
        )
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: item(primary: "message", images: [image]),
            indexPath: IndexPath(item: 0, section: 0),
            context: .empty()
        )
        let request = try XCTUnwrap(
            resources.compactMap { resource -> ChatThumbnailRequest? in
                guard case .image(_, let request) = resource else {
                    return nil
                }
                return request
            }.first
        )

        XCTAssertEqual(image.url, sourceURL)
        XCTAssertEqual(request.url, previewURL)
    }

    func testLocalUploadPreviewPrefetchDoesNotAuthenticateTheLocalFileAsCiphertext() throws {
        let localURL = URL(fileURLWithPath: "/tmp/outgoing-preview.jpg")
        let descriptor = ChatEncryptedAttachmentDescriptor(
            metadata: ["encryption-key": "pending"], url: nil,
            owner: "owner@example.com", referenceIdentity: "image"
        )
        let image = ChatCollectionPrefetchImageReference(
            primary: "image", url: localURL, previewURL: localURL,
            encryptedAttachment: descriptor
        )
        let resources = ChatCollectionPrefetchPlanner.resources(
            for: item(primary: "message", images: [image]),
            indexPath: IndexPath(item: 0, section: 0), context: .empty()
        )
        let request = try XCTUnwrap(resources.compactMap { resource -> ChatThumbnailRequest? in
            guard case .image(_, let request) = resource else { return nil }
            return request
        }.first)

        XCTAssertEqual(request.url, localURL)
        XCTAssertNil(request.encryptedAttachment)
    }

    func testContentPrefetcherDoesNotStartDuplicateImageWork() {
        let imageURL = URL(string: "https://cdn.example.com/duplicate.jpg")!
        let pipeline = FakeChatCollectionThumbnailPipeline()
        let prefetcher = ChatCollectionContentPrefetcher(
            locationSnapshotPipeline: FakeChatLocationSnapshotProvider(),
            thumbnailPipeline: pipeline
        )
        let resource = ChatCollectionPrefetchResource.image(
            identity: identity(.image, message: "message", reference: "image"),
            request: mediaRequest(url: imageURL)
        )

        prefetcher.prefetch([resource])
        prefetcher.prefetch([resource])

        XCTAssertEqual(pipeline.requests.count, 1)
        XCTAssertEqual(prefetcher.activeImagePrefetchCount, 1)
    }

    func testCoordinatorCancelAllClearsImageAndLocationWork() {
        let imageURL = URL(string: "https://cdn.example.com/image.jpg")!
        let snapshotProvider = FakeChatLocationSnapshotProvider()
        let thumbnailPipeline = FakeChatCollectionThumbnailPipeline()
        let contentPrefetcher = ChatCollectionContentPrefetcher(
            locationSnapshotPipeline: snapshotProvider,
            thumbnailPipeline: thumbnailPipeline
        )
        let coordinator = ChatCollectionPrefetchCoordinator(
            itemProvider: { _ in
                self.item(
                    primary: "message",
                    images: [.init(primary: "image", url: imageURL)],
                    locations: [.init(primary: "loc", latitude: 51.5, longitude: -0.12, address: "London", geoURI: "geo:51.5,-0.12", snapshotURL: nil)]
                )
            },
            contextProvider: {
                ChatCollectionPrefetchContext(
                    locationSnapshotSize: ChatCollectionPrefetchSize(width: 220, height: 220)
                )
            },
            prefetcher: contentPrefetcher
        )

        coordinator.prefetchItems(at: [IndexPath(item: 0, section: 0)])
        XCTAssertEqual(contentPrefetcher.activeImagePrefetchCount, 1)
        XCTAssertEqual(contentPrefetcher.activeLocationSnapshotCount, 1)

        coordinator.cancelAll()

        XCTAssertEqual(thumbnailPipeline.subscriptions.first?.cancelCount, 1)
        XCTAssertEqual(contentPrefetcher.activeImagePrefetchCount, 0)
        XCTAssertEqual(contentPrefetcher.activeLocationSnapshotCount, 0)

        snapshotProvider.completeAll(with: .failure(.loadFailed))
        XCTAssertEqual(contentPrefetcher.activeLocationSnapshotCount, 0)
    }

    func testUploadingImagePrefetchUsesLocalFileURLUntilRemoteExists() throws {
        let localURL = URL(fileURLWithPath: "/tmp/uploading-local-image.jpg")
        let remoteURL = try XCTUnwrap(URL(string: "https://cdn.example.com/uploaded-image.jpg"))
        let uploading = mediaReference(primary: "uploading", localURL: localURL, remoteURL: nil)
        let uploaded = mediaReference(primary: "uploaded", localURL: localURL, remoteURL: remoteURL)

        XCTAssertEqual(ChatViewController.mapReferenceAttachments([uploading]).images.first?.url, localURL)
        XCTAssertEqual(ChatViewController.mapReferenceAttachments([uploaded]).images.first?.url, remoteURL)
    }

    func testUploadedImageKeepsLocalPreviewAndRemoteSource() throws {
        let localURL = URL(fileURLWithPath: "/tmp/outgoing-preview.jpg")
        let remoteURL = try XCTUnwrap(URL(string: "https://cdn.example.com/uploaded-image.jpg"))
        let reference = mediaReference(primary: "uploaded", localURL: localURL, remoteURL: remoteURL)
        reference.metadata?["thumbnail-uri"] = "data:image/jpeg;base64,/9j/2Q=="

        let image = try XCTUnwrap(ChatViewController.mapReferenceAttachments([reference]).images.first)

        XCTAssertEqual(image.previewUrl, localURL)
        XCTAssertEqual(image.url, remoteURL)
    }

    func testVideoReferencesPreserveUnknownDimensionsUntilLayout() {
        let missingDimensions = videoReference(primary: "missing-dimensions", dimensions: nil)
        let zeroDimensions = videoReference(primary: "zero-dimensions", dimensions: .zero)
        let negativeDimensions = videoReference(
            primary: "negative-dimensions",
            dimensions: CGSize(width: -1, height: -1)
        )

        XCTAssertNil(zeroDimensions.sizeInPx)
        XCTAssertNil(negativeDimensions.sizeInPx)

        let mapped = ChatViewController.mapReferenceAttachments([
            missingDimensions,
            zeroDimensions,
            negativeDimensions
        ])

        XCTAssertEqual(mapped.videos.map(\.size), [.zero, .zero, .zero])
    }

    func testStaleIndexPathsAfterDatasetShrinkDoNotPrefetchWrongContent() {
        let visibleURL = URL(string: "https://cdn.example.com/visible.jpg")!
        let prefetcher = FakeChatCollectionContentPrefetcher()
        let coordinator = ChatCollectionPrefetchCoordinator(
            itemProvider: { indexPath in
                indexPath.section == 0
                    ? self.item(primary: "visible", images: [.init(primary: "visible-image", url: visibleURL)])
                    : nil
            },
            contextProvider: { .empty() },
            prefetcher: prefetcher
        )

        coordinator.prefetchItems(at: [IndexPath(item: 0, section: 4)])

        XCTAssertTrue(prefetcher.prefetchedResources().isEmpty)
    }

    private func item(
        primary: String,
        owner: String = "owner@example.com",
        jid: String = "chat@example.com",
        avatarURL: URL? = nil,
        images: [ChatCollectionPrefetchImageReference] = [],
        videos: [ChatCollectionPrefetchVideoReference] = [],
        locations: [ChatCollectionPrefetchLocationReference] = [],
        contacts: [ChatCollectionPrefetchContactReference] = []
    ) -> ChatCollectionPrefetchItem {
        ChatCollectionPrefetchItem(
            messagePrimary: primary,
            owner: owner,
            jid: jid,
            avatarURL: avatarURL,
            images: images,
            videos: videos,
            locations: locations,
            contacts: contacts
        )
    }

    private func identity(
        _ kind: ChatCollectionPrefetchIdentity.Kind,
        message: String,
        reference: String
    ) -> ChatCollectionPrefetchIdentity {
        ChatCollectionPrefetchIdentity(
            kind: kind,
            messagePrimary: message,
            referencePrimary: reference
        )
    }

    private func mediaRequest(
        url: URL,
        size: ChatCollectionPrefetchSize = ChatCollectionPrefetchSize(width: 220, height: 220),
        scale: Double = 2
    ) -> ChatCollectionPrefetchImageRequest {
        ChatCollectionPrefetchImageRequest(url: url, displaySize: size, scale: scale, owner: "owner@example.com")
    }

    private func mediaReference(primary: String, localURL: URL, remoteURL: URL?) -> MessageReferenceStorageItem {
        let reference = MessageReferenceStorageItem()
        reference.primary = primary
        reference.kind = .media
        reference.mimeType = "image/jpeg"
        reference.metadata = ["media-type": "image/jpeg"]
        reference.localFileUrl = localURL
        reference.downloadUrl = remoteURL
        return reference
    }

    private func videoReference(primary: String, dimensions: CGSize?) -> MessageReferenceStorageItem {
        let reference = MessageReferenceStorageItem()
        reference.primary = primary
        reference.kind = .media
        reference.mimeType = "video/quicktime"
        var metadata: [String: Any] = ["media-type": "video/quicktime"]
        if let dimensions {
            metadata["width"] = Int(dimensions.width)
            metadata["height"] = Int(dimensions.height)
        }
        reference.metadata = metadata
        return reference
    }
}

private final class FakeChatCollectionContentPrefetcher: ChatCollectionContentPrefetching {
    private var prefetched: [Set<ChatCollectionPrefetchResource>] = []
    private var cancelled: [Set<ChatCollectionPrefetchResource>] = []

    func prefetch(_ resources: Set<ChatCollectionPrefetchResource>) {
        prefetched.append(resources)
    }

    func cancelPrefetching(_ resources: Set<ChatCollectionPrefetchResource>) {
        cancelled.append(resources)
    }

    func prefetchedResources() -> Set<ChatCollectionPrefetchResource> {
        prefetched.reduce(into: Set<ChatCollectionPrefetchResource>()) { partialResult, resources in
            partialResult.formUnion(resources)
        }
    }

    func cancelledResources() -> Set<ChatCollectionPrefetchResource> {
        cancelled.reduce(into: Set<ChatCollectionPrefetchResource>()) { partialResult, resources in
            partialResult.formUnion(resources)
        }
    }
}

private final class FakeChatCollectionThumbnailPipeline: ChatThumbnailServing {
    private(set) var requests: [ChatThumbnailRequest] = []
    private(set) var subscriptions: [FakeChatCollectionThumbnailSubscription] = []

    func acquire(
        _ request: ChatThumbnailRequest,
        consumer: ChatThumbnailConsumer,
        completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
    ) -> ChatThumbnailSubscription {
        let subscription = FakeChatCollectionThumbnailSubscription()
        requests.append(request)
        subscriptions.append(subscription)
        return subscription
    }
}

private final class FakeChatCollectionThumbnailSubscription: ChatThumbnailSubscription {
    private(set) var cancelCount = 0

    func cancel() {
        cancelCount += 1
    }
}

private final class FakeChatLocationSnapshotProvider: ChatLocationSnapshotServing {
    private var completions: [(Result<ChatLocationSnapshotDelivery, ChatLocationSnapshotPipelineError>) -> Void] = []
    private(set) var subscriptions: [FakeChatLocationSnapshotSubscription] = []

    @discardableResult
    func acquire(
        _ request: ChatLocationSnapshotRequest,
        consumer: ChatLocationSnapshotConsumer,
        completion: ((Result<ChatLocationSnapshotDelivery, ChatLocationSnapshotPipelineError>) -> Void)?
    ) -> ChatLocationSnapshotSubscription {
        let subscription = FakeChatLocationSnapshotSubscription()
        subscriptions.append(subscription)
        completions.append(completion ?? { _ in })
        return subscription
    }

    func completeAll(with result: Result<ChatLocationSnapshotDelivery, ChatLocationSnapshotPipelineError>) {
        let completions = completions
        self.completions.removeAll()
        completions.forEach { $0(result) }
    }
}

private final class FakeChatLocationSnapshotSubscription: ChatLocationSnapshotSubscription {
    private(set) var cancelCount = 0

    func cancel() {
        cancelCount += 1
    }
}
