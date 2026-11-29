import XCTest
@testable import xabber

final class QuotaInfoCellTests: XCTestCase {
    func testBinarySizesUsePowerOf1024ThresholdsAndTwoDecimals() {
        let sizes: [(Int, String)] = [
            (0, "0 B"), (1, "1.00 B"), (1023, "1023.00 B"),
            (1024, "1.00 KiB"), (1024 * 1024, "1.00 MiB"),
            (300 * 1024 * 1024, "300.00 MiB"),
            (3 * 1024 * 1024 * 1024, "3.00 GiB"),
            (3_000_000_000, "2.79 GiB"),
            (1024 * 1024 * 1024 * 1024, "1.00 TiB")
        ]
        for (bytes, expected) in sizes {
            XCTAssertEqual(AccountQuotaStorageItem.beautify(size: bytes), expected, "\(bytes) bytes")
        }
    }

    func testSettingsUsesCompactQuotaWhileGalleryKeepsPreciseUnits() {
        let bytes = 3 * 1024 * 1024 * 1024
        let item = AccountQuotaStorageItem()
        item.quotaBytes = bytes
        let settings = SettingsCloudStorageQuotaDisplayState.resolve(hasCachedQuota: true, quotaBytes: bytes,
            isRefreshing: false, lastRefreshFailed: false, isAvailable: true)
        XCTAssertEqual(item.quota, "3.00 GiB")
        XCTAssertEqual(settings.detailText, "3 GiB")
        XCTAssertEqual(QuotaInfoCellPresentation.quotaText(used: "0 B", quotaBytes: bytes), "0 B of 3.00 GiB")
    }

    #if DEBUG && targetEnvironment(simulator)
    func testSettingsLocalAllowanceUsesCurrentAccountPlanAndReplacementAddOn() {
        let defaults = UserDefaults(suiteName: "settings-quota-\(UUID().uuidString)")!
        let store = SimulatorSubscriptionStore(defaults: defaults)
        defer { store.reset() }
        let owner = "settings-quota@dxs.xabber.com"
        let liveQuota = 300 * 1024 * 1024
        func displayed(_ jid: String) -> String {
            SettingsCloudStorageQuotaDisplayState.resolve(hasCachedQuota: true, quotaBytes: liveQuota,
                isRefreshing: false, lastRefreshFailed: false, isAvailable: true,
                localTestQuotaBytes: store.storageMegabytes(jid: jid) * 1024 * 1024).detailText
        }
        XCTAssertEqual(displayed(owner), "300 MiB")
        store.set(jid: owner, productID: "com_xabber_premium_account.monthly", expires: Date().addingTimeInterval(3600))
        XCTAssertEqual(displayed(owner), "3 GiB")
        for (extra, total) in [(3, 6), (50, 53), (100, 103)] {
            store.set(jid: owner, productID: "sim.storage.\(extra).monthly", expires: Date().addingTimeInterval(3600))
            XCTAssertEqual(displayed(owner), "\(total) GiB")
        }
        XCTAssertEqual(displayed("different@dxs.xabber.com"), "300 MiB")
        store.reset()
        XCTAssertEqual(displayed(owner), "300 MiB")
    }
    #endif

    func testSettingsLocalAllowanceSurvivesAnUnavailableLiveGallery() {
        let state = SettingsCloudStorageQuotaDisplayState.resolve(hasCachedQuota: false, quotaBytes: 0,
            isRefreshing: false, lastRefreshFailed: true, isAvailable: false,
            localTestQuotaBytes: 6 * 1024 * 1024 * 1024)
        XCTAssertEqual(state.detailText, "6 GiB")
    }

    func testLiveSettingsDoesNotInventQuotaFromPremiumStatus() {
        let state = SettingsCloudStorageQuotaDisplayState.resolve(hasCachedQuota: true, quotaBytes: 300 * 1024 * 1024,
            isRefreshing: false, lastRefreshFailed: false, isAvailable: true, galleryType: .premium)
        XCTAssertEqual(state.detailText, "300 MiB")
    }

    func testQuotaTextUsesUnlimitedLabelForNegativeQuota() {
        var formattedValues: [Int] = []
        let text = QuotaInfoCellPresentation.quotaText(
            used: "25 MiB",
            quotaBytes: -1,
            quotaFormatter: { value in
                formattedValues.append(value)
                return "unexpected"
            }
        )

        XCTAssertEqual(text, "25 MiB of Unlimited")
        XCTAssertFalse(text.contains("-1"))
        XCTAssertTrue(formattedValues.isEmpty)
    }

    func testQuotaTextUsesFormattedQuotaForFiniteQuota() {
        let text = QuotaInfoCellPresentation.quotaText(
            used: "25 MiB",
            quotaBytes: 100,
            quotaFormatter: { value in
                XCTAssertEqual(value, 100)
                return "100 MiB"
            }
        )

        XCTAssertEqual(text, "25 MiB of 100 MiB")
    }

    func testLegendWrapsAllSixCategoriesIntoTwoRows() {
        XCTAssertEqual(
            QuotaInfoCellPresentation.legendRows.map { $0.map(\.rawValue) },
            [
                ["images", "videos", "voice"],
                ["calls", "files", "avatars"]
            ]
        )
    }

    func testChartUsageKeepsVoiceAndCallsAsSeparateSegments() {
        let item = AccountQuotaStorageItem()
        item.imagesBytes = 1
        item.videosBytes = 2
        item.voicesBytes = 3
        item.audioBytes = 4
        item.filesBytes = 5
        item.avatarsBytes = 6

        let usage = QuotaInfoCellPresentation.usageBytes(from: item)

        XCTAssertEqual(usage[.images], 1)
        XCTAssertEqual(usage[.videos], 2)
        XCTAssertEqual(usage[.voice], 3)
        XCTAssertEqual(usage[.calls], 4)
        XCTAssertEqual(usage[.files], 5)
        XCTAssertEqual(usage[.avatars], 6)
    }

    func testInlineIncreaseOfferExpandsQuotaCardAtPhoneWidth() {
        let premiumCell = QuotaInfoCell(style: .default, reuseIdentifier: nil)
        premiumCell.setup(
            title: "Media Gallery",
            owner: "owner@example.com",
            displayState: .loading,
            increaseStorage: nil
        )

        let basicCell = QuotaInfoCell(style: .default, reuseIdentifier: nil)
        basicCell.setup(
            title: "Media Gallery",
            owner: "owner@example.com",
            displayState: .loading,
            increaseStorage: .inlineState(hasActivePremium: false)
        )

        let fittingSize = CGSize(width: 350, height: UIView.layoutFittingCompressedSize.height)
        let premiumHeight = premiumCell.contentView.systemLayoutSizeFitting(
            fittingSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let basicHeight = basicCell.contentView.systemLayoutSizeFitting(
            fittingSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height

        XCTAssertGreaterThan(basicHeight, premiumHeight + 60)
    }

    func testWholeInlineIncreaseSurfaceTriggersPremiumAction() throws {
        var actionCount = 0
        let cell = QuotaInfoCell(style: .default, reuseIdentifier: nil)
        cell.setup(
            title: "Media Gallery",
            owner: "owner@example.com",
            displayState: .loading,
            increaseStorage: .inlineState(hasActivePremium: false),
            onIncreaseStorage: { actionCount += 1 }
        )

        let fittingSize = CGSize(width: 350, height: UIView.layoutFittingCompressedSize.height)
        let height = cell.contentView.systemLayoutSizeFitting(
            fittingSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        cell.frame = CGRect(x: 0, y: 0, width: 350, height: height)
        cell.contentView.frame = cell.bounds
        cell.layoutIfNeeded()

        let increaseView = try XCTUnwrap(
            findSubview(in: cell.contentView, accessibilityIdentifier: "cloudStorage.increaseStorage") as? UIControl
        )
        let points = [
            CGPoint(x: 2, y: 2),
            CGPoint(x: increaseView.bounds.midX, y: increaseView.bounds.midY),
            CGPoint(x: increaseView.bounds.maxX - 2, y: increaseView.bounds.maxY - 2)
        ]
        for point in points {
            XCTAssertTrue(increaseView.hitTest(point, with: nil) === increaseView)
        }

        increaseView.sendActions(for: .touchUpInside)
        XCTAssertEqual(actionCount, 1)
    }

    private func findSubview(in view: UIView, accessibilityIdentifier: String) -> UIView? {
        if view.accessibilityIdentifier == accessibilityIdentifier {
            return view
        }
        for subview in view.subviews {
            if let match = findSubview(in: subview, accessibilityIdentifier: accessibilityIdentifier) {
                return match
            }
        }
        return nil
    }
}
