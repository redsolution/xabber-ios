import XCTest
@testable import xabber

@MainActor
final class MentionButtonLoadingTests: XCTestCase {
    private var ticks: [() -> Void] = []
    private var states: [Bool] = []

    private func makeLoading() -> MentionButtonLoading {
        MentionButtonLoading(schedule: { [weak self] delay, callback in
            XCTAssertEqual(delay, 0.15)
            self?.ticks.append(callback)
        }, changed: { [weak self] in self?.states.append($0) })
    }

    func testFastPositionAndLeavingBeforeDelayNeverFlash() {
        let loading = makeLoading()
        let fast = loading.begin()
        XCTAssertTrue(loading.finish(fast))
        _ = loading.begin()
        loading.cancel()
        ticks.forEach { $0() }
        XCTAssertEqual(states, [])
    }

    func testRetryAfterFailureIgnoresEarlierTimeoutAndLatePosition() {
        let loading = makeLoading()
        let failed = loading.begin()
        ticks[0]()
        XCTAssertTrue(loading.finish(failed))
        let retry = loading.begin()
        ticks[1]()
        XCTAssertFalse(loading.finish(failed))
        XCTAssertEqual(states, [true, false, true])
        XCTAssertTrue(loading.finish(retry))
        XCTAssertEqual(states, [true, false, true, false])
    }

    func testReplacementKeepsOneDelayAndOneRingUntilCancellation() {
        let loading = makeLoading()
        let deleted = loading.begin()
        let replacement = loading.begin()
        XCTAssertEqual(ticks.count, 1)
        ticks[0]()
        XCTAssertFalse(loading.finish(deleted))
        XCTAssertEqual(states, [true])
        loading.cancel()
        XCTAssertFalse(loading.finish(replacement))
        XCTAssertEqual(states, [true, false])
    }

    func testReducedMotionKeepsStaticIndicatorAndCountWithoutResizing() {
        let view = ChatViewController.UnreadMentionsNavigatorView(frame: .zero)
        view.update(mode: .indicator, unreadCount: 123, accentColor: .systemBlue)
        let size = view.preferredSize
        view.setLoading(true, reduceMotion: true)
        XCTAssertFalse(view.loadingRing.isHidden)
        XCTAssertNil(view.loadingRing.animationKeys())
        XCTAssertEqual(view.preferredSize, size)
        XCTAssertEqual(view.currentUnreadCountText, "99+")
        let button = view.subviews.first { $0.accessibilityIdentifier == "chat-unread-mentions-button" }
        XCTAssertEqual(button?.accessibilityValue, "99+")
        view.setLoading(true, reduceMotion: false)
        XCTAssertNotNil(view.loadingRing.animationKeys())
        view.setLoading(false, reduceMotion: false)
        XCTAssertTrue(view.loadingRing.isHidden)
        XCTAssertNil(view.loadingRing.animationKeys())
    }
}
