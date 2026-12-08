import Foundation
import XMPPFramework

struct ContactLastActivitySample {
    let secondsAtReceipt: TimeInterval
    let receivedAt: TimeInterval
    let lastSeenAt: Date
}

/// One instance per account. Requests, stream callbacks, and timeouts run on the account queue.
final class ContactLastActivity {
    private static let namespace = "jabber:iq:last"
    private static let timeout: TimeInterval = 10
    private static let cacheLifetime: TimeInterval = 60

    typealias Completion = (ContactLastActivitySample?) -> Void

    private struct Request {
        let id: String
        let stream: XMPPStream
        let deadline: TimeInterval
        let timeout: AccountConnectionResilienceCancellable
        var completions: [Completion]
    }

    let scheduler: AccountConnectionResilienceScheduling
    private let owner: String
    private let date: () -> Date
    private var requests: [String: Request] = [:]
    private var cache: [String: ContactLastActivitySample] = [:]

    init(owner: String, scheduler: AccountConnectionResilienceScheduling, date: @escaping () -> Date) {
        self.owner = owner
        self.scheduler = scheduler
        self.date = date
    }

    func request(for contact: String, stream: XMPPStream, send: (XMPPIQ) -> Bool,
                 completion: @escaping Completion) {
        guard let jid = XMPPJID(string: contact)?.bareJID, jid.user != nil, jid.bare != owner,
              stream.isAuthenticated else {
            completion(nil)
            return
        }

        let key = jid.bare
        let now = scheduler.now
        cache = cache.filter { now - $0.value.receivedAt < Self.cacheLifetime }
        if let sample = cache[key] {
            completion(sample)
            return
        }
        if let request = requests[key] {
            if request.stream === stream, now < request.deadline {
                requests[key]?.completions.append(completion)
                return
            }
            finish(key)
        }

        let id = UUID().uuidString
        let timeout = scheduler.schedule(after: Self.timeout) { [weak self] in
            guard let self, self.requests[key]?.id == id else { return }
            self.finish(key)
        }
        requests[key] = Request(id: id, stream: stream, deadline: now + Self.timeout,
                                timeout: timeout, completions: [completion])
        let query = DDXMLElement(name: "query", xmlns: Self.namespace)
        let iq = XMPPIQ(iqType: .get, to: jid, elementID: id, child: query)
        if !send(iq) {
            finish(key)
        }
    }

    func read(_ iq: XMPPIQ, from stream: XMPPStream) -> Bool {
        guard iq.isResultIQ || iq.isErrorIQ,
              let contact = iq.from?.full,
              let request = requests[contact], request.stream === stream, iq.elementID == request.id,
              iq.to == nil || iq.to?.bare == owner else {
            return false
        }
        let now = scheduler.now
        if now >= request.deadline {
            finish(contact)
            return false
        }

        let sample = iq.isResultIQ ? parse(iq, receivedAt: now) : nil
        finish(contact, sample: sample)
        return true
    }

    func sendFailed(_ iq: XMPPIQ, on stream: XMPPStream) {
        guard let contact = iq.to?.full, let request = requests[contact],
              request.stream === stream, iq.elementID == request.id else { return }
        finish(contact)
    }

    func contactBecameAvailable(_ jid: String) {
        cache.removeValue(forKey: jid)
        finish(jid)
    }

    func clearSession() {
        cache.removeAll()
        for jid in Array(requests.keys) {
            finish(jid)
        }
    }

    private func parse(_ iq: XMPPIQ, receivedAt: TimeInterval) -> ContactLastActivitySample? {
        guard let query = iq.element(forName: "query", xmlns: Self.namespace),
              let value = query.attributeStringValue(forName: "seconds"),
              let seconds = UInt64(value) else { return nil }
        let age = TimeInterval(seconds)
        let lastSeenAt = date().addingTimeInterval(-age)
        guard lastSeenAt >= Date.distantPast else { return nil }
        return ContactLastActivitySample(secondsAtReceipt: age, receivedAt: receivedAt, lastSeenAt: lastSeenAt)
    }

    private func finish(_ jid: String, sample: ContactLastActivitySample? = nil) {
        guard let request = requests.removeValue(forKey: jid) else { return }
        request.timeout.cancel()
        if let sample {
            cache[jid] = sample
        }
        request.completions.forEach { $0(sample) }
    }
}
