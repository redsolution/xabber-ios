import XCTest
@testable import xabber

final class BotReplyKeyboardResolverTests: XCTestCase {
    private let scope = BotReplyKeyboardResolver.Scope(owner: "a@example.org", peer: "bot@example.org")

    private func source(_ id: String, time: TimeInterval, revision: UInt64 = 1,
                        state: BotReplyKeyboardResolver.Source.State) -> BotReplyKeyboardResolver.Source {
        .init(scope: scope, id: id, position: MessageHistoryOrderKey(primary: id, archivedId: nil,
              messageId: id, date: Date(timeIntervalSince1970: time)), revision: revision, state: state)
    }

    func testOutOfOrderInsertionAndPlainMessageKeepNewestReply() {
        let first = source("first", time: 1, state: .reply(dismissed: false))
        let second = source("second", time: 2, state: .reply(dismissed: false))
        let plain = source("plain", time: 3, state: .ordinary)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [plain, second, first]), .active(id: "second", revision: 1))
    }

    func testRemovedLatestKeyboardDoesNotResurrectOlderSource() {
        let older = source("older", time: 1, state: .reply(dismissed: false))
        let removed = source("newer", time: 2, revision: 2, state: .removed)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [removed, older]), .none)
    }

    func testInlineAndOneTimeDismissalKeepBoundary() {
        let older = source("older", time: 1, state: .reply(dismissed: false))
        for state in [BotReplyKeyboardResolver.Source.State.inline, .reply(dismissed: true)] {
            let newer = source("newer", time: 2, state: state)
            XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                            sources: [older, newer]), .none)
        }
    }

    func testIncompleteTailDoesNotActivateCachedKeyboard() {
        let saved = source("saved", time: 1, state: .reply(dismissed: false))
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: false,
                        sources: [saved]), .unknown)
    }

    func testLatestRevisionWinsForSameSourceAndOtherAccountIsIgnored() {
        let old = source("same", time: 1, revision: 1, state: .reply(dismissed: false))
        let replacement = source("same", time: 1, revision: 2, state: .removed)
        let other = BotReplyKeyboardResolver.Source(scope: .init(owner: "b@example.org", peer: scope.peer),
            id: "other", position: old.position, revision: 1, state: .reply(dismissed: false))
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [replacement, other, old]), .none)
    }

    func testConflictingSameRevisionDoesNotChooseArbitrarily() {
        let one = source("same", time: 1, state: .reply(dismissed: false))
        let other = source("same", time: 1, state: .removed)
        XCTAssertEqual(BotReplyKeyboardResolver.resolve(scope: scope, historyComplete: true,
                        sources: [one, other]), .unknown)
    }
}
