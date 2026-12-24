import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

/// Historical correction records can reuse a logical origin ID. Their edit
/// namespace must not make two positively different MAM records lose a cursor.
final class ArchiveRewriteRecordIdentityTests: XCTestCase {
    private let owner = "owner@example.com"
    private let peer = "peer@example.com"
    private let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
    private var previousConfiguration: Realm.Configuration!
    private var realmAnchor: Realm!

    override func setUp() {
        super.setUp()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "ArchiveRewriteRecordIdentity-\(name)")
        realmAnchor = try! WRealm.safe()
    }

    override func tearDown() {
        realmAnchor = nil
        Realm.Configuration.defaultConfiguration = previousConfiguration
        super.tearDown()
    }

    private func wire(query: String, cursor: String, offset: TimeInterval,
        annotation: String = "", peerStanzaID: String = "authored-stanza",
        body: String = "same authored text"
    ) throws -> XMPPMessage {
        let stamp = firstDate.addingTimeInterval(offset).XMPPFormattedDate
        let xml = """
        <message from='\(owner)' to='\(owner)'>
          <result xmlns='urn:xmpp:mam:2' queryid='\(query)' id='\(cursor)'>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <message xmlns='jabber:client' from='\(peer)' to='\(owner)' type='chat' id='shared-origin'>
                <archived xmlns='urn:xmpp:mam:tmp' by='\(owner)' id='\(cursor)'/>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='\(cursor)'/>
                <time xmlns='https://xabber.com/protocol/delivery' by='\(owner)' stamp='\(stamp)'/>
                <origin-id xmlns='urn:xmpp:sid:0' id='shared-origin'/>
                <body>\(body)</body>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(peer)' id='\(peerStanzaID)'/>
                \(annotation)
              </message>
              <delay xmlns='urn:xmpp:delay' stamp='\(stamp)'/>
            </forwarded>
          </result>
        </message>
        """
        return XMPPMessage(from: try XCTUnwrap(DDXMLDocument(xmlString: xml, options: 0).rootElement()))
    }

    private func manager(query: String) -> MessageManager {
        let manager = MessageManager(withOwner: owner, activeStream: false)
        manager.unsubscribeReceiver()
        manager.archiveQueryIdPersistenceResolver = { $0 == query }
        manager.beginArchiveQueryBatch(queryId: query, priority: .interactive)
        return manager
    }

    func testArchiveReplayReadsStoredForwardWithNestedXMLLanguage() throws {
        let annotation = """
            <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='4'>
              <forwarded xmlns='urn:xmpp:forward:0'>
                <message xmlns='jabber:client' from='sender@example.test' to='peer@example.test' xml:lang='ru'>
                  <body>text</body>
                </message>
              </forwarded>
            </reference>
            """
        let initial = manager(query: "language-initial")
        initial.receiveArchived(try wire(query: "language-initial", cursor: "language-row", offset: 0,
                                         annotation: annotation, body: "text"))
        XCTAssertEqual(initial.finishArchiveQueryBatchSummary(queryId: "language-initial").persistedRows, 1)
        let replay = manager(query: "language-replay")
        replay.receiveArchived(try wire(query: "language-replay", cursor: "language-row", offset: 0,
                                        annotation: annotation, body: "text"))
        XCTAssertEqual(replay.finishArchiveQueryBatchSummary(queryId: "language-replay").persistedRows, 1)
        realmAnchor.refresh()
        let row = try XCTUnwrap(realmAnchor.objects(MessageStorageItem.self).first)
        XCTAssertNotNil(MessageDeleteManager.originalForRewrite(row, in: realmAnchor))
        XCTAssertEqual(realmAnchor.objects(MessageStorageItem.self).count, 1)
    }

    func testVerifiedOutgoingReplayRestoresMissingTargetAndFormatting() throws {
        let cursor = "own-stanza"
        func replay(_ query: String, verified: Bool, origin: String = "shared-origin", edit: Bool = false) throws {
            let manager = manager(query: query)
            let stamp = firstDate.addingTimeInterval(60).XMPPFormattedDate
            let annotation = edit ? """
            <replaced xmlns='https://xabber.com/protocol/rewrite' stamp='\(stamp)'/>
            <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='9'>
              <bold xmlns='https://xabber.com/protocol/markup'/>
            </reference>
            """ : ""
            let message = try wire(query: query, cursor: cursor, offset: 0, annotation: annotation,
                                   body: edit ? "A &amp; B" : "text")
            let inner = try XCTUnwrap(message.element(forName: "result")?.element(forName: "forwarded")?.element(forName: "message"))
            inner.attribute(forName: "from")?.stringValue = owner
            inner.attribute(forName: "to")?.stringValue = peer
            inner.element(forName: "origin-id")?.attribute(forName: "id")?.stringValue = origin
            manager.receiveArchived(message, encryption: .plaintext, verifiedRewriteArchive: verified ? owner : nil)
            _ = manager.finishArchiveQueryBatchSummary(queryId: query)
            realmAnchor.refresh()
        }
        try replay("initial", verified: true)
        let row = try XCTUnwrap(realmAnchor.objects(MessageStorageItem.self).first)
        XCTAssertTrue(row.outgoing)
        let stored = try XCTUnwrap(realmAnchor.object(ofType: MessageStanzaStorageItem.self, forPrimaryKey: row.primary + "_stanza"))
        let local = try DDXMLElement(xmlString: stored.stanza)
        SCEReceivePolicy.children(of: local, named: "stanza-id", xmlns: "urn:xmpp:sid:0").forEach { $0.detach() }
        try realmAnchor.write { stored.stanza = local.xmlString }
        try replay("unverified", verified: false)
        try replay("foreign", verified: true, origin: "different")
        XCTAssertFalse(stored.stanza.contains("stanza-id"))
        try replay("verified", verified: true)
        XCTAssertEqual(RewriteV3.target(in: try DDXMLElement(xmlString: stored.stanza), by: owner)?.id, cursor)
        try replay("edit", verified: true, edit: true)
        XCTAssertEqual(row.body, "A & B")
        XCTAssertEqual(row.references.first?.range, NSRange(location: 0, length: 5))
    }

    func testVerifiedMAMReplacementKeepsIdentityAndSurvivesAnOlderArchivePage() throws {
        let cursor = "rewrite-existing"
        let originalQuery = "rewrite-original"
        let original = manager(query: originalQuery)
        original.receiveArchived(try wire(query: originalQuery, cursor: cursor, offset: 0))
        XCTAssertEqual(original.finishArchiveQueryBatchSummary(queryId: originalQuery).persistedRows, 1)
        let row = try XCTUnwrap(realmAnchor.objects(MessageStorageItem.self).first)
        let primary = row.primary
        let date = row.date

        let editQuery = "rewrite-new"
        let edited = manager(query: editQuery)
        let stamp = firstDate.addingTimeInterval(60).XMPPFormattedDate
        edited.receiveArchived(try wire(query: editQuery, cursor: cursor, offset: 0,
            annotation: "<replaced xmlns='https://xabber.com/protocol/rewrite' stamp='\(stamp)'/>",
            body: "edited text"), encryption: .plaintext, verifiedRewriteArchive: owner)
        XCTAssertEqual(edited.finishArchiveQueryBatchSummary(queryId: editQuery).persistedRows, 1)
        realmAnchor.refresh()
        XCTAssertEqual(row.primary, primary)
        XCTAssertEqual(row.date, date)
        XCTAssertEqual(row.mamArchiveId, cursor)
        XCTAssertEqual(row.body, "edited text")
        XCTAssertEqual(row.editDate, firstDate.addingTimeInterval(60))

        let oldQuery = "rewrite-stale"
        let stale = manager(query: oldQuery)
        stale.receiveArchived(try wire(query: oldQuery, cursor: cursor, offset: 0),
            encryption: .plaintext, verifiedRewriteArchive: owner)
        XCTAssertEqual(stale.finishArchiveQueryBatchSummary(queryId: oldQuery).persistedRows, 1)
        realmAnchor.refresh()
        XCTAssertEqual(row.body, "edited text")
        let stanza = try XCTUnwrap(realmAnchor.object(ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: primary + "_stanza"))
        XCTAssertTrue(stanza.stanza.contains("edited text"))
    }

    func testUnqualifiedMAMReplacementCannotChangeAnExistingRecord() throws {
        let cursor = "rewrite-untrusted"
        let originalQuery = "rewrite-clean"
        let original = manager(query: originalQuery)
        original.receiveArchived(try wire(query: originalQuery, cursor: cursor, offset: 0))
        XCTAssertEqual(original.finishArchiveQueryBatchSummary(queryId: originalQuery).persistedRows, 1)

        let editQuery = "rewrite-untrusted-request"
        let candidate = manager(query: editQuery)
        let stamp = firstDate.addingTimeInterval(60).XMPPFormattedDate
        candidate.receiveArchived(try wire(query: editQuery, cursor: cursor, offset: 0,
            annotation: "<replaced xmlns='https://xabber.com/protocol/rewrite' stamp='\(stamp)'/>",
            body: "untrusted edit"), encryption: .plaintext)
        XCTAssertEqual(candidate.finishArchiveQueryBatchSummary(queryId: editQuery).persistedRows, 0)
        realmAnchor.refresh()
        XCTAssertEqual(realmAnchor.objects(MessageStorageItem.self).first?.body, "same authored text")
        XCTAssertNil(realmAnchor.objects(MessageStorageItem.self).first?.editDate)
    }


    func testLocalClearHidesUnseenOlderArchiveRowsButKeepsNewerRows() throws {
        let boundary = firstDate.addingTimeInterval(30)
        try MessageDeleteManager.hideConversation(owner: owner, jid: peer, type: .regular,
                                                   through: boundary, in: realmAnchor)
        // Both results arrive after confirmation. Only the older archive
        // entry belongs to the locally cleared history.
        let query = "archive-after-local-clear"
        let manager = manager(query: query)
        manager.receiveArchived(try wire(query: query, cursor: "old-result", offset: 0),
                                encryption: .plaintext, verifiedRewriteArchive: owner)
        manager.receiveArchived(try wire(query: query, cursor: "new-result", offset: 60,
            peerStanzaID: "new-peer-id", body: "new message"),
            encryption: .plaintext, verifiedRewriteArchive: owner)

        let summary = manager.finishArchiveQueryBatchSummary(queryId: query)
        realmAnchor.refresh()
        XCTAssertEqual(summary.persistedRows, 1)
        XCTAssertEqual(summary.skippedArchiveIds.map(\.rawValue), ["old-result"])
        XCTAssertEqual(realmAnchor.objects(MessageStorageItem.self).first?.body, "new message")
    }

    private func resolveAndValidate(summary: MessageManager.ArchivePersistenceSummary,
        query: String, delivered: [String], expectedRows: Int
    ) async throws -> [String: String] {
        let conversation = ArchiveConversationKey(owner: owner, jid: peer, conversationType: .regular)
        let configuration = Realm.Configuration.defaultConfiguration
        let repository = RealmArchiveCoverageRepository { try Realm(configuration: configuration) }
        let rows = try await repository.materializedMessages(conversation: conversation, archiveIDs: delivered)
        let accounting = ArchiveTransportPersistenceAccounting.make(summary: summary,
            deliveredArchiveIDs: delivered, explicitlyConsumedArchiveIDs: summary.skippedArchiveIds,
            materializedMessages: rows, conversation: conversation, queryID: query)
        XCTAssertEqual(rows.count, expectedRows, "Every distinct verified record retains its exact MAM UID")
        XCTAssertEqual(accounting.persistedResultCount, expectedRows)
        XCTAssertEqual(accounting.intentionallyConsumedResultCount, 0,
            "Edit metadata is not authority to consume an unmaterialized MAM result")
        XCTAssertEqual(accounting.failedPersistenceCount, 0)
        let request = ArchiveTransportRequest(queryID: query, conversation: conversation,
            locator: .older(before: ArchiveCursor(rawValue: "already-loaded-boundary")!),
            connectionGeneration: 1, pageSize: 100, contextBefore: 100, contextAfter: 0,
            proofFingerprint: "session:1", isUnfiltered: true, producesContinuousCoverage: true,
            usesFlippedPage: false)
        let receipt = ArchiveTransportReceipt(queryID: query, connectionGeneration: 1,
            resultArchiveIDs: delivered, messagePrimaryIDs: accounting.messagePrimaryIDs,
            first: delivered.first ?? "", last: delivered.last ?? "", complete: false,
            cheapPageCount: delivered.count, deliveredResultCount: delivered.count,
            persistedResultCount: accounting.persistedResultCount,
            intentionallyConsumedResultCount: accounting.intentionallyConsumedResultCount,
            failedPersistenceCount: accounting.failedPersistenceCount, finalReceived: true)
        XCTAssertNoThrow(try ArchiveTransportReceiptValidator.validate(receipt, for: request))
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.archiveID, $0.primaryID) })
    }

    func testDistinctArchivedCorrectionRecordsPreserveEveryMAMIdentityAndStrictOlderReceipt() async throws {
        let query = "correction-record-current-page"
        let delivered = ["original-record", "edited-record"]
        let manager = manager(query: query)
        let first = try wire(query: query, cursor: delivered[0], offset: 0,
            annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='first-correction-target'/>")
        let second = try wire(query: query, cursor: delivered[1], offset: 60,
            annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='second-correction-target'/>",
            peerStanzaID: "edited-authored-stanza")
        let firstSource = try XCTUnwrap(ArchivePlaintextMAMSource.make(
            message: try XCTUnwrap(getArchivedMessageContainer(first)), archiveOwner: owner,
            expectedArchiveID: delivered[0], expectedDate: firstDate))
        let secondSource = try XCTUnwrap(ArchivePlaintextMAMSource.make(
            message: try XCTUnwrap(getArchivedMessageContainer(second)), archiveOwner: owner,
            expectedArchiveID: delivered[1], expectedDate: firstDate.addingTimeInterval(60)))
        XCTAssertEqual(secondSource.duplicateProbe(comparedTo: firstSource,
            sameQuery: true, canonicalFork: false), 226,
            "Match the physical D10 diagnostic: rewrite plus changed transport/nontransport children")
        manager.receiveArchived(first)
        manager.receiveArchived(second)

        let summary = manager.finishArchiveQueryBatchSummary(queryId: query)

        XCTAssertEqual(summary.savedNew, 2)
        XCTAssertEqual(summary.updatedExisting, 0)
        XCTAssertEqual(summary.failed, 0)
        XCTAssertTrue(summary.provenLogicalDuplicates.isEmpty)
        let primaries = try await resolveAndValidate(summary: summary, query: query,
            delivered: delivered, expectedRows: 2)
        XCTAssertEqual(Set(primaries.values).count, 2)
        let realm = try WRealm.safe()
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 2)
        XCTAssertEqual(Set(realm.objects(MessageStorageItem.self).map(\.body)), ["same authored text"])
    }

    func testCorrectionRecordReplayKeepsBothPrimariesAndCurrentQueryAccounting() async throws {
        let delivered = ["replay-original-record", "replay-edited-record"]
        var originalPrimaries: [String: String] = [:]
        for query in ["correction-record-first", "correction-record-replay"] {
            let manager = manager(query: query)
            manager.receiveArchived(try wire(query: query, cursor: delivered[0], offset: 0,
                annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='first-correction-target'/>"))
            manager.receiveArchived(try wire(query: query, cursor: delivered[1], offset: 60,
                annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='second-correction-target'/>",
                peerStanzaID: "edited-authored-stanza"))
            let summary = manager.finishArchiveQueryBatchSummary(queryId: query)
            let primaries = try await resolveAndValidate(summary: summary, query: query,
                delivered: delivered, expectedRows: 2)
            if originalPrimaries.isEmpty { originalPrimaries = primaries }
            else { XCTAssertEqual(primaries, originalPrimaries) }
        }
        let realm = try WRealm.safe()
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 2)
    }

    func testSameMAMCorrectionUIDWithDifferentOriginalSourceFailsClosed() throws {
        let query = "same-correction-UID-conflict"
        let manager = manager(query: query)
        for (index, target) in ["first-correction-target", "conflicting-correction-target"].enumerated() {
            manager.receiveArchived(try wire(query: query, cursor: "same-record", offset: Double(index * 60),
                annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='\(target)'/>"))
        }

        let summary = manager.finishArchiveQueryBatchSummary(queryId: query)

        XCTAssertEqual(summary.savedNew, 1)
        XCTAssertEqual(summary.updatedExisting, 0)
        XCTAssertEqual(summary.failed, 1,
            "Positive source conflict under one MAM UID must not claim a successful update")
        XCTAssertTrue(summary.provenLogicalDuplicates.isEmpty)
        let realm = try! WRealm.safe()
        realm.refresh()
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 1)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).first?.mamArchiveId, "same-record")
    }

    func testAuthoritativeCorrectionPairRepairsLegacyScalarRebindWithoutResettingExistingStorage() async throws {
        let delivered = ["legacy-correction-source-A", "legacy-correction-source-B"]
        let seedQuery = "legacy-correction-seed"
        let seed = manager(query: seedQuery)
        seed.receiveArchived(try wire(query: seedQuery, cursor: delivered[0], offset: 0,
            annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='first-correction-target'/>"))
        XCTAssertEqual(seed.finishArchiveQueryBatchSummary(queryId: seedQuery).savedNew, 1)
        let realm = try WRealm.safe()
        realm.refresh()
        let original = try XCTUnwrap(realm.objects(MessageStorageItem.self).first)
        let originalPrimary = original.primary
        let originalSource = try XCTUnwrap(realm.object(ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: originalPrimary + "_stanza")?.stanza)
        // Reproduce the committed physical state: sourceA survived while the
        // later current-query update replaced only its scalar MAM pointer.
        try realm.write { original.mamArchiveId = delivered[1] }

        let query = "legacy-correction-authoritative-recovery"
        let manager = manager(query: query)
        manager.receiveArchived(try wire(query: query, cursor: delivered[0], offset: 0,
            annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='first-correction-target'/>"))
        manager.receiveArchived(try wire(query: query, cursor: delivered[1], offset: 60,
            annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='second-correction-target'/>",
            peerStanzaID: "edited-authored-stanza"))

        let summary = manager.finishArchiveQueryBatchSummary(queryId: query)

        XCTAssertEqual(summary.savedNew, 1)
        XCTAssertEqual(summary.updatedExisting, 1)
        XCTAssertEqual(summary.failed, 0)
        realm.refresh()
        XCTAssertEqual(original.primary, originalPrimary)
        XCTAssertEqual(original.mamArchiveId, delivered[0])
        XCTAssertEqual(realm.object(ofType: MessageStanzaStorageItem.self,
            forPrimaryKey: originalPrimary + "_stanza")?.stanza, originalSource)
        let primaries = try await resolveAndValidate(summary: summary, query: query,
            delivered: delivered, expectedRows: 2)
        XCTAssertEqual(primaries[delivered[0]], originalPrimary)
        XCTAssertNotEqual(primaries[delivered[1]], originalPrimary)
    }

    func testIdenticalCorrectionCopiesRemainExcludedFromLogicalDuplicateConsumption() async throws {
        let query = "identical-correction-copies"
        let delivered = ["correction-copy-A", "correction-copy-B"]
        let manager = manager(query: query)
        for (index, cursor) in delivered.enumerated() {
            manager.receiveArchived(try wire(query: query, cursor: cursor,
                offset: Double(index * 60),
                annotation: "<replace xmlns='urn:xmpp:message-correct:0' id='same-correction-target'/>"))
        }
        let summary = manager.finishArchiveQueryBatchSummary(queryId: query)
        XCTAssertTrue(summary.provenLogicalDuplicates.isEmpty,
            "This fix preserves distinct records; it must not consume active edit controls as transparent copies")
        let configuration = Realm.Configuration.defaultConfiguration
        let repository = RealmArchiveCoverageRepository { try Realm(configuration: configuration) }
        let conversation = ArchiveConversationKey(owner: owner, jid: peer, conversationType: .regular)
        let rows = try await repository.materializedMessages(conversation: conversation, archiveIDs: delivered)
        let accounting = ArchiveTransportPersistenceAccounting.make(summary: summary,
            deliveredArchiveIDs: delivered, explicitlyConsumedArchiveIDs: [],
            materializedMessages: rows, conversation: conversation, queryID: query)
        XCTAssertEqual(accounting.intentionallyConsumedResultCount, 0)
        XCTAssertGreaterThan(accounting.failedPersistenceCount, 0)
    }
}
