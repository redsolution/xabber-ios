import XCTest
import XMPPFramework
@testable import xabber

final class MiniAppPrivateStorageTests: XCTestCase {
    func testNamespaceMatchesWebForValidatedKey() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "Bot@example.test/phone", appID: "game"))
        XCTAssertEqual(scope.namespace(key: "SCORE"), "urn:xabber:app:bot@example.test:game:score")
        XCTAssertNil(scope.namespace(key: "my key"))
        XCTAssertNil(scope.namespace(key: ""))
        XCTAssertNil(scope.namespace(key: String(repeating: "a", count: 65)))
    }

    func testReadWriteAndRemoveUseExactPrivateNamespace() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        let namespace = try XCTUnwrap(scope.namespace(key: "state"))
        let read = try XCTUnwrap(MiniAppPrivateStorage.query(namespace: namespace, operation: .get))
        XCTAssertEqual(read.uri, "jabber:iq:private")
        let data = try XCTUnwrap(SCEReceivePolicy.children(of: read, named: "data", xmlns: namespace).first)
        XCTAssertEqual(data.stringValue ?? "", "")
        let write = try XCTUnwrap(MiniAppPrivateStorage.query(namespace: namespace, operation: .set("{\"v\":42}")))
        XCTAssertEqual(SCEReceivePolicy.children(of: write, named: "data", xmlns: namespace).first?.stringValue, "{\"v\":42}")
        let remove = try XCTUnwrap(MiniAppPrivateStorage.query(namespace: namespace, operation: .remove))
        XCTAssertEqual(SCEReceivePolicy.children(of: remove, named: "data", xmlns: namespace).first?.stringValue ?? "", "")
    }

    func testRejectsUntrustedScopeAndOversizedValue() {
        XCTAssertNil(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "bad:scope"))
        XCTAssertNil(MiniAppPrivateStorage.Scope(bot: "", appID: "game"))
        XCTAssertNil(MiniAppPrivateStorage.query(namespace: "urn:test", operation: .set(String(repeating: "x", count: 65537))))
    }

    func testResultIsCorrelatedToOwnIQAndCompletesOnce() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        var sent: XMPPIQ?
        var values: [String] = []
        let service = MiniAppPrivateStorageService(scope: scope, isActive: { true },
            send: { sent = $0; return true })
        XCTAssertTrue(service.begin(id: "sdk-1", key: "state", operation: .get, now: 0) { result in
            if case let .value(value) = result, let dictionary = value as? [String: Int] {
                values.append("\(dictionary["x"] ?? 0)")
            }
        })
        let id = try XCTUnwrap(sent?.elementID)
        let ns = try XCTUnwrap(scope.namespace(key: "state"))
        let response = try XCTUnwrap(XMPPIQ(iqType: .result, elementID: id,
            child: MiniAppPrivateStorage.query(namespace: ns, operation: .set("{\"x\":1}"))))
        XCTAssertTrue(service.receive(response, now: 1))
        XCTAssertFalse(service.receive(response, now: 2))
        XCTAssertEqual(values, ["1"])
    }

    func testTimeoutAndLogoutCancelPendingAndIgnoreLateReplies() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        var id: String?
        var errors = 0
        let service = MiniAppPrivateStorageService(scope: scope, isActive: { true }, send: {
            id = $0.elementID
            return true
        })
        XCTAssertTrue(service.begin(id: "sdk-1", key: "state", operation: .remove, now: 0) { result in
            if case .failure = result { errors += 1 }
        })
        service.expire(now: 12)
        service.invalidate()
        XCTAssertEqual(errors, 1)
        let response = try XCTUnwrap(XMPPIQ(iqType: .result, elementID: try XCTUnwrap(id), child: nil))
        XCTAssertFalse(service.receive(response, now: 31))
    }

    func testStorageDeadlineExpiresBeforeSDKRequestTimeout() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        var failures = 0
        let service = MiniAppPrivateStorageService(scope: scope, isActive: { true }, send: { _ in true })
        XCTAssertTrue(service.begin(id: "1", key: "state", operation: .get, now: 0) {
            if case .failure = $0 { failures += 1 }
        })
        service.expire(now: 11)
        XCTAssertEqual(failures, 0)
        service.expire(now: 12)
        XCTAssertEqual(failures, 1)
    }

    func testSameKeyOperationsAreSentInOrder() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        var sent: [XMPPIQ] = []
        let service = MiniAppPrivateStorageService(scope: scope, isActive: { true }, send: { sent.append($0); return true })
        XCTAssertTrue(service.begin(id: "1", key: "state", operation: .set("1"), now: 0) { _ in })
        XCTAssertTrue(service.begin(id: "2", key: "state", operation: .remove, now: 1) { _ in })
        XCTAssertEqual(sent.count, 1)
        let response = XMPPIQ(iqType: .result, elementID: try XCTUnwrap(sent.first?.elementID), child: nil)
        XCTAssertTrue(service.receive(response, now: 2))
        XCTAssertEqual(sent.count, 2)
        XCTAssertNotEqual(sent[0].elementID, sent[1].elementID)
    }

    func testQueuedRequestExpiresWithoutBeingSent() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        var sent: [XMPPIQ] = []
        var errors = 0
        let service = MiniAppPrivateStorageService(scope: scope, isActive: { true }, send: { sent.append($0); return true })
        XCTAssertTrue(service.begin(id: "1", key: "state", operation: .get, now: 0) { _ in })
        XCTAssertTrue(service.begin(id: "2", key: "state", operation: .remove, now: 0) {
            if case .failure = $0 { errors += 1 }
        })
        service.expire(now: 12)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(errors, 1)
    }

    func testAmbiguousTimeoutDoesNotSendLaterMutationForSameKey() throws {
        let scope = try XCTUnwrap(MiniAppPrivateStorage.Scope(bot: "bot@example.test", appID: "game"))
        var sent: [XMPPIQ] = []
        var errors = 0
        let service = MiniAppPrivateStorageService(scope: scope, isActive: { true }, send: { sent.append($0); return true })
        XCTAssertTrue(service.begin(id: "1", key: "state", operation: .set("1"), now: 0) { _ in })
        XCTAssertTrue(service.begin(id: "2", key: "state", operation: .set("2"), now: 1) {
            if case .failure = $0 { errors += 1 }
        })
        service.expire(now: 12)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(errors, 1)
    }
}
