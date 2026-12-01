import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

/// Positive cases use the actual durable ACK store and transmitted SM tracker.
final class ClientSyncUnknownResolutionTests: XCTestCase {
    private let owner = "reader@example.test"
    private let peer = "peer@example.test"
    private let generation: UInt64 = 42
    private final class Cancel: AccountConnectionResilienceCancellable { func cancel() {} }
    private final class Scheduler: AccountConnectionResilienceScheduling {
        var now: TimeInterval { 1 }
        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> AccountConnectionResilienceCancellable { Cancel() }
    }
    private struct Fixture {
        let realm: Realm
        let page: ValidatedArchiveTransportPage
        let marker: DeferredDisplayedAcknowledgedMarker
        let candidate: MessageStorageItem
        let later: MessageStorageItem
        let chat: LastChatsStorageItem
    }

    private func fixture(configuration: Realm.Configuration? = nil) throws -> Fixture {
        let realm = try Realm(configuration: configuration ?? .init(inMemoryIdentifier: UUID().uuidString))
        let ids = try ["candidate", "target", "after", "later"].map { try XCTUnwrap(ArchiveCursor(rawValue: $0)) }
        let segment = try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ids,
            reachesArchiveStart: false, reachesLiveEdge: true, fingerprint: "session:42", isVerified: true))
        let rows = ids.map { cursor -> MessageStorageItem in
            let row = MessageStorageItem(); row.primary = "p-\(cursor.rawValue)"; row.owner = owner
            row.opponent = peer; row.conversationType = .regular; row.messageId = "m-\(cursor.rawValue)"
            row.mamArchiveId = cursor.rawValue; row.archivedId = "a-\(cursor.rawValue)"
            row.outgoing = false; row.isRead = true; return row
        }
        rows[0].liveUnreadIngressKind_ = "direct"; rows[0].liveUnreadMembershipUnknown = true
        rows[0].unreadCounterBucket = .unresolvedSnapshotOverlap
        rows[3].liveUnreadIngressKind_ = "direct"; rows[3].liveUnreadMembershipUnknown = true
        let chat = LastChatsStorageItem(); chat.jid = peer; chat.conversationType = .regular
        chat.setPrimary(withOwner: owner); chat.syncUnreadCount = 7; chat.unread = 7
        let stanza = MessageStanzaStorageItem()
        stanza.set(rows[1].messageId, for: owner,
            with: "<message from='\(peer)/phone' to='\(owner)' id='\(rows[1].messageId)' type='chat'><body>x</body></message>",
            at: Date(), primary: rows[1].primary)
        try realm.write {
            realm.add(rows); realm.add(chat); realm.add(stanza)
            XCTAssertTrue(DeferredDisplayedMarkerStore.prepareNormalMarker(primary: rows[1].primary,
                markerTargetID: rows[1].messageId, stanzaID: "marker-1", owner: owner, in: realm))
        }
        let tracker = AccountPrimaryStreamStanzaTracker(scheduler: Scheduler(), onAckTimeout: { _ in })
        _ = tracker.track(stanzaId: "marker-1", kind: .message, replayPolicy: .notReplayable)
        tracker.noteDidSend(id: "marker-1")
        let evidence = tracker.noteAckWithTransmissionEvidence(ids: ["marker-1"])
        var markers: [DeferredDisplayedAcknowledgedMarker] = []
        try realm.write { markers = DeferredDisplayedMarkerStore.acknowledgeTrackedMarkersAndCollect(evidence, owner: owner, in: realm) }
        let page = ValidatedArchiveTransportPage(chronologicalArchiveIDs: ids.map(\.rawValue),
            messagePrimaryIDs: rows.map(\.primary), segment: segment, adjacency: nil,
            isAuthoritativeEmpty: false, cheapPageCount: ids.count, deliveredResultCount: ids.count,
            intentionallyConsumedResultCount: 0, requestComplete: true)
        return Fixture(realm: realm, page: page, marker: try XCTUnwrap(markers.first),
                       candidate: rows[0], later: rows[3], chat: chat)
    }

    func testReadUnknownBeforeAckTargetResolvedWithoutChangingAggregate() throws {
        let f = try fixture()
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: generation, in: f.realm), 1)
        }
        XCTAssertFalse(f.candidate.liveUnreadMembershipUnknown)
        XCTAssertEqual(f.candidate.unreadCounterBucket, .none)
        XCTAssertTrue(f.later.liveUnreadMembershipUnknown, "Newer incoming must not be consumed")
        XCTAssertEqual(f.chat.syncUnreadCount, 7)
        XCTAssertEqual(f.chat.unread, 7)
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: generation, in: f.realm), 0)
        }
    }

    func testUnreadUnknownAndBeforeTargetAfterRemainUnresolved() throws {
        let f = try fixture()
        try f.realm.write { f.candidate.isRead = false }
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: generation, in: f.realm), 0)
        }
        XCTAssertTrue(f.candidate.liveUnreadMembershipUnknown)
        try f.realm.write { f.candidate.isRead = true }
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "candidate")!, generation: generation, in: f.realm), 0)
        }
        XCTAssertTrue(f.candidate.liveUnreadMembershipUnknown)
    }

    func testStaleGenerationOrReboundAckTargetCannotResolve() throws {
        let f = try fixture()
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: 43, in: f.realm), 0)
        }
        let target = try XCTUnwrap(f.realm.object(ofType: MessageStorageItem.self, forPrimaryKey: f.marker.primary))
        try f.realm.write { target.mamArchiveId = "rebound" }
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: generation, in: f.realm), 0)
        }
        XCTAssertTrue(f.candidate.liveUnreadMembershipUnknown)
    }

    func testDuplicateMAMIdentityCannotResolve() throws {
        let f = try fixture()
        let duplicate = MessageStorageItem(); duplicate.primary = "duplicate"; duplicate.owner = owner
        duplicate.opponent = peer; duplicate.conversationType = .regular; duplicate.mamArchiveId = "candidate"
        try f.realm.write { f.realm.add(duplicate) }
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: generation, in: f.realm), 0)
        }
        XCTAssertTrue(f.candidate.liveUnreadMembershipUnknown)
    }
    func testOtherAccountAndConversationNeverResolve() throws {
        let f = try fixture()
        let foreign = MessageStorageItem(); foreign.primary = "foreign"
        foreign.owner = "other@example.test"; foreign.opponent = peer
        foreign.conversationType = .regular; foreign.mamArchiveId = "candidate"
        foreign.isRead = true; foreign.liveUnreadIngressKind_ = "direct"
        foreign.liveUnreadMembershipUnknown = true
        let otherPeer = MessageStorageItem(); otherPeer.primary = "other-peer"
        otherPeer.owner = owner; otherPeer.opponent = "other@example.test"
        otherPeer.conversationType = .regular; otherPeer.mamArchiveId = "candidate"
        otherPeer.isRead = true; otherPeer.liveUnreadIngressKind_ = "direct"
        otherPeer.liveUnreadMembershipUnknown = true
        try f.realm.write { f.realm.add([foreign, otherPeer]) }
        try f.realm.write {
            XCTAssertEqual(SyncUnknownReadResolver.resolve(marker: f.marker, page: f.page,
                after: ArchiveCursor(rawValue: "after")!, generation: generation, in: f.realm), 1)
        }
        XCTAssertTrue(foreign.liveUnreadMembershipUnknown)
        XCTAssertTrue(otherPeer.liveUnreadMembershipUnknown)
    }

    func testBootstrapResponseCannotBeUsedAsPostAckSnapshot() throws {
        let f = try fixture()
        let tracker = ClientSyncDeferredReadFrontierRequests()
        let stream = XMPPStream(), foreign = XMPPStream()
        XCTAssertTrue(tracker.begin(id: "pre-ack", owner: owner, jid: peer, type: .regular,
                                    stream: stream, generation: generation))
        XCTAssertTrue(tracker.begin(id: "post-ack", owner: owner, jid: peer, type: .regular,
                                    stream: stream, generation: generation,
                                    acknowledgedMarker: f.marker, verifiedPage: f.page))
        func response(_ id: String) throws -> XMPPIQ {
            let xml = "<iq type='result' id='\(id)' from='\(owner)'/>"
            return XMPPIQ(from: try XCTUnwrap(DDXMLDocument(xmlString: xml, options: 0).rootElement()))
        }
        let bootstrap = try XCTUnwrap(tracker.consume(try response("pre-ack"), stream: stream, generation: generation))
        XCTAssertNil(bootstrap.acknowledgedMarker)
        XCTAssertNil(tracker.consume(try response("post-ack"), stream: foreign, generation: generation))
        XCTAssertNil(tracker.consume(try response("post-ack"), stream: stream, generation: generation + 1))
        let fresh = try XCTUnwrap(tracker.consume(try response("post-ack"), stream: stream, generation: generation))
        XCTAssertEqual(fresh.acknowledgedMarker?.primary, f.marker.primary)
        XCTAssertNotNil(fresh.verifiedPage)
        XCTAssertNil(tracker.consume(try response("post-ack"), stream: stream, generation: generation))
    }

    func testFreshCorrelatedIQResolvesReadUnknownAndKeepsAggregate() throws {
        try exerciseCorrelatedResponse(after: "after", expectedResolved: true)
    }

    func testCorrelatedIQBeforeTargetSchedulesRetryWithoutResolving() throws {
        try exerciseCorrelatedResponse(after: "candidate", expectedResolved: false)
    }

    private func exerciseCorrelatedResponse(after: String, expectedResolved: Bool) throws {
        let previous = Realm.Configuration.defaultConfiguration
        let config = Realm.Configuration(inMemoryIdentifier: "correlated-read-\(UUID().uuidString)")
        Realm.Configuration.defaultConfiguration = config
        defer {
            AccountManager.shared.users.removeAll()
            Realm.Configuration.defaultConfiguration = previous
        }
        let f = try fixture(configuration: config)
        let afterRow = try XCTUnwrap(f.realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "p-\(after)"))
        let wireStanza = MessageStanzaStorageItem()
        wireStanza.set(afterRow.messageId, for: owner,
            with: "<message from='\(peer)' to='\(owner)' id='\(afterRow.messageId)'><stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='\(afterRow.archivedId)'/></message>",
            at: Date(), primary: afterRow.primary)
        try f.realm.write { f.realm.add(wireStanza, update: .modified); f.later.isRead = false }
        let account = Account(jid: owner, queue: DispatchQueue(label: "correlated-read"))
        let stream = SyncUnknownReadCaptureStream(); account.xmppStream = stream
        AccountManager.shared.users.removeAll(); AccountManager.shared.users.append(account)
        account.noteAuthenticatedArchiveIngressStream(stream)
        let activeGeneration = try XCTUnwrap(account.archiveEngineConnectionGeneration(for: stream))
        account.syncManager.isAvailable = true
        let ids = f.page.segment!.orderedArchiveIDs
        let segment = try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ids,
            reachesArchiveStart: false, reachesLiveEdge: true,
            fingerprint: "session:\(activeGeneration)", isVerified: true))
        let page = ValidatedArchiveTransportPage(chronologicalArchiveIDs: ids.map(\.rawValue),
            messagePrimaryIDs: f.page.messagePrimaryIDs, segment: segment, adjacency: nil,
            isAuthoritativeEmpty: false, cheapPageCount: ids.count, deliveredResultCount: ids.count,
            intentionallyConsumedResultCount: 0, requestComplete: true)
        var wakeCount = 0
        account.syncManager.didCommitUnknownReadResolution = {
            XCTAssertFalse(f.realm.isInWriteTransaction, "Wake must happen after the write commits")
            f.realm.refresh()
            XCTAssertFalse(f.candidate.liveUnreadMembershipUnknown)
            wakeCount += 1
        }
        var outcome: SyncUnknownRetryScheduler.Outcome?
        XCTAssertTrue(account.syncManager.requestDeferredReadFrontier(jid: peer, conversationType: .regular,
            generation: activeGeneration, acknowledgedMarker: f.marker, verifiedPage: page,
            completion: { outcome = $0 }))
        let id = try XCTUnwrap(stream.lastIQID)
        let xml = "<iq type='result' id='\(id)' from='\(owner)'><query xmlns='https://xabber.com/protocol/synchronization'><conversation jid='\(peer)' type='\(ClientSynchronizationManager.ConversationType.regular.rawValue)' status='active'><metadata node='https://xabber.com/protocol/synchronization'><unread count='7' after='\(afterRow.archivedId)'/></metadata></conversation></query></iq>"
        let response = XMPPIQ(from: try XCTUnwrap(DDXMLDocument(xmlString: xml, options: 0).rootElement()))
        XCTAssertFalse(account.syncManager.read(withIQ: response, sourceStream: SyncUnknownReadCaptureStream()))
        XCTAssertNil(outcome)
        XCTAssertTrue(account.syncManager.read(withIQ: response, sourceStream: stream))
        f.realm.refresh()
        XCTAssertEqual(f.candidate.liveUnreadMembershipUnknown, !expectedResolved)
        XCTAssertEqual(wakeCount, expectedResolved ? 1 : 0)
        switch outcome {
        case .resolved?: XCTAssertTrue(expectedResolved)
        case .retry?: XCTAssertFalse(expectedResolved)
        case nil: XCTFail("A correlated response must finish its retry attempt")
        }
        XCTAssertEqual(f.chat.syncUnreadCount, 7)
        XCTAssertEqual(f.chat.unread, 7)
    }

}

private final class SyncUnknownReadCaptureStream: XMPPStream {
    override var isAuthenticated: Bool { true }
    override var isConnected: Bool { true }
    private(set) var lastIQID: String?
    override func send(_ element: DDXMLElement) { if element.name == "iq" { lastIQID = element.attributeStringValue(forName: "id") } }
}
