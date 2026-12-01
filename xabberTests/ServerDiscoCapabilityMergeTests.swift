import XCTest
import XMPPFramework
import RxSwift
import RealmSwift
@testable import xabber

final class ServerDiscoCapabilityMergeTests: XCTestCase {
    private var owner: String!
    private var originalNewAccountJID: String!
    private var originalObserver: AccountManager.UserObserver!

    override func setUp() {
        super.setUp()
        owner = "push-capability-\(UUID().uuidString.lowercased())@example.com"
        let manager = AccountManager.shared
        originalNewAccountJID = manager.newAccountJid
        originalObserver = manager.newAccountObservable.value
        manager.users.removeAll()
        manager.newAccountJid = owner
        manager.newAccountObservable.accept(
            AccountManager.UserObserver(jid: owner, state: .auth)
        )
    }

    override func tearDown() {
        let manager = AccountManager.shared
        manager.users.forEach { $0.disco.clearSession() }
        manager.users.removeAll()
        manager.newAccountJid = originalNewAccountJID
        manager.newAccountObservable.accept(originalObserver)
        SettingManager.shared.removeItem(for: owner, scope: .httpUploader, key: "node")
        originalObserver = nil
        originalNewAccountJID = nil
        owner = nil
        super.tearDown()
    }

    func testDeinitAfterDiscoveredGroupServicePublishesOwnerSnapshotWithoutRetainingManager() throws {
        var manager: ServerDiscoManager? = ServerDiscoManager(withOwner: owner)

        let itemsID = "group-items-\(UUID().uuidString)"
        manager?.queryIds.insert(itemsID)
        XCTAssertTrue(
            manager?.read(
                withIQ: try makeDiscoItemsResult(
                    id: itemsID,
                    serviceJID: "groups.example.com"
                )
            ) == true
        )

        let initialChange = expectation(description: "group service discovered")
        let initialObserver = NotificationCenter.default.addObserver(
            forName: .groupServiceDiscoveryDidChange,
            object: nil,
            queue: .main
        ) { [owner] notification in
            guard notification.userInfo?["owner"] as? String == owner else {
                return
            }
            initialChange.fulfill()
        }

        let infoID = "group-info-\(UUID().uuidString)"
        manager?.queryIds.insert(infoID)
        XCTAssertTrue(
            manager?.read(
                withIQ: try makeDiscoResult(
                    id: infoID,
                    from: "groups.example.com",
                    features: [GroupProtocolNamespace.groups]
                )
            ) == true
        )
        wait(for: [initialChange], timeout: 1)
        NotificationCenter.default.removeObserver(initialObserver)
        XCTAssertEqual(manager?.groupServiceJID, "groups.example.com")

        let resetChange = expectation(description: "group service reset")
        var resetNotificationObject: Any?
        let resetObserver = NotificationCenter.default.addObserver(
            forName: .groupServiceDiscoveryDidChange,
            object: nil,
            queue: .main
        ) { [owner] notification in
            guard notification.userInfo?["owner"] as? String == owner else {
                return
            }
            resetNotificationObject = notification.object
            resetChange.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(resetObserver) }

        weak var weakManager = manager
        manager = nil

        wait(for: [resetChange], timeout: 1)
        XCTAssertNil(weakManager)
        XCTAssertNil(
            resetNotificationObject,
            "A teardown notification must carry immutable owner data without retaining the deallocating manager"
        )
    }

    func testBareJIDPushCapabilitiesMergeIntoRootCapabilitiesWithoutExtraWait() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery()
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["urn:xmpp:push:0", "https://xabber.com/protocol/push"]
                )
            )
        )
        assertOnboardingIsStillAuthenticating()

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2", "http://jabber.org/protocol/pubsub"]
                )
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains("pubsub"))
        XCTAssertTrue(capabilities.contains("push"))
        XCTAssertTrue(capabilities.contains("xpush"))
        XCTAssertFalse(capabilities.contains(ServerDiscoManager.retryableServerCapabilitiesMarker))
    }

    func testRootResponseWaitsOnlyForInFlightBareJIDCapabilityResponse() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery()
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )
        assertOnboardingIsStillAuthenticating()

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["https://xabber.com/protocol/push"]
                )
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains("xpush"))
        XCTAssertFalse(capabilities.contains(ServerDiscoManager.retryableServerCapabilitiesMarker))
    }

    func testMissingBareJIDResponseReleasesOnboardingAsRetryableWithinBoundedGrace() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery()
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))
        let released = expectation(description: "bounded bare-JID capability grace releases onboarding")
        let subscription = AccountManager.shared.newAccountObservable
            .skip(1)
            .subscribe(onNext: { observer in
                if case .capsReceived = observer.state {
                    released.fulfill()
                }
            })
        defer { subscription.dispose() }

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )
        assertOnboardingIsStillAuthenticating()

        wait(for: [released], timeout: 1)

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains(ServerDiscoManager.retryableServerCapabilitiesMarker))
        XCTAssertFalse(capabilities.contains("xpush"))
        XCTAssertFalse(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["https://xabber.com/protocol/push"]
                )
            ),
            "A late bare-JID response must not publish a second onboarding snapshot"
        )
    }

    func testProductionGraceDoesNotAddPerceptibleOnboardingDelay() {
        XCTAssertLessThanOrEqual(
            ServerDiscoManager.defaultAccountOwnerCapabilityGraceInterval,
            0.1
        )
    }

    func testOnlyTrackedBareJIDCanAuthorizePushCapabilities() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery()
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))
        let contactQueryID = "contact-disco-\(UUID().uuidString)"
        account.disco.queryIds.insert(contactQueryID)

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: contactQueryID,
                    from: "contact@example.net/phone",
                    features: ["https://xabber.com/protocol/push"]
                )
            )
        )
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2", "https://xabber.com/protocol/push"]
                )
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertFalse(capabilities.contains("push"))
        XCTAssertFalse(capabilities.contains("xpush"))
        XCTAssertFalse(capabilities.contains(ServerDiscoManager.retryableServerCapabilitiesMarker))
    }

    func testCachedUploaderDoesNotSuppressBareJIDCapabilityDiscovery() {
        SettingManager.shared.saveItem(
            for: owner,
            scope: .httpUploader,
            key: "node",
            value: "upload.example.com"
        )

        let (_, stream) = makeAccountAndConfigureDiscovery()

        XCTAssertNotNil(stream.discoInfoRequestID(to: owner))
    }

    func testRepeatedConfigureKeepsOneCoherentCapabilityDiscoveryPair() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery()

        account.disco.configure(stream)

        XCTAssertEqual(stream.discoInfoRequestCount(to: owner), 1)
        XCTAssertEqual(stream.discoInfoRequestCount(to: "example.com"), 1)
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["https://xabber.com/protocol/push"]
                )
            )
        )
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains("xpush"))
    }

    func testConfigureAttachesBareJIDToAlreadyActiveRootDiscovery() throws {
        let account = makeAccount(graceInterval: 0.02)
        let stream = ServerDiscoCapabilityCapturingStream()
        stream.myJID = XMPPJID(string: owner, resource: "ios")
        account.disco.requestServerFeatures(stream)
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))

        account.disco.configure(stream)

        XCTAssertEqual(stream.discoInfoRequestCount(to: owner), 1)
        XCTAssertEqual(stream.discoInfoRequestCount(to: "example.com"), 1)
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["https://xabber.com/protocol/push"]
                )
            )
        )
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains("xpush"))
    }

    func testResetStreamCancelsOldPairBeforeStartingNewCapabilityDiscovery() throws {
        let account = makeAccount(graceInterval: 0.02)
        let oldStream = ServerDiscoCapabilityCapturingStream()
        oldStream.myJID = XMPPJID(string: owner, resource: "old-ios")
        account.disco.configure(oldStream)
        let oldBareQueryID = try XCTUnwrap(oldStream.discoInfoRequestID(to: owner))
        let oldRootQueryID = try XCTUnwrap(oldStream.discoInfoRequestID(to: "example.com"))

        account.resetStream()
        XCTAssertEqual(
            account.cloudStorage.availabilityRelay.value,
            .retryableFailure(stage: .disconnected, endpoint: nil)
        )
        AccountManager.shared.newAccountJid = owner
        AccountManager.shared.newAccountObservable.accept(
            AccountManager.UserObserver(jid: owner, state: .auth)
        )

        let newStream = ServerDiscoCapabilityCapturingStream()
        newStream.myJID = XMPPJID(string: owner, resource: "new-ios")
        account.disco.configure(newStream)
        let newBareQueryID = try XCTUnwrap(newStream.discoInfoRequestID(to: owner))
        let newRootQueryID = try XCTUnwrap(newStream.discoInfoRequestID(to: "example.com"))

        XCTAssertNotEqual(newBareQueryID, oldBareQueryID)
        XCTAssertNotEqual(newRootQueryID, oldRootQueryID)
        XCTAssertFalse(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: oldRootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: newBareQueryID,
                    from: owner,
                    features: ["https://xabber.com/protocol/push"]
                )
            )
        )
        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: newRootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains("xpush"))
    }

    func testBareJIDErrorReleasesPendingRootImmediatelyAsRetryable() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery(graceInterval: 0.25)
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )
        assertOnboardingIsStillAuthenticating()

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoError(id: bareQueryID, from: owner)
            )
        )

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains(ServerDiscoManager.retryableServerCapabilitiesMarker))
    }

    func testDisconnectDuringBareJIDGraceReleasesOnceAndRejectsLateResponse() throws {
        let (account, stream) = makeAccountAndConfigureDiscovery(graceInterval: 0.25)
        let bareQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: owner))
        let rootQueryID = try XCTUnwrap(stream.discoInfoRequestID(to: "example.com"))

        XCTAssertTrue(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: rootQueryID,
                    from: "example.com",
                    features: ["urn:xmpp:mam:2"]
                )
            )
        )
        assertOnboardingIsStillAuthenticating()

        account.disco.clearSession()

        let capabilities = try terminalCapabilities()
        XCTAssertTrue(capabilities.contains("mam"))
        XCTAssertTrue(capabilities.contains(ServerDiscoManager.retryableServerCapabilitiesMarker))
        XCTAssertFalse(
            account.disco.read(
                withIQ: try makeDiscoResult(
                    id: bareQueryID,
                    from: owner,
                    features: ["https://xabber.com/protocol/push"]
                )
            )
        )
    }

    func testBotDiscoProbeRejectsUncorrelatedPeerBeforeAcceptingCorrectResponse() throws {
        let account = makeAccount(graceInterval: 0.02)
        let stream = BotDiscoCapturingStream()
        account.disco.requestBotIdentity(stream, jid: "weather@example.test")
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        let spoof = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='attacker@example.test'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='bot'/></query></iq>")
        account.disco.observeBotIdentity(spoof)
        XCTAssertFalse(account.presences.isKnownBot(jid: "attacker@example.test"))
        let inboundGet = try XMPPIQ(xmlString: "<iq type='get' id='\(id)' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>")
        account.disco.observeBotIdentity(inboundGet)
        let result = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='bot'/></query></iq>")
        account.disco.observeBotIdentity(result)
        XCTAssertTrue(account.presences.isKnownBot(jid: "weather@example.test"))
    }

    func testExplicitStreamResetRejectsOutstandingBotCatalogAndDiscoReplies() throws {
        let account = makeAccount(graceInterval: 0.02)
        let stream = BotDiscoCapturingStream()
        let peer = "bot-\(UUID().uuidString.lowercased())@example.test"
        account.botCatalog.fetch(jid: peer, on: stream)
        let catalogRequest = try XCTUnwrap(stream.sent.first { $0.element(forName: "pubsub") != nil })
        let discoRequest = try XCTUnwrap(stream.sent.first { $0.element(forName: "query") != nil })
        let catalogID = try XCTUnwrap(catalogRequest.attributeStringValue(forName: "id"))
        let discoID = try XCTUnwrap(discoRequest.attributeStringValue(forName: "id"))
        account.resetStream()

        let catalog = try XMPPIQ(xmlString: "<iq type='result' id='\(catalogID)' from='\(peer)'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        let disco = try XMPPIQ(xmlString: "<iq type='result' id='\(discoID)' from='\(peer)'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='bot'/></query></iq>")
        XCTAssertFalse(account.botCatalog.receive(iq: catalog, from: stream))
        account.disco.observeBotIdentity(disco)
        XCTAssertFalse(account.presences.isKnownBot(jid: peer))
    }

    func testResourceDiscoTimeoutDropsLateIdentityResponse() throws {
        let account = makeAccount(graceInterval: 0.02)
        let stream = BotDiscoCapturingStream()
        var expire: (() -> Void)?
        account.disco.botDiscoveryTimeoutScheduler = { expire = $0 }
        let peer = "bot-\(UUID().uuidString.lowercased())@example.test/mobile"
        account.disco.requestIdentity(stream, for: try XCTUnwrap(XMPPJID(string: peer)))
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        try XCTUnwrap(expire)()
        let late = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='\(peer)'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='bot'/></query></iq>")
        account.disco.observeBotIdentity(late)
        XCTAssertFalse(account.presences.isKnownBot(jid: peer))
    }

    private func makeAccountAndConfigureDiscovery(
        graceInterval: TimeInterval = 0.02
    ) -> (Account, ServerDiscoCapabilityCapturingStream) {
        let account = makeAccount(graceInterval: graceInterval)
        let stream = ServerDiscoCapabilityCapturingStream()
        stream.myJID = XMPPJID(string: owner, resource: "ios")

        account.disco.configure(stream)

        return (account, stream)
    }

    private func makeAccount(graceInterval: TimeInterval) -> Account {
        let account = Account(
            jid: owner,
            queue: DispatchQueue(label: "ServerDiscoCapabilityMergeTests.\(UUID().uuidString)")
        )
        AccountManager.shared.users.append(account)
        account.disco.accountOwnerCapabilityGraceInterval = graceInterval
        return account
    }

    private func makeDiscoResult(
        id: String,
        from: String,
        features: [String]
    ) throws -> XMPPIQ {
        let featureXML = features
            .map { "<feature var=\"\($0)\" />" }
            .joined()
        let document = try DDXMLDocument(
            xmlString: """
            <iq type="result" id="\(id)" from="\(from)">
              <query xmlns="http://jabber.org/protocol/disco#info">
                \(featureXML)
              </query>
            </iq>
            """,
            options: 0
        )
        return XMPPIQ(from: try XCTUnwrap(document.rootElement()))
    }

    private func makeDiscoItemsResult(
        id: String,
        serviceJID: String
    ) throws -> XMPPIQ {
        let document = try DDXMLDocument(
            xmlString: """
            <iq type="result" id="\(id)" from="example.com">
              <query xmlns="http://jabber.org/protocol/disco#items">
                <item jid="\(serviceJID)" />
              </query>
            </iq>
            """,
            options: 0
        )
        return XMPPIQ(from: try XCTUnwrap(document.rootElement()))
    }

    private func makeDiscoError(id: String, from: String) throws -> XMPPIQ {
        let document = try DDXMLDocument(
            xmlString: """
            <iq type="error" id="\(id)" from="\(from)">
              <error type="wait">
                <remote-server-timeout xmlns="urn:ietf:params:xml:ns:xmpp-stanzas" />
              </error>
            </iq>
            """,
            options: 0
        )
        return XMPPIQ(from: try XCTUnwrap(document.rootElement()))
    }

    private func assertOnboardingIsStillAuthenticating(
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .auth = AccountManager.shared.newAccountObservable.value.state else {
            return XCTFail("Capability merge must not complete from an incomplete authority set", file: file, line: line)
        }
    }

    private func terminalCapabilities() throws -> [String] {
        guard case .capsReceived(let capabilities) = AccountManager.shared.newAccountObservable.value.state else {
            throw ServerDiscoCapabilityMergeTestError.missingTerminalCapabilities
        }
        return capabilities
    }
}

private enum ServerDiscoCapabilityMergeTestError: Error {
    case missingTerminalCapabilities
}

private final class BotDiscoCapturingStream: XMPPStream {
    var sent: [DDXMLElement] = []
    override var isAuthenticated: Bool { true }
    override func send(_ element: DDXMLElement) { sent.append(element) }
}

private final class ServerDiscoCapabilityCapturingStream: XMPPStream {
    private var discoInfoRequestIDs: [String: String] = [:]
    private var discoInfoRequestTargets: [String] = []

    override func send(_ element: DDXMLElement) {
        guard element.element(forName: "query")?.xmlns() == "http://jabber.org/protocol/disco#info",
              let target = element.attributeStringValue(forName: "to"),
              let elementID = element.attributeStringValue(forName: "id") else {
            return
        }
        discoInfoRequestIDs[target] = elementID
        discoInfoRequestTargets.append(target)
    }

    func discoInfoRequestID(to target: String) -> String? {
        discoInfoRequestIDs[target]
    }

    func discoInfoRequestCount(to target: String) -> Int {
        discoInfoRequestTargets.filter { $0 == target }.count
    }
}

final class BotIdentityEvidenceTests: XCTestCase {
    private var previousConfiguration: Realm.Configuration!

    override func setUp() {
        super.setUp()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
    }

    override func tearDown() {
        Realm.Configuration.defaultConfiguration = previousConfiguration
        previousConfiguration = nil
        super.tearDown()
    }

    func testPresenceEvidenceRequiresDirectBotMarkerAndKeepsAccountScope() throws {
        let first = PresenceManager(withOwner: "alice@example.test", withoutSubscribtion: true)
        let second = PresenceManager(withOwner: "bob@example.test", withoutSubscribtion: true)
        let valid = try XCTUnwrap(XMPPPresence(xmlString: "<presence from='weather@example.test/mobile'><x xmlns='https://xabber.com/protocol/bot'><name>Weather</name></x></presence>"))
        let nested = try XCTUnwrap(XMPPPresence(xmlString: "<presence from='other@example.test/mobile'><wrapper><x xmlns='https://xabber.com/protocol/bot'/></wrapper></presence>"))
        let wrong = try XCTUnwrap(XMPPPresence(xmlString: "<presence from='wrong@example.test/mobile'><x xmlns='urn:other'/></presence>"))

        first.observeBotPresence(valid)
        first.observeBotPresence(nested)
        first.observeBotPresence(wrong)

        XCTAssertTrue(first.isKnownBot(jid: "weather@example.test"))
        XCTAssertFalse(first.isKnownBot(jid: "other@example.test"))
        XCTAssertFalse(first.isKnownBot(jid: "wrong@example.test"))
        XCTAssertFalse(second.isKnownBot(jid: "weather@example.test"))
        XCTAssertTrue(PresenceManager(withOwner: "alice@example.test", withoutSubscribtion: true)
            .isKnownBot(jid: "weather@example.test"))
    }

    func testInvalidatedAccountCannotRecreateIdentity() throws {
        let manager = PresenceManager(withOwner: "alice@example.test", withoutSubscribtion: true)
        manager.invalidatePendingPresencePersistence()
        manager.confirmBot(jid: "weather@example.test")
        XCTAssertFalse(manager.isKnownBot(jid: "weather@example.test"))
    }

    func testDiscoEvidenceRequiresDirectClientBotIdentity() throws {
        let valid = try XMPPIQ(xmlString: "<iq type='result' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='bot'/></query></iq>")
        let unrelated = try XMPPIQ(xmlString: "<iq type='result' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='phone'/></query></iq>")
        let error = try XMPPIQ(xmlString: "<iq type='error' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='client' type='bot'/></query></iq>")
        let wrongNamespace = try XMPPIQ(xmlString: "<iq type='result' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'><identity xmlns='urn:other' category='client' type='bot'/></query></iq>")
        XCTAssertTrue(ServerDiscoManager.containsBotIdentity(valid))
        XCTAssertFalse(ServerDiscoManager.containsBotIdentity(unrelated))
        XCTAssertFalse(ServerDiscoManager.containsBotIdentity(error))
        XCTAssertFalse(ServerDiscoManager.containsBotIdentity(wrongNamespace))
    }
}

final class BotCatalogStoreTests: XCTestCase {
    func testAccountScopedSnapshotsReplaceAndPersistIdentity() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let alice = BotCatalogStore(owner: "alice@example.test")
        let bob = BotCatalogStore(owner: "bob@example.test")
        let jid = "weather@example.test"

        try alice.confirmBot(jid: jid, realm: realm)
        try alice.replace(jid: jid, itemID: "current", data: Data("first".utf8), realm: realm)
        try bob.replace(jid: jid, itemID: "current", data: Data("other".utf8), realm: realm)
        try alice.replace(jid: jid, itemID: "current", data: Data("[]".utf8), realm: realm)

        let restored = BotCatalogStore(owner: "alice@example.test")
        let snapshot = try XCTUnwrap(restored.snapshot(jid: jid, realm: realm))
        XCTAssertTrue(snapshot.isBot)
        XCTAssertEqual(snapshot.data, Data("[]".utf8))
        XCTAssertEqual(bob.snapshot(jid: jid, realm: realm)?.data, Data("other".utf8))
    }

    func testDeniedAccessHidesSnapshotUntilFreshRead() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let store = BotCatalogStore(owner: "alice@example.test")
        let jid = "weather@example.test"
        try store.replace(jid: jid, itemID: "current", data: Data("one".utf8), realm: realm)
        try store.deny(jid: jid, realm: realm)
        XCTAssertNil(store.snapshot(jid: jid, realm: realm)?.data)
        XCTAssertTrue(store.snapshot(jid: jid, realm: realm)?.isBot == true)
        try store.replace(jid: jid, itemID: "current", data: Data("two".utf8), realm: realm)
        XCTAssertEqual(store.snapshot(jid: jid, realm: realm)?.data, Data("two".utf8))
    }
}

final class BotCatalogTransportTests: XCTestCase {
    private final class Stream: XMPPStream {
        var sent: [DDXMLElement] = []
        var onSend: (() -> Void)?
        override var isAuthenticated: Bool { true }
        override func send(_ element: DDXMLElement) { sent.append(element); onSend?() }
    }

    func testFetchAcceptsOnlyCorrelatedPeerAndPersistsSnapshot() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        manager.fetch(jid: "weather@example.test", on: stream)
        manager.fetch(jid: "weather@example.test", on: stream)
        XCTAssertEqual(stream.sent.count, 1)
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        let spoof = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='attacker@example.test'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        XCTAssertFalse(manager.receive(iq: spoof, from: stream))
        let inboundGet = try XMPPIQ(xmlString: "<iq type='get' id='\(id)' from='weather@example.test'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>")
        XCTAssertFalse(manager.receive(iq: inboundGet, from: stream))
        let valid = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='weather@example.test'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        XCTAssertTrue(manager.receive(iq: valid, from: stream))
        let realm = try WRealm.safe()
        let snapshot = try XCTUnwrap(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm))
        XCTAssertTrue(snapshot.isBot)
        XCTAssertEqual(try JSONDecoder().decode([BotCommand].self, from: XCTUnwrap(snapshot.data)), [])
    }

    func testFetchAlsoProbesDiscoBeforeSubscription() {
        var probed: [String] = []
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true },
                                        onDiscoveryNeeded: { peer, _ in probed.append(peer) })
        let stream = Stream()
        manager.fetch(jid: "weather@example.test/resource", on: stream)
        manager.fetch(jid: "weather@example.test", on: stream)
        XCTAssertEqual(probed, ["weather@example.test"])
    }

    func testPushWinsOverEarlierFetchAndKeepsBodyInMessagePipeline() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        stream.myJID = XMPPJID(string: "alice@example.test/ios")
        manager.fetch(jid: "weather@example.test", on: stream)
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        let push = try XMPPMessage(xmlString: "<message from='weather@example.test' to='alice@example.test/ios'><body>Hello</body><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'><command node='help'><name>Help</name></command></commands></item></items></event></message>")
        XCTAssertFalse(manager.receive(message: push, from: stream))
        let stale = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='weather@example.test'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        XCTAssertTrue(manager.receive(iq: stale, from: stream))
        let realm = try WRealm.safe()
        let snapshot = try XCTUnwrap(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm))
        XCTAssertEqual(try JSONDecoder().decode([BotCommand].self, from: XCTUnwrap(snapshot.data)).map(\.node), ["help"])
        let wrongNamespace = try XMPPMessage(xmlString: "<message from='weather@example.test'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='https://xabber.com/protocol/bot-commands'><retract xmlns='urn:other' id='current'/></items></event></message>")
        _ = manager.receive(message: wrongNamespace, from: stream)
        let retained = try XCTUnwrap(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm)?.data)
        XCTAssertEqual(try JSONDecoder().decode([BotCommand].self, from: retained).map(\.node), ["help"])
    }

    func testDisconnectBeforeStorageCommitDiscardsOldResponse() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        manager.fetch(jid: "weather@example.test", on: stream)
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        manager.beforePersistForTesting = { [weak manager] in manager?.reset() }
        let response = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='weather@example.test'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        XCTAssertTrue(manager.receive(iq: response, from: stream))
        let realm = try WRealm.safe()
        XCTAssertNil(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm))
    }

    func testUnrelatedRetractDoesNotDiscardInFlightFetch() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        manager.fetch(jid: "weather@example.test", on: stream)
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        let retract = try XMPPMessage(xmlString: "<message from='weather@example.test'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='https://xabber.com/protocol/bot-commands'><retract id='unrelated'/></items></event></message>")
        XCTAssertTrue(manager.receive(message: retract, from: stream))
        let result = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='weather@example.test'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        XCTAssertTrue(manager.receive(iq: result, from: stream))
        let realm = try WRealm.safe()
        XCTAssertTrue(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm)?.isBot == true)
    }

    func testResetWaitsUntilAcceptedSnapshotCommits() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        manager.fetch(jid: "weather@example.test", on: stream)
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        let attempted = DispatchSemaphore(value: 0)
        let resetFinished = DispatchSemaphore(value: 0)
        manager.afterValidationForTesting = { [weak manager] in
            guard let manager else { return }
            DispatchQueue.global().async {
                attempted.signal()
                manager.reset()
                resetFinished.signal()
            }
            XCTAssertEqual(attempted.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(resetFinished.wait(timeout: .now() + 0.1), .timedOut)
        }
        let response = try XMPPIQ(xmlString: "<iq type='result' id='\(id)' from='weather@example.test'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></pubsub></iq>")
        XCTAssertTrue(manager.receive(iq: response, from: stream))
        XCTAssertEqual(resetFinished.wait(timeout: .now() + 2), .success)
    }

    func testUnsupportedMessageTypesCannotChangeCatalog() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        for type in ["groupchat", "error"] {
            let message = try XMPPMessage(xmlString: "<message type='\(type)' from='weather@example.test'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></event></message>")
            XCTAssertFalse(manager.receive(message: message, from: stream))
        }
        let realm = try WRealm.safe()
        XCTAssertNil(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm))
    }

    func testDelayedEventPreservesCurrentSnapshotAndRequestsFreshState() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let store = BotCatalogStore(owner: "alice@example.test")
        let peer = "weather@example.test"
        let original = Data("existing snapshot".utf8)
        try store.replace(jid: peer, itemID: "current", data: original, realm: realm)
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        let refresh = expectation(description: "delayed event requests a fresh snapshot")
        stream.onSend = { refresh.fulfill() }
        let delayed = try XMPPMessage(xmlString: "<message from='weather@example.test'><delay xmlns='urn:xmpp:delay' stamp='2020-01-01T00:00:00Z'/><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></event></message>")
        XCTAssertTrue(manager.receive(message: delayed, from: stream))
        XCTAssertEqual(store.snapshot(jid: peer, realm: realm)?.data, original)
        wait(for: [refresh], timeout: 3)
        XCTAssertEqual(stream.sent.count, 1)
    }

    func testOfflineStorageEventRequestsFreshStateEvenWithoutDelayElement() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let manager = BotCatalogManager(owner: "alice@example.test", isCurrent: { true })
        let stream = Stream()
        let refresh = expectation(description: "offline storage event requests refresh")
        stream.onSend = { refresh.fulfill() }
        let message = try XMPPMessage(xmlString: "<message from='weather@example.test'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='https://xabber.com/protocol/bot-commands'><item id='current'><commands xmlns='https://xabber.com/protocol/bot-commands'/></item></items></event></message>")
        XCTAssertTrue(manager.receive(message: message, from: stream, delayed: true))
        let realm = try WRealm.safe()
        XCTAssertNil(BotCatalogStore(owner: "alice@example.test").snapshot(jid: "weather@example.test", realm: realm))
        wait(for: [refresh], timeout: 3)
    }
}

final class BotCapabilityAdvertisementTests: XCTestCase {
    private final class Stream: XMPPStream {
        var sent: [DDXMLElement] = []
        override func send(_ element: DDXMLElement) { sent.append(element) }
    }

    func testWebAppFeatureTracksRuntimeAndAppearsInDisco() throws {
        let disabled = ServerDiscoManager(withOwner: "alice@example.test")
        disabled.registerBotWebAppFeature(enabled: false)
        let disabledVersion = disabled.generateVer()
        XCTAssertFalse(disabled.clientFeatures.contains(BotWebAppLaunch.namespace))
        let enabled = ServerDiscoManager(withOwner: "alice@example.test")
        enabled.registerBotWebAppFeature(enabled: true)
        enabled.registerBotWebAppFeature(enabled: true)
        XCTAssertNotEqual(enabled.generateVer(), disabledVersion)
        let stream = Stream()
        enabled.sendIdentity(stream, to: XMPPJID(string: "requester@example.test"), for: "id", node: nil)
        let query = try XCTUnwrap(stream.sent.first?.element(forName: "query"))
        XCTAssertEqual(query.elements(forName: "feature").filter {
            $0.attributeStringValue(forName: "var") == BotWebAppLaunch.namespace
        }.count, 1)
    }

    func testBotUIFeatureAppearsOnceInDiscoResponse() throws {
        let manager = ServerDiscoManager(withOwner: "alice@example.test")
        manager.registerClientFeature(BotKeyboardParser.namespace)
        manager.registerClientFeature(BotKeyboardParser.namespace)

        let stream = Stream()
        manager.sendIdentity(stream, to: XMPPJID(string: "requester@example.test"), for: "id", node: nil)
        let query = try XCTUnwrap(stream.sent.first?.element(forName: "query"))
        XCTAssertEqual(query.elements(forName: "feature").filter {
            $0.attributeStringValue(forName: "var") == BotKeyboardParser.namespace
        }.count, 1)
    }

    func testCapabilitiesRegisterOnceAndRespondWithRequestedNode() throws {
        let manager = ServerDiscoManager(withOwner: "alice@example.test")
        let feature = "https://xabber.com/protocol/bot-commands+notify"
        manager.registerClientFeature(feature)
        let version = manager.generateVer()
        manager.registerClientFeature(feature)
        XCTAssertEqual(manager.clientFeatures.filter { $0 == feature }.count, 1)
        XCTAssertEqual(manager.generateVer(), version)
        let stream = Stream()
        let node = "https://www.xabber.com#\(version)"
        manager.sendIdentity(stream, to: XMPPJID(string: "requester@example.test"), for: "id", node: node)
        let query = try XCTUnwrap(stream.sent.first?.element(forName: "query"))
        XCTAssertEqual(query.attributeStringValue(forName: "node"), node)
        XCTAssertEqual(query.elements(forName: "feature").filter { $0.attributeStringValue(forName: "var") == feature }.count, 1)
    }
}

extension ServerDiscoCapabilityMergeTests {
    func testArchiveDiscoSnapshotExpiresAtThirtyDaysAndPersists() {
        let suiteName = "archive-disco-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let origin = Date(timeIntervalSince1970: 1_000_000)
        let cache = ArchiveDiscoSnapshotCache(defaults: defaults)
        cache.store(owner: "a@example.org", archive: "a@example.org",
                    features: ["urn:xmpp:mam:2:search"], now: origin)

        let reopened = ArchiveDiscoSnapshotCache(defaults: defaults)
        XCTAssertEqual(reopened.support(owner: "a@example.org", archive: "a@example.org",
                                        now: origin.addingTimeInterval(30 * 86400 - 1)), true)
        XCTAssertNil(reopened.support(owner: "a@example.org", archive: "a@example.org",
                                      now: origin.addingTimeInterval(30 * 86400)))
        XCTAssertNil(reopened.support(owner: "a@example.org", archive: "a@example.org",
                                      now: origin.addingTimeInterval(-1)))
    }

    func testArchiveDiscoEmptySnapshotAndOwnerIsolation() {
        let suiteName = "archive-disco-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cache = ArchiveDiscoSnapshotCache(defaults: defaults)
        let now = Date()
        cache.store(owner: "a@example.org", archive: "room@example.org", features: [], now: now)
        cache.store(owner: "b@example.org", archive: "room@example.org",
                    features: ["urn:xmpp:mam:2:search"], now: now)
        XCTAssertEqual(cache.support(owner: "a@example.org", archive: "room@example.org", now: now), false)
        XCTAssertEqual(cache.support(owner: "b@example.org", archive: "room@example.org", now: now), true)
        cache.remove(owner: "a@example.org", archive: "room@example.org")
        XCTAssertNil(cache.support(owner: "a@example.org", archive: "room@example.org", now: now))
        XCTAssertEqual(cache.support(owner: "b@example.org", archive: "room@example.org", now: now), true)
    }
}

extension ServerDiscoCapabilityMergeTests {
    func testArchiveDiscoDeduplicatesAndRejectsOtherSender() throws {
        let manager = ServerDiscoManager(withOwner: owner)
        let stream = BotDiscoCapturingStream()
        var replies: [Bool?] = []
        manager.resolveArchiveSearchSupport(stream: stream, archive: "archive.example.org") { replies.append($0) }
        manager.resolveArchiveSearchSupport(stream: stream, archive: "archive.example.org") { replies.append($0) }
        XCTAssertEqual(stream.sent.count, 1)
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        XCTAssertFalse(manager.read(withIQ: try makeDiscoResult(id: id, from: "other.example.org",
                                                                 features: [ArchiveDiscoSnapshotCache.searchFeature])))
        XCTAssertTrue(replies.isEmpty)
        XCTAssertTrue(manager.read(withIQ: try makeDiscoResult(id: id, from: "archive.example.org",
                                                                features: [ArchiveDiscoSnapshotCache.searchFeature])))
        XCTAssertEqual(replies.compactMap { $0 }, [true, true])
        SettingManager.shared.removeItem(for: owner, scope: .messageArchive, key: ArchiveDiscoSnapshotCache.key)
    }

    func testArchiveDiscoCancelledResponseCannotPopulateCache() throws {
        let manager = ServerDiscoManager(withOwner: owner)
        let stream = BotDiscoCapturingStream()
        var callbacks = 0
        manager.resolveArchiveSearchSupport(stream: stream, archive: "archive.example.org") {
            callbacks += 1
            XCTAssertNil($0)
        }
        let id = try XCTUnwrap(stream.sent.first?.attributeStringValue(forName: "id"))
        manager.cancelArchiveSearchDiscovery()
        XCTAssertEqual(callbacks, 1)
        XCTAssertFalse(manager.read(withIQ: try makeDiscoResult(id: id, from: "archive.example.org",
                                                                 features: [ArchiveDiscoSnapshotCache.searchFeature])))
        XCTAssertNil(ArchiveDiscoSnapshotCache().support(owner: owner, archive: "archive.example.org"))
    }
}
