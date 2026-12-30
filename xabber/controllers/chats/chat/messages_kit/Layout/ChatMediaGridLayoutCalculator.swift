import CoreGraphics
import Foundation

struct ChatMediaGridLayout: Equatable {
    let size: CGSize
    /// One frame per visible attachment, in message order.
    let frames: [CGRect]

    static let empty = ChatMediaGridLayout(size: .zero, frames: [])

    /// A capped portrait fills its preview only if the crop stays small.
    fileprivate(set) var cropsSingleItem = false

    // Caption changes can resize a preview even when the file is unchanged.
    // Checking these avoids hashing the entire message again during scrolling.
    fileprivate var aspects: [CGFloat] = []
    fileprivate var availableWidth: CGFloat = 0
    fileprivate var hasCaption = false

    func matches(sizes: [CGSize], maxWidth: CGFloat?, hasCaption: Bool) -> Bool {
        guard self.hasCaption == hasCaption else { return false }
        guard !frames.isEmpty, maxWidth.map({ abs($0 - availableWidth) < 0.01 }) ?? true else { return false }
        return aspects == sizes.map(ChatMediaGridLayoutCalculator.aspectRatio)
    }
}

enum ChatMediaGridLayoutCalculator {
    static let visibleLimit = 6
    private static let minimumTileSide: CGFloat = 44

    static func layout(sizes: [CGSize], maxWidth: CGFloat, hasCaption: Bool = false) -> ChatMediaGridLayout {
        guard maxWidth.isNormal, maxWidth > 0, !sizes.isEmpty else { return .empty }
        let aspects = sizes.prefix(visibleLimit).map(aspectRatio)
        var layout = makeLayout(aspects: aspects, maxWidth: maxWidth, hasCaption: hasCaption)
        layout.hasCaption = hasCaption
        layout.aspects = aspects
        layout.availableWidth = maxWidth
        return layout
    }

    private static func makeLayout(aspects: [CGFloat], maxWidth: CGFloat, hasCaption: Bool) -> ChatMediaGridLayout {
        if aspects.count == 1 {
            let ratio = aspects[0]
            let minimum = min(minimumTileSide, maxWidth)
            // A standalone portrait grows at its natural aspect. With a caption the
            // preview spans the text block, allowing more height for phone screens.
            let maximumHeight = maxWidth * (hasCaption ? 1.9 : 1.6)
            let naturalHeight = maxWidth / ratio
            let height = max(minimum, min(naturalHeight, maximumHeight))
            let width = hasCaption || naturalHeight <= maximumHeight
                ? maxWidth : max(minimum, height * ratio)
            let size = CGSize(width: width, height: height)
            var grid = ChatMediaGridLayout(size: size, frames: [CGRect(origin: .zero, size: size)])
            // Keep at least 85% of a screenshot. Extra-long captures use aspect fit.
            grid.cropsSingleItem = hasCaption && naturalHeight > height && height / naturalHeight >= 0.85
            return grid
        }

        // Limit the influence of panoramas and long screenshots on neighbouring tiles.
        let ratios = aspects.map { min(2, max(0.5, $0)) }
        let grid = Grid(width: maxWidth, fillsWidth: hasCaption)
        switch ratios.count {
        case 2:
            return grid.rows(ratios.allSatisfy { $0 > 1.2 } ? [1, 1] : [2], ratios)
        case 3:
            return grid.leadingItem(ratios)
        case 4:
            return grid.best([grid.rows([2, 2], ratios), grid.leadingItem(ratios)], ratios)
        case 5:
            return grid.best([[2, 3], [3, 2], [1, 2, 2], [2, 1, 2], [2, 2, 1]].map {
                grid.rows($0, ratios)
            }, ratios)
        default:
            return grid.best([[3, 3], [2, 2, 2], [1, 2, 3], [1, 3, 2], [2, 1, 3], [2, 3, 1],
                              [3, 1, 2], [3, 2, 1]].map { grid.rows($0, ratios) }, ratios)
        }
    }

    fileprivate static func aspectRatio(_ size: CGSize) -> CGFloat {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return 1 }
        return size.width / size.height
    }

    private struct Grid {
        let width: CGFloat
        let gap: CGFloat
        let fillsWidth: Bool

        init(width: CGFloat, fillsWidth: Bool) {
            self.fillsWidth = fillsWidth
            self.width = width
            gap = min(4, width / 12)
        }

        /// Transposing the same two-row layout puts a portrait on the left.
        func leadingItem(_ ratios: [CGFloat]) -> ChatMediaGridLayout {
            let counts = [1, ratios.count - 1]
            guard ratios[0] < 1 else { return rows(counts, ratios) }
            let columns = rows(counts, ratios.map { 1 / $0 }, transposed: true)
            return ChatMediaGridLayout(
                size: CGSize(width: columns.size.height, height: columns.size.width),
                frames: columns.frames.map {
                    CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width)
                }
            )
        }

        func rows(_ counts: [Int], _ ratios: [CGFloat], transposed: Bool = false) -> ChatMediaGridLayout {
            var start = 0
            let groups = counts.map { count in
                defer { start += count }
                let items = Array(ratios[start..<(start + count)])
                return (items: items, gaps: gap * CGFloat(count - 1), slope: 1 / items.reduce(0, +))
            }
            // Each justified row has height (rowWidth - gaps) / sum(aspect ratios).
            // Solve for the width that fits all rows before resorting to cropping.
            let rowGaps = gap * CGFloat(groups.count - 1)
            let slope = groups.reduce(CGFloat.zero) { $0 + $1.slope }
            let correction = groups.reduce(CGFloat.zero) { $0 + $1.gaps * $1.slope }
            let fittingWidth = (width - rowGaps + correction) / slope
            let columns = CGFloat(counts.max() ?? 1)
            let touchWidth = columns * minimumTileSide + (columns - 1) * gap
            let rowWidth = fillsWidth && !transposed ? width : min(width, max(0.82 * width, touchWidth, fittingWidth))
            let idealHeights = groups.map { (rowWidth - $0.gaps) * $0.slope }
            let contentHeight = max(minimumTileSide * CGFloat(groups.count), idealHeights.reduce(0, +))
            let height = fillsWidth && transposed ? width : min(width, contentHeight + rowGaps)
            let heights = distribute(height - rowGaps, weights: idealHeights)
            var frames: [CGRect] = []
            frames.reserveCapacity(ratios.count)
            var y: CGFloat = 0
            for (group, rowHeight) in zip(groups, heights) {
                let widths = distribute(rowWidth - group.gaps, weights: group.items)
                let top = origin(y, length: rowHeight, limit: height)
                var x: CGFloat = 0
                for tileWidth in widths {
                    let left = origin(x, length: tileWidth, limit: rowWidth)
                    frames.append(CGRect(x: left, y: top, width: tileWidth, height: rowHeight))
                    x += tileWidth + gap
                }
                y += rowHeight + gap
            }
            return ChatMediaGridLayout(size: CGSize(width: rowWidth, height: height), frames: frames)
        }

        /// Fractional widths can add up to a point just beyond the trailing edge.
        /// Move that tile inward by the rounding error, keeping its tap area intact.
        private func origin(_ value: CGFloat, length: CGFloat, limit: CGFloat) -> CGFloat {
            value + length <= limit ? value : max(0, (limit - length).nextDown)
        }

        /// Reserve the minimum for undersized tiles and redistribute the remainder.
        private func distribute(_ length: CGFloat, weights: [CGFloat]) -> [CGFloat] {
            let minimum = min(minimumTileSide, length / CGFloat(weights.count))
            let sum = weights.reduce(0, +)
            let ideal = weights.map { length * ($0 / sum) }
            guard ideal.contains(where: { $0 < minimum }) else { return ideal }
            let extra = ideal.map { max(0, $0 - minimum) }
            let surplus = extra.reduce(0, +)
            guard surplus > 0 else { return Array(repeating: length / CGFloat(weights.count), count: weights.count) }
            let remainder = max(0, length - minimum * CGFloat(weights.count))
            return extra.map { minimum + remainder * ($0 / surplus) }
        }

        /// Prefer less aspect-fill cropping, then a compact set of similarly sized tiles.
        func best(_ candidates: [ChatMediaGridLayout], _ ratios: [CGFloat]) -> ChatMediaGridLayout {
            var best = ChatMediaGridLayout.empty
            var lowestCost = CGFloat.infinity
            for candidate in candidates {
                var cost: CGFloat = 0
                for (tile, ratio) in zip(candidate.frames, ratios) {
                    let relativeAspect = (tile.width / tile.height) / ratio
                    let crop = 1 - min(relativeAspect, 1 / relativeAspect)
                    let relativeArea = (tile.width / width) * (tile.height / width) * CGFloat(ratios.count)
                    cost += crop + 0.2 * abs(1 - relativeArea)
                }
                if cost < lowestCost {
                    lowestCost = cost
                    best = candidate
                }
            }
            return best
        }
    }
}
