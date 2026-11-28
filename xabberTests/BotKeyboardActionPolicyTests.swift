import XCTest
@testable import xabber

final class BotKeyboardActionPolicyTests: XCTestCase {
    private let scope = BotKeyboardActionPolicy.Scope(owner: "owner@example.org", peer: "bot@example.org", sceneID: "scene")

    private func keyboard(kind: BotKeyboard.Kind = .inline, actions: [BotKeyboard.Action] = [.send("hello")]) -> BotKeyboard {
        BotKeyboard(kind: kind, begin: 0, end: 1, language: nil, oneTime: false, placeholder: nil,
            rows: [actions.enumerated().map { index, action in
                BotKeyboard.Button(id: nil, label: "Same label", action: action, documentIndex: index)
            }], hasRejectedButtons: false)
    }

    private func handle(surface: BotKeyboard.Kind = .inline, revision: UInt64 = 2) -> BotKeyboardActionPolicy.Handle {
        .init(scope: scope, accountGeneration: 4, streamGeneration: 7, sourceID: "source",
              revision: revision, referenceIndex: 0, buttonIndex: 0, surface: surface)
    }

    private func context(keyboards: [BotKeyboard]? = nil) -> BotKeyboardActionPolicy.Context {
        .init(scope: scope, accountGeneration: 4, streamGeneration: 7, sourceID: "source", revision: 2,
              isRegularChat: true, isEligible: true, isBot: true, isBlocked: false, isIncoming: true,
              isDeleted: false, isCurrentScene: true, connectionReady: true,
              activeReply: nil, keyboards: keyboards ?? [keyboard()])
    }

    func testCurrentActionComesFromSnapshot() {
        let actual = context(keyboards: [keyboard(actions: [.send("new value")])])
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: actual), .admitted(.send("new value")))
    }

    func testScopeRevisionAndAccountGenerationGuardOldHandle() {
        var current = context()
        current.scope = .init(owner: "other@example.org", peer: scope.peer, sceneID: scope.sceneID)
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(); current.scope = .init(owner: scope.owner, peer: "other@example.org", sceneID: scope.sceneID)
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(); current.scope = .init(owner: scope.owner, peer: scope.peer, sceneID: "other")
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(); current.revision = 3
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(); current.accountGeneration = 5
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
    }

    func testPolicyDeniesBlockedDeletedUnsupportedAndOutgoing() {
        var denied = context(); denied.isBlocked = true
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: denied), .forbidden)
        denied = context(); denied.isDeleted = true
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: denied), .stale)
        denied = context(); denied.isRegularChat = false
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: denied), .forbidden)
        denied = context(); denied.isIncoming = false
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: denied), .forbidden)
        denied = context(); denied.isCurrentScene = false
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: denied), .forbidden)
        denied = context(); denied.isBot = false
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: denied), .forbidden)
    }

    func testReplyMustMatchCurrentActiveSourceAndRevision() {
        var current = context(keyboards: [keyboard(kind: .reply)])
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(surface: .reply), context: current), .stale)
        current.activeReply = .init(sourceID: "source", revision: 2)
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(surface: .reply), context: current), .admitted(.send("hello")))
        current.activeReply = .init(sourceID: "source", revision: 3)
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(surface: .reply), context: current), .stale)
    }

    func testCallbackNeedsLiveMatchingStreamButOrdinarySendCanQueueOffline() {
        var current = context(keyboards: [keyboard(actions: [.callback("opaque")])])
        current.connectionReady = false
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .offline)
        current.connectionReady = true; current.streamGeneration = 8
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(); current.connectionReady = false; current.streamGeneration = nil
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .admitted(.send("hello")))
    }

    func testDuplicateDocumentIndexIsRejected() {
        let button = BotKeyboard.Button(id: nil, label: "x", action: .send("one"), documentIndex: 0)
        let duplicate = BotKeyboard(kind: .inline, begin: 0, end: 1, language: nil, oneTime: false,
            placeholder: nil, rows: [[button, button]], hasRejectedButtons: false)
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: context(keyboards: [duplicate])), .stale)
    }

    func testInvalidSourceAndPresentationContextFailClosed() {
        var current = context()
        current.sourceID = "different"
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(); current.isEligible = false
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .forbidden)
        current = context(keyboards: [keyboard(kind: .reply)])
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
        current = context(keyboards: [])
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(), context: current), .stale)
    }

    func testReplyCannotExecuteNonSendActionEvenIfSnapshotIsMalformed() {
        var current = context(keyboards: [keyboard(kind: .reply, actions: [.url("https://example.org")])])
        current.activeReply = .init(sourceID: "source", revision: 2)
        XCTAssertEqual(BotKeyboardActionPolicy.evaluate(handle(surface: .reply), context: current), .forbidden)
    }
}
