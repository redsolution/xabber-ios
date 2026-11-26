import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

/// Integration proof for the normal marker's actual send path, not a direct
/// invocation of the durable intent store alone.
final class NormalDisplayedWireAcceptanceTests: XCTestCase {
    private var oldConfig: Realm.Configuration!
    private let owner = "normal-wire@example.test"
    private let peer = "peer@example.test"

    override func setUp() {
        super.setUp()
        oldConfig = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "normal-wire-\(UUID())")
        AccountManager.shared.users.removeAll()
    }

    override func tearDown() {
        AccountManager.shared.users.removeAll()
        Realm.Configuration.defaultConfiguration = oldConfig
        oldConfig = nil
        super.tearDown()
    }

    func testNormalDisplayedPersistsAttemptThenSendsWithoutWaitingForAck() throws {
        let (account, stream, row) = try fixture()
        account.chatMarkers.displayed(stream, message: row.primary)

        let marker = try XCTUnwrap(stream.messages.first)
        XCTAssertFalse(row.normalDisplayedStanzaID.isEmpty, "The durable binding must be prepared before send")
        XCTAssertEqual(marker.elementID, row.normalDisplayedStanzaID)
        XCTAssertFalse(row.displayedMarkerAcked, "Local submission is not a server ACK")
        account.notePrimaryStreamStanzaDidSend(marker, fromPrimaryStream: true)
        account.xmppStreamManagement(account.sm, didReceiveAckForStanzaIds: [try XCTUnwrap(marker.elementID)])
        row.realm?.refresh()
        XCTAssertTrue(row.displayedMarkerAcked)
    }

    func testUnreadySMDoesNotSendAndKeepsDurableNormalAttemptForRetry() throws {
        let (account, stream, row) = try fixture(ready: false)
        account.chatMarkers.displayed(stream, message: row.primary)
        XCTAssertTrue(stream.messages.isEmpty)
        XCTAssertFalse(row.normalDisplayedStanzaID.isEmpty, "A temporary unavailable stream must not lose intent")
        XCTAssertFalse(row.displayedMarkerAcked)
    }

    func testNormalAttemptRetriesAfterReadyAndOldAckCannotConfirmReplacement() throws {
        let (account, stream, row) = try fixture(ready: false)
        account.chatMarkers.displayed(stream, message: row.primary)
        let oldID = row.normalDisplayedStanzaID
        XCTAssertFalse(oldID.isEmpty)
        let sent = expectation(description: "pending normal marker retries after ready")
        stream.onSend = { sent.fulfill() }
        account.sendReadiness.markStreamManagementEnabled()
        DeferredDisplayedMarkerCoordinator.shared.kickPending(owner: owner)
        wait(for: [sent], timeout: 3)
        row.realm?.refresh()
        let marker = try XCTUnwrap(stream.messages.last)
        let newID = try XCTUnwrap(marker.elementID)
        XCTAssertNotEqual(newID, oldID)
        account.xmppStreamManagement(account.sm, didReceiveAckForStanzaIds: [oldID])
        row.realm?.refresh()
        XCTAssertFalse(row.displayedMarkerAcked)
        account.notePrimaryStreamStanzaDidSend(marker, fromPrimaryStream: true)
        account.xmppStreamManagement(account.sm, didReceiveAckForStanzaIds: [newID])
        row.realm?.refresh()
        XCTAssertTrue(row.displayedMarkerAcked)
    }

    func testUnprovenMappingDoesNotCreateFrontier() throws {
        let (account, stream, row) = try fixture()
        try XCTUnwrap(row.realm).write { row.mamArchiveId = "" }
        account.chatMarkers.displayed(stream, message: row.primary)
        XCTAssertEqual(stream.messages.count, 1, "An unproven frontier must not suppress the ordinary receipt")
        XCTAssertTrue(row.normalDisplayedStanzaID.isEmpty)
        XCTAssertFalse(row.displayedMarkerAcked)
    }

    private func fixture(ready: Bool = true) throws -> (Account, NormalDisplayedCaptureStream, MessageStorageItem) {
        let realm = try WRealm.safe()
        let row = MessageStorageItem(); row.owner = owner; row.opponent = peer
        row.conversationType = .regular; row.messageId = "wire-id"; row.mamArchiveId = "mam-id"
        row.updatePrimary(); row.isRead = true
        let stanza = MessageStanzaStorageItem()
        stanza.set(row.messageId, for: owner,
            with: "<message from='\(peer)/phone' to='\(owner)' id='wire-id' type='chat'><body>x</body></message>",
            at: Date(), primary: row.primary)
        try realm.write { realm.add(row); realm.add(stanza) }
        let account = Account(jid: owner, queue: DispatchQueue(label: "normal-wire-account"))
        let stream = NormalDisplayedCaptureStream(); account.xmppStream = stream
        account.chatMarkers = ChatMarkersManager(withOwner: owner, withoutAfterburnTimer: true)
        AccountManager.shared.users.append(account)
        account.noteAuthenticatedArchiveIngressStream(stream)
        if ready { account.sendReadiness.markStreamManagementEnabled() }
        return (account, stream, row)
    }
}

private final class NormalDisplayedCaptureStream: XMPPStream {
    override var isAuthenticated: Bool { true }
    override var isConnected: Bool { true }
    private let lock = NSLock()
    private var captured: [XMPPMessage] = []
    var onSend: (() -> Void)?
    var messages: [XMPPMessage] { lock.lock(); defer { lock.unlock() }; return captured }
    override func send(_ element: DDXMLElement) {
        guard let message = element as? XMPPMessage else { return }
        lock.lock(); captured.append(message); let callback = onSend; lock.unlock()
        callback?()
    }
}
