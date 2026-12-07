import XCTest
import UIKit
import RealmSwift
import XMPPFramework
@testable import xabber

@MainActor
final class RedmineIssue56120Tests: XCTestCase {
    // Regression coverage for https://redmine.redsolution.ru/issues/56120
    private var originalConfiguration: Realm.Configuration!
    private var originalUsers: [Account] = []
    private var realm: Realm!
    private var account: Account!
    private var stream: LastActivityRecordingStream!
    private var controller: ContactInfoViewController!
    private var owner = ""
    private let contact = "contact@example.test"

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalConfiguration = Realm.Configuration.defaultConfiguration
        originalUsers = AccountManager.shared.users
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "RedmineIssue56120Tests-\(UUID().uuidString)"
        )
        realm = try WRealm.safe()
        owner = "owner-\(UUID().uuidString.lowercased())@example.test"
        account = Account(jid: owner, queue: DispatchQueue(label: "Redmine56120-\(UUID())"))
        stream = LastActivityRecordingStream()
        stream.myJID = XMPPJID(string: owner)
        account.xmppStream = stream
        AccountManager.shared.users.append(account)
        try realm.write {
            let item = AccountStorageItem()
            item.jid = owner
            item.enabled = true
            realm.add(item)
            let roster = RosterStorageItem()
            roster.primary = RosterStorageItem.genPrimary(jid: contact, owner: owner)
            roster.owner = owner
            roster.jid = contact
            realm.add(roster)
        }
        account.sendReadiness.markStreamManagementEnabled()
    }

    override func tearDownWithError() throws {
        controller?.beginAppearanceTransition(false, animated: false)
        controller?.endAppearanceTransition()
        controller?.unsubscribe()
        controller = nil
        account?.vcards.clearSession()
        account?.xmppTaskScheduler.reset()
        account?.queue.sync {}
        AccountManager.shared.users = originalUsers
        account = nil
        stream = nil
        realm = nil
        Realm.Configuration.defaultConfiguration = originalConfiguration
        try super.tearDownWithError()
    }

    func testOfflineContactRequestsLastActivityForBareJID() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        XCTAssertEqual(request.attributeStringValue(forName: "type"), "get")
        XCTAssertEqual(request.attributeStringValue(forName: "to"), contact)
        XCTAssertNotNil(request.attributeStringValue(forName: "id"))
    }

    func testStoredOfflineResourceStillRequestsLastActivity() throws {
        try addResource(owner: owner, resource: "phone", status: .offline)
        try openContactCard()
        let request = try requireLastActivityRequest()
        XCTAssertEqual(request.attributeStringValue(forName: "to"), contact)
    }

    func testOtherAccountsOnlineResourceDoesNotSuppressOfflineContactQuery() throws {
        try addResource(owner: "other@example.test", resource: "other-phone", status: .online)
        try addResource(owner: owner, resource: "phone", status: .offline)
        try openContactCard()
        let request = try requireLastActivityRequest()
        XCTAssertEqual(request.attributeStringValue(forName: "to"), contact)
    }

    func testOnlineResourceDoesNotShowLastSeenOrRequestLastActivity() throws {
        try addResource(owner: owner, resource: "phone", status: .away)
        try openContactCard()
        XCTAssertFalse(waitUntil(timeout: 0.5) { self.stream.lastActivityRequest != nil })
        XCTAssertNil(lastSeenFooterText())
    }

    func testOfflineResultShowsLocalizedLastSeenBelowXMPPID() throws {
        try addResource(owner: owner, resource: "phone", status: .offline)
        try openContactCard()
        let request = try requireLastActivityRequest()
        try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>")
        let expected = "last seen just now".localizeString(id: "last_seen_now", arguments: [])
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == expected },
                      "A successful Last Activity response must be displayed under XMPP ID")
    }

    func testForbiddenLastActivityDoesNotShowInventedTime() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        try deliverResponse(to: request, type: "error", response: """
        <query xmlns='jabber:iq:last'/><error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error>
        """)
        let footer = lastSeenFooterText()
        let offline = "Offline".localizeString(id: "groupchat_status_offline", arguments: [])
        XCTAssertTrue(footer == nil || footer == offline,
                      "A denied request must not fabricate a last-seen timestamp")
    }

    func testMalformedLastActivityDoesNotShowInventedTime() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='invalid'/>",
                            requireHandled: false)
        let footer = lastSeenFooterText()
        let offline = "Offline".localizeString(id: "groupchat_status_offline", arguments: [])
        XCTAssertTrue(footer == nil || footer == offline,
                      "An invalid seconds value must not produce a last-seen timestamp")
    }

    func testUnansweredLastActivityDoesNotShowInventedTime() throws {
        try openContactCard()
        _ = try requireLastActivityRequest()
        let footer = lastSeenFooterText()
        let offline = "Offline".localizeString(id: "groupchat_status_offline", arguments: [])
        XCTAssertTrue(footer == nil || footer == offline,
                      "A pending request must not invent a last-seen timestamp")
    }

    func testLateOfflineResultDoesNotShowLastSeenAfterResourceBecomesOnline() throws {
        try addResource(owner: owner, resource: "phone", status: .offline)
        try openContactCard()
        let request = try requireLastActivityRequest()
        try setResourceStatus(owner: owner, resource: "phone", status: .online)
        try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>")
        let justNow = "last seen just now".localizeString(id: "last_seen_now", arguments: [])
        XCTAssertFalse(waitUntil(timeout: 0.5) { self.lastSeenFooterText() == justNow },
                       "A stale offline response must not be shown after the contact becomes online")
    }

    private func openContactCard() throws {
        controller = ContactInfoViewController()
        controller.owner = owner
        controller.jid = contact
        controller.loadViewIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        XCTAssertTrue(waitUntil(timeout: 2) { self.xmppIDSection != nil },
                      "The real contact card must finish building its XMPP ID section")
        XCTAssertTrue(waitUntil(timeout: 2) { self.stream.didSendVCardRequest },
                      "The fake authenticated stream must carry the card's ordinary vCard request")
    }

    private var xmppIDSection: Int? {
        controller.datasource.firstIndex { section in
            section.childs.contains { $0.kind == .jid }
        }
    }

    private func requireLastActivityRequest() throws -> DDXMLElement {
        _ = waitUntil(timeout: 1) { self.stream.lastActivityRequest != nil }
        return try XCTUnwrap(stream.lastActivityRequest,
                             "An offline contact must trigger an XEP-0012 Last Activity request")
    }

    private func deliverResponse(to request: DDXMLElement, type: String = "result", response: String,
                                 requireHandled: Bool = true) throws {
        let id = try XCTUnwrap(request.attributeStringValue(forName: "id"))
        let iq = try XMPPIQ(xmlString: """
        <iq type='\(type)' id='\(id)' from='\(contact)' to='\(owner)/ios'>\(response)</iq>
        """)
        let handled = account.xmppStream(stream, didReceive: iq)
        if requireHandled {
            XCTAssertTrue(handled, "The correlated Last Activity response must be accepted by the account")
        }
    }

    private func lastSeenFooterText() -> String? {
        guard let section = xmppIDSection else { return nil }
        let table = controller.tableView
        if let text = table.dataSource?.tableView?(table, titleForFooterInSection: section),
           !text.isEmpty {
            return text
        }
        guard let view = table.delegate?.tableView?(table, viewForFooterInSection: section) else {
            return nil
        }
        return labelText(in: view)
    }

    private func labelText(in view: UIView) -> String? {
        if let label = view as? UILabel, let text = label.text, !text.isEmpty { return text }
        for child in view.subviews {
            if let text = labelText(in: child) { return text }
        }
        return nil
    }

    private func addResource(owner: String, resource: String, status: ResourceStatus) throws {
        let item = ResourceStorageItem()
        item.primary = ResourceStorageItem.genPrimary(jid: contact, owner: owner, resource: resource)
        item.owner = owner
        item.jid = contact
        item.resource = resource
        item.status = status
        try realm.write { realm.add(item, update: .modified) }
    }

    private func setResourceStatus(owner: String, resource: String, status: ResourceStatus) throws {
        let primary = ResourceStorageItem.genPrimary(jid: contact, owner: owner, resource: resource)
        let item = try XCTUnwrap(realm.object(ofType: ResourceStorageItem.self, forPrimaryKey: primary))
        try realm.write { item.status = status }
    }

    private func waitUntil(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }
}

private final class LastActivityRecordingStream: XMPPStream {
    private let lock = NSLock()
    private var sent: [DDXMLElement] = []

    override var isAuthenticated: Bool { true }
    override var isConnected: Bool { true }

    override func send(_ element: DDXMLElement) {
        lock.lock()
        sent.append(element.copy() as! DDXMLElement)
        lock.unlock()
    }

    var didSendVCardRequest: Bool {
        elements.contains { $0.element(forName: "vCard", xmlns: "vcard-temp") != nil }
    }

    var lastActivityRequest: DDXMLElement? {
        elements.first { $0.element(forName: "query", xmlns: "jabber:iq:last") != nil }
    }

    private var elements: [DDXMLElement] {
        lock.lock()
        defer { lock.unlock() }
        return sent
    }
}
