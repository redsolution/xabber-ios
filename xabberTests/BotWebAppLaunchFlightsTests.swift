import XCTest
@testable import xabber

final class BotWebAppLaunchFlightsTests: XCTestCase {
    func testListLaunchCancellationDistinguishesUnsentAndUncertain() throws {
        let tracker = BotMiniAppListLaunchTracker()
        let unsent = UUID()
        let inFlight = UUID()
        var cancelled: [UUID: Bool] = [:]
        tracker.register(unsent) { cancelled[unsent] = $0 }
        tracker.register(inFlight) { cancelled[inFlight] = $0 }
        XCTAssertTrue(tracker.beginSend(inFlight))

        tracker.cancelAll()

        XCTAssertEqual(cancelled[unsent], false)
        XCTAssertEqual(cancelled[inFlight], true)
        XCTAssertFalse(tracker.beginSend(unsent))
        XCTAssertFalse(tracker.beginSend(inFlight))
    }

    func testListLaunchCancellationQuarantinesOnlySentAttempt() throws {
        let tracker = BotMiniAppListLaunchTracker()
        let flights = BotWebAppLaunchFlights(timeout: 15)
        let sentScope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "sent")
        let unsentScope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "unsent")
        let sent = try XCTUnwrap(flights.begin(scope: sentScope, stream: 1, scene: "a", now: 0))
        let unsent = try XCTUnwrap(flights.begin(scope: unsentScope, stream: 1, scene: "a", now: 0))
        tracker.register(sent.id) { uncertain in
            if uncertain { flights.cancelUncertain(sent) } else { flights.cancelUnsent(sent) }
        }
        tracker.register(unsent.id) { uncertain in
            if uncertain { flights.cancelUncertain(unsent) } else { flights.cancelUnsent(unsent) }
        }
        XCTAssertTrue(tracker.beginSend(sent.id))

        tracker.cancelAll()

        let retrySent = try XCTUnwrap(flights.begin(scope: sentScope, stream: 1, scene: "a", now: 1))
        let retryUnsent = try XCTUnwrap(flights.begin(scope: unsentScope, stream: 1, scene: "a", now: 1))
        XCTAssertTrue(retrySent.isAmbiguous)
        XCTAssertFalse(retryUnsent.isAmbiguous)
        XCTAssertNil(flights.receive(scope: sentScope, stream: 1, now: 2))
        XCTAssertEqual(flights.receiveForUserReview(scope: sentScope, stream: 1, now: 2), retrySent)
    }
    func testPendingStateIsScopedAndExpires() throws {
        var now: TimeInterval = 0
        let coordinator = BotWebAppLaunchCoordinator<String>(clock: { now }, schedule: { $0() },
            scheduleTimeout: { _, _ in })
        let alice = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let bob = BotWebAppLaunchFlights.Scope(owner: "bob", bot: "bot")
        XCTAssertFalse(coordinator.hasPending(scope: alice))
        _ = try XCTUnwrap(coordinator.begin(scope: alice, stream: 1, scene: "a",
                                            isCurrent: { true }, deliver: { _, _ in }))
        XCTAssertTrue(coordinator.hasPending(scope: alice))
        XCTAssertFalse(coordinator.hasPending(scope: bob))
        XCTAssertNil(coordinator.begin(scope: alice, stream: 1, scene: "a",
                                       isCurrent: { true }, deliver: { _, _ in }))
        now = 15
        XCTAssertFalse(coordinator.hasPending(scope: alice))
    }

    func testAccountDisconnectImmediatelyInvalidatesPendingLaunch() throws {
        let owner = "launch-disconnect-\(UUID().uuidString)@example.test"
        let account = Account(jid: owner, queue: DispatchQueue(label: "launch-disconnect-test"))
        let scope = BotWebAppLaunchFlights.Scope(owner: owner, bot: "bot@example.test")
        _ = try XCTUnwrap(account.botWebAppLaunches.begin(scope: scope, stream: 1, scene: "scene",
            isCurrent: { true }, deliver: { _, _ in XCTFail("disconnected launch") }))
        XCTAssertTrue(account.botWebAppLaunches.hasPending(scope: scope))
        account.disconnect(hard: true, cause: .accountDeletion)
        XCTAssertFalse(account.botWebAppLaunches.hasPending(scope: scope))
    }

    func testAccountDisconnectCancelsAlreadyScheduledLaunchDelivery() throws {
        let owner = "launch-disconnect-\(UUID().uuidString)@example.test"
        let account = Account(jid: owner, queue: DispatchQueue(label: "launch-delivery-disconnect-test"))
        let scope = BotWebAppLaunchFlights.Scope(owner: owner, bot: "bot@example.test")
        let delivered = expectation(description: "launch is cancelled")
        delivered.isInverted = true
        let descriptor = BotWebAppLaunch.Descriptor(fallback: "Open",
            request: URLRequest(url: try XCTUnwrap(URL(string: "https://example.test"))))
        let receiveAndDisconnect = {
            XCTAssertNotNil(account.botWebAppLaunches.begin(scope: scope, stream: 1, scene: "scene",
                isCurrent: { true }, deliver: { _, _ in delivered.fulfill() }))
            XCTAssertTrue(account.botWebAppLaunches.receive(scope: scope, stream: 1, value: descriptor))
            account.disconnect(hard: true, cause: .accountDeletion)
        }
        if Thread.isMainThread { receiveAndDisconnect() }
        else { DispatchQueue.main.sync(execute: receiveAndDisconnect) }
        wait(for: [delivered], timeout: 0.2)
    }

    func testComposerDoesNotSendSecondCommandDuringPendingLaunch() throws {
        let coordinator = BotWebAppLaunchCoordinator<String>(clock: { 0 }, schedule: { $0() },
            scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let first = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "a",
            isCurrent: { true }, deliver: { _, _ in }))
        var sends = 0
        var failures = 0
        BotWebAppComposerAdmission.perform(scope: scope, attempt: first, coordinator: coordinator,
            send: { sends += 1 }, blocked: { failures += 1 })
        let duplicate = coordinator.begin(scope: scope, stream: 1, scene: "a",
                                          isCurrent: { true }, deliver: { _, _ in })
        BotWebAppComposerAdmission.perform(scope: scope, attempt: duplicate, coordinator: coordinator,
            send: { sends += 1 }, blocked: { failures += 1 })
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(failures, 1)
        coordinator.cancelUnsent(first)
        BotWebAppComposerAdmission.perform(scope: scope, attempt: nil, coordinator: coordinator,
            send: { sends += 1 }, blocked: { failures += 1 })
        XCTAssertEqual(sends, 2)
    }

    func testTimeoutReportsOnceAndLateReplyCannotOpen() throws {
        var now: TimeInterval = 0
        var timers: [() -> Void] = []
        var failures: [BotWebAppLaunchCoordinator<String>.Failure] = []
        let coordinator = BotWebAppLaunchCoordinator<String>(clock: { now }, schedule: { $0() },
            scheduleTimeout: { _, action in timers.append(action) })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        _ = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "a",
            isCurrent: { true }, onFailure: { failures.append($0) }, deliver: { _, _ in XCTFail("late") }))
        now = 15
        timers.removeFirst()()
        XCTAssertEqual(failures, [.timeout])
        XCTAssertFalse(coordinator.receive(scope: scope, stream: 1, value: "late"))
    }

    func testInvalidResponseCompletesOnlyMatchingFlight() throws {
        var failures: [BotWebAppLaunchCoordinator<String>.Failure] = []
        let coordinator = BotWebAppLaunchCoordinator<String>(clock: { 0 }, schedule: { $0() },
            scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        _ = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "a",
            isCurrent: { true }, onFailure: { failures.append($0) }, deliver: { _, _ in XCTFail("invalid") }))
        XCTAssertFalse(coordinator.receiveFailure(scope: scope, stream: 2, reason: .invalidResponse))
        XCTAssertTrue(coordinator.receiveFailure(scope: scope, stream: 1, reason: .invalidResponse))
        XCTAssertFalse(coordinator.receiveFailure(scope: scope, stream: 1, reason: .invalidResponse))
        XCTAssertEqual(failures, [.invalidResponse])
    }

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

    func testDeliveryIsRecheckedAfterSchedulingAndCancelledByClear() throws {
        var scheduled: [() -> Void] = []
        var current = true
        var delivered = 0
        let coordinator = BotWebAppLaunchCoordinator<String>(clock: { 0 }, schedule: { scheduled.append($0) })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        let token = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "a",
                                                   isCurrent: { current }, deliver: { _, _ in delivered += 1 }))
        XCTAssertTrue(coordinator.receive(scope: scope, stream: 1, value: "launch"))
        current = false
        scheduled.removeFirst()()
        XCTAssertEqual(delivered, 0)
        coordinator.clear(owner: "alice")
        coordinator.cancelUnsent(token)
    }

    func testClearPreventsAlreadyScheduledDelivery() throws {
        var scheduled: [() -> Void] = []
        var delivered = 0
        let coordinator = BotWebAppLaunchCoordinator<String>(clock: { 0 }, schedule: { scheduled.append($0) })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice", bot: "bot")
        _ = try XCTUnwrap(coordinator.begin(scope: scope, stream: 1, scene: "a",
                                            isCurrent: { true }, deliver: { _, _ in delivered += 1 }))
        XCTAssertTrue(coordinator.receive(scope: scope, stream: 1, value: "launch"))
        coordinator.clear(owner: "alice")
        scheduled.removeFirst()()
        XCTAssertEqual(delivered, 0)
    }
}

@MainActor
final class BotMiniAppChatListLaunchScopeTests: XCTestCase {
    func testLeavingChatListCancelsAResponseAlreadyScheduledForPresentation() throws {
        let list = LastChatsViewController()
        let lease = list.botMiniAppScopeLease
        let leaseToken = lease.begin(sceneID: "scene-a")
        var scheduled: [() -> Void] = []
        var opened: [String] = []
        let coordinator = BotWebAppLaunchCoordinator<String>(
            clock: { 0 },
            schedule: { scheduled.append($0) },
            scheduleTimeout: { _, _ in }
        )
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        _ = try XCTUnwrap(coordinator.begin(
            scope: scope,
            stream: 1,
            scene: "scene-a",
            appID: "console",
            isCurrent: { lease.isCurrent(leaseToken) },
            deliver: { value, _ in opened.append(value) }
        ))
        XCTAssertTrue(coordinator.receive(scope: scope, stream: 1, value: "launch"))
        XCTAssertEqual(scheduled.count, 1)

        list.viewWillDisappear(false)
        scheduled.removeFirst()()

        XCTAssertTrue(opened.isEmpty)
        XCTAssertFalse(lease.isCurrent(leaseToken))
        let nextLease = lease.begin(sceneID: "scene-a")
        XCTAssertNotEqual(nextLease, leaseToken)
        XCTAssertTrue(lease.isCurrent(nextLease))
    }

    func testListLaunchResponseIsBoundToOwnerBotAndStream() throws {
        let list = LastChatsViewController()
        let lease = list.botMiniAppScopeLease
        let leaseToken = lease.begin(sceneID: "scene-a")
        var opened: [String] = []
        let coordinator = BotWebAppLaunchCoordinator<String>(
            clock: { 0 },
            schedule: { $0() },
            scheduleTimeout: { _, _ in }
        )
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        _ = try XCTUnwrap(coordinator.begin(
            scope: scope,
            stream: 7,
            scene: "scene-a",
            appID: "console",
            isCurrent: { lease.isCurrent(leaseToken) },
            deliver: { value, _ in opened.append(value) }
        ))
        XCTAssertFalse(coordinator.receive(
            scope: .init(owner: "other@example.test", bot: scope.bot), stream: 7, value: "wrong-owner"
        ))
        XCTAssertFalse(coordinator.receive(
            scope: .init(owner: scope.owner, bot: "other@example.test"), stream: 7, value: "wrong-bot"
        ))
        XCTAssertFalse(coordinator.receive(scope: scope, stream: 8, value: "wrong-stream"))
        XCTAssertTrue(coordinator.receive(scope: scope, stream: 7, value: "expected"))
        XCTAssertEqual(opened, ["expected"])
    }
}
