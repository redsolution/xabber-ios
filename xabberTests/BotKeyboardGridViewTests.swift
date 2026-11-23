import XCTest
@testable import xabber

@MainActor
final class BotKeyboardGridViewTests: XCTestCase {
    private func item(_ label: String, id: String? = nil, enabled: Bool = true, busy: Bool = false) -> BotKeyboardGridView.Item {
        .init(id: id ?? label, label: label, enabled: enabled, busy: busy)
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
}
