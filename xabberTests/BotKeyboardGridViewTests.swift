import XCTest
@testable import xabber

@MainActor
final class BotKeyboardGridViewTests: XCTestCase {
    private func item(_ label: String, id: String? = nil, enabled: Bool = true, busy: Bool = false) -> BotKeyboardGridView.Item {
        .init(id: id ?? label, label: label, enabled: enabled, busy: busy)
    }

    func testInlineButtonsShareGlassWithoutBlockingActions() throws {
        let view = BotKeyboardGridView(style: .inlineGlass)
        var selected: [String] = []
        view.configure(rows: [[item("Open", id: "open"), item("Help", id: "help")]], onTap: { selected.append($0) })
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 44)
        view.layoutIfNeeded()

        let surface = try XCTUnwrap(view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        XCTAssertEqual(view.subviews.compactMap { $0 as? UIVisualEffectView }.count, 1)
        XCTAssertTrue(view.buttons.allSatisfy { $0.backgroundColor == .clear })
        XCTAssertTrue(view.buttons.allSatisfy { !$0.subviews.contains { $0 is UIVisualEffectView } })
        XCTAssertFalse(surface.isUserInteractionEnabled)
        XCTAssertEqual(surface.frame, view.bounds)
        if #available(iOS 26.0, *) {
            XCTAssertTrue(surface.effect is UIGlassEffect)
        } else {
            XCTAssertTrue(surface.effect is UIBlurEffect)
        }
        view.buttons.forEach { $0.sendActions(for: .touchUpInside) }
        XCTAssertEqual(selected, ["open", "help"])
    }

    func testInlineGlassUsesConfiguredIndividualBubbleCorners() throws {
        let view = BotKeyboardGridView(style: .inlineGlass)
        view.setInlineCornerRadii(topLeft: 4, topRight: 8, bottomLeft: 12, bottomRight: 16)
        view.configure(rows: [[item("First"), item("Second")]], onTap: { _ in })
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 44)
        view.layoutIfNeeded()
        let surface = try XCTUnwrap(view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        if #available(iOS 26.0, *) {
            XCTAssertEqual(surface.cornerConfiguration, .corners(topLeftRadius: .fixed(4), topRightRadius: .fixed(8), bottomLeftRadius: .fixed(12), bottomRightRadius: .fixed(16)))
        } else {
            let mask = try XCTUnwrap(surface.layer.mask as? CAShapeLayer)
            XCTAssertNotNil(mask.path)
        }
    }

    func testDefaultKeyboardKeepsReplyButtonAppearance() throws {
        let view = BotKeyboardGridView()
        view.configure(rows: [[item("Reply")]], onTap: { _ in })
        let button = try XCTUnwrap(view.buttons.first)
        XCTAssertEqual(button.backgroundColor, .secondarySystemBackground)
        XCTAssertFalse(button.subviews.contains { $0 is UIVisualEffectView })
    }

    func testRowsWrapAtNarrowWidthWithoutCombiningExplicitRows() {
        let view = BotKeyboardGridView()
        view.configure(rows: [[item("a"), item("b"), item("c")], [item("d")]], onTap: { _ in })
        view.frame = CGRect(x: 0, y: 0, width: 190, height: 300)
        view.layoutIfNeeded()
        let frames = view.buttons.map(\.frame)
        XCTAssertEqual(frames.count, 4)
        XCTAssertEqual(frames[0].minY, frames[1].minY)
        XCTAssertGreaterThan(frames[2].minY, frames[1].minY)
        XCTAssertGreaterThan(frames[3].minY, frames[2].minY)
        XCTAssertTrue(frames.allSatisfy { $0.width >= 44 && $0.height >= 44 })
        XCTAssertEqual(view.sizeThatFits(CGSize(width: 190, height: CGFloat.greatestFiniteMagnitude)).height, frames.last?.maxY)
    }

    func testReconfigureRemovesOldHandlersAndPreservesIdentity() {
        let view = BotKeyboardGridView()
        var selected: [String] = []
        view.configure(rows: [[item("Same", id: "old")]], onTap: { selected.append($0) })
        let staleButton = view.buttons[0]
        view.configure(rows: [[item("Same", id: "new")]], onTap: { selected.append($0) })
        staleButton.sendActions(for: .touchUpInside)
        view.buttons[0].sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, ["new"])
    }

    func testDisabledAndBusyButtonsCannotTriggerActions() {
        let view = BotKeyboardGridView()
        var selected: [String] = []
        view.configure(rows: [[item("disabled", enabled: false), item("busy", busy: true)]], onTap: { selected.append($0) })
        XCTAssertTrue(view.buttons.allSatisfy { !$0.isEnabled })
        view.buttons.forEach { $0.sendActions(for: .touchUpInside) }
        XCTAssertTrue(selected.isEmpty)
    }

    func testRTLReversesVisualPlacementAndPreservesAccessibleLabels() {
        let view = BotKeyboardGridView()
        view.semanticContentAttribute = .forceRightToLeft
        view.configure(rows: [[item("first"), item("second")]], onTap: { _ in })
        view.frame = CGRect(x: 0, y: 0, width: 220, height: 100)
        view.layoutIfNeeded()
        XCTAssertGreaterThan(view.buttons[0].frame.minX, view.buttons[1].frame.minX)
        XCTAssertEqual(view.buttons.map(\.accessibilityLabel), ["first", "second"])
    }

    func testLongLabelContributesToHeightAndIsNotTruncated() {
        let view = BotKeyboardGridView()
        let label = String(repeating: "long label ", count: 20)
        view.configure(rows: [[item(label)]], onTap: { _ in })
        let size = view.sizeThatFits(CGSize(width: 120, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertGreaterThan(size.height, 44)
        XCTAssertEqual(view.buttons[0].titleLabel?.numberOfLines, 0)
        XCTAssertEqual(view.buttons[0].accessibilityLabel, label)
    }

    func testPureGeometryWrapsRowsAndPreservesOrder() {
        let result = BotKeyboardGridGeometry.layout(rowCounts: [3, 1], width: 190, rightToLeft: false) { index, _ in
            index == 1 ? 60 : 20
        }
        XCTAssertEqual(result.frames.count, 4)
        XCTAssertEqual(result.frames[0].height, 60)
        XCTAssertEqual(result.frames[1].height, 60)
        XCTAssertEqual(result.frames[2].height, 44)
        XCTAssertGreaterThan(result.frames[3].minY, result.frames[2].minY)
        XCTAssertEqual(result.height, result.frames[3].maxY)
    }

    func testPureGeometryHandlesEmptyAndInvalidWidths() {
        for width in [CGFloat.zero, -.infinity, .infinity, .nan] {
            let result = BotKeyboardGridGeometry.layout(rowCounts: [1], width: width, rightToLeft: false) { _, _ in 44 }
            XCTAssertTrue(result.frames.isEmpty)
            XCTAssertEqual(result.height, 0)
        }
        let empty = BotKeyboardGridGeometry.layout(rowCounts: [], width: 200, rightToLeft: false) { _, _ in 44 }
        XCTAssertEqual(empty.height, 0)
    }

    func testPureGeometryMatchesViewFrames() {
        let view = BotKeyboardGridView()
        let items = [[item("First"), item("Second"), item("Third")]]
        view.configure(rows: items, onTap: { _ in })
        view.frame = CGRect(x: 0, y: 0, width: 190, height: 200)
        view.layoutIfNeeded()
        let font = view.buttons[0].titleLabel!.font!
        let labels = items.flatMap { $0.map(\.label) }
        let expected = BotKeyboardGridGeometry.layout(rowCounts: items.map(\.count), width: 190, rightToLeft: false) { index, width in
            BotKeyboardGridGeometry.buttonHeight(label: labels[index], width: width, font: font)
        }
        XCTAssertEqual(view.buttons.map(\.frame), expected.frames)
        XCTAssertEqual(view.sizeThatFits(CGSize(width: 190, height: 1000)).height, expected.height)
    }
}
