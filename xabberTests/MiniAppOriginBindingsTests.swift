import XCTest
@testable import xabber

final class MiniAppOriginBindingsTests: XCTestCase {
    func testFirstApprovedOriginPersistsAndChangedOriginIsDenied() throws {
        let suite = "MiniAppOriginBindingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let identity = try XCTUnwrap(BotMiniAppSession.Identity(owner: "user@example.test",
            bot: "bot@example.test", appID: "game", url: URL(string: "https://example.test")!,
            sceneID: "scene"))
        let other = try XCTUnwrap(BotMiniAppSession.Identity(owner: identity.owner,
            bot: identity.bot, appID: identity.appID, url: URL(string: "https://other.test")!,
            sceneID: "scene"))
        XCTAssertTrue(MiniAppOriginBindings(defaults: defaults).acceptFirstOrigin(identity))
        XCTAssertTrue(MiniAppOriginBindings(defaults: defaults).matches(identity))
        XCTAssertFalse(MiniAppOriginBindings(defaults: defaults).acceptFirstOrigin(other))
        XCTAssertFalse(MiniAppOriginBindings(defaults: defaults).matches(other))
    }

    func testAccountAndAppHaveSeparateBindings() throws {
        let suite = "MiniAppOriginBindingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try XCTUnwrap(BotMiniAppSession.Identity(owner: "one@example.test",
            bot: "bot@example.test", appID: "game", url: URL(string: "https://one.test")!, sceneID: "scene"))
        let second = try XCTUnwrap(BotMiniAppSession.Identity(owner: "two@example.test",
            bot: "bot@example.test", appID: "game", url: URL(string: "https://two.test")!, sceneID: "scene"))
        let bindings = MiniAppOriginBindings(defaults: defaults)
        XCTAssertTrue(bindings.acceptFirstOrigin(first))
        XCTAssertTrue(bindings.acceptFirstOrigin(second))
        bindings.removeAccount(first.owner)
        XCTAssertFalse(bindings.matches(first))
        XCTAssertTrue(bindings.matches(second))
    }
}
