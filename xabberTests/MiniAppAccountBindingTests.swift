import XCTest
@testable import xabber

final class MiniAppAccountBindingTests: XCTestCase {
    func testLoadingDoesNotInvalidateBindingBeforeDocumentCommit() {
        XCTAssertFalse(MiniAppAccountBinding.shouldInvalidate(
            state: .loading, accountCurrent: true, documentCurrent: false))
        XCTAssertFalse(MiniAppAccountBinding.shouldInvalidate(
            state: .awaitingDocument, accountCurrent: true, documentCurrent: false))
        XCTAssertTrue(MiniAppAccountBinding.shouldInvalidate(
            state: .displayed, accountCurrent: true, documentCurrent: false))
        XCTAssertTrue(MiniAppAccountBinding.shouldInvalidate(
            state: .loading, accountCurrent: false, documentCurrent: false))
        XCTAssertTrue(MiniAppAccountBinding.shouldInvalidate(
            state: .closed, accountCurrent: true, documentCurrent: false))
        XCTAssertTrue(MiniAppAccountBinding.shouldInvalidate(
            state: .suspended, accountCurrent: true, documentCurrent: false))
    }

    func testRequiresCurrentAccountAndKnownApp() throws {
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "user@example.test",
            bot: "bot@example.test", appID: "game", url: URL(string: "https://example.test")!,
            sceneID: "scene"))
        XCTAssertTrue(MiniAppAccountBinding.matches(identity: identity, accountOwner: "user@example.test",
                                                     accountCurrent: true, streamCurrent: true))
        XCTAssertFalse(MiniAppAccountBinding.matches(identity: identity, accountOwner: "other@example.test",
                                                      accountCurrent: true, streamCurrent: true))
        XCTAssertFalse(MiniAppAccountBinding.matches(identity: identity, accountOwner: "user@example.test",
                                                      accountCurrent: false, streamCurrent: true))
        XCTAssertFalse(MiniAppAccountBinding.matches(identity: identity, accountOwner: "user@example.test",
                                                      accountCurrent: true, streamCurrent: false))
        let unknown = try XCTUnwrap(BotMiniAppSession.Identity(owner: "user@example.test",
            bot: "bot@example.test", appID: nil, url: URL(string: "https://example.test")!, sceneID: "scene"))
        XCTAssertFalse(MiniAppAccountBinding.matches(identity: unknown, accountOwner: "user@example.test",
                                                      accountCurrent: true, streamCurrent: true))
    }
}
