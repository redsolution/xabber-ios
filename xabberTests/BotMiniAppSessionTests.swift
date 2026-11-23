import XCTest
@testable import xabber

final class BotMiniAppSessionTests: XCTestCase {
    func testMinimizedSessionRequiresSameAccountChatAndForegroundScene() throws {
        let app = try identity()
        XCTAssertTrue(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                         scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: "other", bot: app.bot,
                                                          scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: "other",
                                                          scene: app.sceneID, foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                          scene: "other", foreground: true, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                          scene: app.sceneID, foreground: false, accountCurrent: true))
        XCTAssertFalse(BotMiniAppMinimizePolicy.canResume(identity: app, owner: app.owner, bot: app.bot,
                                                          scene: app.sceneID, foreground: true, accountCurrent: false))
    }
    private func identity(owner: String = "alice@example.org", bot: String = "bot@example.org", app: String? = "game", origin: String = "https://example.org", scene: String = "scene-1") throws -> BotMiniAppSession.Identity {
        try XCTUnwrap(BotMiniAppSession.Identity(owner: owner, bot: bot, appID: app, url: XCTUnwrap(URL(string: origin)), sceneID: scene))
    }

    func testIdentitySeparatesOwnersAppsOriginsAndScenes() throws {
        let base = try identity()
        XCTAssertNotEqual(base, try identity(owner: "bob@example.org"))
        XCTAssertNotEqual(base, try identity(bot: "other@example.org"))
        XCTAssertNotEqual(base, try identity(app: "other"))
        XCTAssertNotEqual(base, try identity(origin: "https://other.example.org"))
        XCTAssertNotEqual(base, try identity(scene: "scene-2"))
        XCTAssertEqual(base.origin, try identity(origin: "https://EXAMPLE.org:443/path?secret=1").origin)
        XCTAssertNil(try identity(app: nil).persistentKey)
    }

    func testRejectsInsecureOrIncompleteIdentity() throws {
        XCTAssertNil(BotMiniAppSession.Identity(owner: "", bot: "bot@example.org", appID: "game", url: try XCTUnwrap(URL(string: "https://example.org")), sceneID: "scene"))
        XCTAssertNil(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: "game", url: try XCTUnwrap(URL(string: "http://example.org")), sceneID: "scene"))
        XCTAssertNil(BotMiniAppSession.Identity(owner: "alice@example.org", bot: "bot@example.org", appID: "game", url: try XCTUnwrap(URL(string: "https://user@example.org")), sceneID: "scene"))
    }

    func testDocumentReplacementInvalidatesOldCallbacksAndBridge() throws {
        let session = BotMiniAppSession(identity: try identity())
        let first = try XCTUnwrap(session.beginDocument())
        XCTAssertTrue(session.didFinishDocument(first))
        XCTAssertTrue(session.markBridgeReady(first))
        let second = try XCTUnwrap(session.beginDocument())
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(session.didFinishDocument(first))
        XCTAssertFalse(session.markBridgeReady(first))
        XCTAssertFalse(session.bridgeReady)
        XCTAssertTrue(session.didFinishDocument(second))
    }

    func testSuspendAndCloseRevokeCallsAndCloseIsIdempotent() throws {
        let session = BotMiniAppSession(identity: try identity())
        let document = try XCTUnwrap(session.beginDocument())
        XCTAssertTrue(session.didFinishDocument(document))
        XCTAssertTrue(session.markBridgeReady(document))
        session.suspend()
        XCTAssertFalse(session.allowsBridgeCall(document))
        XCTAssertFalse(session.markBridgeReady(document))
        session.close()
        session.close()
        XCTAssertEqual(session.state, .closed)
        XCTAssertNil(session.beginDocument())
        XCTAssertFalse(session.didFinishDocument(document))
    }
}
