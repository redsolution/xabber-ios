import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

/// Exercise the same admission path as the notification manager. No account
/// connection, media download or group history is required.
enum MentionDetailFixture {
    static let owner = "viewer@example.test"
    static let group = "team@groups.example.test"

    static func copy(_ content: String) throws -> MentionNotificationCopy {
        let doc = try DDXMLDocument(xmlString: """
        <message xmlns='jabber:client' from='notifications.example.test' to='\(owner)' type='chat'>
          <stanza-id xmlns='urn:xmpp:sid:0' by='\(owner)' id='receipt'/>
          <notification xmlns='urn:xabber:xen:0' category='mention'>
            <mention xmlns='https://xabber.com/protocol/markup'>xmpp:\(group)?id=target</mention>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <message xmlns='jabber:client' from='\(group)' to='\(owner)' type='chat' id='inner'>
                <stanza-id xmlns='urn:xmpp:sid:0' by='\(group)' id='target'/>
                \(content)
              </message>
            </forwarded>
          </notification>
          <addresses xmlns='http://jabber.org/protocol/address'><address type='ofrom' jid='\(group)'/></addresses>
          <time xmlns='https://xabber.com/protocol/delivery' by='\(owner)' stamp='2026-03-24T11:00:00Z'/>
        </message>
        """, options: 0)
        let message = XMPPMessage(from: try XCTUnwrap(doc.rootElement()))
        let parsed = try XCTUnwrap(XMPPNotificationsManager.parsePayload(from: message, owner: owner,
            notificationService: "notifications.example.test"))
        return try XCTUnwrap(MentionNotificationCopy(parsed, owner: owner))
    }

    static func reference(_ kind: MessageReferenceStorageItem.Kind, _ fields: [String: Any]) -> MessageReferenceStorageItem {
        let item = MessageReferenceStorageItem()
        item.owner = owner
        item.kind = kind
        item.primary = UUID().uuidString
        item.metadata = fields
        return item
    }
}

@MainActor
final class MentionNotificationAttachmentTests: XCTestCase {
    private let owner = MentionDetailFixture.owner

    func testMissingWireSizeIsDistinctFromZero() throws {
        func file(_ size: String) throws -> MessageReferenceStorageItem {
            let xml = """
            <message xmlns='jabber:client' type='chat'>
              <body>https://files.test/doc</body>
              <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='22'>
                <file-sharing xmlns='https://xabber.com/protocol/files'>
                  <file><media-type>application/pdf</media-type><name>doc.pdf</name>\(size)</file>
                  <sources><uri>https://files.test/doc</uri></sources>
                </file-sharing>
              </reference>
            </message>
            """
            return try XCTUnwrap(parseReferences(try XMPPMessage(xmlString: xml), primary: "doc",
                jid: MentionDetailFixture.group, owner: owner).first)
        }
        XCTAssertNil(try file("").metadata?["size"])
        XCTAssertNil(try file("<size>bad</size>").metadata?["size"])
        XCTAssertEqual(try file("<size>0</size>").metadata?["size"] as? Int, 0)
    }
}

extension MentionNotificationAttachmentTests {
    private func items(_ refs: [MessageReferenceStorageItem]) -> [MentionAttachment] {
        MentionAttachment.items(refs, owner: owner, message: "original")
    }

    func testMixedOrderSafeFileNamesDurationAndRealSamples() throws {
        let pdf = MentionDetailFixture.reference(.media, ["name": "../x\\report.pdf", "size": 0, "media-type": "application/pdf"])
        let voice = MentionDetailFixture.reference(.voice, ["duration": 62, "pcm": "0.1 NaN 0.6"])
        let picture = MentionDetailFixture.reference(.media, ["media-type": "image/png"])
        picture.url = "https://files.test/photo"
        let location = MentionDetailFixture.reference(.geoloc, ["lat": "56.78", "lon": "12.34"])
        let result = items([pdf, voice, picture, location])
        XCTAssertEqual(result.count, 4)
        guard result.count == 4, case .file(let name, let size, _) = result[0],
              case .voice(let duration, let levels) = result[1], case .visual = result[2],
              case .location(let lat, let lon) = result[3] else { return XCTFail("Order changed") }
        XCTAssertEqual(name, "report.pdf")
        XCTAssertEqual(size, 0)
        XCTAssertEqual(duration, 62)
        XCTAssertEqual(levels, [0.1, 0.6])
        XCTAssertEqual(lat, 56.78)
        XCTAssertEqual(lon, 12.34)
        let message = MessageStorageItem()
        message.owner = owner
        let forward = MessageForwardsInlineStorageItem()
        forward.owner = owner
        forward.body = "Caption"
        forward.references.append(objectsIn: [pdf, voice, picture, location])
        message.inlineForwards.append(forward)
        let block = try XCTUnwrap(MentionForwardBlock.blocks(in: message).first)
        XCTAssertEqual(block.body, "Caption")
        XCTAssertEqual(block.attachments.count, 4)
    }

    func testXENAndNestedFilesHaveNoExportedURLs() throws {
        let doc = """
        <body>https://files.test/doc</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='22'>
          <file-sharing xmlns='https://xabber.com/protocol/files'>
            <file><media-type>application/pdf</media-type><name>../safe.pdf</name></file>
            <sources><uri>https://files.test/doc</uri></sources>
          </file-sharing>
        </reference>
        """
        let main = try MentionDetailFixture.copy(doc)
        XCTAssertTrue(main.body.isEmpty)
        guard case .file(let name, let bytes, _) = main.attachments.first else { return XCTFail() }
        XCTAssertEqual(name, "safe.pdf")
        XCTAssertNil(bytes)
        let nested = try MentionDetailFixture.copy("""
        <body>fallback</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='8'>
          <forwarded xmlns='urn:xmpp:forward:0'>
            <message xmlns='jabber:client' from='friend@example.test' to='\(owner)' type='chat'>\(doc)</message>
          </forwarded>
        </reference>
        """)
        XCTAssertEqual(nested.forwards.first?.attachments, main.attachments)
    }

    func testXENVoiceStickerAndCoordinatesUseTheSameProjection() throws {
        let voice = try MentionDetailFixture.copy("""
        <body>https://files.test/doc</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='22'>
          <voice-message xmlns='https://xabber.com/protocol/voice-messages'>
            <file-sharing xmlns='https://xabber.com/protocol/files'>
              <file><media-type>audio/ogg</media-type><duration>3</duration><meters>0.2 0.4</meters></file>
              <sources><uri>https://files.test/doc</uri></sources>
            </file-sharing>
          </voice-message>
        </reference>
        """)
        XCTAssertEqual(voice.attachments, [.voice(3, [0.2, 0.4])])
        let loc = try MentionDetailFixture.copy("""
        <body>geo:1,2</body>
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='7'>
          <geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>1</lat><lon>2</lon></geoloc>
        </reference>
        """)
        XCTAssertEqual(loc.attachments, [.location(1, 2)])
        let sticker = try MentionDetailFixture.copy("""
        <body>x</body>
        <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='1'>
          <sticker xmlns='https://xabber.com/protocol/stickers' name='hi'>
            <file-sharing xmlns='https://xabber.com/protocol/files'>
              <file><media-type>image/webp</media-type></file>
              <sources><uri>https://files.test/sticker</uri></sources>
            </file-sharing>
          </sticker>
        </reference>
        """)
        XCTAssertEqual(sticker.attachments, [.sticker(nil, URL(string: "https://files.test/sticker"))])
    }

    func testRestrictedContentAndUnknownMeasurementsDoNotLeakOrStartRequests() throws {
        let file = MentionDetailFixture.reference(.media, ["name": "secret", "size": 2300])
        file.isSensitive = true
        let hidden = MentionDetailFixture.reference(.media, ["name": "hidden"])
        hidden.isLocallyHiddenByReport = true
        let sticker = MentionDetailFixture.reference(.sticker, ["sticker-inline-thumbnail": "bad"])
        sticker.url = "file:///private/secret"
        let location = MentionDetailFixture.reference(.geoloc, ["lat": 99, "lon": 1])
        let voice = MentionDetailFixture.reference(.voice, [:])
        let result = items([file, hidden, sticker, voice, location])
        XCTAssertEqual(result.count, 4)
        XCTAssertFalse(String(describing: result).contains("secret"))
        XCTAssertTrue(result.contains(.voice(nil, [])))
        let view = MentionAttachmentStack()
        let stub = Loader()
        view.images = stub
        view.maps = stub
        view.allowsMap = { _ in false }
        view.show(result + [.location(1, 2)], owner: owner, message: "one", expanded: false) { true }
        XCTAssertEqual(stub.mapCount, 0)
        XCTAssertTrue(stub.requests.isEmpty)
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertFalse(view.arrangedSubviews.compactMap(\.accessibilityLabel).joined().contains("secret"))
    }

    func testReuseCancelsMapAndStickerAndLateResultCannotPaintNewRow() throws {
        let view = MentionAttachmentStack()
        let stub = Loader()
        view.images = stub
        view.maps = stub
        view.allowsMap = { _ in true }
        view.show([.location(1, 2), .sticker(nil, URL(string: "https://files.test/s"))],
            owner: owner, message: "one", expanded: true) { true }
        XCTAssertEqual(stub.mapCount, 1)
        XCTAssertEqual(stub.requests.map(\.isSticker), [true])
        XCTAssertEqual(stub.requests.first?.allowsImageConsent, false)
        stub.callback?(.failure(.loadFailed))
        view.show([], owner: owner, message: "two", expanded: false) { true }
        XCTAssertEqual(stub.cancelCount, 2)
        stub.mapCallback?(.success(.init(image: UIImage(), source: .loader)))
        XCTAssertTrue(view.arrangedSubviews.isEmpty)
    }

    private final class Loader: ChatThumbnailServing, ChatLocationSnapshotServing,
        ChatLocationSnapshotSubscription, ChatThumbnailSubscription {
        var requests = [ChatThumbnailRequest]()
        var mapCount = 0
        var cancelCount = 0
        var callback: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?
        var mapCallback: ((Result<ChatLocationSnapshotDelivery, ChatLocationSnapshotPipelineError>) -> Void)?
        func cancel() { cancelCount += 1 }
        func acquire(_ request: ChatThumbnailRequest, consumer: ChatThumbnailConsumer,
                     completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?) -> ChatThumbnailSubscription {
            requests.append(request)
            callback = completion
            return self
        }
        func acquire(_ request: ChatLocationSnapshotRequest, consumer: ChatLocationSnapshotConsumer,
                     completion: ((Result<ChatLocationSnapshotDelivery, ChatLocationSnapshotPipelineError>) -> Void)?) -> ChatLocationSnapshotSubscription {
            mapCount += 1
            mapCallback = completion
            return self
        }
    }
}

extension MentionNotificationAttachmentTests {
    func testCompactFallbackAndCommentRemainAvailableForCopy() {
        let card = MentionNotificationCard(group: nil, participantID: nil, avatar: nil,
            title: "", body: "Caption\nFile\nContact", runs: [], caption: "Caption", hasContact: true)
        let visible = card.displayingAttachments(true)
        XCTAssertEqual(visible.body.components(separatedBy: "\n").count, 2)
        XCTAssertTrue(visible.body.hasPrefix("Caption\n"))
        XCTAssertEqual(card.formattedBody().string, "Caption\nFile\nContact")
        XCTAssertEqual(card.displayingAttachments(false).body, card.body)
    }

    func testValidInlineStickerNeverRequestsRemoteImage() throws {
        let data = UIGraphicsImageRenderer(size: .init(width: 4, height: 4)).pngData { renderer in
            renderer.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let sticker = MentionDetailFixture.reference(.sticker, ["sticker-inline-thumbnail": data.base64EncodedString()])
        sticker.url = "https://files.test/sticker"
        let view = MentionAttachmentStack()
        let stub = Loader()
        view.images = stub
        for expanded in [false, true] {
            view.show(items([sticker]), owner: owner, message: "one", expanded: expanded) { true }
            XCTAssertNotNil((view.arrangedSubviews.first as? UIImageView)?.image)
            XCTAssertTrue(stub.requests.isEmpty)
        }
    }
}
