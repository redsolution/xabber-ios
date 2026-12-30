import CoreGraphics
import XCTest
@testable import xabber

final class ChatMediaGridLayoutCalculatorTests: XCTestCase {
    private let portrait = CGSize(width: 900, height: 1600)
    private let landscape = CGSize(width: 1600, height: 900)
    private let square = CGSize(width: 800, height: 800)

    private func layout(_ sizes: [CGSize], width: CGFloat = 300) -> ChatMediaGridLayout {
        ChatMediaGridLayoutCalculator.layout(sizes: sizes, maxWidth: width)
    }

    func testEmptyAndUnusableWidthHaveNoFrames() {
        XCTAssertEqual(layout([]), .empty)
        for width: CGFloat in [0, -1, .nan, .infinity] {
            XCTAssertEqual(layout([portrait, square], width: width), .empty)
        }
    }

    func testUncaptionedSinglePreservesAspectAndCanUseMoreHeightThanWidth() {
        for size in [portrait, landscape, square, CGSize(width: 3, height: 4), CGSize(width: 60, height: 300)] {
            let grid = layout([size])
            XCTAssertEqual(grid.frames, [CGRect(origin: .zero, size: grid.size)])
            XCTAssertLessThanOrEqual(grid.size.width, 300)
            XCTAssertLessThanOrEqual(grid.size.height, 480)
            XCTAssertEqual(grid.size.height, min(480, 300 * size.height / size.width), accuracy: 0.001)
            XCTAssertEqual(grid.size.width / grid.size.height, size.width / size.height, accuracy: 0.0001)
        }
    }

    func testExtremeSingleHasRoomForATapEvenWhenTheContentIsNarrower() {
        for width: CGFloat in [24, 296] {
            let shortSide = min(44, width)
            let tall = layout([CGSize(width: 1, height: 10_000)], width: width)
            let wide = layout([CGSize(width: 10_000, height: 1)], width: width)

            XCTAssertEqual(tall.size, CGSize(width: shortSide, height: width * 1.6))
            XCTAssertEqual(wide.size, CGSize(width: width, height: shortSide))
            XCTAssertEqual(tall.frames, [CGRect(origin: .zero, size: tall.size)])
            XCTAssertEqual(wide.frames, [CGRect(origin: .zero, size: wide.size)])
        }
    }

    func testCaptionedScreenshotCropsOnlySlightlyAndExtremeCapturesRemainReadableInFull() {
        for width: CGFloat in [240, 310, 416] {
            let screen = CGSize(width: 1170, height: 2532)
            let grid = ChatMediaGridLayoutCalculator.layout(sizes: [screen], maxWidth: width, hasCaption: true)
            XCTAssertEqual(grid.size.width, width)
            XCTAssertEqual(grid.size.height, width * 1.9, accuracy: 0.001)
            XCTAssertTrue(grid.cropsSingleItem)
            XCTAssertGreaterThan(grid.size.height / width * screen.width / screen.height, 0.85)
            let tall = ChatMediaGridLayoutCalculator.layout(
                sizes: [CGSize(width: 400, height: 2400)], maxWidth: width, hasCaption: true
            )
            XCTAssertFalse(tall.cropsSingleItem)
            XCTAssertLessThanOrEqual(tall.size.height, width * 1.9)
        }
    }

    func testCaptionedAlbumsFillTheAvailableWidthIncludingLeadingPortrait() {
        for count in 2...6 {
            for size in [portrait, landscape, square] {
                let grid = ChatMediaGridLayoutCalculator.layout(
                    sizes: Array(repeating: size, count: count), maxWidth: 310, hasCaption: true
                )
                XCTAssertEqual(grid.size.width, 310)
                XCTAssertEqual(grid.frames.map(\.maxX).max() ?? 0, 310, accuracy: 0.001)
                XCTAssertLessThanOrEqual(grid.size.height, 310)
                XCTAssertEqual(grid.frames.count, count)
            }
        }
    }

    func testStackedVideosShrinkTogetherToKeepBothFramesUncropped() {
        let grid = layout([landscape, landscape], width: 296)

        XCTAssertEqual(grid.size.height, 296, accuracy: 0.001)
        XCTAssertEqual(grid.size.width, 146 * 16.0 / 9.0, accuracy: 0.001)
        for tile in grid.frames {
            XCTAssertEqual(tile.width / tile.height, 16.0 / 9.0, accuracy: 0.001)
        }
    }

    func testVariableRowWidthsAccountForEachInternalGapWhenShrinking() {
        let sizes = [landscape, square, square]
        let grid = layout(sizes, width: 296)

        XCTAssertLessThan(grid.size.width, 296)
        XCTAssertEqual(grid.size.height, 296, accuracy: 0.001)
        XCTAssertEqual(grid.frames[2].minX - grid.frames[1].maxX, 4, accuracy: 0.001)
        for (frame, original) in zip(grid.frames, sizes) {
            XCTAssertEqual(frame.width / frame.height, original.width / original.height, accuracy: 0.001)
        }
    }

    func testShrinkingNeverMakesTheAlbumTooNarrowOrConsumesTheTapArea() {
        let video = CGSize(width: 4, height: 3)
        let grid = layout([video, video], width: 296)
        XCTAssertGreaterThanOrEqual(grid.size.width, 0.82 * 296)
        for tile in layout([landscape, portrait, portrait, portrait], width: 140).frames {
            XCTAssertGreaterThanOrEqual(min(tile.width, tile.height), 44)
        }
    }

    func testTwoPortraitsShareOneRowAndTwoLandscapesStack() {
        let verticals = layout([portrait, portrait])
        let horizontals = layout([landscape, landscape])

        XCTAssertEqual(verticals.frames[0].width, verticals.frames[1].width, accuracy: 0.001)
        XCTAssertEqual(verticals.frames[1].minX - verticals.frames[0].maxX, 4, accuracy: 0.001)
        XCTAssertEqual(verticals.frames[0].height, verticals.size.height)
        XCTAssertEqual(horizontals.frames[0].height, horizontals.frames[1].height, accuracy: 0.001)
        XCTAssertEqual(horizontals.frames[1].minY - horizontals.frames[0].maxY, 4, accuracy: 0.001)
        XCTAssertEqual(horizontals.frames[0].width, horizontals.size.width)
    }

    func testMixedPairGivesMoreWidthToLandscapeWhileKeepingOrder() {
        let grid = layout([portrait, landscape])
        XCTAssertGreaterThan(grid.frames[1].width, grid.frames[0].width)
        XCTAssertEqual(grid.frames[0].minX, 0)
        XCTAssertEqual(grid.frames[1].maxX, grid.size.width, accuracy: 0.001)
    }

    func testFirstOfThreeSpansTheMatchingEdge() {
        let left = layout([portrait, square, square])
        let top = layout([landscape, square, square])

        XCTAssertEqual(left.frames[0].height, left.size.height)
        XCTAssertEqual(left.frames[1].minX, left.frames[2].minX)
        XCTAssertLessThan(left.frames[1].minY, left.frames[2].minY)
        XCTAssertEqual(top.frames[0].width, top.size.width)
        XCTAssertEqual(top.frames[1].minY, top.frames[2].minY)
        XCTAssertLessThan(top.frames[1].minX, top.frames[2].minX)
    }

    func testFourItemsAdaptToWideFirstItem() {
        XCTAssertEqual(rowCounts(layout([landscape, portrait, portrait, portrait])), [1, 3])
        XCTAssertEqual(rowCounts(layout([square, square, square, square])), [2, 2])
    }

    func testFiveItemsPickRowBreaksInOriginalOrder() {
        XCTAssertEqual(rowCounts(layout([portrait, portrait, portrait, landscape, landscape])), [3, 2])
        XCTAssertEqual(rowCounts(layout([landscape, landscape, portrait, portrait, portrait])), [2, 3])
    }

    func testSixItemsUseDifferentRowsForPortraitsAndLandscapes() {
        XCTAssertEqual(rowCounts(layout(Array(repeating: portrait, count: 6))), [3, 3])
        XCTAssertEqual(rowCounts(layout(Array(repeating: landscape, count: 6))), [2, 2, 2])
    }

    func testOnlyFirstSixDetermineGeometry() {
        let visible = [square, portrait, landscape, square, landscape, portrait]
        XCTAssertEqual(layout(visible + [portrait, landscape]), layout(visible))
    }

    func testMissingAndInvalidDimensionsBehaveLikeSquares() {
        let invalid: [CGSize] = [.zero, CGSize(width: -12, height: 3),
                                 CGSize(width: CGFloat.nan, height: 3), CGSize(width: 3, height: CGFloat.infinity)]
        XCTAssertEqual(layout(invalid), layout(Array(repeating: square, count: invalid.count)))
        XCTAssertEqual(layout([.zero]), layout([square]))
    }

    func testFractionalRowHeightsDoNotExtendBeyondTheGrid() {
        let wide = CGSize(width: 100, height: 1)
        let grid = layout([wide, square, wide, square, wide, square], width: 1)
        let bounds = CGRect(origin: .zero, size: grid.size)
        XCTAssertTrue(grid.frames.allSatisfy(bounds.contains))
    }

    func testLayoutsStayInsideBoundsAndSeparateEveryTileAtDifferentWidths() {
        let sizes = [portrait, landscape, CGSize(width: 1, height: 10_000),
                     CGSize(width: 10_000, height: 1), square, CGSize.zero]
        for width: CGFloat in [1, 96, 188, 319.5, 416] {
            for count in 2...6 {
                let input = Array(sizes.prefix(count))
                let grid = layout(input, width: width)
                XCTAssertEqual(grid, layout(input, width: width))
                XCTAssertEqual(grid.frames.count, count)
                XCTAssertLessThanOrEqual(grid.size.width, width)
                XCTAssertLessThanOrEqual(grid.size.height, width)
                for (index, frame) in grid.frames.enumerated() {
                    XCTAssertGreaterThanOrEqual(frame.minX, 0)
                    XCTAssertGreaterThanOrEqual(frame.minY, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, grid.size.width)
                    XCTAssertLessThanOrEqual(frame.maxY, grid.size.height)
                    XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), width >= 188 ? 44 : 0.01)
                    for other in grid.frames.prefix(index) {
                        XCTAssertFalse(frame.intersects(other))
                    }
                }
            }
        }
    }

    private func rowCounts(_ grid: ChatMediaGridLayout) -> [Int] {
        let rows = Dictionary(grouping: grid.frames, by: \.minY)
        return rows.keys.sorted().map { rows[$0]!.count }
    }
}
