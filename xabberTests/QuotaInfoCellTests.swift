import XCTest
@testable import xabber

final class QuotaInfoCellTests: XCTestCase {
    func testGalleryQuotaOf103GiBMatchesSettingsAndCloudStorage() {
        let reportedBytes = 110_595_407_872
        let item = AccountQuotaStorageItem()
        item.quotaBytes = reportedBytes
        let settings = SettingsCloudStorageQuotaDisplayState.resolve(
            hasCachedQuota: true,
            quotaBytes: reportedBytes,
            isRefreshing: false,
            lastRefreshFailed: false,
            isAvailable: true
        )

        XCTAssertEqual(item.quota, "103.00 GiB")
        XCTAssertEqual(settings.detailText, item.quota)
        XCTAssertEqual(QuotaInfoCellPresentation.quotaText(used: "0 B", quotaBytes: reportedBytes), "0 B of 103.00 GiB")
    }

    func testStorageSizesScaleAtBinaryThresholds() {
        let cases: [(Int, String)] = [
            (0, "0 B"),
            (1_023, "1023.00 B"),
            (1_024, "1.00 KiB"),
            (1_048_576, "1.00 MiB"),
            (1_073_741_824, "1.00 GiB"),
            (3_000_000_000, "2.79 GiB"),
            (1_099_511_627_776, "1.00 TiB")
        ]
        for (bytes, expected) in cases {
            XCTAssertEqual(AccountQuotaStorageItem.beautify(size: bytes), expected, "\(bytes) bytes")
        }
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

        let usage = QuotaInfoCellPresentation.usageBytes(from: item, recordingBytes: 1)

        XCTAssertEqual(usage[.images], 1)
        XCTAssertEqual(usage[.videos], 2)
        XCTAssertEqual(usage[.voice], 3)
        XCTAssertEqual(usage[.calls], 1)
        XCTAssertEqual(usage[.files], 5)
        XCTAssertEqual(usage[.avatars], 6)
    }

    func testInlineIncreaseButtonAddsATappableRowAtPhoneWidth() {
        let cellWithoutAction = QuotaInfoCell(style: .default, reuseIdentifier: nil)
        cellWithoutAction.setup(
            title: "Media Gallery",
            owner: "owner@example.com",
            displayState: .loading
        )

        let cellWithAction = QuotaInfoCell(style: .default, reuseIdentifier: nil)
        cellWithAction.setup(
            title: "Media Gallery",
            owner: "owner@example.com",
            displayState: .loading,
            onIncreaseStorage: {}
        )

        let fittingSize = CGSize(width: 350, height: UIView.layoutFittingCompressedSize.height)
        let heightWithoutAction = cellWithoutAction.contentView.systemLayoutSizeFitting(
            fittingSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let heightWithAction = cellWithAction.contentView.systemLayoutSizeFitting(
            fittingSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height

        XCTAssertGreaterThanOrEqual(heightWithAction - heightWithoutAction, 44)
    }

    func testWholeInlineIncreaseSurfaceTriggersStorageAction() throws {
        var actionCount = 0
        let cell = QuotaInfoCell(style: .default, reuseIdentifier: nil)
        cell.setup(
            title: "Media Gallery",
            owner: "owner@example.com",
            displayState: .loading,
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
        XCTAssertTrue(increaseView.accessibilityTraits.contains(.button))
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
