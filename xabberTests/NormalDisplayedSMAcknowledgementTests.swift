import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

/// An ACK witness is usable as a displayed frontier only after the exact
/// tracked stanza was transmitted on the primary stream.
final class NormalDisplayedSMAcknowledgementTests: XCTestCase {
    private var previousRealmConfiguration: Realm.Configuration!

    override func setUp() {
        super.setUp()
        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "NormalDisplayedSMAck-\(UUID().uuidString)"
        )
    }

    override func tearDown() {
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        previousRealmConfiguration = nil
        super.tearDown()
    }

    private final class Cancellation: AccountConnectionResilienceCancellable {
        func cancel() {}
    }

    private final class AuthenticatedStream: XMPPStream {
        override var isAuthenticated: Bool { true }
        override var isConnected: Bool { true }
    }

    private final class Scheduler: AccountConnectionResilienceScheduling {
        var now: TimeInterval = 1
        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> AccountConnectionResilienceCancellable {
            Cancellation()
        }
    }

    private func tracker() -> AccountPrimaryStreamStanzaTracker {
        AccountPrimaryStreamStanzaTracker(scheduler: Scheduler(), onAckTimeout: { _ in })
    }

    func testTrackedButNotTransmittedCannotBecomeAcknowledgedEvidence() {
        let tracker = tracker()
        _ = tracker.track(stanzaId: "queued-marker", kind: .message, replayPolicy: .notReplayable)

        XCTAssertTrue(tracker.noteAckWithTransmissionEvidence(ids: ["queued-marker"]).isEmpty)
    }

    func testOnlyExactTransmittedAcknowledgementCreatesOneWitness() {
        let tracker = tracker()
        _ = tracker.track(stanzaId: "marker-one", kind: .message, replayPolicy: .notReplayable)
        _ = tracker.track(stanzaId: "marker-two", kind: .message, replayPolicy: .notReplayable)
        tracker.noteDidSend(id: "marker-one")

        XCTAssertTrue(tracker.noteAckWithTransmissionEvidence(ids: ["unknown"]).isEmpty)
        let evidence = tracker.noteAckWithTransmissionEvidence(ids: ["marker-one", "marker-one", "marker-two"])
        XCTAssertEqual(evidence.map { $0.stanza.stanzaId }, ["marker-one"])
        XCTAssertTrue(tracker.noteAckWithTransmissionEvidence(ids: ["marker-one"]).isEmpty,
                      "A repeated ACK cannot produce another frontier witness")
    }

    func testResumeOnlyAcknowledgesActuallyTransmittedTrackedStanzas() {
        let tracker = tracker()
        _ = tracker.track(stanzaId: "transmitted", kind: .message, replayPolicy: .notReplayable)
        _ = tracker.track(stanzaId: "not-transmitted", kind: .message, replayPolicy: .notReplayable)
        tracker.noteDidSend(id: "transmitted")
        tracker.noteStreamDidDisconnect(canResume: true)

        let evidence = tracker.noteResumeSucceededWithTransmissionEvidence(ackedIds: ["not-transmitted", "transmitted"])
        XCTAssertEqual(evidence.map { $0.stanza.stanzaId }, ["transmitted"])
    }

    func testFailedResumeDoesNotProduceProofFromOldSession() {
        let tracker = tracker()
        _ = tracker.track(stanzaId: "old-marker", kind: .message, replayPolicy: .notReplayable)
        tracker.noteDidSend(id: "old-marker")
        tracker.noteStreamDidDisconnect(canResume: false)

        XCTAssertTrue(tracker.noteResumeSucceededWithTransmissionEvidence(ackedIds: ["old-marker"]).isEmpty)
    }

    func testForeignStreamDidSendCannotAuthorizePrimaryAck() {
        let account = Account(jid: "marker-foreign-\(UUID().uuidString)@example.test",
                              queue: DispatchQueue(label: "marker-foreign-stream"))
        let tracker = account.primaryStreamStanzaTracker
        _ = tracker.track(stanzaId: "foreign-only", kind: .message, replayPolicy: .notReplayable)
        let stanza = XMPPMessage(messageType: .chat, to: XMPPJID(string: "peer@example.test"), elementID: "foreign-only")
        account.notePrimaryStreamStanzaDidSend(stanza, fromPrimaryStream: false)

        XCTAssertTrue(tracker.noteAckWithTransmissionEvidence(ids: ["foreign-only"]).isEmpty)
    }
    func testForeignManagementAckDoesNotConsumePrimaryTransmission() {
        let account = Account(jid: "marker-foreign-sm-\(UUID().uuidString)@example.test",
                              queue: DispatchQueue(label: "marker-foreign-sm"))
        let tracker = account.primaryStreamStanzaTracker
        _ = tracker.track(stanzaId: "primary-message", kind: .message, replayPolicy: .notReplayable)
        tracker.noteDidSend(id: "primary-message")
        let other = XMPPStreamManagement(storage: XMPPStreamManagementMemoryStorage(),
                                         dispatchQueue: DispatchQueue(label: "foreign-sm"))
        account.xmppStreamManagement(other, didReceiveAckForStanzaIds: ["primary-message"])

        let evidence = tracker.noteAckWithTransmissionEvidence(ids: ["primary-message"])
        XCTAssertEqual(evidence.map { $0.stanza.stanzaId }, ["primary-message"],
                       "A stale or auxiliary SM object must not consume active primary tracking")
    }

    func testDisplayedWithoutReadyStreamIsNeitherSentNorQueued() {
        let account = Account(jid: "marker-not-ready@example.test",
                              queue: DispatchQueue(label: "marker-not-ready"))
        account.xmppStream = AuthenticatedStream()
        AccountManager.shared.users.append(account)
        defer { AccountManager.shared.users.removeAll() }
        account.syncManager.isAvailable = true
        account.syncManager.prepareForAuthenticatedStream(didResume: false)
        account.sendReadiness.markStreamManagementEnabled()
        let message = XMPPMessage(messageType: .chat, to: XMPPJID(string: "peer@example.test"),
                                  elementID: "no-queue-marker")
        let displayed = DDXMLElement(name: "displayed", xmlns: "urn:xmpp:chat-markers:0")
        displayed.addAttribute(withName: "id", stringValue: "target")
        message.addChild(displayed)

        XCTAssertNil(account.sendPrimaryDisplayedWithoutQueue(message))
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0)
        XCTAssertFalse(account.preparePrimaryStreamStanzaForSend(message, finalDelegate: true,
                                                                 allowStartupDeferral: false))
        XCTAssertEqual(account.startupQueuedStanzaCountForTests, 0,
                       "The final delegate must reject without requeueing the marker")
    }

    func testPrimaryTransmittedAckPersistsOnlyMatchingNormalMarker() throws {
        let owner = "primary-ack@example.test"
        let account = Account(jid: owner, queue: DispatchQueue(label: "primary-ack"))
        AccountManager.shared.users.removeAll()
        AccountManager.shared.users.append(account)
        defer { AccountManager.shared.users.removeAll() }
        let (realm, row) = try pendingNormalMarker(owner: owner, stanzaID: "ack-marker")
        _ = account.primaryStreamStanzaTracker.track(stanzaId: "ack-marker", kind: .message, replayPolicy: .notReplayable)
        account.primaryStreamStanzaTracker.noteDidSend(id: "ack-marker")

        account.xmppStreamManagement(account.sm, didReceiveAckForStanzaIds: ["wrong-marker"])
        XCTAssertFalse(row.displayedMarkerAcked)
        account.xmppStreamManagement(account.sm, didReceiveAckForStanzaIds: ["ack-marker"])
        realm.refresh()
        XCTAssertTrue(row.displayedMarkerAcked)
        XCTAssertTrue(row.normalDisplayedStanzaID.isEmpty)
    }

    func testReplacedAccountCannotPersistOldAccountAck() throws {
        let owner = "replaced-ack@example.test"
        let oldAccount = Account(jid: owner, queue: DispatchQueue(label: "old-ack"))
        let currentAccount = Account(jid: owner, queue: DispatchQueue(label: "current-ack"))
        AccountManager.shared.users.removeAll()
        AccountManager.shared.users.append(currentAccount)
        defer { AccountManager.shared.users.removeAll() }
        let (realm, row) = try pendingNormalMarker(owner: owner, stanzaID: "stale-marker")
        _ = oldAccount.primaryStreamStanzaTracker.track(stanzaId: "stale-marker", kind: .message, replayPolicy: .notReplayable)
        oldAccount.primaryStreamStanzaTracker.noteDidSend(id: "stale-marker")

        oldAccount.xmppStreamManagement(oldAccount.sm, didReceiveAckForStanzaIds: ["stale-marker"])
        realm.refresh()
        XCTAssertFalse(row.displayedMarkerAcked)
        XCTAssertEqual(row.normalDisplayedStanzaID, "stale-marker")
    }

    private func pendingNormalMarker(owner: String, stanzaID: String) throws -> (Realm, MessageStorageItem) {
        let realm = try WRealm.safe()
        let row = MessageStorageItem()
        row.owner = owner
        row.opponent = "peer@example.test"
        row.conversationType = .regular
        row.messageId = "wire-id"
        row.mamArchiveId = "mam-id"
        row.updatePrimary()
        let stanza = MessageStanzaStorageItem()
        stanza.set(row.messageId, for: owner,
            with: "<message from='peer@example.test/mobile' to='\(owner)' id='wire-id' type='chat'><body>x</body></message>",
            at: Date(), primary: row.primary)
        try realm.write {
            realm.add(row)
            realm.add(stanza)
            XCTAssertTrue(DeferredDisplayedMarkerStore.prepareNormalMarker(primary: row.primary,
                markerTargetID: "wire-id", stanzaID: stanzaID, owner: owner, in: realm))
        }
        return (realm, row)
    }
}
