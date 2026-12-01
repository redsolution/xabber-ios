import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatStickerPickerTests: XCTestCase {
    private let manifestURL = URL(string: "https://stickers.example.com/owls/pack.xml")!
    private let owner = "first@example.com"

    func testInlinePickerUsesSystemGlassForItsToolbarAndGrid() throws {
        let panel = ChatStickerPickerViewController(
            owner: owner, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        panel.loadViewIfNeeded()
        panel.updatePanelSurface(reduceTransparency: false)

        let surface = try XCTUnwrap(panel.view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        if #available(iOS 26.0, *), panel.traitCollection.userInterfaceIdiom != .phone {
            XCTAssertTrue(surface.effect is UIGlassEffect)
        } else {
            XCTAssertTrue(surface.effect is UIBlurEffect)
        }
        XCTAssertEqual(panel.view.backgroundColor, UIColor.clear)
        XCTAssertEqual(surface.backgroundColor, UIColor.clear)
        XCTAssertNotNil(viewWithIdentifier("chat.stickers.keyboard", in: surface.contentView))
        XCTAssertNotNil(viewWithIdentifier("chat.stickers.picker", in: surface.contentView))
    }

    func testInlinePickerBecomesOpaqueWhenTransparencyIsReduced() throws {
        let panel = ChatStickerPickerViewController(
            owner: owner, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        panel.loadViewIfNeeded()

        panel.updatePanelSurface(reduceTransparency: true)

        let surface = try XCTUnwrap(panel.view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        XCTAssertEqual(surface.backgroundColor, UIColor.secondarySystemBackground)
        XCTAssertEqual(surface.contentView.backgroundColor, UIColor.secondarySystemBackground)

        panel.updatePanelSurface(reduceTransparency: false)

        XCTAssertNotNil(surface.effect)
        XCTAssertEqual(surface.backgroundColor, UIColor.clear)
        XCTAssertEqual(surface.contentView.backgroundColor, UIColor.clear)
    }

    func testInlinePickerButtonsUseApplicationColor() throws {
        let panel = ChatStickerPickerViewController(
            owner: owner, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        let host = UIView()
        host.tintColor = .secondaryLabel
        host.addSubview(panel.view)
        let appTint = AppearanceCoordinator.shared.snapshot(for: panel.traitCollection).accent.uiColor
        let buttonIDs = [
            "chat.stickers.add_packs",
            "chat.stickers.settings",
            "chat.stickers.keyboard",
            "chat.stickers.collapse"
        ] + ChatStickerStarterPack.all.map { "chat.stickers.install.\($0.id)" }

        for id in buttonIDs {
            let button = try XCTUnwrap(viewWithIdentifier(id, in: panel.view) as? UIButton)
            XCTAssertEqual(button.tintColor.resolvedColor(with: button.traitCollection), appTint, id)
            XCTAssertEqual(button.configuration?.baseForegroundColor?.resolvedColor(with: button.traitCollection), appTint, id)
        }
    }

    func testManifestPreservesEmojiMetadataAndEscapesFilenames() throws {
        let pack = try ChatStickerPackManifest.parse(Data(xml(version: 2).utf8), url: manifestURL)
        let entry = try XCTUnwrap(pack.stickers.first)

        XCTAssertEqual(pack.manifestURL, manifestURL)
        XCTAssertEqual(pack.version, 2)
        XCTAssertEqual(pack.coverURL?.absoluteString, "https://stickers.example.com/owls/cover.webp")
        XCTAssertEqual(entry.imageURL.absoluteString, "https://stickers.example.com/owls/Daffodil%20%23%201.webp")
        XCTAssertEqual(entry.name, "Daffodil")
        XCTAssertEqual(entry.emojis, ["🦉", "💐"])
        XCTAssertEqual(entry.width, 512)
        XCTAssertEqual(entry.descriptor(preferredEmoji: "💐").emoji, "💐")
    }

    func testStickerGridExtendsToPanelBottomWithSafeAreaAsScrollInset() throws {
        let panel = ChatStickerPickerViewController(
            owner: owner, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        panel.additionalSafeAreaInsets.bottom = 34
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 344))
        window.rootViewController = panel
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        panel.view.layoutIfNeeded()
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let bottomSafeArea = panel.view.safeAreaInsets.bottom

        XCTAssertGreaterThan(bottomSafeArea, 0)
        XCTAssertEqual(grid.convert(grid.bounds, to: panel.view).maxY, panel.view.bounds.maxY, accuracy: 0.5)
        XCTAssertEqual(grid.adjustedContentInset.bottom, bottomSafeArea)
        XCTAssertEqual(grid.verticalScrollIndicatorInsets.bottom, bottomSafeArea)
    }

    func testStickerGridShowsLargerTilesOnPhoneAndFitsMoreTilesOnTablet() throws {
        let panel = ChatStickerPickerViewController(
            owner: owner, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let layout = try XCTUnwrap(grid.collectionViewLayout as? UICollectionViewFlowLayout)

        func visibleColumns(at width: CGFloat) -> Int {
            grid.bounds.size.width = width
            let tile = panel.collectionView(grid, layout: layout, sizeForItemAt: IndexPath(item: 0, section: 0))
            XCTAssertGreaterThan(tile.width, 100)
            let available = width - layout.sectionInset.left - layout.sectionInset.right
            return Int((available + layout.minimumInteritemSpacing) / (tile.width + layout.minimumInteritemSpacing))
        }

        XCTAssertEqual(visibleColumns(at: 390), 3)
        XCTAssertGreaterThan(visibleColumns(at: 768), 3)
    }

    func testManifestRejectsExternalEntitiesAndUnsafeMediaURLs() {
        let externalEntity = """
        <!DOCTYPE sticker-pack [<!ENTITY content SYSTEM 'file:///private/stickers'>]>
        <sticker-pack name="Unsafe"><stickers><sticker name="&content;"/></stickers></sticker-pack>
        """
        let unsafeURL = xml(version: 1, fileURL: "file:///private/secrets.webp")

        XCTAssertThrowsError(try ChatStickerPackManifest.parse(Data(externalEntity.utf8), url: manifestURL))
        XCTAssertThrowsError(try ChatStickerPackManifest.parse(Data(unsafeURL.utf8), url: manifestURL))
        XCTAssertNil(ChatStickerPackManifest.manifestURL("https://user:pass@stickers.example.com/pack.xml"))
    }

    func testInstallPersistsPerOwnerAndRefreshCannotDowngrade() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        var version = 3
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in Data(self.xml(version: version).utf8) }

        try await catalogue.install(manifestURL, owner: owner)
        version = 2
        try await catalogue.install(manifestURL, owner: owner)

        let restored = ChatStickerCatalogue(defaults: defaults) { _, _ in throw ChatStickerPackManifest.Failure.invalidManifest }
        XCTAssertEqual(restored.installed(for: owner).map(\.version), [3])
        XCTAssertTrue(restored.installed(for: "second@example.com").isEmpty)
        try restored.remove(manifestURL, owner: owner)
        XCTAssertTrue(catalogue.installed(for: owner).isEmpty)
    }

    func testSuggestionsMatchALoneEmojiAndKeepAlternatives() throws {
        let pack = try ChatStickerPackManifest.parse(Data(xml(version: 1, secondSticker: true).utf8), url: manifestURL)

        XCTAssertEqual(ChatStickerSuggestion.matches(text: " 🦉 ", packs: [pack]).map(\.name), ["Daffodil", "Owl"])
        XCTAssertTrue(ChatStickerSuggestion.matches(text: "Hello 🦉", packs: [pack]).isEmpty)
        XCTAssertTrue(ChatStickerSuggestion.matches(text: "🦉🦉", packs: [pack]).isEmpty)
        XCTAssertTrue(ChatStickerSuggestion.matches(text: "x", packs: [pack]).isEmpty)
    }

    func testStickerThumbnailResumesCancelledRequestAndRetainsRenderedImage() async throws {
        let pack = try ChatStickerPackManifest.parse(Data(xml(version: 1).utf8), url: manifestURL)
        let sticker = try XCTUnwrap(pack.stickers.first)
        let pipeline = PickerThumbnailPipeline()
        let view = ChatStickerThumbnailView(thumbnails: pipeline)
        let imageSize = CGSize(width: 8, height: 8)
        let image = UIGraphicsImageRenderer(size: imageSize).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: imageSize))
        }
        view.load(sticker, owner: owner, size: 72)
        let original = pipeline.request

        view.pauseThumbnailLoad()
        pipeline.complete(image)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertNil(view.inlineThumbnail(for: sticker), "A cancelled request must not change the binding")

        view.resumeThumbnailLoad()
        view.resumeThumbnailLoad()
        XCTAssertEqual(pipeline.acquisitionCount, 2)
        XCTAssertEqual(pipeline.request, original)
        pipeline.complete(image)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        view.pauseThumbnailLoad()
        view.resumeThumbnailLoad()
        XCTAssertNotNil(view.inlineThumbnail(for: sticker))
        XCTAssertEqual(pipeline.acquisitionCount, 2)
    }

    func testInstalledStickerThumbnailReplacesEmojiUsingStickerRoute() async throws {
        let pack = try ChatStickerPackManifest.parse(Data(xml(version: 1).utf8), url: manifestURL)
        let entry = try XCTUnwrap(pack.stickers.first)
        let pipeline = PickerThumbnailPipeline()
        let view = ChatStickerThumbnailView(thumbnails: pipeline)

        view.load(entry, owner: owner, size: 72)

        let request = try XCTUnwrap(pipeline.request)
        XCTAssertEqual(request.url, entry.imageURL)
        XCTAssertEqual(request.owner, owner)
        XCTAssertTrue(request.isSticker)
        XCTAssertNil(view.inlineThumbnail(for: entry))
        let placeholder = try XCTUnwrap(view.subviews.compactMap { $0 as? UILabel }.first)
        XCTAssertEqual(placeholder.text, "🦉")
        XCTAssertFalse(placeholder.isHidden)

        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        pipeline.complete(image)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        XCTAssertTrue(placeholder.isHidden)
        XCTAssertNotNil(view.inlineThumbnail(for: entry))
    }

    func testStickerThumbnailCacheIsSeparateFromPhotosAndOtherAccounts() throws {
        let pack = try ChatStickerPackManifest.parse(Data(xml(version: 1).utf8), url: manifestURL)
        let imageURL = try XCTUnwrap(pack.stickers.first?.imageURL)
        let size = ChatCollectionPrefetchSize(width: 72, height: 72)
        let photo = ChatThumbnailRequest(url: imageURL, displaySize: size, scale: 2, owner: owner)
        let sticker = ChatThumbnailRequest(url: imageURL, displaySize: size, scale: 2, owner: owner,
                                           isSticker: true)
        let secondAccount = ChatThumbnailRequest(url: imageURL, displaySize: size, scale: 2,
                                                 owner: "second@example.com", isSticker: true)

        XCTAssertNotEqual(sticker.cacheKey, photo.cacheKey)
        XCTAssertNotEqual(sticker.cacheKey, secondAccount.cacheKey)
    }

    func testUninstallFencesAPendingInstallResponse() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let started = expectation(description: "Manifest request started")
        var receipt: CheckedContinuation<Data, Error>?
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in
            try await withCheckedThrowingContinuation {
                receipt = $0
                started.fulfill()
            }
        }
        let install = Task { try await catalogue.install(manifestURL, owner: owner) }
        await fulfillment(of: [started], timeout: 2)
        try catalogue.remove(manifestURL, owner: owner)
        try XCTUnwrap(receipt).resume(returning: Data(xml(version: 2).utf8))

        if case .success = await install.result {
            XCTFail("A late manifest response restored a removed pack")
        }
        XCTAssertTrue(catalogue.installed(for: owner).isEmpty)
    }

    func testInlinePickerSendsOncePerTapAndKeepsItsPackSelected() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in Data(self.xml(version: 1).utf8) }
        try await catalogue.install(manifestURL, owner: owner)
        var sent: [ChatStickerDescriptor] = []
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { true },
                                                    onSend: { sent.append($0) }, onSchedule: { _ in })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)

        panel.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
        panel.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))

        XCTAssertEqual(sent.map(\.name), ["Daffodil", "Daffodil"])
        XCTAssertFalse(grid.isHidden)
        XCTAssertEqual(panel.collectionView(grid, numberOfItemsInSection: 0), 1)
    }

    func testRemovingSelectedPackFallsBackToRemainingInstalledPack() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let otherURL = manifestURL.deletingLastPathComponent().appendingPathComponent("another.xml")
        let catalogue = ChatStickerCatalogue(defaults: defaults) { url, _ in
            Data(self.xml(version: 1, secondSticker: url == otherURL).utf8)
        }
        try await catalogue.install(manifestURL, owner: owner)
        try await catalogue.install(otherURL, owner: owner)
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { false },
                                                    onSend: { _ in }, onSchedule: { _ in })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        XCTAssertEqual(panel.collectionView(grid, numberOfItemsInSection: 0), 1)

        try catalogue.remove(manifestURL, owner: owner)

        XCTAssertFalse(grid.isHidden)
        XCTAssertEqual(panel.collectionView(grid, numberOfItemsInSection: 0), 2)
    }

    func testInlinePickerKeepsAllPacksInTheGridAndRibbonScrollsToASection() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let otherURL = manifestURL.deletingLastPathComponent().appendingPathComponent("another.xml")
        let catalogue = ChatStickerCatalogue(defaults: defaults) { url, _ in
            Data(self.xml(version: 1, secondSticker: url == otherURL).utf8)
        }
        try await catalogue.install(manifestURL, owner: owner)
        try await catalogue.install(otherURL, owner: owner)
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { false },
                                                    onSend: { _ in }, onSchedule: { _ in })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let ribbon = try XCTUnwrap(viewWithIdentifier("chat.stickers.packs", in: panel.view) as? UICollectionView)
        panel.view.frame = CGRect(x: 0, y: 0, width: 390, height: 176)
        panel.view.layoutIfNeeded()

        XCTAssertEqual(panel.numberOfSections(in: grid), 2)
        XCTAssertEqual(panel.collectionView(grid, numberOfItemsInSection: 0), 1)
        XCTAssertEqual(panel.collectionView(grid, numberOfItemsInSection: 1), 2)
        XCTAssertEqual(ribbon.numberOfItems(inSection: 0), 2)

        let first = IndexPath(item: 0, section: 0)
        let second = IndexPath(item: 1, section: 0)
        let firstCategory = try XCTUnwrap(ribbon.cellForItem(at: first))
        let secondCategory = try XCTUnwrap(ribbon.cellForItem(at: second))
        try assertCategorySelection(firstCategory, selected: true)
        try assertCategorySelection(secondCategory, selected: false)

        panel.collectionView(ribbon, didSelectItemAt: second)
        ribbon.layoutIfNeeded()

        XCTAssertGreaterThan(grid.contentOffset.y, 0)
        XCTAssertEqual(panel.numberOfSections(in: grid), 2)
        try assertCategorySelection(firstCategory, selected: false)
        try assertCategorySelection(secondCategory, selected: true)
    }

    func testStickerCellBelowRecentsKeepsItsPlaceholderWhenRedisplayed() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in
            Data(self.xml(version: 1, secondSticker: true).utf8)
        }
        let pack = try await catalogue.install(manifestURL, owner: owner)
        let recent = try XCTUnwrap(pack.stickers.first)
        catalogue.recordStickerUse(recent.descriptor(), owner: owner)
        let panel = ChatStickerPickerViewController(
            owner: owner, catalogue: catalogue, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 344))
        window.rootViewController = panel
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        panel.view.layoutIfNeeded()
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let path = IndexPath(item: 0, section: 1)
        let cell = try XCTUnwrap(grid.cellForItem(at: path))
        let thumbnail = try XCTUnwrap(cell.contentView.subviews.compactMap { $0 as? ChatStickerThumbnailView }.first)
        let placeholder = try XCTUnwrap(thumbnail.subviews.compactMap { $0 as? UILabel }.first)
        let emoji = try XCTUnwrap(recent.emojis.first)
        XCTAssertEqual(placeholder.text, emoji)

        grid.delegate?.collectionView?(grid, didEndDisplaying: cell, forItemAt: path)
        grid.delegate?.collectionView?(grid, willDisplay: cell, forItemAt: path)

        XCTAssertEqual(placeholder.text, emoji)
        XCTAssertFalse(placeholder.isHidden)
    }

    func testAddingARecentSectionPreservesTheVisiblePackPosition() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let otherURL = manifestURL.deletingLastPathComponent().appendingPathComponent("other/pack.xml")
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in Data(self.xml(version: 1).utf8) }
        let first = try await catalogue.install(manifestURL, owner: owner)
        try await catalogue.install(otherURL, owner: owner)
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { false },
                                                    onSend: { _ in }, onSchedule: { _ in })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let ribbon = try XCTUnwrap(viewWithIdentifier("chat.stickers.packs", in: panel.view) as? UICollectionView)
        panel.view.frame = CGRect(x: 0, y: 0, width: 390, height: 176)
        panel.view.layoutIfNeeded()
        panel.collectionView(ribbon, didSelectItemAt: IndexPath(item: 1, section: 0))

        func headerY(in section: Int) throws -> CGFloat {
            try XCTUnwrap(grid.collectionViewLayout.layoutAttributesForSupplementaryView(
                ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: section)
            )).frame.minY
        }

        let offsetInPack = grid.contentOffset.y - (try headerY(in: 1))
        let sticker = try XCTUnwrap(first.stickers.first)

        catalogue.recordStickerUse(sticker.descriptor(), owner: owner)

        XCTAssertEqual(panel.numberOfSections(in: grid), 3)
        XCTAssertEqual(panel.collectionView(grid, numberOfItemsInSection: 0), 1)
        XCTAssertEqual(grid.contentOffset.y - (try headerY(in: 2)), offsetInPack, accuracy: 0.5)

        let recentIndex = IndexPath(item: 0, section: 0)
        panel.collectionView(ribbon, didSelectItemAt: recentIndex)
        ribbon.layoutIfNeeded()

        XCTAssertEqual(grid.contentOffset.y, 0, accuracy: 0.5)
        let recentCategory = try XCTUnwrap(ribbon.cellForItem(at: recentIndex))
        try assertCategorySelection(recentCategory, selected: true)
        let clock = try XCTUnwrap(recentCategory.contentView.subviews.compactMap { $0 as? UIImageView }.first)
        let accent = AppearanceCoordinator.shared.snapshot(for: clock.traitCollection).accent.uiColor
        XCTAssertEqual(clock.tintColor.resolvedColor(with: clock.traitCollection), accent)
    }

    func testRecentlyUsedDisappearsFromGridAndRibbonAfterRemovingItsLastSticker() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let otherURL = manifestURL.deletingLastPathComponent().appendingPathComponent("other/pack.xml")
        let catalogue = ChatStickerCatalogue(defaults: defaults) { url, _ in
            Data(self.xml(version: 1, secondSticker: url == otherURL).utf8)
        }
        let first = try await catalogue.install(manifestURL, owner: owner)
        try await catalogue.install(otherURL, owner: owner)
        let sticker = try XCTUnwrap(first.stickers.first)
        catalogue.recordStickerUse(sticker.descriptor(), owner: owner)
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { false },
                                                    onSend: { _ in }, onSchedule: { _ in })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let ribbon = try XCTUnwrap(viewWithIdentifier("chat.stickers.packs", in: panel.view) as? UICollectionView)

        XCTAssertEqual(grid.numberOfSections, 3)
        XCTAssertEqual(ribbon.numberOfItems(inSection: 0), 3)

        try catalogue.remove(manifestURL, owner: owner)

        XCTAssertFalse(grid.isHidden)
        XCTAssertEqual(grid.numberOfSections, 1)
        XCTAssertEqual(grid.numberOfItems(inSection: 0), 2)
        XCTAssertEqual(ribbon.numberOfItems(inSection: 0), 1)
    }

    func testInlinePickerScheduleMenuDoesNotTriggerImmediateSend() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in Data(self.xml(version: 1).utf8) }
        try await catalogue.install(manifestURL, owner: owner)
        var canSchedule = true
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { canSchedule },
                onSend: { _ in XCTFail("Opening the menu sent a sticker") },
                onSchedule: { _ in XCTFail("Opening the menu scheduled a sticker") })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let item = IndexPath(item: 0, section: 0)

        XCTAssertNotNil(panel.collectionView(grid, contextMenuConfigurationForItemAt: item, point: .zero))

        canSchedule = false
        XCTAssertNil(panel.collectionView(grid, contextMenuConfigurationForItemAt: item, point: .zero))
    }

    func testInlineStarterInstallOffersRetryAndOpensInstalledPack() async throws {
        let key = "ChatStickerPickerTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let starters = ChatStickerStarterPack.all
        XCTAssertEqual(starters.map(\.id), ["owls", "monsters"])
        let starter = try XCTUnwrap(starters.first)
        let other = try XCTUnwrap(starters.last)
        var attempts: [URL] = []
        let catalogue = ChatStickerCatalogue(defaults: defaults) { url, _ in
            attempts.append(url)
            guard attempts.count > 1 else { throw ChatStickerPackManifest.Failure.unavailable }
            return Data(self.xml(version: 1).utf8)
        }
        var lastSent: ChatStickerDescriptor?
        let panel = ChatStickerPickerViewController(owner: owner, catalogue: catalogue, canSchedule: { false },
                                                    onSend: { lastSent = $0 }, onSchedule: { _ in })
        let grid = try XCTUnwrap(viewWithIdentifier("chat.stickers.picker", in: panel.view) as? UICollectionView)
        let buttonID = "chat.stickers.install.\(starter.id)"
        let add = try XCTUnwrap(viewWithIdentifier(buttonID, in: panel.view) as? UIButton)
        let addTitle = add.configuration?.title
        XCTAssertTrue(grid.isHidden)

        add.sendActions(for: .touchUpInside)
        try await waitFor { add.isEnabled && add.configuration?.title != addTitle }
        XCTAssertTrue(catalogue.installed(for: owner).isEmpty)
        add.sendActions(for: .touchUpInside)
        try await waitFor { !grid.isHidden }

        let openStarters = try XCTUnwrap(viewWithIdentifier("chat.stickers.add_packs", in: panel.view) as? UIButton)
        openStarters.sendActions(for: .touchUpInside)
        XCTAssertTrue(grid.isHidden)
        let installOther = try XCTUnwrap(viewWithIdentifier("chat.stickers.install.\(other.id)", in: panel.view) as? UIButton)
        installOther.sendActions(for: .touchUpInside)
        try await waitFor { !grid.isHidden }
        panel.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 1))

        XCTAssertEqual(attempts, [starter.manifestURL, starter.manifestURL, other.manifestURL])
        XCTAssertEqual(catalogue.installed(for: owner).map(\.manifestURL), starters.map(\.manifestURL))
        XCTAssertEqual(lastSent?.packURL, other.manifestURL)
    }

    func testComposerStickerActionHasSeparateDelegateRouteAndKeepsDraft() {
        let delegate = StickerComposerDelegate()
        let view = ModernXabberInputView(frame: CGRect(x: 0, y: 0, width: 390, height: 49))
        view.delegate = delegate
        view.stickerOwner = owner

        view.stickerButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(delegate.opened, 1)
        view.setComposerText("Unrelated draft")
        view.textViewDidChange(force: true)
        XCTAssertTrue(view.stickerButton.isHidden)
        view.stickerButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(delegate.opened, 1)
        XCTAssertEqual(view.textField.text, "Unrelated draft")
        view.changeState(to: .selection)
        XCTAssertTrue(view.stickerButton.isHidden)
        view.stickerButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(delegate.opened, 1)

        view.changeState(to: .normal)
        view.showSelectionPanel()
        XCTAssertTrue(view.stickerButton.isHidden)
        view.hideSelectionPanel()
        XCTAssertTrue(view.stickerButton.isHidden)
        view.setComposerText(nil)
        view.textViewDidChange(force: true)
        XCTAssertFalse(view.stickerButton.isHidden)
    }

    func testStickerButtonHidesForAnyTextInEveryChatTypeAndReturnsWhenCleared() {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let view = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(view)
        view.update(screenHeight: window.bounds.height, keyboardHeight: 0)
        view.stickerOwner = owner

        for type: ClientSynchronizationManager.ConversationType in [.regular, .group, .channel, .omemo, .omemo1, .axolotl, .notifications, .saved] {
            view.mentionConversationType = type
            for text in ["", "a", " ", "🦉", ""] {
                view.textField.text = text
                view.textViewDidChange(force: true)
                view.layoutIfNeeded()
                XCTAssertEqual(view.stickerButton.isHidden, !text.isEmpty, "\(type.rawValue): \(text.debugDescription)")
            }
        }
    }

    func testStickerEmojiSuggestionsRemainVisibleWhileStickerButtonIsHidden() async throws {
        let owner = "sticker-suggestion-\(UUID().uuidString.lowercased())@example.com"
        let defaults = UserDefaults(suiteName: CredentialsManager.uniqueAccessGroup()) ?? .standard
        let catalogue = ChatStickerCatalogue(defaults: defaults) { _, _ in Data(self.xml(version: 1).utf8) }
        try await catalogue.install(manifestURL, owner: owner)
        defer { try? catalogue.remove(manifestURL, owner: owner) }
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let view = ModernXabberInputView(frame: CGRect(x: 0, y: 600, width: 390, height: 64))
        host.view.addSubview(view)
        view.update(screenHeight: window.bounds.height, keyboardHeight: 0)
        view.stickerOwner = owner
        XCTAssertTrue(view.textField.becomeFirstResponder())
        view.textField.text = "🦉"
        view.textViewDidChange(force: true)
        XCTAssertTrue(view.stickerButton.isHidden)
        XCTAssertNotNil(viewWithIdentifier("chat.stickers.suggestions", in: host.view))
    }

    private func xml(version: Int, fileURL: String = "", secondSticker: Bool = false) -> String {
        """
        <sticker-pack name="Owls" version="\(version)">
          <cover><file><name>cover.webp</name></file></cover>
          <stickers>
            <sticker name="Daffodil"><file id="01"><name>Daffodil # 1.webp</name><url>\(fileURL)</url><media-type>image/webp</media-type><width>512</width><height>400</height></file><emojis><emoji>🦉</emoji><emoji>💐</emoji></emojis></sticker>
            \(secondSticker ? "<sticker name='Owl'><file id='02'><name>owl.webp</name></file><emojis><emoji>🦉</emoji></emojis></sticker>" : "")
          </stickers>
        </sticker-pack>
        """
    }

    private func viewWithIdentifier(_ identifier: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        for child in root.subviews {
            if let result = viewWithIdentifier(identifier, in: child) { return result }
        }
        return nil
    }

    private func assertCategorySelection(
        _ cell: UICollectionViewCell, selected: Bool, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(cell.accessibilityTraits.contains(.selected), selected, file: file, line: line)
        XCTAssertEqual(cell.contentView.backgroundColor ?? .clear, .clear, file: file, line: line)
        let underline = cell.contentView.subviews.first { $0.isMember(of: UIView.self) && !$0.isHidden }
        guard selected else {
            XCTAssertNil(underline, file: file, line: line)
            return
        }
        let lineView = try XCTUnwrap(underline, file: file, line: line)
        let accent = AppearanceCoordinator.shared.snapshot(for: cell.traitCollection).accent.uiColor
        XCTAssertEqual(lineView.backgroundColor?.resolvedColor(with: cell.traitCollection), accent, file: file, line: line)
        XCTAssertGreaterThan(lineView.frame.width, lineView.frame.height, file: file, line: line)
        XCTAssertEqual(lineView.frame.maxY, cell.contentView.bounds.maxY, accuracy: 0.5, file: file, line: line)
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<60 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Timed out waiting for the sticker panel to update", file: file, line: line)
    }

    private final class PickerThumbnailPipeline: ChatThumbnailServing {
        private(set) var request: ChatThumbnailRequest?
        private(set) var acquisitionCount = 0
        private var completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?

        func acquire(
            _ request: ChatThumbnailRequest,
            consumer: ChatThumbnailConsumer,
            completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
        ) -> ChatThumbnailSubscription {
            acquisitionCount += 1
            self.request = request
            self.completion = completion
            return Subscription()
        }

        func complete(_ image: UIImage) {
            completion?(.success(ChatThumbnailDelivery(image: image,
                pixelSize: ChatCollectionPrefetchSize(width: 8, height: 8), source: .loader)))
        }

        private final class Subscription: ChatThumbnailSubscription {
            func cancel() {}
        }
    }

    private final class StickerComposerDelegate: XabberInputBarDelegate {
        private(set) var opened = 0
        func stickerPickerButtonTouchUp() { opened += 1 }
        func sendButtonTouchUp(with text: String) {}
        func sendButtonLongPressMenuRequested(sourceView: UIView, payload: ComposerMessagePayload) {}
        func scheduledMessagesButtonTouchUp() {}
        func attachmentButtonTouchUp() {}
        func onAfterburnButtonTouchUp() {}
        func onHeightChanged(to height: CGFloat, bar barHeight: CGFloat) {}
        func onCheckDevices() {}
        func onCheckContactDevices() {}
        func onUpdateSignature() {}
        func onIdentityVerification() {}
        func onTextDidChange(to text: String?) {}
        func onAudioMessageStartRecord(sessionID: UUID) {}
        func onAudioMessageDidCancel(sessionID: UUID) {}
        func onAudioMessageDidFinish(sessionID: UUID, intent: VoiceRecordingFinishIntent) {}
        func onAudioMessagePreviewSend(sessionID: UUID) {}
        func onAudioMessagePreviewDelete(sessionID: UUID) {}
        func recordAndPlayPanelPlayButtonTouchUp(sessionID: UUID) {}
        func didStopPlayingAudio() {}
        func didSetAudioPositionBar(percentage: Float) -> TimeInterval { 0 }
    }
}

@MainActor
final class ChatStickerInteractiveFallbackTests: XCTestCase {
    func testVisibleWindowDragRestoresOriginalComposerAccessibility() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let chat = makeChat()
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = chat
        window.makeKeyAndVisible()
        defer {
            chat.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        let input = chat.xabberInputView!
        input.textField.text = "Draft"
        XCTAssertFalse(input.accessibilityElementsHidden)
        let panel = ChatStickerPickerViewController(
            owner: chat.owner, canSchedule: { false }, onSend: { _ in }, onSchedule: { _ in }
        )
        chat.installInlineStickerPanel(panel)
        chat.setInlineStickerPanelVisible(true, animated: false)
        XCTAssertTrue(input.isHidden)
        XCTAssertFalse(chat.fallbackStickerPanelComposerAccessibilityHidden)
        let height = try XCTUnwrap(chat.inlineStickerPanelHeightConstraint).constant

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: height * 0.8, velocityY: 0)
        XCTAssertTrue(input.accessibilityElementsHidden)
        chat.updateFallbackStickerPanelDrag(state: .ended, translationY: height * 0.8, velocityY: 0)

        XCTAssertFalse(chat.isInlineStickerPanelVisible)
        XCTAssertFalse(input.isHidden)
        XCTAssertFalse(input.accessibilityElementsHidden)
        XCTAssertEqual(input.textField.text, "Draft")
    }

    func testPanelPreservesExplicitlyHiddenComposerAccessibility() {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        let input = chat.xabberInputView!
        input.accessibilityElementsHidden = true
        chat.stickerPickerButtonTouchUp()
        let height = chat.inlineStickerPanelHeightConstraint?.constant ?? 0

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: height * 0.8, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .ended, translationY: height * 0.8, velocityY: 0)

        XCTAssertFalse(input.isHidden)
        XCTAssertTrue(input.accessibilityElementsHidden)
    }

    func testCancelledPartialDragThenFullDragClosesAndRestoresAccessibleComposer() async throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        let input = chat.xabberInputView!
        input.textField.text = "Draft"
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)
        let height = try XCTUnwrap(chat.inlineStickerPanelHeightConstraint).constant

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0, activationDistance: 20)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 120, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .ended, translationY: 120, velocityY: 0)
        let settled = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated { !chat.fallbackStickerPanelDragSettling }
        }, evaluatedWith: nil)
        await fulfillment(of: [settled], timeout: 2)
        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertTrue(input.isHidden)
        XCTAssertFalse(chat.fallbackStickerPanelComposerAccessibilityHidden)

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0, activationDistance: 20)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: height + 20, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .ended, translationY: height + 20, velocityY: 0)

        XCTAssertFalse(chat.isInlineStickerPanelVisible, "Moving the panel offscreen must complete its lifecycle")
        XCTAssertFalse(input.isHidden)
        XCTAssertFalse(input.accessibilityElementsHidden)
        XCTAssertEqual(input.textField.text, "Draft")
        XCTAssertEqual(panel.transform.ty, height, accuracy: 0.5)
    }

    func testResizingDuringDragRestoresPanelAndCancelsGesture() throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)
        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 100, velocityY: 0)
        XCTAssertFalse(chat.xabberInputView.isHidden)

        chat.view.frame.size = CGSize(width: 700, height: 500)
        chat.view.setNeedsLayout()
        chat.view.layoutIfNeeded()
        chat.reconcileFallbackStickerPanelInteractiveBounds()

        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertFalse(chat.fallbackStickerPanelDragActive)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
        XCTAssertTrue(chat.xabberInputView.isHidden)
        XCTAssertEqual(chat.messagesCollectionView.contentInset.bottom,
                       chat.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight +
                       ChatFloatingHeaderLayoutPolicy.composerMessageSpacing, accuracy: 0.5)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 220, velocityY: 0)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
    }

    func testExternalCloseDuringDragRestoresAccessibilityAndAllowsReopening() throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        let input = chat.xabberInputView!
        input.textField.text = "Draft"
        chat.stickerPickerButtonTouchUp()
        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 100, velocityY: 0)
        XCTAssertTrue(input.accessibilityElementsHidden)

        chat.setInlineStickerPanelVisible(false, animated: false)
        chat.setInlineStickerPanelVisible(true, animated: false)

        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertTrue(input.isHidden)
        XCTAssertFalse(chat.fallbackStickerPanelComposerAccessibilityHidden)
        XCTAssertEqual(input.textField.text, "Draft")
        XCTAssertEqual(try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded).transform.ty, 0, accuracy: 0.5)
    }

    func testDraggingWhilePanelReturnsAfterCancellationDoesNotInterruptSettling() throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)
        chat.fallbackStickerPanelDragSettling = true

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 80, velocityY: 0)

        XCTAssertFalse(chat.fallbackStickerPanelDragActive)
        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
        chat.fallbackStickerPanelDragSettling = false
    }

    func testPanelMovesOnlyAfterTouchReachesItsTopAndTracksReversal() throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)
        let originalInset = chat.messagesCollectionView.contentInset.bottom

        chat.updateFallbackStickerPanelDrag(
            state: .began, translationY: 0, velocityY: 0, activationDistance: 100
        )
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 75, velocityY: 0)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
        XCTAssertEqual(chat.messagesCollectionView.contentInset.bottom, originalInset, accuracy: 0.5)

        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 150, velocityY: 0)
        XCTAssertEqual(panel.transform.ty, 50, accuracy: 0.5)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 110, velocityY: -200)
        XCTAssertEqual(panel.transform.ty, 10, accuracy: 0.5)
        UIView.performWithoutAnimation {
            chat.updateFallbackStickerPanelDrag(state: .ended, translationY: 75, velocityY: 700)
        }

        XCTAssertTrue(chat.isInlineStickerPanelVisible, "A fast drag ending above the panel must not dismiss it")
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
    }

    func testDownwardDragTracksFingerAndCancellationRestoresPanelAndDraft() async throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        let input = chat.xabberInputView!
        input.textField.text = "Draft"
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)
        let originalInset = chat.messagesCollectionView.contentInset.bottom

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 90, velocityY: 0)

        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertEqual(panel.transform.ty, 90, accuracy: 0.5)
        XCTAssertLessThan(chat.messagesCollectionView.contentInset.bottom, originalInset)

        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 35, velocityY: -200)
        XCTAssertEqual(panel.transform.ty, 35, accuracy: 0.5)
        UIView.performWithoutAnimation {
            chat.updateFallbackStickerPanelDrag(state: .cancelled, translationY: 35, velocityY: 0)
        }

        let settled = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated { !chat.fallbackStickerPanelDragSettling }
        }, evaluatedWith: nil)
        await fulfillment(of: [settled], timeout: 2)

        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
        XCTAssertTrue(input.isHidden)
        XCTAssertEqual(input.textField.text, "Draft")
        XCTAssertEqual(chat.messagesCollectionView.contentInset.bottom, originalInset, accuracy: 0.5)
    }

    func testUpwardOrShortReversedDragLeavesPanelOpen() async throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: -90, velocityY: -200)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: 60, velocityY: 100)
        UIView.performWithoutAnimation {
            chat.updateFallbackStickerPanelDrag(state: .ended, translationY: 20, velocityY: -200)
        }

        let settled = expectation(for: NSPredicate { _, _ in
            MainActor.assumeIsolated { !chat.fallbackStickerPanelDragSettling }
        }, evaluatedWith: nil)
        await fulfillment(of: [settled], timeout: 2)

        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
        XCTAssertTrue(chat.xabberInputView.isHidden)
    }

    func testCompletedDownwardDragDismissesAndCanReopenPanel() throws {
        let chat = makeChat()
        defer { chat.performTerminalChatResourceTeardownForTesting() }
        let input = chat.xabberInputView!
        input.textField.text = "Draft"
        chat.stickerPickerButtonTouchUp()
        let panel = try XCTUnwrap(chat.inlineStickerPanel?.viewIfLoaded)
        let height = try XCTUnwrap(chat.inlineStickerPanelHeightConstraint).constant

        chat.updateFallbackStickerPanelDrag(state: .began, translationY: 0, velocityY: 0)
        chat.updateFallbackStickerPanelDrag(state: .changed, translationY: height * 0.7, velocityY: 0)
        XCTAssertEqual(panel.transform.ty, height * 0.7, accuracy: 0.5)
        UIView.performWithoutAnimation {
            chat.updateFallbackStickerPanelDrag(state: .ended, translationY: height * 0.7, velocityY: 0)
        }

        XCTAssertFalse(chat.isInlineStickerPanelVisible)
        XCTAssertFalse(input.isHidden)
        XCTAssertEqual(input.textField.text, "Draft")
        chat.setInlineStickerPanelVisible(true, animated: false)
        XCTAssertTrue(chat.isInlineStickerPanelVisible)
        XCTAssertEqual(panel.transform.ty, 0, accuracy: 0.5)
    }

    private func makeChat() -> ChatViewController {
        let chat = ChatViewController()
        chat.owner = "sticker-owner@example.com"
        chat.jid = "sticker-contact@example.com"
        chat.conversationType = .regular
        chat.ownerSender = Sender(id: chat.owner, displayName: "Owner")
        chat.opponentSender = Sender(id: chat.jid, displayName: "Contact")
        chat.showSkeletonObserver.accept(false)
        chat.loadViewIfNeeded()
        chat.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        chat.view.layoutIfNeeded()
        return chat
    }
}
