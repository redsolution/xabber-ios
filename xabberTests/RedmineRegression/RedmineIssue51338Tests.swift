import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

final class RedmineIssue51338Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/51338
    private let owner = "romeo@example.org"
    private let otherOwner = "mercutio@example.org"
    private let contact = "juliet@example.org"
    private let avatarID = "avatar-51338-hash"
    private let originalURL = "https://avatars.example.org/original.png"
    private let smallURL = "https://avatars.example.org/avatar-128.png"
    private let largeURL = "https://avatars.example.org/avatar-512.png"
    private var previousConfiguration: Realm.Configuration!

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "RedmineIssue51338Tests-\(UUID().uuidString)"
        )
    }

    override func tearDownWithError() throws {
        Realm.Configuration.defaultConfiguration = previousConfiguration
        try super.tearDownWithError()
    }

    func testRedmineIssue51338_contactsRegression() throws {
        let realm = try WRealm.safe()
        let roster = makeRoster(owner: owner, legacyAvatar: "legacy-owner-avatar")
        let otherRoster = makeRoster(owner: otherOwner, legacyAvatar: "legacy-other-avatar")
        try realm.write { realm.add([roster, otherRoster], update: .modified) }
        let manager = XmppAvatarManager(withOwner: owner)
        let metadata = try publishedMetadata(thumbnails: [
            (smallURL, 128), (largeURL, 512)
        ])

        XCTAssertTrue(manager.readMessage(metadata))
        let firstTimestamp = roster.avatarUpdatedTS
        XCTAssertTrue(manager.readMessage(metadata))

        XCTAssertEqual(roster.jid, contact, "A full-JID event must update its bare roster JID")
        XCTAssertEqual(roster.oldschoolAvatarKey, avatarID)
        XCTAssertEqual(roster.avatarMaxUrl, largeURL)
        XCTAssertEqual(roster.avatarMinUrl, smallURL)
        XCTAssertEqual(roster.avatarUrl, largeURL)
        XCTAssertEqual(roster.avatarUpdatedTS, firstTimestamp, "Repeated metadata must not change stored avatar state")
        XCTAssertEqual(otherRoster.oldschoolAvatarKey, "legacy-other-avatar")
        XCTAssertNil(otherRoster.avatarMaxUrl)
        XCTAssertNil(otherRoster.avatarMinUrl)
        XCTAssertEqual(otherRoster.avatarUrl, "legacy-other-avatar")
        XCTAssertEqual(realm.objects(RosterStorageItem.self).filter("jid == %@", contact).count, 2)
    }

    func testOwnMetadataRestoresOriginalURLInsteadOfUnavailableThumbnail() throws {
        let realm = try WRealm.safe()
        let account = AccountStorageItem()
        account.jid = owner
        account.oldschoolAvatarKey = avatarID
        account.avatarMaxUrl = largeURL
        account.avatarMinUrl = smallURL
        try realm.write { realm.add(account) }
        let manager = XmppAvatarManager(withOwner: owner)
        let metadata = try publishedMetadata(thumbnails: [(smallURL, 128), (largeURL, 512)])
        let item = try XCTUnwrap(metadata.element(forName: "event", xmlns: "http://jabber.org/protocol/pubsub#event")?
            .element(forName: "items")?.element(forName: "item"))

        XCTAssertTrue(manager.readFromPubSubMetadata(jid: owner, pubsub: item))
        XCTAssertEqual(account.avatarMaxUrl, originalURL)
        XCTAssertEqual(account.avatarUrl, originalURL)
        XCTAssertEqual(account.avatarMinUrl, smallURL)
        let timestamp = account.avatarUpdatedTS
        XCTAssertTrue(manager.readFromPubSubMetadata(jid: owner, pubsub: item))
        XCTAssertEqual(account.avatarUpdatedTS, timestamp)
    }

    func testMetadataWithoutThumbnailsUsesOriginalAvatarURL() throws {
        let realm = try WRealm.safe()
        let roster = makeRoster(owner: owner, legacyAvatar: "old-avatar")
        try realm.write { realm.add(roster) }
        let manager = XmppAvatarManager(withOwner: owner)

        XCTAssertTrue(manager.readMessage(try publishedMetadata(thumbnails: [])))

        XCTAssertEqual(roster.oldschoolAvatarKey, avatarID)
        XCTAssertEqual(roster.avatarMaxUrl, originalURL)
        XCTAssertNil(roster.avatarMinUrl)
        XCTAssertEqual(roster.avatarUrl, originalURL)
    }

    func testMetadataWithOnlySmallThumbnailKeepsOriginalAndSmallURL() throws {
        let realm = try WRealm.safe()
        let roster = makeRoster(owner: owner, legacyAvatar: "old-avatar")
        try realm.write { realm.add(roster) }
        let manager = XmppAvatarManager(withOwner: owner)

        XCTAssertTrue(manager.readMessage(try publishedMetadata(thumbnails: [(smallURL, 128)])))

        XCTAssertEqual(roster.avatarMaxUrl, originalURL)
        XCTAssertEqual(roster.avatarMinUrl, smallURL)
        XCTAssertEqual(roster.avatarUrl, originalURL)
    }

    func testUnrelatedPubSubNodeDoesNotChangeStoredAvatar() throws {
        let realm = try WRealm.safe()
        let roster = makeRoster(owner: owner, legacyAvatar: "old-avatar")
        try realm.write { realm.add(roster) }
        let manager = XmppAvatarManager(withOwner: owner)
        let message = try makeMessage("""
        <message type='headline' from='\(contact)/desktop' to='\(owner)/ios'>
          <event xmlns='http://jabber.org/protocol/pubsub#event'>
            <items node='urn:xmpp:avatar:data'><item id='ignored'/></items>
          </event>
        </message>
        """)

        XCTAssertFalse(manager.readMessage(message))
        XCTAssertEqual(roster.avatarUrl, "old-avatar")
        XCTAssertNil(roster.avatarMaxUrl)
        XCTAssertNil(roster.avatarMinUrl)
    }

    private func publishedMetadata(thumbnails: [(String, Int)]) throws -> XMPPMessage {
        let payload: [String: Any] = [
            "file": originalURL,
            "hash": avatarID,
            "name": "avatar.png",
            "quota": 100_000,
            "used": 1_000,
            "size": 1_000,
            "thumbnails": thumbnails.map { url, width in
                ["url": url, "width": width, "height": width] as [String: Any]
            }
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let response = try JSONDecoder().decode(AvatarUploadManager.AvatarResponse.self, from: data)
        let iq = AvatarUploadManager(withOwner: contact).makeImageMetadataIQ(
            avatar: response, to: nil, elementID: "avatar-51338"
        )
        let item = try XCTUnwrap(
            iq.element(forName: "pubsub", xmlns: "http://jabber.org/protocol/pubsub")?
                .element(forName: "publish")?.element(forName: "item")
        )
        return try makeMessage("""
        <message type='headline' from='\(contact)/mobile' to='\(owner)/ios'>
          <event xmlns='http://jabber.org/protocol/pubsub#event'>
            <items node='urn:xmpp:avatar:metadata'>\(item.xmlString)</items>
          </event>
        </message>
        """)
    }

    private func makeRoster(owner: String, legacyAvatar: String) -> RosterStorageItem {
        let item = RosterStorageItem()
        item.primary = RosterStorageItem.genPrimary(jid: contact, owner: owner)
        item.owner = owner
        item.jid = contact
        item.username = "Juliet"
        item.oldschoolAvatarKey = legacyAvatar
        return item
    }

    private func makeMessage(_ xml: String) throws -> XMPPMessage {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        return XMPPMessage(from: try XCTUnwrap(document.rootElement()))
    }
}
