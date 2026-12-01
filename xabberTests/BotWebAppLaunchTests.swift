import XCTest
import XMPPFramework
@testable import xabber

final class BotWebAppLaunchTests: XCTestCase {
    private var documents: [DDXMLDocument] = []

    private func stanza(_ body: String, type: String = "headline",
                        hints: String = "<private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/>") throws -> DDXMLElement {
        let xml = "<message type='\(type)'>\(hints)\(body)</message>"
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        documents.append(document)
        return try XCTUnwrap(document.rootElement())
    }

    private func payload(_ url: String) -> String {
        "<body>Open app</body><webapp-launch xmlns='https://xabber.com/protocol/webapp'>\(url)</webapp-launch>"
    }

    func testGetPreservesURLAndCreatesNoBody() throws {
        let message = try stanza(payload("<url href='https://example.test/app?a=1&amp;a=2#frag'/>"))
        guard case let .launch(launch) = BotWebAppLaunch.parse(message) else {
            return XCTFail("Expected launch")
        }
        XCTAssertEqual(launch.request.url?.absoluteString, "https://example.test/app?a=1&a=2#frag")
        XCTAssertEqual(launch.request.httpMethod, "GET")
        XCTAssertNil(launch.request.httpBody)
        XCTAssertEqual(launch.fallback, "Open app")
    }

    func testLaunchDisplayNameUsesOnlyBoundedDirectWebAppText() throws {
        func displayName(_ metadata: String) throws -> String? {
            let message = try stanza(payload("<url href='https://example.test'/>" + metadata))
            guard case let .launch(descriptor) = BotWebAppLaunch.parse(message) else {
                XCTFail("Optional metadata must not prevent launch")
                return nil
            }
            return descriptor.displayName
        }

        XCTAssertEqual(try displayName("<name>  Кабинет  </name>"), "Кабинет")
        XCTAssertEqual(try displayName("<w:name xmlns:w='https://xabber.com/protocol/webapp'>App</w:name>"), "App")
        for invalid in ["", "<name>   </name>", "<name xmlns='urn:other'>Other</name>",
                        "<extra><name>Nested</name></extra>", "<name><b>Nested</b></name>",
                        "<name>First</name><name>Second</name>", "<name>one&#10;two</name>",
                        "<name>" + String(repeating: "x", count: 513) + "</name>"] {
            XCTAssertNil(try displayName(invalid), invalid)
        }
    }

    func testCorrelatedLaunchPreservesDisplayName() throws {
        let coordinator = BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>(
            clock: { 1 }, schedule: { $0() }, scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        var delivered: BotWebAppLaunch.Descriptor?
        XCTAssertNotNil(coordinator.begin(scope: scope, stream: 4, scene: "scene", appID: "app",
            isCurrent: { true }, deliver: { value, _ in delivered = value }))
        let message = try stanza(payload("<url href='https://example.test'/><name>My App</name>"))
        message.addAttribute(withName: "from", stringValue: "bot@example.test/device")
        message.addAttribute(withName: "to", stringValue: "alice@example.test/ios")
        XCTAssertTrue(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 4))
        XCTAssertEqual(delivered?.trustedAppID, "app")
        XCTAssertEqual(delivered?.displayName, "My App")
    }

    func testPostPreservesOrderedDuplicateFieldsAndUtf8() throws {
        let url = "<url href='https://example.test' method='post'><field name='x'> a+b&amp;</field><field name='x'>☃</field><field name='empty'></field></url>"
        guard case let .launch(launch) = BotWebAppLaunch.parse(try stanza(payload(url))) else {
            return XCTFail("Expected launch")
        }
        XCTAssertEqual(launch.request.httpMethod, "POST")
        XCTAssertEqual(launch.request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded; charset=utf-8")
        XCTAssertEqual(String(data: try XCTUnwrap(launch.request.httpBody), encoding: .utf8), "x=+a%2Bb%26&x=%E2%98%83&empty=")
    }

    func testControlRecognitionRequiresDirectNamespacedElement() throws {
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza("<body>normal</body>")), .notLaunch)
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza("<outer><webapp-launch xmlns='https://xabber.com/protocol/webapp'/></outer>")), .notLaunch)
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza("<webapp-launch xmlns='wrong'/>")), .notLaunch)
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza(payload("<url href='https://example.test'/>"), type: "chat")), .invalid)
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza(payload("<url href='https://example.test'/>"), hints: "")), .invalid)
    }

    func testRejectsInvalidMethodsUrlsAndFieldShapes() throws {
        let bad = [
            "<url href='http://example.test'/>",
            "<url href='https://user@example.test'/>",
            "<url href='https://example.test' method='GET'/>",
            "<url href='https://example.test' method='get'><field name='x'>1</field></url>",
            "<url href='https://example.test' method='post'/>",
            "<url href='https://example.test' method='post'><field>1</field></url>",
            "<url href='https://example.test' method='post'><field name='x'><nested/></field></url>",
            "<url href='https://example.test'/><url href='https://example.test'/>"
        ]
        for item in bad {
            XCTAssertEqual(BotWebAppLaunch.parse(try stanza(payload(item))), .invalid, item)
        }
    }

    func testRejectsMissingFallbackAndDuplicatePayload() throws {
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza("<webapp-launch xmlns='https://xabber.com/protocol/webapp'><url href='https://example.test'/></webapp-launch>")), .invalid)
        XCTAssertEqual(BotWebAppLaunch.parse(try stanza(payload("<url href='https://example.test'/>") + payload("<url href='https://example.test'/>"))), .invalid)
    }

    func testLocalizedFallbackUsesPreferredLanguageAndRejectsDuplicateTags() throws {
        let launch = "<webapp-launch xmlns='https://xabber.com/protocol/webapp'><url href='https://example.test'/></webapp-launch>"
        let message = try stanza("<body xml:lang='en'>Open</body><body xml:lang='ru'>Открыть</body>" + launch)
        guard case let .launch(value) = BotWebAppLaunch.parse(message, preferredLanguages: ["ru-RU", "en"]) else {
            return XCTFail("Expected localized launch")
        }
        XCTAssertEqual(value.fallback, "Открыть")
        let duplicate = try stanza("<body xml:lang='en'>Open</body><body xml:lang='EN'>Other</body>" + launch)
        XCTAssertEqual(BotWebAppLaunch.parse(duplicate, preferredLanguages: ["en"]), .invalid)
    }

    func testLocalizedFallbackUsesClientNamespaceAndInheritedLanguage() throws {
        let document = try DDXMLDocument(xmlString: """
        <c:message xmlns:c='jabber:client' xml:lang='en' type='headline'>
          <private xmlns='urn:xmpp:carbons:2'/><no-store xmlns='urn:xmpp:hints'/>
          <c:body>Open</c:body><c:body xml:lang='ru'>Открыть</c:body>
          <body xmlns='urn:unrelated'>Wrong</body>
          <webapp-launch xmlns='https://xabber.com/protocol/webapp'><url href='https://example.test'/></webapp-launch>
        </c:message>
        """, options: 0)
        documents.append(document)
        guard case let .launch(value) = BotWebAppLaunch.parse(try XCTUnwrap(document.rootElement()), preferredLanguages: ["ru"]) else {
            return XCTFail("Expected client fallback")
        }
        XCTAssertEqual(value.fallback, "Открыть")
    }

    func testScopedControlOnlyConsumesDirectLaunchOwnedByAccount() throws {
        let body = payload("<url href='https://example.test'/>")
        let incoming = try stanza(body)
        incoming.addAttribute(withName: "from", stringValue: "bot@example.test/device")
        incoming.addAttribute(withName: "to", stringValue: "alice@example.test/ios")
        XCTAssertTrue(BotWebAppLaunch.isScopedControl(incoming, owner: "alice@example.test"))
        XCTAssertFalse(BotWebAppLaunch.isScopedControl(incoming, owner: "bob@example.test"))
        let ordinary = try stanza("<body>hello</body>")
        XCTAssertFalse(BotWebAppLaunch.isScopedControl(ordinary, owner: "alice@example.test"))
    }

    func testLiveDeliveryRequiresMatchingSenderRecipientAndGeneration() throws {
        let coordinator = BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>(
            clock: { 1 }, schedule: { $0() })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        var delivered = 0
        XCTAssertNotNil(coordinator.begin(scope: scope, stream: 4, scene: "scene",
                                           isCurrent: { true }, deliver: { _, _ in delivered += 1 }))
        let message = try stanza(payload("<url href='https://example.test'/>"))
        message.addAttribute(withName: "from", stringValue: "bot@example.test/device")
        message.addAttribute(withName: "to", stringValue: "alice@example.test/ios")
        XCTAssertFalse(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/other", stream: 4))
        XCTAssertFalse(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 5))
        XCTAssertFalse(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 4,
            authenticatedSender: "attacker@example.test"))
        XCTAssertTrue(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 4))
        XCTAssertFalse(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 4))
        XCTAssertEqual(delivered, 1)
    }

    func testInvalidLiveResponseReportsFailureWithoutExposingPayload() throws {
        let coordinator = BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>(
            clock: { 1 }, schedule: { $0() }, scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        var failures: [BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>.Failure] = []
        XCTAssertNotNil(coordinator.begin(scope: scope, stream: 4, scene: "scene",
            isCurrent: { true }, onFailure: { failures.append($0) }, deliver: { _, _ in XCTFail("invalid") }))
        let message = try stanza(payload("<url href='http://example.test'/>"))
        message.addAttribute(withName: "from", stringValue: "bot@example.test/device")
        message.addAttribute(withName: "to", stringValue: "alice@example.test/ios")
        XCTAssertTrue(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 4))
        XCTAssertEqual(failures, [.invalidResponse])
    }

    func testAppIdentityComesFromPendingCommandAndMismatchFails() throws {
        for (expected, received, expectedTrust, shouldFail) in [
            ("game" as String?, "game" as String?, "game" as String?, false),
            ("game", nil, "game", false),
            (nil, "game", nil, false),
            ("game", "other", nil, true)
        ] {
            let coordinator = BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>(
                clock: { 1 }, schedule: { $0() }, scheduleTimeout: { _, _ in })
            let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
            var trusted: String?
            var failures = 0
            XCTAssertNotNil(coordinator.begin(scope: scope, stream: 1, scene: "scene", appID: expected,
                isCurrent: { true }, onFailure: { _ in failures += 1 },
                deliver: { value, _ in trusted = value.trustedAppID }))
            let node = received.map { " node='\($0)'" } ?? ""
            let xml = "<body>Open</body><webapp-launch xmlns='https://xabber.com/protocol/webapp'\(node)><url href='https://example.test'/></webapp-launch>"
            let message = try stanza(xml)
            message.addAttribute(withName: "from", stringValue: "bot@example.test/device")
            message.addAttribute(withName: "to", stringValue: "alice@example.test/ios")
            XCTAssertTrue(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
                owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 1))
            XCTAssertEqual(trusted, expectedTrust)
            XCTAssertEqual(failures, shouldFail ? 1 : 0)
        }
    }

    func testInvalidNodeIsRejected() throws {
        for node in ["", "/start", "bad node"] {
            let xml = "<body>Open</body><webapp-launch xmlns='https://xabber.com/protocol/webapp' node='\(node)'><url href='https://example.test'/></webapp-launch>"
            XCTAssertEqual(BotWebAppLaunch.parse(try stanza(xml)), .invalid)
        }
    }

    func testAmbiguousResponseNeverReceivesTrustedAppIdentity() throws {
        let coordinator = BotWebAppLaunchCoordinator<BotWebAppLaunch.Descriptor>(
            clock: { 1 }, schedule: { $0() }, scheduleTimeout: { _, _ in })
        let scope = BotWebAppLaunchFlights.Scope(owner: "alice@example.test", bot: "bot@example.test")
        let message = try stanza(payload("<url href='https://example.test'/>"))
        message.addAttribute(withName: "from", stringValue: "bot@example.test")
        message.addAttribute(withName: "to", stringValue: "alice@example.test/ios")
        XCTAssertNotNil(coordinator.begin(scope: scope, stream: 1, scene: "scene", appID: "first",
            isCurrent: { true }, deliver: { _, _ in }))
        XCTAssertTrue(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 1))
        var received: BotWebAppLaunch.Descriptor?
        var ambiguous = false
        XCTAssertNotNil(coordinator.begin(scope: scope, stream: 1, scene: "scene", appID: "second",
            isCurrent: { true }, deliver: { value, review in received = value; ambiguous = review }))
        XCTAssertTrue(BotWebAppLaunch.receiveLive(message, coordinator: coordinator,
            owner: "alice@example.test", localJID: "alice@example.test/ios", stream: 1))
        XCTAssertTrue(ambiguous)
        XCTAssertNotNil(received)
        XCTAssertNil(received?.trustedAppID)
    }
}
