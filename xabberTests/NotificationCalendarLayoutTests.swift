import XCTest
@testable import xabber

@MainActor
final class NotificationCalendarLayoutTests: XCTestCase {
    typealias Model = ChatSearchCalendarModel
    struct Clock: ChatSearchCalendarClock { let now: Date }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        value.firstWeekday = 2
        return value
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func model() -> Model {
        .notifications(calendar: calendar, locale: Locale(identifier: "en_GB"),
            now: date(2027, 1, 25), dates: [date(2026, 12, 31), date(2027, 1, 3), date(2027, 1, 3)])
    }

    private func resize(_ controller: ChatSearchCalendarViewController, width: CGFloat, height: CGFloat = 900) {
        controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        controller.calendarView.layoutIfNeeded()
    }

    func testThresholdUsesSafeWidthHeightAndFontMetrics() {
        func fits(_ width: CGFloat, height: CGFloat = 900, font: UIContentSizeCategory = .large,
                  inset: CGFloat = 0) -> Bool {
            ChatSearchCalendarLayout.fitsNotificationMonths(
                in: CGSize(width: width, height: height),
                safeAreaInsets: .init(top: 0, left: inset, bottom: 0, right: inset),
                contentSizeCategory: font)
        }
        let threshold: CGFloat = 14 * 44 + 3 * 16
        XCTAssertTrue(fits(threshold))
        XCTAssertFalse(fits(threshold - 1))
        XCTAssertFalse(fits(threshold, inset: 12))
        XCTAssertFalse(fits(900, height: 360))
        XCTAssertFalse(fits(threshold, font: .accessibilityExtraExtraExtraLarge))
    }

    func testPairSharesSelectionFiltersAndWeekdaysAcrossNewYearAndLocale() throws {
        var current = model()
        let months = current.notificationMonths
        XCTAssertEqual(months.count, 2)
        let december = try XCTUnwrap(months.first)
        let january = try XCTUnwrap(months.last)
        XCTAssertEqual(december.visibleMonthStart, date(2026, 12, 1))
        XCTAssertEqual(january.visibleMonthStart, date(2027, 1, 1))
        XCTAssertEqual(december.weekdaySymbols, january.weekdaySymbols)
        XCTAssertEqual(january.daySlots.first { $0.dayNumber == 3 }?.notificationCount, 2)
        let previous = try XCTUnwrap(december.daySlots.first { $0.dayNumber == 31 })
        XCTAssertTrue(current.selectDay(id: previous.id))
        XCTAssertEqual(current.selectedDate, date(2026, 12, 31))
        current.resetNotificationCalendar(calendar: calendar, locale: Locale(identifier: "ru_RU"),
            now: date(2027, 1, 25), dates: [date(2026, 12, 31)])
        let changed = current.notificationMonths
        XCTAssertNotEqual(changed.first?.monthTitle, december.monthTitle)
        XCTAssertEqual(changed.flatMap(\.daySlots).filter(\.isSelected).map(\.id), [previous.id])
        XCTAssertEqual(changed.last?.daySlots.first { $0.dayNumber == 3 }?.notificationCount, 0)
    }

    func testWideSheetHasOneSetOfActionsAndReturnsToSelectedMonthAfterResize() throws {
        let controller = ChatSearchCalendarViewController(model: model(), animationSpec: .immediate)
        let view = controller.calendarView
        resize(controller, width: 800)
        XCTAssertTrue(view.previousButton.isHidden)
        XCTAssertTrue(view.nextButton.isHidden)
        XCTAssertTrue(view.monthButton.isHidden)
        let other = try XCTUnwrap(view.previousMonthCollection)
        XCTAssertLessThan(other.frame.maxX, view.collectionView.frame.minX)
        XCTAssertGreaterThanOrEqual(other.bounds.width / 7, 44)
        XCTAssertEqual(view.contentScrollView.contentSize.width, view.bounds.width)
        let december = try XCTUnwrap(view.previousMonthSnapshot)
        let i = try XCTUnwrap(december.daySlots.firstIndex { $0.dayNumber == 31 })
        var completed: Date?
        controller.onComplete = { completed = $0 }
        view.collectionView(other, didSelectItemAt: IndexPath(item: i, section: 0))
        XCTAssertEqual(completed, date(2026, 12, 31))
        XCTAssertTrue(view.preferredAccessibilityFocusView is ChatSearchCalendarDayCell)
        controller.updateNotificationDates([date(2026, 12, 31), date(2026, 12, 31)])
        XCTAssertEqual(view.previousMonthSnapshot?.daySlots[i].notificationCount, 2)
        resize(controller, width: 390)
        XCTAssertNil(view.previousMonthSnapshot)
        XCTAssertFalse(view.nextButton.isHidden)
        XCTAssertEqual(view.renderedSnapshot?.visibleMonthStart, date(2026, 12, 1))
        XCTAssertEqual(view.renderedSnapshot?.daySlots[i].isSelected, true)
        XCTAssertEqual(view.renderedSnapshot?.daySlots[i].notificationCount, 2)
        resize(controller, width: 800)
        XCTAssertEqual(view.previousMonthSnapshot?.daySlots[i].isSelected, true)
        resize(controller, width: 800, height: 320)
        XCTAssertNil(view.previousMonthSnapshot)
    }

    func testRTLUsesReadingOrderOnceForUnequalWeekCountsAndChatAlwaysStaysSingle() throws {
        let model = Model.notifications(calendar: calendar, locale: Locale(identifier: "en_GB"),
            now: date(2025, 6, 30), dates: [date(2025, 5, 1), date(2025, 6, 1)])
        let controller = ChatSearchCalendarViewController(model: model, animationSpec: .immediate)
        let view = controller.calendarView
        view.semanticContentAttribute = .forceRightToLeft
        resize(controller, width: 830)
        let older = try XCTUnwrap(view.previousMonthCollection)
        let first = try XCTUnwrap(view.previousMonthSnapshot)
        let last = try XCTUnwrap(view.renderedSnapshot)
        XCTAssertNotEqual(first.rowCount, last.rowCount)
        XCTAssertGreaterThan(older.frame.minX, view.collectionView.frame.maxX)
        for grid in [older, view.collectionView] {
            grid.layoutIfNeeded()
            let start = try XCTUnwrap(grid.cellForItem(at: IndexPath(item: 0, section: 0)))
            let end = try XCTUnwrap(grid.cellForItem(at: IndexPath(item: 6, section: 0)))
            XCTAssertGreaterThan(start.frame.minX, end.frame.minX)
        }
        let order = try XCTUnwrap(view.accessibilityElements as? [UIView])
        XCTAssertEqual(order.compactMap { $0 as? UICollectionView }, [older, view.collectionView])
        XCTAssertEqual(order.filter { $0 === view.doneButton }.count, 1)
        XCTAssertEqual(order.compactMap { ($0 as? UILabel)?.text }.suffix(2), [first.monthTitle, last.monthTitle])
        let ids = (first.daySlots + last.daySlots).filter(\.isInVisibleMonth).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        let chat = ChatSearchCalendarViewController(model: Model(calendar: calendar, locale: .current,
            clock: Clock(now: date(2025, 6, 30))), animationSpec: .immediate)
        resize(chat, width: 1024)
        XCTAssertNil(chat.calendarView.previousMonthSnapshot)
        XCTAssertFalse(chat.calendarView.monthButton.isHidden)
    }
}
