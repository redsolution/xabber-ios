import UIKit
import XCTest
@testable import xabber

final class CloudStorageManagementTests: XCTestCase {
    func testCategoryLayoutMatchesAttachmentTypeScreenMetrics() {
        XCTAssertEqual(CloudStorageCategoryLayoutPolicy.spacing, InfoScreenFooterView.cellSpacing)
        XCTAssertEqual(CloudStorageCategoryLayoutPolicy.numberOfColumns, InfoScreenFooterView.numberOfCells)
        XCTAssertEqual(
            CloudStorageCategoryLayoutPolicy.sectionInsets,
            UIEdgeInsets(
                top: 12,
                left: InfoScreenFooterView.cellSpacing,
                bottom: 15,
                right: InfoScreenFooterView.cellSpacing
            )
        )
        XCTAssertEqual(
            CloudStorageCategoryLayoutPolicy.gridItemWidth(containerWidth: 390),
            119.33,
            accuracy: 0.001
        )
        XCTAssertEqual(CloudStorageCategoryLayoutPolicy.listItemWidth(containerWidth: 390), 374)
        XCTAssertEqual(CloudStorageCategoryLayoutPolicy.listItemHeight, 60)
    }

    func testCleanupOptionsAreExactlyRequestedTargets() {
        XCTAssertEqual(CloudStorageCleanupPolicy.supportedPercents, [25, 50, 75])
        XCTAssertTrue(CloudStorageCleanupPolicy.isEnabled(percent: 25, currentFreePercent: 24))
        XCTAssertFalse(CloudStorageCleanupPolicy.isEnabled(percent: 25, currentFreePercent: 25))
        XCTAssertTrue(CloudStorageCleanupPolicy.isEnabled(percent: 75, currentFreePercent: 74))
        XCTAssertFalse(CloudStorageCleanupPolicy.isEnabled(percent: 75, currentFreePercent: 75))
        XCTAssertTrue(CloudStorageCleanupPolicy.hasEnabledTarget(currentFreePercent: 74))
        XCTAssertFalse(CloudStorageCleanupPolicy.hasEnabledTarget(currentFreePercent: 75))
    }

    func testFreePercentageUsesRawQuotaAndClampsInvalidValues() {
        XCTAssertEqual(CloudStorageCleanupPolicy.freePercentage(quotaBytes: 1_000, usedBytes: 750), 25)
        XCTAssertEqual(CloudStorageCleanupPolicy.freePercentage(quotaBytes: 1_000, usedBytes: 1_500), 0)
        XCTAssertEqual(CloudStorageCleanupPolicy.freePercentage(quotaBytes: 1_000, usedBytes: -1), 100)
        XCTAssertEqual(CloudStorageCleanupPolicy.freePercentage(quotaBytes: 0, usedBytes: 100), 0)
        XCTAssertEqual(CloudStorageCleanupPolicy.freePercentage(quotaBytes: -1, usedBytes: 100), 0)
        XCTAssertEqual(CloudStorageCleanupPolicy.freePercentage(quotaBytes: Int.max, usedBytes: 1), 99)
    }

    func testOverviewCategoriesMatchReferenceOrderCopyIconsAndFilters() {
        let categories = CloudStorageOverviewCategory.allCases

        XCTAssertEqual(categories.map(\.rawValue), [
            "images", "videos", "voice", "calls", "files", "avatars"
        ])
        XCTAssertEqual(categories.map(\.title), [
            "Images", "Videos", "Voice messages", "Calls", "Files", "Avatars"
        ])
        XCTAssertEqual(categories.map(\.subtitle), [
            "Photos and pictures",
            "Video files",
            "Voice messages",
            "Call recordings",
            "Documents and files",
            "Account avatars"
        ])
        XCTAssertEqual(categories.map(\.systemImageName), [
            "photo.fill", "film.fill", "mic.fill", "phone.fill", "doc.fill", "camera.fill"
        ])
        XCTAssertEqual(categories.map { $0.fileFilter?.rawValue }, [
            "image", "video", "voice", "audio", "file", nil
        ])
    }

    func testQuotaRowsUseRawCountsAndSeparateVoiceFromCalls() {
        let item = AccountQuotaStorageItem()
        item.imagesBytes = 1_024
        item.imagesCount = 2
        item.videosBytes = 2_048
        item.videosCount = 3
        item.filesBytes = 3_072
        item.filesCount = 4
        item.audioBytes = 99_999
        item.audioCount = 99
        item.voicesBytes = 4_096
        item.voicesCount = 5
        item.avatarsBytes = 5_120
        item.avatarsCount = 6

        let rows = CloudStorageQuotaCategoryPresentation.rows(from: item)

        XCTAssertEqual(rows["images"], .init(count: 2, bytes: 1_024))
        XCTAssertEqual(rows["videos"], .init(count: 3, bytes: 2_048))
        XCTAssertEqual(rows["voice"], .init(count: 5, bytes: 4_096))
        XCTAssertEqual(rows["calls"], .init(count: 99, bytes: 99_999))
        XCTAssertEqual(rows["files"], .init(count: 4, bytes: 3_072))
        XCTAssertEqual(rows["avatars"], .init(count: 6, bytes: 5_120))
        XCTAssertEqual(rows["voice"]?.detailText, "5 \u{00b7} 4.00 KiB")
        XCTAssertEqual(rows["calls"]?.sizeText, "97.66 KiB")
    }

    func testCategoryGridShowsSixVisibleSquareIconTilesAndRoutesSelection() throws {
        let cell = CloudStorageCategoryGridCell(style: .default, reuseIdentifier: nil)
        var selected: CloudStorageOverviewCategory?

        cell.configure(
            items: CloudStorageOverviewCategory.allCases.map {
                CloudStorageCategoryGridItem(category: $0, value: "12 MB")
            },
            onSelect: { selected = $0 }
        )

        XCTAssertEqual(cell.categoryTiles.count, 6)
        XCTAssertEqual(cell.categoryRowCount, 3)
        let callsTile = try XCTUnwrap(cell.categoryTiles.first { $0.category == .calls })
        XCTAssertEqual(callsTile.titleText, "Calls")
        XCTAssertEqual(callsTile.valueText, "12 MB")
        XCTAssertEqual(callsTile.iconSize, CGSize(width: 36, height: 36))
        XCTAssertEqual(callsTile.accessibilityIdentifier, "cloudStorage.category.calls")
        XCTAssertEqual(callsTile.backgroundColor, .tertiarySystemGroupedBackground)
        XCTAssertEqual(callsTile.layer.borderWidth, 0)
        XCTAssertNil(callsTile.layer.borderColor)

        callsTile.sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, .calls)
    }

    func testWholeCategoryCardSurfaceBelongsToTileControl() throws {
        let cell = CloudStorageCategoryGridCell(style: .default, reuseIdentifier: nil)
        cell.configure(
            items: [CloudStorageCategoryGridItem(category: .images, value: "12 MB")],
            onSelect: { _ in }
        )
        let tile = try XCTUnwrap(cell.categoryTiles.first)
        let fittingSize = CGSize(width: 350, height: UIView.layoutFittingCompressedSize.height)
        let height = cell.contentView.systemLayoutSizeFitting(
            fittingSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        cell.frame = CGRect(x: 0, y: 0, width: 350, height: height)
        cell.contentView.frame = cell.bounds
        cell.layoutIfNeeded()

        let points = [
            CGPoint(x: 4, y: 4),
            CGPoint(x: 30, y: tile.bounds.midY),
            CGPoint(x: tile.bounds.midX, y: tile.bounds.midY),
            CGPoint(x: tile.bounds.maxX - 4, y: tile.bounds.maxY - 4)
        ]

        for point in points {
            let hitView = tile.hitTest(point, with: nil)
            XCTAssertTrue(
                hitView === tile,
                "point=\(point), bounds=\(tile.bounds), hidden=\(tile.isHidden), enabled=\(tile.isUserInteractionEnabled), alpha=\(tile.alpha), hit=\(String(describing: hitView))"
            )
        }
    }

    func testOverviewBuildsAllCategoriesInsideOneSection() {
        let controller = CloudStorageViewController()
        controller.jid = "owner@example.com"
        controller.rebuildDatasource()

        let categorySections = controller.datasource.filter { section in
            section.children.contains { $0.key == "category_grid" }
        }

        XCTAssertEqual(categorySections.count, 1)
        XCTAssertEqual(categorySections.first?.children.count, 1)

        let freeUpSpace = controller.datasource
            .flatMap(\.children)
            .first { $0.key == "delete_files" }
        XCTAssertEqual(freeUpSpace?.title, "Free up space")
        XCTAssertNil(controller.datasource.flatMap(\.children).first { $0.key == "storage_upsell" })
    }

    @MainActor
    func testIncreaseStorageOpensConfiguredAccountPageForViewedOwner() throws {
        let manager = CommonConfigManager.shared
        let originalConfig = manager.config
        defer { manager.config = originalConfig }
        manager.config.support_xabber_account = true
        manager.config.support_subscribtions = false
        manager.config.xabber_account_url = "https://account.example.test:8443/"
        manager.config.xabber_account_storage_url = "https://account.example.test:8443/cabinet/#/storage/"
        let expectedURL = "https://account.example.test:8443/cabinet/storage/?platform=ios&theme=light"

        let controller = CloudStorageViewController()
        controller.jid = "owner@example.com"
        let navigationController = CloudStorageNavigationSpy(rootViewController: controller)
        controller.rebuildDatasource()

        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let button = try XCTUnwrap(increaseStorageControl(in: cell))
        XCTAssertFalse(button.isHidden)
        button.sendActions(for: .touchUpInside)

        let accountController = try XCTUnwrap(navigationController.openedAccount)
        XCTAssertEqual(accountController.owner, controller.jid)
        XCTAssertEqual(accountController.jid, controller.jid)
        XCTAssertEqual(accountController.initialURL?.absoluteString, expectedURL)
        XCTAssertEqual(XabberAccountWebViewController().initialURL?.absoluteString, "https://account.example.test:8443/?platform=ios&theme=light")
    }

    @MainActor
    func testIncreaseStorageIsHiddenWhenXabberAccountIsDisabled() throws {
        let manager = CommonConfigManager.shared
        let originalConfig = manager.config
        defer { manager.config = originalConfig }
        manager.config.support_xabber_account = false
        manager.config.support_subscribtions = true
        manager.config.xabber_account_url = "https://account.example.test/"

        let controller = CloudStorageViewController()
        controller.jid = "owner@example.com"
        controller.rebuildDatasource()

        let cell = controller.tableView(controller.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        XCTAssertTrue(try XCTUnwrap(increaseStorageControl(in: cell)).isHidden)
    }

    func testAccountStorageURLFallsBackToTheConfiguredCabinetForOlderConfigs() {
        var config = CommonConfigManager.shared.config
        config.xabber_account_url = "https://account.example.test:8443/cabinet"
        config.xabber_account_storage_url = nil

        XCTAssertEqual(config.xabberAccountStorageURL?.absoluteString, "https://account.example.test:8443/cabinet/storage/")
    }

    func testAccountStorageURLKeepsTheCabinetOriginWhenTheOverrideChangesThePort() {
        var config = CommonConfigManager.shared.config
        config.xabber_account_url = "https://account.example.test:8443/"
        config.xabber_account_storage_url = "https://account.example.test/#/storage/"

        XCTAssertEqual(config.xabberAccountStorageURL?.absoluteString, "https://account.example.test:8443/storage/")
    }

    // #89402: the cabinet uses path routes; a page is a path under the base.
    func testCabinetPagesArePathsUnderTheConfiguredBase() {
        var config = CommonConfigManager.shared.config
        config.xabber_account_url = "https://testrun.xabber.com:8084/"
        XCTAssertEqual(config.xabberAccountURL()?.absoluteString, "https://testrun.xabber.com:8084/")
        XCTAssertEqual(config.xabberAccountURL(.billing)?.absoluteString, "https://testrun.xabber.com:8084/billing/")
        XCTAssertEqual(config.xabberAccountURL(.addStorage)?.absoluteString, "https://testrun.xabber.com:8084/feature/add-storage/")
        XCTAssertEqual(config.xabberAccountURL(.storage, query: [URLQueryItem(name: "add", value: "1")])?.absoluteString,
                       "https://testrun.xabber.com:8084/storage/?add=1")

        config.xabber_account_url = "https://example.test/cabinet"
        XCTAssertEqual(config.xabberAccountURL(.email)?.absoluteString, "https://example.test/cabinet/email/")

        config.xabber_account_url = "http://example.test/"
        XCTAssertNil(config.xabberAccountURL(.billing))
    }

    func testAPathFormStorageOverrideIsUsedAsIs() {
        var config = CommonConfigManager.shared.config
        config.xabber_account_url = "https://account.example.test/"
        config.xabber_account_storage_url = "https://account.example.test/storage/?add=1"
        XCTAssertEqual(config.xabberAccountStorageURL?.absoluteString, "https://account.example.test/storage/?add=1")
    }

    @MainActor
    private func increaseStorageControl(in view: UIView) -> UIControl? {
        if view.accessibilityIdentifier == "cloudStorage.increaseStorage" {
            return view as? UIControl
        }
        for subview in view.subviews {
            if let control = increaseStorageControl(in: subview) {
                return control
            }
        }
        return nil
    }

    func testCategoryGridHasDeterministicHeightAtPhoneWidth() {
        let cell = CloudStorageCategoryGridCell(style: .default, reuseIdentifier: nil)
        cell.configure(
            items: CloudStorageOverviewCategory.allCases.map {
                CloudStorageCategoryGridItem(category: $0, value: "12 MB")
            },
            onSelect: { _ in }
        )

        let size = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: 350, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )

        XCTAssertGreaterThan(size.height, 240)
    }

    func testPagedLoaderRequestsPagesSequentiallyAndRemovesDuplicateIDs() {
        let loader = CloudStoragePagedLoader()
        var requestedPages: [Int] = []
        var result: Result<[NSDictionary], CloudStorageListLoadError>?

        loader.loadAll(fetchPage: { page, completion in
            requestedPages.append(page)
            switch page {
            case 1:
                completion(.success(.init(
                    items: [["id": 1], ["id": 2]],
                    totalObjects: 4,
                    objectsPerPage: 2,
                    totalPages: 3,
                    page: page
                )))
            case 2:
                completion(.success(.init(
                    items: [["id": 2], ["id": 3]],
                    totalObjects: 4,
                    objectsPerPage: 2,
                    totalPages: 3,
                    page: page
                )))
            default:
                completion(.success(.init(
                    items: [["id": 4]],
                    totalObjects: 4,
                    objectsPerPage: 2,
                    totalPages: 3,
                    page: page
                )))
            }
        }, completion: { result = $0 })

        XCTAssertEqual(requestedPages, [1, 2, 3])
        XCTAssertEqual(try? result?.get().compactMap { $0["id"] as? Int }, [1, 2, 3, 4])
    }

    func testPagedLoaderCompletesForEmptyStorage() {
        let loader = CloudStoragePagedLoader()
        var result: Result<[NSDictionary], CloudStorageListLoadError>?

        loader.loadAll(fetchPage: { page, completion in
            completion(.success(.init(
                items: [],
                totalObjects: 0,
                objectsPerPage: 50,
                totalPages: 0,
                page: page
            )))
        }, completion: { result = $0 })

        XCTAssertEqual(try? result?.get().count, 0)
    }

    func testPagedLoaderStopsAtFirstFailureAndCompletesOnce() {
        let loader = CloudStoragePagedLoader()
        var requestedPages: [Int] = []
        var completions = 0
        var receivedError: CloudStorageListLoadError?

        loader.loadAll(fetchPage: { page, completion in
            requestedPages.append(page)
            if page == 1 {
                completion(.success(.init(
                    items: [["id": 1]],
                    totalObjects: 3,
                    objectsPerPage: 1,
                    totalPages: 3,
                    page: page
                )))
            } else {
                completion(.failure(.server(statusCode: 500)))
            }
        }, completion: { result in
            completions += 1
            if case .failure(let error) = result {
                receivedError = error
            }
        })

        XCTAssertEqual(requestedPages, [1, 2])
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(receivedError, .server(statusCode: 500))
    }

    func testIncrementalPagerPublishesFirstPageWithoutRequestingTheNextPage() {
        let cache = CloudStorageGalleryMemoryCache(maximumAge: 300)
        let key = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .images
        )
        var requestedPages: [Int] = []
        let pager = CloudStorageIncrementalPager(cacheKey: key, cache: cache) { page, completion in
            requestedPages.append(page)
            completion(.success(.init(
                items: [["id": 1], ["id": 2]],
                totalObjects: 4,
                objectsPerPage: 2,
                totalPages: 2,
                page: page
            )))
            return nil
        }

        pager.start()

        XCTAssertEqual(requestedPages, [1])
        XCTAssertEqual(pager.state.items.compactMap { $0["id"] as? Int }, [1, 2])
        XCTAssertEqual(pager.state.currentPage, 1)
        XCTAssertEqual(pager.state.totalPages, 2)
        XCTAssertTrue(pager.state.canLoadNextPage)
        XCTAssertEqual(pager.state.indicator, .none)
    }

    func testIncrementalPagerAppendsAndDeduplicatesOnlyWhenNextPageIsRequested() {
        let cache = CloudStorageGalleryMemoryCache(maximumAge: 300)
        let key = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .images
        )
        var requestedPages: [Int] = []
        let pager = CloudStorageIncrementalPager(cacheKey: key, cache: cache) { page, completion in
            requestedPages.append(page)
            let values: [NSDictionary] = page == 1
                ? [["id": 1], ["id": 2]]
                : [["id": 2], ["id": 3]]
            completion(.success(.init(
                items: values,
                totalObjects: 3,
                objectsPerPage: 2,
                totalPages: 2,
                page: page
            )))
            return nil
        }

        pager.start()
        pager.loadNextPageIfNeeded()

        XCTAssertEqual(requestedPages, [1, 2])
        XCTAssertEqual(pager.state.items.compactMap { $0["id"] as? Int }, [1, 2, 3])
        XCTAssertFalse(pager.state.canLoadNextPage)
    }

    func testIncrementalPagerKeepsLoadedItemsAndRetriesOnlyFailedLaterPage() {
        let cache = CloudStorageGalleryMemoryCache(maximumAge: 300)
        let key = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .files
        )
        var requestedPages: [Int] = []
        var pageTwoAttempts = 0
        let pager = CloudStorageIncrementalPager(cacheKey: key, cache: cache) { page, completion in
            requestedPages.append(page)
            if page == 1 {
                completion(.success(.init(
                    items: [["id": 1]],
                    totalObjects: 2,
                    objectsPerPage: 1,
                    totalPages: 2,
                    page: page
                )))
            } else {
                pageTwoAttempts += 1
                if pageTwoAttempts == 1 {
                    completion(.failure(.transport))
                } else {
                    completion(.success(.init(
                        items: [["id": 2]],
                        totalObjects: 2,
                        objectsPerPage: 1,
                        totalPages: 2,
                        page: page
                    )))
                }
            }
            return nil
        }

        pager.start()
        pager.loadNextPageIfNeeded()

        XCTAssertEqual(pager.state.items.compactMap { $0["id"] as? Int }, [1])
        XCTAssertEqual(pager.state.failedPage, 2)
        XCTAssertEqual(pager.state.indicator, .nextPageRetry)

        pager.retryFailedPage()

        XCTAssertEqual(requestedPages, [1, 2, 2])
        XCTAssertEqual(pager.state.items.compactMap { $0["id"] as? Int }, [1, 2])
        XCTAssertNil(pager.state.failedPage)
    }

    func testIncrementalPagerShowsCachedContentWhileRefreshingFirstPage() throws {
        var now = Date(timeIntervalSince1970: 100)
        let cache = CloudStorageGalleryMemoryCache(maximumAge: 300, now: { now })
        let key = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "premium|gallery.example",
            category: .videos
        )
        cache.store(
            .init(items: [["id": 7]], currentPage: 1, totalPages: 2),
            for: key
        )
        var heldCompletion: ((Result<CloudStorageListPage, CloudStorageListLoadError>) -> Void)?
        let pager = CloudStorageIncrementalPager(cacheKey: key, cache: cache) { _, completion in
            heldCompletion = completion
            return nil
        }

        now.addTimeInterval(10)
        pager.start()

        XCTAssertEqual(pager.state.items.compactMap { $0["id"] as? Int }, [7])
        XCTAssertTrue(pager.state.isShowingCachedContent)
        XCTAssertEqual(pager.state.loadingPage, 1)
        XCTAssertEqual(pager.state.indicator, .none)

        try XCTUnwrap(heldCompletion)(.failure(.transport))

        XCTAssertEqual(pager.state.items.compactMap { $0["id"] as? Int }, [7])
        XCTAssertEqual(pager.state.failedPage, 1)
        XCTAssertEqual(pager.state.indicator, .refreshRetry)
    }

    func testIncrementalPagerCancellationCancelsTransportAndRejectsLateCompletion() throws {
        let cache = CloudStorageGalleryMemoryCache(maximumAge: 300)
        let key = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .avatars
        )
        let cancellation = CloudStorageGalleryTestCancellation()
        var heldCompletion: ((Result<CloudStorageListPage, CloudStorageListLoadError>) -> Void)?
        let pager = CloudStorageIncrementalPager(cacheKey: key, cache: cache) { _, completion in
            heldCompletion = completion
            return cancellation
        }

        pager.start()
        pager.cancel()
        try XCTUnwrap(heldCompletion)(.success(.init(
            items: [["id": 99]],
            totalObjects: 1,
            objectsPerPage: 50,
            totalPages: 1,
            page: 1
        )))

        XCTAssertTrue(cancellation.wasCancelled)
        XCTAssertTrue(pager.state.items.isEmpty)
        XCTAssertFalse(pager.state.isLoading)
    }

    func testGalleryCacheIsScopedAndExpires() {
        var now = Date(timeIntervalSince1970: 100)
        let cache = CloudStorageGalleryMemoryCache(maximumAge: 30, now: { now })
        let images = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .images
        )
        let videos = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .videos
        )
        cache.store(.init(items: [["id": 1]], currentPage: 1, totalPages: 1), for: images)

        XCTAssertEqual(cache.snapshot(for: images)?.items.count, 1)
        XCTAssertNil(cache.snapshot(for: videos))

        now.addTimeInterval(31)
        XCTAssertNil(cache.snapshot(for: images))
    }

    func testGalleryCacheInvalidatesAffectedGalleryAndThenAllOwnerGalleries() {
        let notificationCenter = NotificationCenter()
        let cache = CloudStorageGalleryMemoryCache(
            maximumAge: 300,
            notificationCenter: notificationCenter
        )
        let basicImages = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "basic|gallery.example",
            category: .images
        )
        let premiumImages = CloudStorageGalleryCacheKey(
            owner: "owner@example.com",
            galleryIdentity: "premium|gallery.example",
            category: .images
        )
        cache.store(.init(items: [["id": 1]], currentPage: 1, totalPages: 1), for: basicImages)
        cache.store(.init(items: [["id": 2]], currentPage: 1, totalPages: 1), for: premiumImages)

        notificationCenter.post(
            name: .cloudStorageContentDidChange,
            object: nil,
            userInfo: [
                "jid": "owner@example.com",
                "galleryIdentity": "basic|gallery.example"
            ]
        )

        XCTAssertNil(cache.snapshot(for: basicImages))
        XCTAssertNotNil(cache.snapshot(for: premiumImages))

        notificationCenter.post(
            name: .cloudStorageGalleryDidChange,
            object: nil,
            userInfo: ["jid": "owner@example.com"]
        )

        XCTAssertNil(cache.snapshot(for: premiumImages))
    }

    func testDeferredCancellationCancelsRequestInstalledAfterOwnerCancellation() {
        let deferred = CloudStorageDeferredRequestCancellation()
        let request = CloudStorageGalleryTestCancellation()

        deferred.cancel()
        deferred.install(request)

        XCTAssertTrue(request.wasCancelled)
    }

    func testCloudStorageListRequestPolicyIsBoundedAndNeverRetries4xxOrCancellation() {
        XCTAssertEqual(CloudStorageListRequestPolicy.timeoutInterval, 15)
        XCTAssertEqual(CloudStorageListRequestPolicy.retryLimit, 1)
        XCTAssertTrue(CloudStorageListRequestPolicy.shouldRetry(
            method: .get,
            statusCode: 503,
            urlErrorCode: nil,
            retryCount: 0
        ))
        XCTAssertTrue(CloudStorageListRequestPolicy.shouldRetry(
            method: .get,
            statusCode: nil,
            urlErrorCode: .timedOut,
            retryCount: 0
        ))
        XCTAssertFalse(CloudStorageListRequestPolicy.shouldRetry(
            method: .get,
            statusCode: 401,
            urlErrorCode: nil,
            retryCount: 0
        ))
        XCTAssertFalse(CloudStorageListRequestPolicy.shouldRetry(
            method: .get,
            statusCode: nil,
            urlErrorCode: .cancelled,
            retryCount: 0
        ))
        XCTAssertFalse(CloudStorageListRequestPolicy.shouldRetry(
            method: .post,
            statusCode: 503,
            urlErrorCode: nil,
            retryCount: 0
        ))
        XCTAssertFalse(CloudStorageListRequestPolicy.shouldRetry(
            method: .get,
            statusCode: 503,
            urlErrorCode: nil,
            retryCount: 1
        ))
        XCTAssertEqual(CloudStorageListRequestPolicy.retryDelay(randomUnit: 0), 0.4)
        XCTAssertEqual(CloudStorageListRequestPolicy.retryDelay(randomUnit: 1), 0.8)
    }

    func testCloudStorageFilesRequestCarriesBoundedTimeoutPaginationAndCorrelation() throws {
        let request = try XCTUnwrap(AlamofireCloudStorageQuotaAPIClient.filesRequest(
            baseURL: URL(string: "https://storage.example/api/")!,
            token: "secret-token",
            filter: .images,
            page: 3,
            traceID: "trace-123"
        ))

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.timeoutInterval, 15)
        XCTAssertEqual(request.url?.absoluteString, "https://storage.example/api/v1/files/?type=image&page=3")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Xabber-Trace-ID"), "trace-123")
    }

    func testCloudStorageStatsRequestCarriesBoundedTimeoutAndCorrelation() throws {
        let request = try XCTUnwrap(AlamofireCloudStorageQuotaAPIClient.statsRequest(
            baseURL: URL(string: "https://storage.example/api/")!,
            token: "secret-token",
            traceID: "stats-trace-123"
        ))

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.timeoutInterval, 15)
        XCTAssertEqual(request.url?.absoluteString, "https://storage.example/api/v1/files/stats/")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Xabber-Trace-ID"), "stats-trace-123")
    }

    func testItemMapperHandlesNSNumberSizeAndClassifiesContextBeforeMime() throws {
        let payload: NSDictionary = [
            "id": NSNumber(value: 42),
            "file": "https://gallery.example/avatar.jpg",
            "name": "avatar.jpg",
            "size": NSNumber(value: 2_048),
            "media_type": "image/jpeg",
            "context": "avatar",
            "created_at": "2026-08-13T10:20:30.000+0000"
        ]

        let item = try XCTUnwrap(CloudStorageItemPresentation.make(from: payload))

        XCTAssertEqual(item.fileId, 42)
        XCTAssertEqual(item.kind, .avatar)
        XCTAssertEqual(item.size, "2.00 KiB")
    }

    func testItemMapperUsesSafePlaceholdersForOptionalFileFields() throws {
        let payload: NSDictionary = [
            "id": "7",
            "file": "https://gallery.example/file",
            "media_type": "application/octet-stream"
        ]

        let item = try XCTUnwrap(CloudStorageItemPresentation.make(from: payload, preferredType: .file))

        XCTAssertEqual(item.fileId, 7)
        XCTAssertEqual(item.fileName, "File")
        XCTAssertEqual(item.size, "0 B")
    }

    func testItemGroupingKeepsEveryCloudStorageCategory() {
        func payload(
            id: Int,
            path: String,
            mediaType: String,
            context: String? = nil
        ) -> NSDictionary {
            var value: [String: Any] = [
                "id": id,
                "file": "https://gallery.example/\(path)",
                "media_type": mediaType,
                "created_at": "2026-08-13T10:20:30Z"
            ]
            value["context"] = context
            return value as NSDictionary
        }

        let groups = CloudStorageItemPresentation.grouped([
            payload(id: 1, path: "image.jpg", mediaType: "image/jpeg"),
            payload(id: 2, path: "video.mp4", mediaType: "video/mp4"),
            payload(id: 3, path: "document.pdf", mediaType: "application/pdf"),
            payload(id: 4, path: "voice.ogg", mediaType: "audio/ogg", context: "voice"),
            payload(id: 5, path: "avatar.jpg", mediaType: "image/jpeg", context: "avatar")
        ])

        XCTAssertEqual(groups.compactMap { $0.first?.kind }, [
            .image, .video, .file, .voice, .avatar
        ])
    }
}

private final class CloudStorageGalleryTestCancellation: CloudStorageRequestCancelling {
    private(set) var wasCancelled = false

    func cancel() {
        wasCancelled = true
    }
}

private final class CloudStorageNavigationSpy: UINavigationController {
    private(set) var openedAccount: XabberAccountWebViewController?

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        if let account = viewController as? XabberAccountWebViewController {
            openedAccount = account
        } else {
            super.pushViewController(viewController, animated: animated)
        }
    }
}
