import XCTest
import RealmSwift
@testable import xabber

final class DeferredDisplayedMarkerTests: XCTestCase {
    private let owner = "reader@example.test"
    private let peer = "sender@example.test"

    func testVisibleReadIntentIsAtomicScopedAndSurvivesRealmReopen() throws {
        let config = makeRealmMigrationConfiguration(
            scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "DeferredDisplayedMarkerTests-\(UUID().uuidString)"
        )
        let realm = try Realm(configuration: config)
        let message = MessageStorageItem()
        message.owner = owner
        message.opponent = peer
        message.conversationType = .regular
        message.messageId = "origin-a"
        message.updatePrimary()
        message.outgoing = false
        message.isRead = false
        try realm.write { realm.add(message) }

        realm.beginWrite()
        message.isRead = true
        XCTAssertTrue(DeferredDisplayedMarkerStore.enqueueVisibleRead(message, in: realm))
        realm.cancelWrite()
        XCTAssertFalse(message.isRead)
        XCTAssertTrue(DeferredDisplayedMarkerStore.pendingPrimaries(owner: owner, jid: peer,
            conversationType: .regular, in: realm).isEmpty)

        try realm.write {
            message.isRead = true
            XCTAssertTrue(DeferredDisplayedMarkerStore.enqueueVisibleRead(message, in: realm))
        }
        let reopened = try Realm(configuration: config)
        XCTAssertEqual(DeferredDisplayedMarkerStore.pendingPrimaries(owner: owner, jid: peer,
            conversationType: .regular, in: reopened), [message.primary])
        XCTAssertTrue(DeferredDisplayedMarkerStore.pendingPrimaries(owner: "other@example.test", jid: peer,
            conversationType: .regular, in: reopened).isEmpty)
        XCTAssertTrue(DeferredDisplayedMarkerStore.pendingPrimaries(owner: owner, jid: "other@example.test",
            conversationType: .regular, in: reopened).isEmpty)
        XCTAssertTrue(DeferredDisplayedMarkerStore.pendingPrimaries(owner: owner, jid: peer,
            conversationType: .omemo, in: reopened).isEmpty)
    }

    func testOnlyAttemptedMatchingOwnerAndStanzaAcknowledgementClearsIntent() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "DeferredDisplayedMarkerAck-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        let row = MessageStorageItem()
        row.owner = owner
        row.opponent = peer
        row.conversationType = .regular
        row.messageId = "origin-ack"
        row.mamArchiveId = "mam-ack"
        row.updatePrimary()
        row.isRead = true
        row.liveUnreadMembershipUnknown = true
        row.liveUnreadIngressKind_ = "direct"
        let stored = MessageStanzaStorageItem()
        stored.set(row.messageId, for: owner,
            with: "<message from='sender@example.test/mobile' to='reader@example.test' id='origin-ack' type='chat'><body>x</body></message>",
            at: Date(), primary: row.primary)
        try realm.write {
            realm.add(row)
            realm.add(stored)
            XCTAssertTrue(DeferredDisplayedMarkerStore.enqueueVisibleRead(row, in: realm))
        }
        let stanzaID = row.deferredDisplayedStanzaID
        XCTAssertFalse(stanzaID.isEmpty)
        let evidence = acknowledgedTransmission(stanzaID)
        let wrongEvidence = acknowledgedTransmission("wrong-stanza")
        try realm.write {
            XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(
                evidence, owner: owner, in: realm), 0, "an unsent intent has no ACK authority")
            XCTAssertTrue(row.pendingDeferredDisplayed)
            XCTAssertTrue(DeferredDisplayedMarkerStore.markAttempting(row, connectionGeneration: 42, in: realm))
            XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(
                evidence, owner: "other@example.test", in: realm), 0)
            XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(
                wrongEvidence, owner: owner, in: realm), 0)
            XCTAssertTrue(row.pendingDeferredDisplayed)
            XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(
                evidence, owner: owner, in: realm), 1)
            XCTAssertFalse(row.pendingDeferredDisplayed)
            XCTAssertTrue(row.displayedMarkerAcked)
        }
        XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgedMarkersNeedingResolution(
            owner: owner, in: realm).map(\.primary), [row.primary])
        let earlier = MessageStorageItem()
        earlier.primary = "earlier-unknown"
        earlier.owner = owner
        earlier.opponent = peer
        earlier.conversationType = .regular
        earlier.isRead = true
        earlier.liveUnreadMembershipUnknown = true
        try realm.write { row.liveUnreadMembershipUnknown = false; realm.add(earlier) }
        XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgedMarkersNeedingResolution(
            owner: owner, in: realm).map(\.primary), [row.primary],
            "An ACKed later target can resolve a different earlier row")
        try realm.write { row.mamArchiveId = "rebound-after-ack" }
        XCTAssertTrue(DeferredDisplayedMarkerStore.acknowledgedMarkersNeedingResolution(
            owner: owner, in: realm).isEmpty)
    }

    func testRecentAcknowledgedTargetIsNotStarvedByHundredOlderMarkers() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "DeferredScannerStarvation-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        var latestPrimary = ""
        for i in 0...100 {
            let row = MessageStorageItem()
            row.owner = owner
            row.opponent = peer
            row.conversationType = .regular
            row.messageId = "wire-\(i)"
            row.mamArchiveId = "mam-\(i)"
            row.date = Date(timeIntervalSince1970: Double(i + 1))
            row.updatePrimary()
            row.isRead = true
            let stored = MessageStanzaStorageItem()
            stored.set(row.messageId, for: owner,
                with: "<message from='sender@example.test/mobile' to='reader@example.test' id='wire-\(i)' type='chat'><body>x</body></message>",
                at: row.date, primary: row.primary)
            try realm.write {
                realm.add(row)
                realm.add(stored)
                XCTAssertTrue(DeferredDisplayedMarkerStore.enqueueVisibleRead(row, in: realm))
                XCTAssertTrue(DeferredDisplayedMarkerStore.markAttempting(row, connectionGeneration: 42, in: realm))
            }
            let evidence = acknowledgedTransmission(row.deferredDisplayedStanzaID)
            try realm.write {
                XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(evidence, owner: owner, in: realm), 1)
            }
            if i == 100 { latestPrimary = row.primary }
        }
        let unresolved = MessageStorageItem()
        unresolved.primary = "later-unresolved"
        unresolved.owner = owner
        unresolved.opponent = peer
        unresolved.conversationType = .regular
        unresolved.isRead = true
        unresolved.liveUnreadMembershipUnknown = true
        try realm.write { realm.add(unresolved) }
        let found = DeferredDisplayedMarkerStore.acknowledgedMarkersNeedingResolution(owner: owner, in: realm)
        XCTAssertEqual(found.count, 100)
        XCTAssertTrue(found.contains { $0.primary == latestPrimary },
            "The newest candidate must be considered even after 100 older ACKed markers")
    }

    func testNormalMarkerFrontierRequiresScopedOriginalTargetAndAcknowledgement() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "NormalDisplayedFrontier-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        let row = MessageStorageItem()
        row.owner = owner
        row.opponent = peer
        row.conversationType = .regular
        row.messageId = "wire-id"
        row.mamArchiveId = "mam-original"
        row.updatePrimary()
        let stanza = MessageStanzaStorageItem()
        stanza.set(row.messageId, for: owner,
            with: "<message from='sender@example.test/mobile' to='reader@example.test' id='wire-id' type='chat'><body>x</body></message>",
            at: Date(), primary: row.primary)
        try realm.write { realm.add(row); realm.add(stanza) }
        let evidence = acknowledgedTransmission("s1")
        var witnesses: [DeferredDisplayedAcknowledgedMarker] = []
        try realm.write {
            XCTAssertFalse(DeferredDisplayedMarkerStore.prepareNormalMarker(primary: row.primary,
                markerTargetID: "different-id", stanzaID: "s1", owner: owner, in: realm))
            XCTAssertFalse(DeferredDisplayedMarkerStore.prepareNormalMarker(primary: row.primary,
                markerTargetID: "wire-id", stanzaID: "s1", owner: "other@example.test", in: realm))
            XCTAssertTrue(DeferredDisplayedMarkerStore.prepareNormalMarker(primary: row.primary,
                markerTargetID: "wire-id", stanzaID: "s1", owner: owner, in: realm))
            XCTAssertFalse(row.displayedMarkerAcked)
            XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(
                evidence, owner: "other@example.test", in: realm), 0)
            XCTAssertFalse(row.displayedMarkerAcked)
            witnesses = DeferredDisplayedMarkerStore.acknowledgeTrackedMarkersAndCollect(
                evidence, owner: owner, in: realm)
            XCTAssertEqual(witnesses.count, 1)
            XCTAssertTrue(row.displayedMarkerAcked)
        }
        let witness = try XCTUnwrap(witnesses.first)
        XCTAssertTrue(DeferredDisplayedMarkerStore.matchesAcknowledgedMarker(witness, in: realm))
        try realm.write { row.liveUnreadMembershipUnknown = true; row.isRead = true }
        XCTAssertTrue(DeferredDisplayedMarkerStore.acknowledgedMarkersNeedingResolution(owner: owner, in: realm).isEmpty,
            "A normal marker ACK does not prove this row was visibly read")
        try realm.write { row.mamArchiveId = "mam-rebound" }
        XCTAssertFalse(DeferredDisplayedMarkerStore.matchesAcknowledgedMarker(witness, in: realm))
        let reopened = try Realm(configuration: config)
        XCTAssertTrue(try XCTUnwrap(reopened.object(ofType: MessageStorageItem.self,
            forPrimaryKey: row.primary)).displayedMarkerAcked)
    }

    func testNormalMarkerAcknowledgementCannotTransferToReboundArchiveRow() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "NormalDisplayedRebind-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        let row = MessageStorageItem()
        row.owner = owner
        row.opponent = peer
        row.conversationType = .regular
        row.messageId = "wire-id"
        row.mamArchiveId = "mam-before"
        row.updatePrimary()
        let stanza = MessageStanzaStorageItem()
        stanza.set(row.messageId, for: owner,
            with: "<message from='sender@example.test/mobile' to='reader@example.test' id='wire-id' type='chat'><body>x</body></message>",
            at: Date(), primary: row.primary)
        try realm.write {
            realm.add(row)
            realm.add(stanza)
            XCTAssertTrue(DeferredDisplayedMarkerStore.prepareNormalMarker(primary: row.primary,
                markerTargetID: "wire-id", stanzaID: "s-rebind", owner: owner, in: realm))
            row.mamArchiveId = "mam-after"
        }
        let evidence = acknowledgedTransmission("s-rebind")
        try realm.write {
            XCTAssertEqual(DeferredDisplayedMarkerStore.acknowledgeTrackedMarkers(
                evidence, owner: owner, in: realm), 0)
            XCTAssertFalse(row.displayedMarkerAcked)
        }
    }

    func testArchiveStartCanBootstrapOnlyWithCompleteVisibleEvidence() throws {
        let ids = try ["z", "a", "0"].map(cursor)
        let segment = try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ids,
            reachesArchiveStart: true, reachesLiveEdge: true, fingerprint: "session:42", isVerified: true))
        let complete: [ArchiveCursor: DeferredDisplayedMarkerRowEvidence] = [
            ids[0]: .incomingRead, ids[1]: .outgoing, ids[2]: .incomingRead
        ]
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: nil, target: ids[2], rows: complete), .send)
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: nil, target: ids[2],
            rows: [ids[1]: .outgoing, ids[2]: .incomingRead]), .wait)
        var unread = complete
        unread[ids[0]] = .incomingUnread
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: nil, target: ids[2], rows: unread), .wait)
    }

    func testRegularMarkerGateBlocksOnlyUnknownIncomingInExactConversation() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "DisplayedGate-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        let row = MessageStorageItem()
        row.primary = "unknown-row"
        row.owner = owner
        row.opponent = peer
        row.conversationType = .regular
        row.liveUnreadMembershipUnknown = true
        try realm.write { realm.add(row) }
        XCTAssertFalse(DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: owner, jid: peer,
            conversationType: .regular, in: realm))
        XCTAssertTrue(DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: owner, jid: "else@example.test",
            conversationType: .regular, in: realm))
        XCTAssertTrue(DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: "else@example.test", jid: peer,
            conversationType: .regular, in: realm))
        XCTAssertTrue(DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: owner, jid: peer,
            conversationType: .omemo, in: realm))
        try realm.write { row.liveUnreadMembershipUnknown = false }
        XCTAssertTrue(DeferredDisplayedMarkerStore.allowsNormalDisplayed(owner: owner, jid: peer,
            conversationType: .regular, in: realm))
    }

    func testSyncFrontierIsConsumedOnlyForMatchingScopeGenerationAndCursor() throws {
        let coordinator = DeferredDisplayedMarkerCoordinator.shared
        let peer = "one-shot-\(UUID().uuidString)@example.test"
        let cursor = try cursor("opaque-frontier")
        coordinator.noteProvenXabberReadFrontier(owner: owner, jid: peer,
            conversationType: .regular, generation: 42, cursor: cursor)
        XCTAssertFalse(coordinator.consumeProvenXabberReadFrontier(owner: owner, jid: peer,
            conversationType: .regular, generation: 41, expected: cursor))
        XCTAssertFalse(coordinator.consumeProvenXabberReadFrontier(owner: owner, jid: peer,
            conversationType: .regular, generation: 42, expected: try self.cursor("different")))
        XCTAssertTrue(coordinator.consumeProvenXabberReadFrontier(owner: owner, jid: peer,
            conversationType: .regular, generation: 42, expected: cursor))
        XCTAssertFalse(coordinator.consumeProvenXabberReadFrontier(owner: owner, jid: peer,
            conversationType: .regular, generation: 42, expected: cursor))
    }

    func testBackgroundPlannerRejectsUnmatchedCursorAndTimestampDerivedRead() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "DeferredPageProof-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        let key = ArchiveConversationKey(owner: owner, jid: peer, conversationType: .regular)
        let ids = try ["first", "middle", "last"].map(cursor)
        let segment = try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ids,
            reachesArchiveStart: false, reachesLiveEdge: true, fingerprint: "session:42", isVerified: true))
        let page = ValidatedArchiveTransportPage(chronologicalArchiveIDs: ids.map(\.rawValue),
            messagePrimaryIDs: ["p1", "p2", "p3"], segment: segment, adjacency: nil,
            isAuthoritativeEmpty: false, cheapPageCount: 3, deliveredResultCount: 3,
            intentionallyConsumedResultCount: 0, requestComplete: true)
        let rows = ["p1", "p2", "p3"].enumerated().map { index, primary in
            let row = MessageStorageItem()
            row.primary = primary
            row.owner = owner
            row.opponent = peer
            row.conversationType = .regular
            row.messageId = "wire-\(index)"
            row.mamArchiveId = ids[index].rawValue
            row.isRead = true
            return row
        }
        rows[1].outgoing = true
        rows[2].pendingDeferredDisplayed = true
        rows[2].deferredDisplayedStanzaID = "deferred-displayed-test"
        let stanza = MessageStanzaStorageItem()
        stanza.set(rows[2].messageId, for: owner,
            with: "<message from='sender@example.test/mobile' to='reader@example.test' id='wire-2' type='chat'><body>x</body><stanza-id xmlns='urn:xmpp:sid:0' by='reader@example.test' id='last'/></message>",
            at: Date(), primary: rows[2].primary)
        try realm.write { realm.add(rows); realm.add(stanza) }
        XCTAssertEqual(DeferredDisplayedMarkerStore.planBackgroundPage(page, conversation: key,
            generation: 42, targetPrimary: "p3", frontier: ids[0], in: realm), .send)
        try realm.write { XCTAssertTrue(DeferredDisplayedMarkerStore.markAttempting(rows[2], connectionGeneration: 42, in: realm)) }
        let marker = try XCTUnwrap(DeferredDisplayedMarkerStore.makeDeferredMarker(rows[2], in: realm))
        let coordinator = DeferredDisplayedMarkerCoordinator.shared
        coordinator.installPermitForTests(id: "deferred-displayed-test", conversation: key,
            generation: 42, page: page, targetPrimary: "p3", frontier: ids[0])
        XCTAssertFalse(coordinator.allowsDeferredAtWillSend(marker, owner: owner, generation: 41, in: realm))
        coordinator.installPermitForTests(id: "deferred-displayed-test", conversation: key,
            generation: 42, page: page, targetPrimary: "p3", frontier: ids[0])
        XCTAssertTrue(coordinator.allowsDeferredAtWillSend(marker, owner: owner, generation: 42, in: realm))
        XCTAssertFalse(coordinator.allowsDeferredAtWillSend(marker, owner: owner, generation: 42, in: realm),
            "A permit cannot be replayed")
        XCTAssertEqual(DeferredDisplayedMarkerStore.planBackgroundPage(page, conversation: key,
            generation: 42, targetPrimary: "p3", frontier: ids[2], in: realm), .covered)
        coordinator.installPermitForTests(id: "deferred-displayed-test", conversation: key,
            generation: 42, page: page, targetPrimary: "p3", frontier: ids[2])
        XCTAssertTrue(coordinator.allowsDeferredAtWillSend(marker, owner: owner, generation: 42, in: realm),
            "A covered exact target may still need its peer marker")
        XCTAssertTrue(rows[2].pendingDeferredDisplayed, "Coverage does not acknowledge our marker")
        let unplaced = MessageStorageItem()
        unplaced.primary = "unplaced-unknown"
        unplaced.owner = owner
        unplaced.opponent = peer
        unplaced.conversationType = .regular
        unplaced.isRead = false
        unplaced.liveUnreadMembershipUnknown = true
        try realm.write { realm.add(unplaced) }
        XCTAssertEqual(DeferredDisplayedMarkerStore.planBackgroundPage(page, conversation: key,
            generation: 42, targetPrimary: "p3", frontier: ids[0], in: realm), .wait,
            "A newly arrived unseen row outside the page has no proved order")
        try realm.write { realm.delete(unplaced) }
        try realm.write { rows[1].mamArchiveId = "not-the-cursor" }
        XCTAssertEqual(DeferredDisplayedMarkerStore.planBackgroundPage(page, conversation: key,
            generation: 42, targetPrimary: "p3", frontier: ids[0], in: realm), .wait)
        try realm.write { rows[1].mamArchiveId = "middle"; rows[1].outgoing = false }
        XCTAssertEqual(DeferredDisplayedMarkerStore.planBackgroundPage(page, conversation: key,
            generation: 42, targetPrimary: "p3", frontier: ids[0], in: realm), .wait,
            "Historical isRead without visible-read provenance is not proof")
    }

    func testSchema28MigrationPreservesExistingIntentAndRecoversMissingStanzaID() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeferredDisplayedMarker28-\(UUID().uuidString).realm")
        var old = makeRealmMigrationConfiguration(scheme: 28)
        old.fileURL = url
        var upgraded = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        upgraded.fileURL = url
        defer { try? Realm.deleteFiles(for: upgraded) }
        try autoreleasepool {
            let realm = try Realm(configuration: old)
            let preserved = MessageStorageItem()
            preserved.primary = "preserved"
            preserved.owner = owner
            preserved.opponent = peer
            preserved.messageId = "origin-preserved"
            preserved.body = "retained"
            preserved.pendingDeferredDisplayed = true
            preserved.deferredDisplayedStanzaID = "existing-stanza-id"
            preserved.deferredDisplayedAttemptGeneration = "42"
            let incomplete = MessageStorageItem()
            incomplete.primary = "incomplete"
            incomplete.owner = owner
            incomplete.opponent = peer
            incomplete.messageId = "origin-incomplete"
            incomplete.pendingDeferredDisplayed = true
            try realm.write { realm.add([preserved, incomplete]) }
        }
        try autoreleasepool {
            let realm = try Realm(configuration: upgraded)
            let preserved = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "preserved"))
            XCTAssertEqual(preserved.body, "retained")
            XCTAssertTrue(preserved.pendingDeferredDisplayed)
            XCTAssertEqual(preserved.deferredDisplayedStanzaID, "existing-stanza-id")
            XCTAssertEqual(preserved.deferredDisplayedAttemptGeneration, "42")
            XCTAssertEqual(preserved.liveUnreadIngressKind_, "")
            XCTAssertFalse(preserved.liveUnreadMembershipUnknown)
            let incomplete = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "incomplete"))
            XCTAssertTrue(incomplete.pendingDeferredDisplayed)
            XCTAssertFalse(incomplete.deferredDisplayedStanzaID.isEmpty)
            XCTAssertTrue(incomplete.deferredDisplayedAttemptGeneration.isEmpty)
            XCTAssertEqual(incomplete.liveUnreadIngressKind_, "")
            XCTAssertFalse(incomplete.liveUnreadMembershipUnknown)
            XCTAssertFalse(upgraded.deleteRealmIfMigrationNeeded)
        }
    }

    func testSchema29MigrationPreservesPendingAndUnreadProvenance() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeferredDisplayedMarker29-\(UUID().uuidString).realm")
        var old = makeRealmMigrationConfiguration(scheme: 29)
        old.fileURL = url
        var upgraded = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        upgraded.fileURL = url
        defer { try? Realm.deleteFiles(for: upgraded) }
        try autoreleasepool {
            let realm = try Realm(configuration: old)
            let row = MessageStorageItem()
            row.primary = "intermediate-29"
            row.owner = owner
            row.opponent = peer
            row.messageId = "origin-29"
            row.body = "retained"
            row.pendingDeferredDisplayed = true
            row.deferredDisplayedStanzaID = "deferred-existing"
            row.deferredDisplayedAttemptGeneration = "42"
            row.liveUnreadIngressKind_ = "direct"
            row.liveUnreadMembershipUnknown = true
            try realm.write { realm.add(row) }
        }
        try autoreleasepool {
            let realm = try Realm(configuration: upgraded)
            let row = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: "intermediate-29"))
            XCTAssertEqual(row.body, "retained")
            XCTAssertTrue(row.pendingDeferredDisplayed)
            XCTAssertEqual(row.deferredDisplayedStanzaID, "deferred-existing")
            XCTAssertEqual(row.deferredDisplayedAttemptGeneration, "42")
            XCTAssertEqual(row.liveUnreadIngressKind_, "direct")
            XCTAssertTrue(row.liveUnreadMembershipUnknown)
            XCTAssertEqual(row.normalDisplayedStanzaID, "")
            XCTAssertFalse(row.displayedMarkerAcked)
            XCTAssertEqual(row.normalDisplayedAttemptBinding, "")
            XCTAssertEqual(row.deferredDisplayedAttemptBinding, "")
            XCTAssertEqual(row.displayedMarkerAcknowledgedBinding, "")
            XCTAssertFalse(upgraded.deleteRealmIfMigrationNeeded)
        }
    }

    func testSchema27MigrationPreservesHistoryAndDoesNotInventIntent() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeferredDisplayedMarkerMigration-\(UUID().uuidString).realm")
        var old = makeRealmMigrationConfiguration(scheme: 27)
        old.fileURL = url
        var upgraded = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current)
        upgraded.fileURL = url
        defer { try? Realm.deleteFiles(for: upgraded) }
        try autoreleasepool {
            let realm = try Realm(configuration: old)
            let row = MessageStorageItem()
            row.owner = owner
            row.opponent = peer
            row.conversationType = .regular
            row.messageId = "migration-origin"
            row.body = "retained"
            row.updatePrimary()
            // The old schema did not contain this field; this deliberately
            // simulates a non-default legacy value to verify reset on upgrade.
            row.pendingDeferredDisplayed = true
            try realm.write { realm.add(row) }
        }
        try autoreleasepool {
            let realm = try Realm(configuration: upgraded)
            let row = try XCTUnwrap(realm.objects(MessageStorageItem.self).first)
            XCTAssertEqual(row.body, "retained")
            XCTAssertFalse(row.pendingDeferredDisplayed)
            XCTAssertFalse(upgraded.deleteRealmIfMigrationNeeded)
        }
    }

    func testEnqueueRejectsUnmanagedUnreadOutgoingAndWrongConversation() throws {
        let config = makeRealmMigrationConfiguration(scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "DeferredDisplayedMarkerSafety-\(UUID().uuidString)")
        let realm = try Realm(configuration: config)
        let message = MessageStorageItem()
        message.owner = owner
        message.opponent = peer
        message.conversationType = .regular
        message.messageId = "origin"
        message.updatePrimary()
        realm.beginWrite()
        XCTAssertFalse(DeferredDisplayedMarkerStore.enqueueVisibleRead(message, in: realm), "unmanaged row")
        realm.add(message)
        XCTAssertFalse(DeferredDisplayedMarkerStore.enqueueVisibleRead(message, in: realm), "unread row")
        message.isRead = true
        message.outgoing = true
        XCTAssertFalse(DeferredDisplayedMarkerStore.enqueueVisibleRead(message, in: realm), "own outgoing row")
        message.outgoing = false
        message.conversationType = .group
        XCTAssertFalse(DeferredDisplayedMarkerStore.enqueueVisibleRead(message, in: realm), "group is outside scope")
        realm.cancelWrite()
    }

    func testForwardMarkerRequiresCurrentContiguousLedgerAndReadEvidence() throws {
        let ids = try ["server-z", "server-a", "server-0"].map(cursor)
        let segment = try makeSegment(ids, fingerprint: "session:42")
        let evidence: [ArchiveCursor: DeferredDisplayedMarkerRowEvidence] = [
            ids[0]: .incomingRead, ids[1]: .outgoing, ids[2]: .incomingRead
        ]
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: ids[0], target: ids[2], rows: evidence), .send)
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:41", frontier: ids[0], target: ids[2], rows: evidence), .wait)
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: nil, target: ids[2], rows: evidence), .wait)
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: ids[0], target: ids[2], rows: [ids[2]: .incomingRead]), .wait)
        var unread = evidence
        unread[ids[1]] = .incomingUnread
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:42", frontier: ids[0], target: ids[2], rows: unread), .wait)
    }

    func testAlreadyCoveredAndAmbiguousTargetNeverSend() throws {
        let ids = try ["z", "a", "0"].map(cursor)
        let segment = try makeSegment(ids, fingerprint: "session:9")
        let rows: [ArchiveCursor: DeferredDisplayedMarkerRowEvidence] = [
            ids[0]: .incomingRead, ids[1]: .incomingRead, ids[2]: .incomingRead
        ]
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:9", frontier: ids[2], target: ids[0], rows: rows), .covered)
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:9", frontier: ids[1], target: ids[1], rows: rows), .covered)
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:9", frontier: ids[0], target: try cursor("not-in-ledger"), rows: rows), .wait)
        var outgoing = rows
        outgoing[ids[2]] = .outgoing
        XCTAssertEqual(DeferredDisplayedMarkerProof.evaluate(segment: segment,
            freshnessFingerprint: "session:9", frontier: ids[0], target: ids[2], rows: outgoing), .wait)
    }

    private func cursor(_ value: String) throws -> ArchiveCursor {
        try XCTUnwrap(ArchiveCursor(rawValue: value))
    }

    private final class TestCancellation: AccountConnectionResilienceCancellable {
        func cancel() {}
    }

    private final class TestScheduler: AccountConnectionResilienceScheduling {
        let now: TimeInterval = 1
        func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> AccountConnectionResilienceCancellable {
            TestCancellation()
        }
    }

    private func acknowledgedTransmission(_ id: String) -> [PrimaryStreamAcknowledgedTransmission] {
        let tracker = AccountPrimaryStreamStanzaTracker(scheduler: TestScheduler(), onAckTimeout: { _ in })
        _ = tracker.track(stanzaId: id, kind: .message, replayPolicy: .notReplayable)
        tracker.noteDidSend(id: id)
        return tracker.noteAckWithTransmissionEvidence(ids: [id])
    }

    private func makeSegment(_ ids: [ArchiveCursor], fingerprint: String) throws -> ArchiveCoverageSegment {
        try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ids,
            reachesArchiveStart: false, reachesLiveEdge: true,
            fingerprint: fingerprint, isVerified: true))
    }
}
