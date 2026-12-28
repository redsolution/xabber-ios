import XCTest
@testable import xabber

@MainActor
final class NotificationCalendarActivityTests: XCTestCase {
    typealias Model = ChatSearchCalendarModel
    let locale = Locale(identifier: "en_US")

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, in cal: Calendar? = nil) -> Date {
        (cal ?? calendar()).date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testActivityLevelsSpokenCountsAndNonColorCue() throws {
        let day = date(2026, 12, 12)
        let cell = ChatSearchCalendarDayCell(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        cell.applyAdaptiveEnvironment(.init(contentSizeCategory: .large, layoutDirection: .rightToLeft,
            accessibilityContrast: .normal, differentiateWithoutColor: true, reduceTransparency: false,
            reduceMotion: false, userInterfaceStyle: .dark))
        var model = Model.notifications(calendar: calendar(), locale: locale, now: date(2026, 12, 15), dates: [])
        var spoken = Set<String>()
        for (count, level) in [(0, 0), (1, 1), (2, 1), (3, 2), (5, 2), (6, 3), (10, 3), (11, 4), (20, 4), (21, 5)] {
            model.updateNotificationDates(Array(repeating: day, count: count))
            let slot = try XCTUnwrap(model.snapshot.daySlots.first { $0.dayNumber == 12 })
            XCTAssertEqual(slot.notificationCount, count)
            XCTAssertEqual(slot.activityLevel, level)
            XCTAssertEqual(slot.isInteractive, count > 0)
            cell.configure(with: slot)
            XCTAssertEqual(cell.activityMark.isHidden, count == 0)
            spoken.insert(try XCTUnwrap(cell.accessibilityValue))
        }
        XCTAssertEqual(spoken.count, 10)
        cell.prepareForReuse()
        XCTAssertTrue(cell.activityMark.isHidden)
        XCTAssertNil(cell.accessibilityValue)
    }

    func testPageReplacementLosingSelectionAndNewYearPreserveMonth() throws {
        let now = date(2027, 1, 2)
        let day = date(2026, 12, 31)
        var model = Model.notifications(calendar: calendar(), locale: locale, now: now, dates: [day, date(2027, 1, 3)])
        XCTAssertFalse(try XCTUnwrap(model.snapshot.daySlots.first { $0.dayNumber == 3 }).isInteractive)
        XCTAssertTrue(model.navigateMonth(.previous))
        let slot = try XCTUnwrap(model.snapshot.daySlots.first { $0.dayNumber == 31 })
        XCTAssertTrue(model.selectDay(id: slot.id))
        model.updateNotificationDates([day])
        XCTAssertEqual(model.snapshot.daySlots.first { $0.id == slot.id }?.notificationCount, 1)
        XCTAssertNotNil(model.completionEvent)
        model.updateNotificationDates([])
        XCTAssertFalse(model.snapshot.isDoneEnabled)
        XCTAssertNil(model.completionEvent)
        XCTAssertEqual(model.snapshot.visibleMonthStart, date(2026, 12, 1, 0))
    }

    func testDSTAndTimeZoneRebucketAbsoluteInstantsAndKeepVisibleLeapMonth() throws {
        let ny = calendar("America/New_York")
        let now = date(2024, 3, 15)
        let dates = [date(2024, 3, 10, 0, in: ny), date(2024, 3, 10, 23, in: ny), date(2024, 3, 1, 1)]
        var model = Model.notifications(calendar: ny, locale: locale, now: now, dates: dates)
        XCTAssertEqual(model.snapshot.daySlots.first { $0.dayNumber == 10 }?.notificationCount, 2)
        XCTAssertTrue(model.navigateMonth(.previous))
        XCTAssertEqual(model.snapshot.daySlots.first { $0.dayNumber == 29 }?.notificationCount, 1)
        model.resetNotificationCalendar(calendar: calendar(), locale: locale, now: now, dates: dates)
        XCTAssertEqual(model.snapshot.daySlots.first { $0.dayNumber == 29 }?.notificationCount, 0)
        XCTAssertTrue(model.navigateMonth(.next))
        XCTAssertEqual(model.snapshot.daySlots.first { $0.dayNumber == 10 }?.notificationCount, 1)
        XCTAssertEqual(model.snapshot.daySlots.first { $0.dayNumber == 11 }?.notificationCount, 1)
    }

    func testDeduplicatesAcrossPagesWithoutMergingOwnersOrCountingHeaders() {
        let controller = NotificationsListViewController()
        func row(_ owner: String, header: Bool = false) -> NotificationsListViewController.DatasourceChild {
            let item = NotificationStorageItem()
            item.owner = owner
            item.primary = owner + "-row"
            item.uniqueId = "shared"
            let child = NotificationsListViewController.DatasourceChild(primary: item.primary, category: .mention,
                owner: owner, jid: "room", title: NSAttributedString(string: "text"), date: Date(),
                avatarUrl: nil, badgeIcon: "", isRead: false, isHeader: header)
            child.notificationKey = NotificationSelectionKey(item, service: "service")
            return child
        }
        controller.datasource = [.init(title: "", key: "notifications", childs: [row("a"), row("b")]),
                                 .init(title: "", key: "notifications", childs: [row("a"), row("c", header: true)])]
        XCTAssertEqual(controller.notificationDates.count, 2)
    }
}
