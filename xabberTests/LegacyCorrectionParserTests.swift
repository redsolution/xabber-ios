import XCTest
import XMPPFramework
@testable import xabber

final class LegacyCorrectionParserTests: XCTestCase {
    private var documents: [DDXMLDocument] = []
    private let owner = "owner@example.org"
    private let peer = "bot@example.org"
    private let namespace = "https://xabber.com/protocol/rewrite#notify"

    private func message(_ payload: String, from: String = "owner@example.org",
                         to: String = "owner@example.org/device", type: String = "headline") throws -> DDXMLElement {
        let doc = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' from='\(from)' to='\(to)' type='\(type)'>\(payload)</message>
        """, options: 0)
        documents.append(doc)
        return try XCTUnwrap(doc.rootElement())
    }

    private func parse(_ element: DDXMLElement, authenticated: Bool = true,
                       archive: LegacyCorrectionParser.Archive = .personal) -> LegacyCorrectionEvent? {
        LegacyCorrectionParser.parse(element, owner: owner, archive: archive, streamAuthenticated: authenticated)
    }

    func testPersonalNotificationsMapToTypedEvents() throws {
        for (element, expected) in [
            ("<retract-message xmlns='\(namespace)' conversation='\(peer)' type='urn:xabber:chat' id='id' version='v1'/>",
             LegacyCorrectionEvent.Kind.retractMessage(id: "id")),
            ("<retract-all xmlns='\(namespace)' conversation='\(peer)' type='regular' version='v2'/>",
             .retractAll),
            ("<invalidate xmlns='\(namespace)' conversation='\(peer)' type='urn:xabber:chat' version='v3'/>",
             .invalidate)
        ] {
            let event = try XCTUnwrap(parse(message(element)))
            XCTAssertEqual(event.kind, expected)
            XCTAssertEqual(event.owner, owner)
            XCTAssertEqual(event.archive, owner)
            XCTAssertEqual(event.conversation, peer)
        }
    }

    func testReplacePreservesInnerPayloadAndOriginalSourceID() throws {
        let payload = """
        <replace xmlns='\(namespace)' conversation='\(peer)' type='regular' id='archive-id' version='v'>
          <message xmlns='jabber:client' from='\(peer)/device' to='\(owner)'>
            <body xml:lang='ru'>Hello</body><origin-id xmlns='urn:xmpp:sid:0' id='original'/>
          </message>
        </replace>
        """
        let event = try XCTUnwrap(parse(message(payload)))
        guard case let .replace(id, xml) = event.kind else { return XCTFail("Expected replace") }
        XCTAssertEqual(id, "archive-id")
        XCTAssertTrue(xml.contains("xml:lang"))
        XCTAssertTrue(xml.contains("origin-id"))
    }

    func testGroupRetractUserHasSeparateAuthorityAndScope() throws {
        let group = "group@example.org"
        let payload = "<retract-user xmlns='\(namespace)' conversation='\(group)' type='urn:xabber:chat' id='member-id' version='v'/>"
        let groupMessage = try message(payload, from: group)
        let event = try XCTUnwrap(parse(groupMessage, archive: .group(group)))
        XCTAssertEqual(event.kind, .retractUser(id: "member-id"))
        XCTAssertEqual(event.archive, group)
        XCTAssertNil(parse(groupMessage))
    }

    func testSpoofsDuplicatesForeignNamespaceAndInvalidDataAreRejected() throws {
        let good = "<retract-message xmlns='\(namespace)' conversation='\(peer)' type='regular' id='id' version='v'/>"
        XCTAssertNil(parse(try message(good), authenticated: false))
        XCTAssertNil(parse(try message(good, from: "attacker@example.org")))
        XCTAssertNil(parse(try message(good, to: "other@example.org")))
        XCTAssertNil(parse(try message(good, type: "chat")))
        XCTAssertNil(parse(try message(good + good)))
        XCTAssertNil(parse(try message("<wrapper>\(good)</wrapper>")))
        XCTAssertNil(parse(try message(good.replacingOccurrences(of: namespace, with: "urn:foreign"))))
        XCTAssertNil(parse(try message(good.replacingOccurrences(of: "version='v'", with: "version=''"))))
        XCTAssertNil(parse(try message(good.replacingOccurrences(of: "type='regular'", with: "type='bogus'"))))
        XCTAssertNil(parse(try message(good.replacingOccurrences(of: peer, with: "\(peer)/resource"))))
    }

    func testReplaceRejectsWrongScopeAndMultipleMessages() throws {
        let before = "<replace xmlns='\(namespace)' conversation='\(peer)' type='regular' id='id' version='v'>"
        let nested = "<message xmlns='jabber:client' from='\(peer)' to='\(owner)'><body>Hi</body></message>"
        XCTAssertNil(parse(try message(before + nested + nested + "</replace>")))
        XCTAssertNil(parse(try message(before + "<message xmlns='jabber:client' from='other@example.org' to='\(owner)'/>" + "</replace>")))
        XCTAssertNil(parse(try message(before + "<message xmlns='urn:foreign' from='\(peer)' to='\(owner)'/>" + "</replace>")))
        let wrongID = "<message xmlns='jabber:client' from='\(peer)' to='\(owner)'><stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='wrong'/></message>"
        XCTAssertNil(parse(try message(before + wrongID + "</replace>")))
    }
}
