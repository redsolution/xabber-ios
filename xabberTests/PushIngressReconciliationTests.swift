import Foundation
import CallKit
import XMPPFramework
import XCTest
import CryptoSwift
import RealmSwift
@testable import xabber

final class PushIngressReconciliationTests: XCTestCase {
    private let owner = "owner@example.invalid"
    private let key = Array(repeating: UInt8(11), count: 32)
    private var nodes: [String] = []
    private var savedRealmConfiguration: Realm.Configuration?

    override func setUp() {
        super.setUp()
        savedRealmConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "push-ingress-\(UUID().uuidString)")
    }

    override func tearDown() {
        nodes.forEach { CredentialsManager.shared.removePushCredentials(for: $0) }
        if let savedRealmConfiguration { Realm.Configuration.defaultConfiguration = savedRealmConfiguration }
        super.tearDown()
    }

    func testBareAcceptFromOwnPushNodeEndsIncomingCallAsAnsweredElsewhere() throws {
        let node = try installCredentials(owner: owner)
        let manager = VoIPManager()
        let call = makeCall(outgoing: false)
        let context = manager.registerSession(callId: call.callId, callUUID: call.callUUID,
                                              owner: owner, jid: call.jid, outgoing: false, phase: .ringing)
        manager.currentCall = call
        let payload = try makePayload(node: node, xml: "<accept xmlns='urn:xmpp:jingle-message:0' id='active-call'/>")

        XCTAssertTrue(manager.onReceivePushUpdate(payload))

        XCTAssertNil(manager.currentCall)
        XCTAssertEqual(context.lastTerminationReason, .answeredElsewhere)
        XCTAssertFalse(call.shouldSendReject)
    }

    func testBareAcceptDoesNotTerminateOutgoingCall() throws {
        let node = try installCredentials(owner: owner)
        let manager = VoIPManager()
        let call = makeCall(outgoing: true)
        manager.currentCall = call

        XCTAssertFalse(manager.onReceivePushUpdate(try makePayload(node: node,
            xml: "<accept xmlns='urn:xmpp:jingle-message:0' id='active-call'/>")))

        XCTAssertTrue(manager.currentCall === call)
    }

    func testBareRejectPreservesDetailedTerminationReason() throws {
        let node = try installCredentials(owner: owner)
        let manager = VoIPManager()
        let call = makeCall(outgoing: true)
        let context = manager.registerSession(callId: call.callId, callUUID: call.callUUID,
                                              owner: owner, jid: call.jid, outgoing: true, phase: .waitingRemoteOffer)
        manager.currentCall = call
        let xml = "<reject xmlns='urn:xmpp:jingle-message:0' id='active-call'><call end-reason='busy' initiator='\(owner)'/></reject>"

        XCTAssertTrue(manager.onReceivePushUpdate(try makePayload(node: node, xml: xml)))

        XCTAssertNil(manager.currentCall)
        XCTAssertEqual(context.lastTerminationReason, .rejectedByCallee)
        XCTAssertFalse(call.shouldSendReject)
    }

    func testOtherAccountsUpdateCannotMutateMatchingCallID() throws {
        let node = try installCredentials(owner: "other@example.invalid")
        let manager = VoIPManager()
        let call = makeCall(outgoing: false)
        manager.currentCall = call

        XCTAssertFalse(manager.onReceivePushUpdate(try makePayload(node: node,
            xml: "<reject xmlns='urn:xmpp:jingle-message:0' id='active-call'/>")))

        XCTAssertTrue(manager.currentCall === call)
        XCTAssertTrue(call.shouldSendReject)
    }

    func testForeignNamespaceRejectCannotMutateCall() throws {
        let node = try installCredentials(owner: owner)
        let manager = VoIPManager()
        let call = makeCall(outgoing: false)
        manager.currentCall = call

        XCTAssertFalse(manager.onReceivePushUpdate(try makePayload(node: node,
            xml: "<reject xmlns='https://foreign.invalid' id='active-call'/>")))

        XCTAssertTrue(manager.currentCall === call)
    }

    func testStaleCallIDCannotMutateCurrentCall() throws {
        let node = try installCredentials(owner: owner)
        let manager = VoIPManager()
        let call = makeCall(outgoing: false)
        manager.currentCall = call

        XCTAssertFalse(manager.onReceivePushUpdate(try makePayload(node: node,
            xml: "<reject xmlns='urn:xmpp:jingle-message:0' id='stale-call'/>")))

        XCTAssertTrue(manager.currentCall === call)
    }

    func testCanonicalDisplayedUsesDecryptedTypeAndCompletesExactlyOnce() throws {
        let node = try installCredentials(owner: owner)
        let manager = APNSManager()
        let completion = expectation(description: "Displayed processing completes")
        completion.assertForOverFulfill = true
        var count = 0
        let payload = try makePayload(node: node, xml: "<displayed xmlns='urn:xmpp:chat-markers:0' id='unknown-message'/>", type: "message")

        let result = try manager.receive(payload) {
            count += 1
            completion.fulfill()
        }

        XCTAssertEqual(result, .displayed)
        wait(for: [completion], timeout: 2)
        XCTAssertEqual(count, 1)
    }

    func testCanonicalDataUpdateCompletesWhenThereIsNoActiveCall() throws {
        let node = try installCredentials(owner: owner)
        var count = 0
        let result = try APNSManager().receive(try makePayload(node: node,
            xml: "<reject xmlns='urn:xmpp:jingle-message:0' id='stale-call'/>", type: "data")) { count += 1 }

        XCTAssertEqual(result, .data)
        XCTAssertEqual(count, 1)
    }

    func testBase64JSONRelayDisplayedDispatchesDespiteUnknownMetadataAndCompletes() throws {
        let node = try installCredentials(owner: owner)
        let canonical = try makePayload(node: node,
            xml: "<displayed xmlns='urn:xmpp:chat-markers:0' id='unknown-message'/>")
        let body = try XCTUnwrap(canonical["body"] as? String)
        let encrypted = try XCTUnwrap(EncryptedPushDate(body).encrypted)
        let json = try JSONSerialization.data(withJSONObject: ["action": "unknown-info-hint", "encrypted": encrypted])
        let completion = expectation(description: "Relay displayed completes")
        completion.assertForOverFulfill = true

        let result = try APNSManager().receive(["target": node, "body": json.base64EncodedString()]) {
            completion.fulfill()
        }

        XCTAssertEqual(result, .displayed)
        wait(for: [completion], timeout: 2)
    }

    func testUnknownJSONRelayWithInvalidEncryptedContentIsIgnoredSafely() throws {
        let node = try installCredentials(owner: owner)
        let body = try JSONSerialization.data(withJSONObject: ["action": "unknown-info-hint", "encrypted": "malformed-fixture"])
        var count = 0

        let result = try APNSManager().receive(["target": node, "body": body.base64EncodedString()]) { count += 1 }

        XCTAssertEqual(result, .ignored)
        XCTAssertEqual(count, 0)
    }

    func testKnownJSONRelayWithInvalidEncryptedContentRemainsInvalidPayload() throws {
        let node = try installCredentials(owner: owner)
        let body = try JSONSerialization.data(withJSONObject: ["action": "displayed", "encrypted": "malformed-fixture"])

        XCTAssertThrowsError(try APNSManager().receive(["target": node, "body": body.base64EncodedString()], completionHandler: nil)) { error in
            guard case APNSManager.APNSError.invalidPayload = error else {
                return XCTFail("Expected invalid payload for a recognized encrypted event")
            }
        }
    }

    private final class IncomingManager: VoIPManager {
        var reports: [(UUID, (Error?) -> Void)] = []
        override func reportToCallKit(uuid: UUID, update: CXCallUpdate, completion: @escaping (Error?) -> Void) {
            reports.append((uuid, completion))
        }
    }

    private func proposal() throws -> [AnyHashable: Any] {
        let xml = "<message from='peer@example.invalid/device'><propose xmlns='urn:xmpp:jingle-message:0' id='active-call'/></message>"
        return try makePayload(node: installCredentials(owner: owner), xml: xml, type: "call")
    }

    @MainActor
    func testPushCompletionAndSignalingSurviveExistingHistoryWrite() throws {
        let manager = IncomingManager()
        var completed = 0
        manager.receiveCall(payload: try proposal()) { completed += 1 }
        let call = try XCTUnwrap(manager.currentCall)
        let stream = CapturingXMPPStream()
        call.stream = stream
        let realm = try WRealm.safe()
        let callback = try XCTUnwrap(manager.reports.first?.1)
        try realm.write { callback(nil) }
        call.queue.sync {}
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(stream.capturedConnectTimeout, VoIPCall.connectTimeout)
        XCTAssertNotNil(manager.currentSession?.confirmationTimeoutTask)
        XCTAssertTrue(manager.currentSession?.didReportIncomingCall == true)
        manager.reset()
    }

    @MainActor
    func testDuplicatePushReportsSameUUIDWithoutResettingActiveCall() throws {
        let manager = IncomingManager()
        let payload = try proposal()
        var completed = 0
        manager.receiveCall(payload: payload) { completed += 1 }
        let call = try XCTUnwrap(manager.currentCall)
        manager.inCallingProcess = true
        manager.receiveCall(payload: payload) { completed += 1 }
        XCTAssertEqual(manager.reports.map { $0.0 }, [call.callUUID, call.callUUID])
        manager.reports.last?.1(NSError(domain: "duplicate", code: 1))
        XCTAssertTrue(manager.currentCall === call)
        XCTAssertTrue(manager.inCallingProcess)
        manager.reports.first?.1(NSError(domain: "denied", code: 1))
        XCTAssertNil(manager.currentCall)
        XCTAssertEqual(completed, 2)
    }

    @MainActor
    func testLateCallKitReportCannotResetReplacementSession() throws {
        let manager = IncomingManager()
        var completed = 0
        manager.receiveCall(payload: try proposal()) { completed += 1 }
        let callback = try XCTUnwrap(manager.reports.first?.1)
        let next = makeCall(outgoing: true)
        manager.currentCall = next
        manager.registerSession(callId: next.callId, callUUID: next.callUUID, owner: next.owner,
                                jid: next.jid, outgoing: true, phase: .connected)
        callback(NSError(domain: "unavailable", code: 1))
        callback(nil)
        XCTAssertTrue(manager.currentCall === next)
        XCTAssertEqual(completed, 1)
    }

    @MainActor
    func testMissingReportCallbackDoesNotLeaveProvisionalCallOrDoubleComplete() throws {
        let manager = IncomingManager()
        let scheduler = CapturingVoIPTimeoutScheduler()
        manager.timeoutScheduler = scheduler
        var completed = 0
        manager.receiveCall(payload: try proposal()) { completed += 1 }
        let callback = try XCTUnwrap(manager.reports.first?.1)
        let timer = try XCTUnwrap(scheduler.tasks.first)
        timer.fire()
        XCTAssertNil(manager.currentSession)
        XCTAssertEqual(completed, 1)
        callback(nil)
        XCTAssertNil(manager.currentCall)
        XCTAssertEqual(completed, 1)
    }

    @MainActor
    func testAcceptEchoAfterLocalAnswerCannotEndConnectedCall() throws {
        let node = try installCredentials(owner: owner)
        let manager = VoIPManager()
        let call = makeCall(outgoing: false)
        manager.currentCall = call
        let context = manager.registerSession(callId: call.callId, callUUID: call.callUUID, owner: owner,
                                              jid: call.jid, outgoing: false, phase: .connected)
        context.localAnswerRequested = true
        let payload = try makePayload(node: node, xml: "<accept xmlns='urn:xmpp:jingle-message:0' id='active-call'/>")
        _ = manager.onReceivePushUpdate(payload)
        XCTAssertTrue(manager.currentCall === call)
        XCTAssertEqual(context.phase, .connected)
    }

    private func liveProposal(extra: String = "") throws -> DDXMLElement {
        let xml = "<message type='chat' from='peer@example.invalid/device' to='\(owner)'><propose xmlns='urn:xmpp:jingle-message:0' id='active-call'/>\(extra)</message>"
        return try XCTUnwrap(DDXMLDocument(xmlString: xml, options: 0).rootElement())
    }

    @MainActor
    func testLiveProposalWithoutPushStartsOnceAndMergesLaterPush() throws {
        let manager = IncomingManager()
        let message = try liveProposal()
        for _ in 0..<2 {
            XCTAssertTrue(manager.onReceiveMessage(message, owner: owner, archivedDate: nil, runtime: true, allowLiveProposal: true))
        }
        let call = try XCTUnwrap(manager.currentCall)
        XCTAssertEqual(manager.reports.count, 1)
        XCTAssertEqual(manager.currentSession?.phase, .awaitingConfirmation)
        var completed = 0
        manager.receiveCall(payload: try proposal()) { completed += 1 }
        XCTAssertEqual(manager.reports.map { $0.0 }, [call.callUUID, call.callUUID])
        manager.reports.last?.1(NSError(domain: "duplicate", code: 1))
        XCTAssertEqual(completed, 1)
        XCTAssertTrue(manager.currentCall === call)
        manager.reports.first?.1(NSError(domain: "cancelled", code: 1))
    }

    @MainActor
    func testDelayedOrCopiedProposalNeverRings() throws {
        let manager = IncomingManager()
        let message = try liveProposal()
        _ = manager.onReceiveMessage(message, owner: owner, archivedDate: nil, runtime: true, outgoing: true)
        _ = manager.onReceiveMessage(message, owner: owner, archivedDate: Date(), runtime: true, allowLiveProposal: true)
        _ = manager.onReceiveMessage(message, owner: "other@example.invalid", archivedDate: nil, runtime: true, allowLiveProposal: true)
        let delayed = try liveProposal(extra: "<delay xmlns='urn:xmpp:delay' stamp='2025-01-01T00:00:00Z'/>")
        _ = manager.onReceiveMessage(delayed, owner: owner, archivedDate: nil, runtime: true, allowLiveProposal: true)
        XCTAssertNil(manager.currentSession)
        XCTAssertTrue(manager.reports.isEmpty)
    }

    // Manual integration run with two local peers, muted audio and the configured TURN.
    // The test only exchanges relay candidates, so a direct path cannot mask relay failures.
    @MainActor
    func testEncryptedPushThroughEarlyAnswerAndJingleConnectsBothPeers() async throws {
        let servers = CommonConfigManager.shared.config.voip_ice_servers ?? []
        try XCTSkipUnless(ProcessInfo.processInfo.environment["XABBER_RUN_TURN_TESTS"] == "1",
                          "Set TEST_RUNNER_XABBER_RUN_TURN_TESTS=1 to exercise the configured TURN server")
        XCTAssertTrue(servers.flatMap { $0.urls }.contains { $0.hasPrefix("turn:") || $0.hasPrefix("turns:") })
        let callee = IncomingManager()
        let caller = VoIPManager()
        defer {
            caller.releaseWebRTC()
            callee.releaseWebRTC()
        }

        var completions = 0
        callee.receiveCall(payload: try proposal()) { completions += 1 }
        let incoming = try XCTUnwrap(callee.currentCall)
        let receiving = try XCTUnwrap(callee.currentSession)
        incoming.stream = CapturingXMPPStream()
        receiving.muted = true
        let report = try XCTUnwrap(callee.reports.first?.1)
        report(nil)
        incoming.queue.sync {}
        callee.requestIncomingAnswer(call: incoming, context: receiving, action: nil)
        XCTAssertTrue(receiving.pendingAnswerRequested)
        XCTAssertNil(callee.webRTC)

        let outgoing = VoIPCall(owner: "peer@example.invalid", fullJid: owner, callId: incoming.callId,
                                callUUID: UUID(), outgoing: true)
        outgoing.stream = CapturingXMPPStream()
        outgoing.delegate = caller
        caller.currentCall = outgoing
        let sending = caller.registerSession(callId: outgoing.callId, callUUID: outgoing.callUUID,
                                             owner: outgoing.owner, jid: owner, outgoing: true,
                                             phase: .waitingRemoteOffer)
        caller.webRTC = WebRTCClient()
        caller.webRTC?.delegate = caller
        caller.disableAudio()
        incoming.confirm()
        let query = try XCTUnwrap(incoming.stanzaQueue.first as? XMPPIQ)
        incoming.stanzaQueue.removeAll()
        query.addAttribute(withName: "from", stringValue: owner + "/phone")
        var response: XMPPIQ?
        (outgoing.stream as? CapturingXMPPStream)?.onSendElement = { response = $0 as? XMPPIQ }
        XCTAssertTrue(outgoing.onConfirmRequest(query))
        let confirmation = try XCTUnwrap(response)
        confirmation.addAttribute(withName: "from", stringValue: incoming.jid)
        XCTAssertTrue(incoming.onConfirmResponse(confirmation))

        // Deliver the application's actual accept, SDP and trickled ICE stanzas.
        func forward(_ source: VoIPCall, to destination: VoIPCall, from: String) {
            source.stanzaQueue.removeAll { batch in
                for element in batch {
                    element.addAttribute(withName: "from", stringValue: from)
                    if let message = element as? XMPPMessage {
                        XCTAssertTrue(destination.onAccept(message))
                    } else if let iq = element as? XMPPIQ {
                        if VoIPCall.incomingIQRoute(for: iq) == .candidate, iq.stringValue?.contains(" typ relay ") != true {
                            continue
                        }
                        XCTAssertTrue(destination.xmppStream(destination.stream, didReceive: iq))
                    }
                }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while ProcessInfo.processInfo.systemUptime < deadline {
            forward(incoming, to: outgoing, from: owner + "/phone")
            forward(outgoing, to: incoming, from: "peer@example.invalid/device")
            if sending.phase == .connected && receiving.phase == .connected { break }
            if sending.phase == .ended || receiving.phase == .ended { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(completions, 1)
        XCTAssertTrue(receiving.localOfferSent)
        XCTAssertTrue(sending.remoteOfferReceived)
        XCTAssertTrue(receiving.remoteAnswerReceived)
        XCTAssertTrue(caller.webRTC?.localCandidates.contains { $0.sdp.contains(" typ relay ") } == true)
        XCTAssertTrue(callee.webRTC?.localCandidates.contains { $0.sdp.contains(" typ relay ") } == true)
        XCTAssertEqual(sending.phase, .connected)
        XCTAssertEqual(receiving.phase, .connected)
        XCTAssertNil(receiving.mediaSetupTimeoutTask)
        XCTAssertNil(sending.mediaSetupTimeoutTask)
    }

    private func makeCall(outgoing: Bool) -> VoIPCall {
        VoIPCall(owner: owner, fullJid: "peer@example.invalid/device", callId: "active-call",
                 callUUID: UUID(), outgoing: outgoing)
    }

    private func installCredentials(owner: String) throws -> String {
        let node = "push-ingress-\(UUID().uuidString)"
        nodes.append(node)
        try CredentialsManager.shared.storePushCredentials(node: node, jid: owner,
            host: "example.invalid", secret: Data(key).base64EncodedString(),
            service: "https://archive.example.invalid", jwt: "opaque-fixture", keyEncoding: .base64)
        return node
    }

    private func makePayload(node: String, xml: String, type: String = "data") throws -> [AnyHashable: Any] {
        let iv = Array(repeating: UInt8(7), count: 16)
        var plaintext = Array(xml.utf8)
        plaintext += Array(repeating: 0, count: 16 - plaintext.count % 16)
        let ciphertext = try AES(key: key, blockMode: CBC(iv: iv), padding: .noPadding).encrypt(plaintext)
        let encrypted = Data(iv + ciphertext).base64EncodedString()
        let body = "<encrypted xmlns='https://xabber.com/protocol/push' iv-length='16'>\(encrypted)</encrypted>"
            + "<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE'><value>https://xabber.com/protocol/push#info</value></field><field var='type'><value>\(type)</value></field></x>"
        return ["target_type": "node", "target": node, "body": body]
    }
}
