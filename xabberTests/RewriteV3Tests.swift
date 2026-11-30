import XCTest
import XMPPFramework
@testable import xabber

final class RewriteV3Tests: XCTestCase {
    private let namespace = "https://xabber.com/protocol/rewrite"
    private let groupType = "https://xabber.com/protocol/groups"
    private let owner = "alice@example.org"
    private let peer = "bob@example.net"
    private var documents: [DDXMLDocument] = []

    private func xml(_ source: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: source, options: 0)
        documents.append(document)
        return try XCTUnwrap(document.rootElement())
    }

    private func headline(_ payload: String, type: String = "headline") throws -> DDXMLElement {
        try xml("""
        <message xmlns='jabber:client' type='\(type)' from='\(owner)' to='\(owner)/phone'>\(payload)</message>
        """)
    }

    func testDecodesArchiveIssuedIdentifierFromPrefixedStanzaID() throws {
        let event = try XCTUnwrap(RewriteV3.decodeHeadline(headline("""
        <r:retract-message xmlns:r='\(namespace)' conversation='\(peer)' version='v:alpha'>
          <s:stanza-id xmlns:s='urn:xmpp:sid:0' id='archive-10' by='\(owner)'/>
        </r:retract-message>
        """)))
        XCTAssertEqual(event.kind, .retractMessage)
        XCTAssertEqual(event.conversation, peer)
        XCTAssertNil(event.conversationType)
        XCTAssertEqual(event.target, .init(id: "archive-10", by: owner))
        XCTAssertEqual(event.version, "v:alpha")
    }

    func testDecodesReplacementAndPreservesOriginalContentNamespace() throws {
        let event = try XCTUnwrap(RewriteV3.decodeHeadline(headline("""
        <replace xmlns='\(namespace)' conversation='\(peer)' version='11'>
          <stanza-id xmlns='urn:xmpp:sid:0' id='archive-10' by='\(owner)'/>
          <replacement>
            <message xmlns='jabber:client' from='\(peer)/phone' to='\(owner)'>
              <body xml:lang='ru'>Текст</body>
              <replaced xmlns='\(namespace)' stamp='2026-11-30T00:00:10Z'/>
            </message>
          </replacement>
        </replace>
        """)))
        XCTAssertEqual(event.kind, .replace)
        XCTAssertNil(event.conversationType)
        let replacement = try XCTUnwrap(event.replacement)
        XCTAssertEqual(replacement.uri, "jabber:client")
        XCTAssertEqual(replacement.element(forName: "body")?.stringValue, "Текст")
    }

    func testAcceptsGroupProfileTypeOnReplacementExample() throws {
        let group = "team@groups.example.org"
        let event = try XCTUnwrap(RewriteV3.decodeHeadline(xml("""
        <message xmlns='jabber:client' type='headline' from='\(group)' to='\(owner)/phone'>
          <replace xmlns='\(namespace)' conversation='\(group)' version='g1' type='\(groupType)'>
            <stanza-id xmlns='urn:xmpp:sid:0' id='shared' by='\(group)'/>
            <replacement><message xmlns='jabber:client'><body>Hello</body></message></replacement>
          </replace>
        </message>
        """)))
        XCTAssertEqual(event.conversationType, groupType)
        XCTAssertEqual(event.target?.by, group)
    }

    func testSeparatesArchiveWipeFromPeerAndParticipantOperations() throws {
        let bulk = try XCTUnwrap(RewriteV3.decodeHeadline(headline("""
        <retract-all xmlns='\(namespace)' conversation='\(peer)' version='a'
                     type='\(groupType)' sender='opaque-member-7'/>
        """)))
        XCTAssertEqual(bulk.kind, .retractAll)
        XCTAssertEqual(bulk.sender, "opaque-member-7")
        XCTAssertEqual(bulk.conversationType, groupType)

        let invalidation = try XCTUnwrap(RewriteV3.decodeHeadline(headline("""
        <invalidate xmlns='\(namespace)' conversation='\(peer)' version='a'/>
        """)))
        XCTAssertEqual(invalidation.kind, .invalidate)
        XCTAssertEqual(invalidation.conversation, peer)
        XCTAssertNil(invalidation.conversationType)

        let wipe = try XCTUnwrap(RewriteV3.decodeHeadline(headline("""
        <retract-archive xmlns='\(namespace)' version='a'/>
        """)))
        XCTAssertEqual(wipe.kind, .retractArchive)
        XCTAssertNil(wipe.conversation)
    }

    func testRejectsLegacyEnvelopeAndMissingOrAmbiguousTargets() throws {
        let sid = "<stanza-id xmlns='urn:xmpp:sid:0' id='valid' by='\(owner)'/>"
        let start = "<retract-message xmlns='\(namespace)' conversation='\(peer)' version='a'>"
        let valid = start + sid + "</retract-message>"
        let invalid: [String] = [
            "<retract-message xmlns='\(namespace)#notify' conversation='\(peer)' id='valid' version='a'/>",
            "<retract-message xmlns='\(namespace)' conversation='\(peer)' id='valid' version='a'/>",
            start + sid + sid + "</retract-message>",
            start + sid.replacingOccurrences(of: "urn:xmpp:sid:0", with: "urn:foreign") + "</retract-message>",
            valid + valid,
            valid.replacingOccurrences(of: "version='a'", with: "version=' '"),
            valid.replacingOccurrences(of: "by='\(owner)'", with: "by='\(owner)/phone'"),
            valid.replacingOccurrences(of: "conversation='\(peer)'", with: "conversation='\(peer)/phone'"),
            "<retract-archive xmlns='\(namespace)' version='a' conversation='\(peer)'/>"
        ]
        for payload in invalid {
            XCTAssertNil(RewriteV3.decodeHeadline(try headline(payload)), payload)
        }
        XCTAssertNil(RewriteV3.decodeHeadline(try headline(valid, type: "chat")))
    }

    func testRejectsReplacementWithoutExactClientMessageOrWithConflictingInnerSID() throws {
        let start = """
        <replace xmlns='\(namespace)' conversation='\(peer)' version='a'>
          <stanza-id xmlns='urn:xmpp:sid:0' id='archive-10' by='\(owner)'/>
        """
        let good = "<message xmlns='jabber:client'><body>Hello</body></message>"
        let conflicting = """
        <message xmlns='jabber:client'><stanza-id xmlns='urn:xmpp:sid:0' id='bad' by='\(owner)'/></message>
        """
        for replacement in [
            good,
            "<replacement>\(good)\(good)</replacement>",
            "<replacement>\(good.replacingOccurrences(of: "jabber:client", with: "urn:foreign"))</replacement>",
            "<replacement>\(conflicting)</replacement>"
        ] {
            XCTAssertNil(RewriteV3.decodeHeadline(try headline(start + replacement + "</replace>")))
        }
    }

    func testSelectsSIDFromExpectedIssuerAndDoesNotUseMessageIDAsOrigin() throws {
        let source = try xml("""
        <message xmlns='jabber:client' id='transport'>
          <stanza-id xmlns='urn:xmpp:sid:0' id='remote' by='\(peer)'/>
          <stanza-id xmlns='urn:xmpp:sid:0' id='local' by='\(owner)'/>
        </message>
        """)
        XCTAssertEqual(RewriteV3.target(in: source, by: owner), .init(id: "local", by: owner))
        XCTAssertNil(RewriteV3.target(in: source, by: "other@example.org"))
        XCTAssertNil(RewriteV3.origin(in: source))
    }

    func testBuildsRetractWithScopedSIDAndExplicitFalse() throws {
        let operation = RewriteV3.retractMessage(
            conversation: peer, target: .init(id: "local", by: owner), origin: "original", symmetric: false
        )
        let wire = try xml(operation.xmlString)
        XCTAssertEqual(wire.uri, namespace)
        XCTAssertEqual(wire.attributeStringValue(forName: "conversation"), peer)
        XCTAssertEqual(wire.attributeStringValue(forName: "symmetric"), "false")
        XCTAssertNil(wire.attribute(forName: "id"))
        XCTAssertNil(wire.attribute(forName: "type"))
        XCTAssertEqual(RewriteV3.target(in: wire, by: owner)?.id, "local")
        XCTAssertEqual(RewriteV3.origin(in: wire), "original")
    }

    func testBuildsReplacementWithProtectedWrapperAndUntouchedPayload() throws {
        let source = try xml("""
        <message xmlns='jabber:client' from='\(owner)/phone' to='\(peer)' id='original'>
          <body>Hello</body><thread>thread-8</thread><feature xmlns='urn:test:feature'/>
        </message>
        """)
        let edit = try xml(RewriteV3.replace(
            conversation: peer, target: .init(id: "local", by: owner), origin: nil, message: source
        ).xmlString)
        let child = try XCTUnwrap(RewriteV3.replacementMessages(in: edit).first)
        XCTAssertEqual(child.uri, "jabber:client")
        XCTAssertEqual(child.attributeStringValue(forName: "id"), "original")
        XCTAssertEqual(child.element(forName: "thread")?.stringValue, "thread-8")
        XCTAssertEqual(child.element(forName: "feature")?.uri, "urn:test:feature")
        XCTAssertNil(edit.attribute(forName: "type"))
        XCTAssertNil(edit.attribute(forName: "symmetric"))
    }

    func testBuildsBulkAndArchiveRequestsWithDifferentScopes() {
        let bulk = RewriteV3.retractAll(
            conversation: peer, conversationType: groupType, sender: "member-7", symmetric: true
        )
        XCTAssertEqual(bulk.localName, "retract-all")
        XCTAssertEqual(bulk.attributeStringValue(forName: "sender"), "member-7")
        XCTAssertEqual(bulk.attributeStringValue(forName: "type"), groupType)
        XCTAssertEqual(bulk.attributeStringValue(forName: "symmetric"), "true")
        let archive = RewriteV3.retractArchive()
        XCTAssertEqual(archive.localName, "retract-archive")
        XCTAssertTrue(archive.attributes?.isEmpty ?? true)
    }

    func testQueryUsesPositiveMaximumAndOpaqueVersion() {
        for limit in [-1, 0, 1, 50] {
            let query = RewriteV3.query(version: "001:z", max: limit)
            XCTAssertEqual(RewriteV3.version(in: query), "001:z")
            XCTAssertEqual(query.attributeStringValue(forName: "max"), limit > 0 ? String(limit) : nil)
            XCTAssertNil(query.attribute(forName: "less-than"))
        }
        XCTAssertNil(RewriteV3.version(in: RewriteV3.query(version: nil, max: nil)))
    }

    func testSyncHintRequiresSingleNodeAndQualifiedQuery() throws {
        let sync = "https://xabber.com/protocol/synchronization"
        let correct = "<metadata node='\(namespace)'><query xmlns='\(namespace)' version='at:001'/></metadata>"
        let conversation = try xml("<conversation xmlns='\(sync)'>\(correct)</conversation>")
        XCTAssertEqual(RewriteV3.syncVersion(in: conversation), "at:001")

        for metadata in [
            correct + correct,
            correct.replacingOccurrences(of: "<query", with: "<rewrite"),
            correct.replacingOccurrences(of: "xmlns='\(namespace)'", with: "xmlns='urn:foreign'"),
            correct.replacingOccurrences(of: "version='at:001'", with: "version=''")
        ] {
            XCTAssertNil(RewriteV3.syncVersion(in: try xml("<conversation xmlns='\(sync)'>\(metadata)</conversation>")))
        }
    }
    func testCorrectionRejectsAnOldEmptyPageAndAcceptsTheNewOne() throws {
        let account = "archive-\(UUID().uuidString.lowercased())@example.org"
        let conversation = ArchiveConversationKey(owner: account, jid: peer, conversationType: .regular)
        let oldRequest = emptyPageRequest("old", conversation: conversation)
        let newRequest = emptyPageRequest("new", conversation: conversation)
        RewriteArchiveFence.register(owner: account, queryID: oldRequest.queryID)
        RewriteArchiveFence.invalidate(conversation)
        RewriteArchiveFence.register(owner: account, queryID: newRequest.queryID)

        XCTAssertThrowsError(try ArchiveTransportReceiptValidator.validate(
            emptyPageReceipt(oldRequest), for: oldRequest
        )) { error in
            XCTAssertEqual(error as? ArchiveTransportValidationError, .staleQuery)
        }
        XCTAssertTrue(try ArchiveTransportReceiptValidator.validate(
            emptyPageReceipt(newRequest), for: newRequest
        ).isAuthoritativeEmpty)
    }

    func testCorrectionFencesOnlyRelatedSearchScopes() {
        let account = "search-\(UUID().uuidString.lowercased())@example.org"
        let conversation = ArchiveConversationKey(owner: account, jid: peer, conversationType: .regular)
        RewriteArchiveFence.register(owner: account, queryID: "before")
        RewriteArchiveFence.invalidate(conversation)
        RewriteArchiveFence.register(owner: account, queryID: "after")

        XCTAssertFalse(RewriteArchiveFence.permitsSearch(.conversation(conversation), queryID: "before"))
        XCTAssertFalse(RewriteArchiveFence.permitsSearch(.accountAll(owner: account), queryID: "before"))
        XCTAssertTrue(RewriteArchiveFence.permitsSearch(.accountAll(owner: account), queryID: "after"))
        XCTAssertFalse(RewriteArchiveFence.permitsSearch(.account(owner: account, conversationType: .regular),
            queryID: "before"))
        XCTAssertTrue(RewriteArchiveFence.permitsSearch(.account(owner: account, conversationType: .group),
            queryID: "before"))
        XCTAssertTrue(RewriteArchiveFence.permitsSearch(.conversation(conversation), queryID: "after"))
    }

    private func emptyPageRequest(_ id: String, conversation: ArchiveConversationKey) -> ArchiveTransportRequest {
        ArchiveTransportRequest(queryID: id, conversation: conversation, locator: .latest,
            connectionGeneration: 7, pageSize: 25, contextBefore: 10, contextAfter: 0,
            proofFingerprint: "wire", isUnfiltered: true, producesContinuousCoverage: true)
    }

    private func emptyPageReceipt(_ request: ArchiveTransportRequest) -> ArchiveTransportReceipt {
        ArchiveTransportReceipt(queryID: request.queryID, connectionGeneration: request.connectionGeneration,
            resultArchiveIDs: [], messagePrimaryIDs: [], first: "", last: "", complete: true,
            cheapPageCount: 0, deliveredResultCount: 0, persistedResultCount: 0,
            intentionallyConsumedResultCount: 0, failedPersistenceCount: 0, finalReceived: true)
    }

}
