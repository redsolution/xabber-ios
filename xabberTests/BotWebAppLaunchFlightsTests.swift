import XCTest
@testable import xabber

final class BotWebAppLaunchFlightsTests: XCTestCase {
    func testOnlyOnePendingLaunchPerAccountAndBot() {
        let flights = BotWebAppLaunchFlights(timeout: 10)
        let alice = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let bob = BotWebAppLaunchFlights.Scope(owner: "bob", bot: "bot")
        let first = flights.begin(scope: alice, stream: 1, scene: "window-a", now: 0)
        XCTAssertNotNil(first)
        XCTAssertNil(flights.begin(scope: alice, stream: 1, scene: "window-b", now: 1))
        XCTAssertNotNil(flights.begin(scope: bob, stream: 1, scene: "window-b", now: 1))
    }

    func testResponseRequiresMatchingStreamAndCompletesOnce() throws {
        let flights = BotWebAppLaunchFlights(timeout: 10)
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let token = try XCTUnwrap(flights.begin(scope: scope, stream: 4, scene: "a", now: 0))
        XCTAssertNil(flights.receive(scope: scope, stream: 5, now: 1))
        XCTAssertEqual(flights.receive(scope: scope, stream: 4, now: 2), token)
        XCTAssertNil(flights.receive(scope: scope, stream: 4, now: 3))
    }

    func testTimeoutMakesLaterResponseAmbiguousAcrossReconnect() throws {
        let flights = BotWebAppLaunchFlights(timeout: 10)
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        _ = try XCTUnwrap(flights.begin(scope: scope, stream: 1, scene: "a", now: 0))
        XCTAssertNil(flights.receive(scope: scope, stream: 1, now: 10))
        let next = try XCTUnwrap(flights.begin(scope: scope, stream: 1, scene: "a", now: 11))
        XCTAssertTrue(next.isAmbiguous)
        XCTAssertNil(flights.receive(scope: scope, stream: 1, now: 12))
        XCTAssertEqual(flights.receiveForUserReview(scope: scope, stream: 1, now: 12), next)
        XCTAssertNil(flights.receiveForUserReview(scope: scope, stream: 1, now: 12))
        flights.clear(owner: "alice")
        let fresh = try XCTUnwrap(flights.begin(scope: scope, stream: 2, scene: "a", now: 13))
        XCTAssertTrue(fresh.isAmbiguous)
    }

    func testCancelledUnsentAttemptDoesNotTaintNextAttempt() throws {
        let flights = BotWebAppLaunchFlights(timeout: 10)
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let token = try XCTUnwrap(flights.begin(scope: scope, stream: 1, scene: "a", now: 0))
        flights.cancelUnsent(token)
        let next = try XCTUnwrap(flights.begin(scope: scope, stream: 1, scene: "a", now: 1))
        XCTAssertFalse(next.isAmbiguous)
        flights.cancelUnsent(token)
        XCTAssertEqual(flights.receive(scope: scope, stream: 1, now: 2), next)
    }

    func testDuplicateResponseRequiresUserReviewForNextLaunch() throws {
        let flights = BotWebAppLaunchFlights(timeout: 10)
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let first = try XCTUnwrap(flights.begin(scope: scope, stream: 1, scene: "a", now: 0))
        XCTAssertEqual(flights.receive(scope: scope, stream: 1, now: 1), first)
        let next = try XCTUnwrap(flights.begin(scope: scope, stream: 1, scene: "a", now: 2))
        XCTAssertNil(flights.receive(scope: scope, stream: 1, now: 3))
        XCTAssertEqual(flights.receiveForUserReview(scope: scope, stream: 1, now: 3), next)
    }
}
