import XCTest
@testable import xabber

final class SyncUnknownRetrySchedulerTests: XCTestCase {
    private final class Clock {
        var tasks: [(TimeInterval, () -> Void)] = []
        func schedule(_ delay: TimeInterval, _ action: @escaping () -> Void) { tasks.append((delay, action)) }
        func fire(_ delay: TimeInterval) {
            guard let index = tasks.firstIndex(where: { $0.0 == delay }) else {
                XCTFail("Missing timer for \(delay)")
                return
            }
            tasks.remove(at: index).1()
        }
    }

    private func key(_ primary: String, generation: UInt64 = 1, stanza: String = "marker") -> SyncUnknownReadRetryKey {
        SyncUnknownReadRetryKey(owner: "owner", jid: "peer", primary: primary, stanzaID: stanza, generation: generation)
    }

    func testWaitingWorkIsDeduplicatedBoundedAndWakesInFIFOOrder() {
        let clock = Clock()
        let scheduler = SyncUnknownRetryScheduler(maxActive: 1, maxWaiting: 2, maxAttempts: 3,
            timeout: 10, retryDelay: 1, scheduleAfter: clock.schedule)
        var started: [String] = []
        var completions: [String: (SyncUnknownRetryScheduler.Outcome) -> Void] = [:]
        func work(_ name: String) -> (@escaping (SyncUnknownRetryScheduler.Outcome) -> Void) -> Void {
            { completion in started.append(name); completions[name] = completion }
        }
        XCTAssertTrue(scheduler.submit(key: key("a"), work: work("a")))
        XCTAssertTrue(scheduler.submit(key: key("b"), work: work("b")))
        XCTAssertTrue(scheduler.submit(key: key("b"), work: work("duplicate")))
        XCTAssertTrue(scheduler.submit(key: key("c"), work: work("c")))
        XCTAssertFalse(scheduler.submit(key: key("overflow"), work: work("overflow")))
        XCTAssertEqual(started, ["a"])
        completions["a"]?(.resolved)
        XCTAssertEqual(started, ["a", "b"])
        completions["b"]?(.resolved)
        XCTAssertEqual(started, ["a", "b", "c"])
    }

    func testNegativeResponseStopsAtThreeAttemptsAndNewGenerationHasOwnBudget() {
        let clock = Clock()
        let scheduler = SyncUnknownRetryScheduler(maxActive: 1, maxWaiting: 2, maxAttempts: 3,
            timeout: 10, retryDelay: 1, scheduleAfter: clock.schedule)
        var starts = 0
        var completion: ((SyncUnknownRetryScheduler.Outcome) -> Void)?
        let work: (@escaping (SyncUnknownRetryScheduler.Outcome) -> Void) -> Void = {
            starts += 1; completion = $0
        }
        XCTAssertTrue(scheduler.submit(key: key("a"), work: work))
        for attempt in 1...3 {
            XCTAssertEqual(starts, attempt)
            completion?(.retry)
            if attempt < 3 { clock.fire(1) }
        }
        XCTAssertFalse(scheduler.submit(key: key("a"), work: work))
        XCTAssertEqual(starts, 3)
        XCTAssertTrue(scheduler.submit(key: key("a", generation: 2), work: work))
        XCTAssertEqual(starts, 4)
    }

    func testTimeoutRetriesAndIgnoresLateCompletionFromPreviousAttempt() {
        let clock = Clock()
        let scheduler = SyncUnknownRetryScheduler(maxActive: 1, maxWaiting: 2, maxAttempts: 3,
            timeout: 10, retryDelay: 1, scheduleAfter: clock.schedule)
        var completions: [(SyncUnknownRetryScheduler.Outcome) -> Void] = []
        XCTAssertTrue(scheduler.submit(key: key("a")) { completions.append($0) })
        XCTAssertEqual(completions.count, 1)
        clock.fire(10)
        clock.fire(1)
        XCTAssertEqual(completions.count, 2)
        completions[0](.resolved)
        completions[1](.retry)
        clock.fire(1)
        XCTAssertEqual(completions.count, 3)
        completions[2](.resolved)
    }

    func testExhaustionCapFailsClosedAndNewGenerationIsIndependent() {
        let clock = Clock()
        let scheduler = SyncUnknownRetryScheduler(maxActive: 1, maxWaiting: 2, maxAttempts: 1,
            maxExhausted: 1, timeout: 10, retryDelay: 1, scheduleAfter: clock.schedule)
        var finish: ((SyncUnknownRetryScheduler.Outcome) -> Void)?
        XCTAssertTrue(scheduler.submit(key: key("a")) { finish = $0 })
        finish?(.retry)
        XCTAssertFalse(scheduler.submit(key: key("a")) { _ in XCTFail("exhausted") })
        XCTAssertFalse(scheduler.submit(key: key("b")) { _ in XCTFail("session is saturated") })
        XCTAssertTrue(scheduler.submit(key: key("b", generation: 2)) { _ in })
        scheduler.retire(owner: "owner", generation: 1)
    }

    func testRetiringGenerationFreesSlotAndIgnoresLateCallback() {
        let clock = Clock()
        let scheduler = SyncUnknownRetryScheduler(maxActive: 1, maxWaiting: 2, maxAttempts: 1,
            maxExhausted: 1, timeout: 10, retryDelay: 1, scheduleAfter: clock.schedule)
        var oldCompletion: ((SyncUnknownRetryScheduler.Outcome) -> Void)?
        var newerStarted = false
        XCTAssertTrue(scheduler.submit(key: key("old")) { oldCompletion = $0 })
        XCTAssertTrue(scheduler.submit(key: key("new", generation: 2)) { _ in newerStarted = true })
        scheduler.retire(owner: "owner", generation: 1)
        XCTAssertTrue(newerStarted)
        oldCompletion?(.retry)
        clock.fire(10)
        XCTAssertFalse(scheduler.submit(key: key("old")) { _ in XCTFail("retired job must not regain admission") })
    }
}
