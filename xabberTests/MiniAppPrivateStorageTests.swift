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
        XCTAssertEqual(read.attributeStringValue(forName: "xmlns"), "jabber:iq:private")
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
}
