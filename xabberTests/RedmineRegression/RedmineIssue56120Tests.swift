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
    private var clock: LastActivityTestClock!
    private var controller: ContactInfoViewController!
    private var owner = ""
    private let contact = "contact@example.test"
    private let receiptDate = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        originalConfiguration = Realm.Configuration.defaultConfiguration
        originalUsers = AccountManager.shared.users
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "RedmineIssue56120Tests-\(UUID().uuidString)"
        )
        realm = try WRealm.safe()
        owner = "owner-\(UUID().uuidString.lowercased())@example.test"
        clock = LastActivityTestClock()
        let receiptDate = self.receiptDate
        account = Account(
            jid: owner,
            queue: DispatchQueue(label: "Redmine56120-\(UUID())"),
            lastActivityScheduler: clock,
            lastActivityDate: { receiptDate }
        )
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
        closeContactCard()
        account?.vcards.clearSession()
        account?.xmppTaskScheduler.reset()
        account?.queue.sync {}
        AccountManager.shared.users = originalUsers
        account = nil
        stream = nil
        clock = nil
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
        try addResource(owner: owner, resource: "desktop", status: .offline)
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
        try addResource(owner: owner, resource: "desktop", status: .offline)
        try addResource(owner: owner, resource: "phone", status: .away)
        try openContactCard()
        XCTAssertFalse(waitUntil(timeout: 0.5) { self.stream.lastActivityRequest != nil })
        XCTAssertNil(lastSeenFooterText())
    }

    func testCardOpenedWithFullJIDQueriesBareJIDAndIgnoresUnrelatedResource() throws {
        try addResource(owner: owner, jid: "unrelated@example.test", resource: "desktop", status: .online)
        try openContactCard(jid: "\(contact)/phone")
        let request = try requireLastActivityRequest()
        XCTAssertEqual(request.attributeStringValue(forName: "to"), contact)
    }

    func testForeignContactReplyCannotConsumeMatchingRequestID() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        let result = "<query xmlns='jabber:iq:last' seconds='0'/>"
        XCTAssertFalse(try deliverResponse(to: request, from: "unrelated@example.test", response: result,
                                           requireHandled: false))
        XCTAssertFalse(try deliverResponse(to: request, recipient: "other@example.test/ios", response: result,
                                           requireHandled: false))
        XCTAssertFalse(try deliverResponse(to: request, on: LastActivityRecordingStream(), response: result,
                                           requireHandled: false))
        try deliverResponse(to: request, response: result)
        let expected = "last seen just now".localizeString(id: "last_seen_now", arguments: [])
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == expected })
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
        XCTAssertEqual(lastSeenFooterText(), offlineText)
        XCTAssertFalse(try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>",
                                           requireHandled: false))
    }

    func testMalformedLastActivityDoesNotShowInventedTime() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='invalid'/>")
        XCTAssertEqual(lastSeenFooterText(), offlineText)
    }

    func testWrongNamespaceDoesNotShowLastActivity() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        try deliverResponse(to: request, response: "<query xmlns='urn:unrelated' seconds='0'/>")
        XCTAssertEqual(lastSeenFooterText(), offlineText)
    }

    func testUnansweredLastActivityDoesNotShowInventedTime() throws {
        try openContactCard()
        let request = try requireLastActivityRequest()
        XCTAssertEqual(lastSeenFooterText(), offlineText)
        advanceClock(by: 10)
        XCTAssertFalse(try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>",
                                           requireHandled: false))
        XCTAssertEqual(lastSeenFooterText(), offlineText)
    }

    func testLateOfflineResultDoesNotShowLastSeenAfterResourceBecomesOnline() throws {
        try addResource(owner: owner, resource: "phone", status: .offline)
        try openContactCard()
        let request = try requireLastActivityRequest()
        try setResourceStatus(owner: owner, resource: "phone", status: .online)
        try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>",
                            requireHandled: false)
        let justNow = "last seen just now".localizeString(id: "last_seen_now", arguments: [])
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == nil })
        try setResourceStatus(owner: owner, resource: "phone", status: .offline)
        XCTAssertTrue(waitUntil(timeout: 2) { self.stream.lastActivityRequests.count == 2 })
        XCTAssertFalse(try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>",
                                           requireHandled: false))
        XCTAssertEqual(lastSeenFooterText(), offlineText)
        let newRequest = try XCTUnwrap(stream.lastActivityRequests.last)
        try deliverResponse(to: newRequest, response: "<query xmlns='jabber:iq:last' seconds='0'/>")
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == justNow })
    }

    func testBecomingAvailableRemovesDisplayedTimeAndInvalidatesCachedReply() throws {
        try addResource(owner: owner, resource: "phone", status: .offline)
        try openContactCard()
        let request = try requireLastActivityRequest()
        try deliverResponse(to: request, response: "<query xmlns='jabber:iq:last' seconds='0'/>")
        let justNow = "last seen just now".localizeString(id: "last_seen_now", arguments: [])
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == justNow })

        try setResourceStatus(owner: owner, resource: "phone", status: .dnd)
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == nil })

        try setResourceStatus(owner: owner, resource: "phone", status: .offline)
        XCTAssertTrue(waitUntil(timeout: 2) { self.stream.lastActivityRequests.count == 2 })
        XCTAssertEqual(lastSeenFooterText(), offlineText)
    }

    func testCachedReplyAgesAndExpiresAfterSixtySeconds() throws {
        try openContactCard()
        let first = try requireLastActivityRequest()
        try deliverResponse(to: first, response: "<query xmlns='jabber:iq:last' seconds='120'/>")
        let justNow = "last seen just now".localizeString(id: "last_seen_now", arguments: [])
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == justNow })

        advanceClock(by: 1)
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == self.relativeText(DateComponents(minute: -2)) })

        advanceClock(by: 58)
        closeContactCard()
        try openContactCard()
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == self.relativeText(DateComponents(minute: -2)) })
        XCTAssertEqual(stream.lastActivityRequests.count, 1)

        advanceClock(by: 1)
        closeContactCard()
        try openContactCard()
        XCTAssertTrue(waitUntil(timeout: 2) { self.stream.lastActivityRequests.count == 2 })
        XCTAssertEqual(lastSeenFooterText(), offlineText)
    }

    func testLastSeenChangesAtHourDayAndWeekBoundaries() throws {
        try openContactCard()
        let first = try requireLastActivityRequest()
        try deliverResponse(to: first, response: "<query xmlns='jabber:iq:last' seconds='3599'/>")
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == self.relativeText(DateComponents(minute: -59)) })

        advanceClock(by: 1)
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == self.relativeText(DateComponents(hour: -1)) })

        advanceClock(by: 86_400 - 3600)
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == self.relativeText(DateComponents(day: -1), style: .named) })

        advanceClock(by: 86_400)
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == self.relativeText(DateComponents(day: -2)) })

        advanceClock(by: 5 * 86_400)
        let date = receiptDate.addingTimeInterval(-3599)
        let dateText = L10n.formatters.dateFormatter(dateStyle: .medium).string(from: date)
        let expected = "last seen %@".localizeString(id: "last_seen_date", arguments: [dateText])
        XCTAssertTrue(waitUntil(timeout: 2) { self.lastSeenFooterText() == expected })
    }

    private var offlineText: String {
        "Offline".localizeString(id: "groupchat_status_offline", arguments: [])
    }

    private func relativeText(_ components: DateComponents,
                              style: RelativeDateTimeFormatter.DateTimeStyle = .numeric) -> String {
        let time = L10n.formatters.relativeDateTimeFormatter(dateTimeStyle: style).localizedString(from: components)
        return "last seen %@".localizeString(id: "last_seen_date", arguments: [time])
    }

    private func advanceClock(by seconds: TimeInterval) {
        account.queue.sync { clock.advance(by: seconds) }
    }

    private func closeContactCard() {
        controller?.beginAppearanceTransition(false, animated: false)
        controller?.endAppearanceTransition()
        controller?.unsubscribe()
        controller = nil
    }

    private func openContactCard(jid: String? = nil) throws {
        controller = ContactInfoViewController()
        controller.owner = owner
        controller.jid = jid ?? contact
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

    @discardableResult
    private func deliverResponse(to request: DDXMLElement, type: String = "result", from: String? = nil,
                                 recipient: String? = nil, on sender: XMPPStream? = nil,
                                 response: String, requireHandled: Bool = true) throws -> Bool {
        let id = try XCTUnwrap(request.attributeStringValue(forName: "id"))
        let iq = try XMPPIQ(xmlString: """
        <iq type='\(type)' id='\(id)' from='\(from ?? contact)' to='\(recipient ?? "\(owner)/ios")'>\(response)</iq>
        """)
        let handled = account.queue.sync { account.xmppStream(sender ?? stream, didReceive: iq) }
        if requireHandled {
            XCTAssertTrue(handled, "The correlated Last Activity response must be accepted by the account")
        }
        return handled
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

    private func addResource(owner: String, jid: String? = nil, resource: String, status: ResourceStatus) throws {
        let jid = jid ?? contact
        let item = ResourceStorageItem()
        item.primary = ResourceStorageItem.genPrimary(jid: jid, owner: owner, resource: resource)
        item.owner = owner
        item.jid = jid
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
        lastActivityRequests.first
    }

    var lastActivityRequests: [DDXMLElement] {
        elements.filter { $0.element(forName: "query", xmlns: "jabber:iq:last") != nil }
    }

    private var elements: [DDXMLElement] {
        lock.lock()
        defer { lock.unlock() }
        return sent
    }
}

private final class LastActivityTestClock: AccountConnectionResilienceScheduling {
    private final class Scheduled: AccountConnectionResilienceCancellable {
        let deadline: TimeInterval
        let item: DispatchWorkItem

        init(deadline: TimeInterval, action: @escaping () -> Void) {
            self.deadline = deadline
            item = DispatchWorkItem(block: action)
        }

        func cancel() { item.cancel() }
    }

    private let lock = NSLock()
    private var time: TimeInterval = 100
    private var scheduled: [Scheduled] = []

    var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return time
    }

    func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) -> AccountConnectionResilienceCancellable {
        lock.lock()
        defer { lock.unlock() }
        let job = Scheduled(deadline: time + delay, action: block)
        scheduled.append(job)
        return job
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        time += seconds
        let due = scheduled.filter { $0.deadline <= time }
        scheduled.removeAll { $0.deadline <= time }
        lock.unlock()
        for job in due.sorted(by: { $0.deadline < $1.deadline }) where !job.item.isCancelled {
            job.item.perform()
        }
    }
}
