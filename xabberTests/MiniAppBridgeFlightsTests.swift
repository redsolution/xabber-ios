import XCTest
@testable import xabber

final class MiniAppBridgeFlightsTests: XCTestCase {
    private func key(_ session: String = "a", _ generation: Int = 1,
                     _ id: String = "1") -> MiniAppBridgeFlights.Key {
        .init(session: session, generation: generation, direction: .pageToHost, id: id)
    }

    func testDuplicateCannotBeginWhilePendingOrDuringQuarantine() {
        let flights = MiniAppBridgeFlights(timeout: 10, quarantine: 20, limit: 4)
        let request = key()
        XCTAssertTrue(flights.begin(request, now: 0))
        XCTAssertFalse(flights.begin(request, now: 1))
        XCTAssertTrue(flights.finish(request, now: 2))
        XCTAssertFalse(flights.finish(request, now: 3))
        XCTAssertFalse(flights.begin(request, now: 21))
        XCTAssertTrue(flights.begin(request, now: 22))
    }

    func testTimeoutCompletesOnceAndRejectsLateResponse() {
        let flights = MiniAppBridgeFlights(timeout: 10, quarantine: 20, limit: 4)
        let request = key()
        XCTAssertTrue(flights.begin(request, now: 0))
        XCTAssertEqual(flights.expire(now: 10), [request])
        XCTAssertFalse(flights.finish(request, now: 11))
        XCTAssertFalse(flights.begin(request, now: 12))
        XCTAssertTrue(flights.begin(request, now: 30))
    }

    func testInvalidationIsScopedAndRejectsLateCompletion() {
        let flights = MiniAppBridgeFlights(timeout: 10, quarantine: 20, limit: 4)
        let old = key()
        let other = key("b")
        let next = key("a", 2)
        XCTAssertTrue(flights.begin(old, now: 0))
        XCTAssertTrue(flights.begin(other, now: 0))
        XCTAssertEqual(flights.invalidate(session: "a", generation: 1, now: 1), [old])
        XCTAssertFalse(flights.finish(old, now: 2))
        XCTAssertTrue(flights.begin(next, now: 2))
        XCTAssertTrue(flights.finish(other, now: 2))
    }

    func testLimitAppliesToEachSessionAndBoundsQuarantine() {
        let flights = MiniAppBridgeFlights(timeout: 10, quarantine: 20, limit: 1)
        XCTAssertTrue(flights.begin(key(), now: 0))
        XCTAssertFalse(flights.begin(key("a", 1, "2"), now: 0))
        XCTAssertTrue(flights.begin(key("b"), now: 0))
        XCTAssertTrue(flights.finish(key(), now: 1))
        XCTAssertFalse(flights.begin(key("a", 1, "2"), now: 1))
        XCTAssertTrue(flights.begin(key("a", 1, "2"), now: 21))
    }
}
