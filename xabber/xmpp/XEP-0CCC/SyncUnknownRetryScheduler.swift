import Foundation

/// A retry identity is scoped to one authenticated stream generation. Stanza
/// and message identifiers are opaque, so equality uses their exact bytes.
struct SyncUnknownReadRetryKey: Hashable {
    let owner: String
    let jid: String
    let primary: String
    let stanzaID: String
    let generation: UInt64

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation &&
        lhs.owner.utf8.elementsEqual(rhs.owner.utf8) &&
        lhs.jid.utf8.elementsEqual(rhs.jid.utf8) &&
        lhs.primary.utf8.elementsEqual(rhs.primary.utf8) &&
        lhs.stanzaID.utf8.elementsEqual(rhs.stanzaID.utf8)
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(Data(owner.utf8)); hasher.combine(Data(jid.utf8))
        hasher.combine(Data(primary.utf8)); hasher.combine(Data(stanzaID.utf8))
        hasher.combine(generation)
    }
}

/// Bounded in-flight and waiting work. Rejected work remains the caller's
/// durable intent and must be resubmitted on a later external wakeup.
final class SyncUnknownRetryScheduler {
    enum Outcome { case resolved, retry }
    typealias Completion = (Outcome) -> Void
    typealias Work = (@escaping Completion) -> Void
    typealias ScheduleAfter = (TimeInterval, @escaping () -> Void) -> Void
    private enum State { case waiting, running(UInt64), delayed(UInt64) }
    private struct Entry { var attempts: Int; var state: State; let work: Work }
    private let lock = NSLock()
    private let maxActive: Int
    private let maxWaiting: Int
    private let maxAttempts: Int
    private let maxExhausted: Int
    private let timeout: TimeInterval
    private let retryDelay: TimeInterval
    private let scheduleAfter: ScheduleAfter
    private var entries: [SyncUnknownReadRetryKey: Entry] = [:]
    private var waiting: [SyncUnknownReadRetryKey] = []
    private var exhausted: Set<SyncUnknownReadRetryKey> = []
    private var retiredThrough: [Data: UInt64] = [:]
    private var running = 0
    private var nextToken: UInt64 = 0

    init(maxActive: Int, maxWaiting: Int, maxAttempts: Int, maxExhausted: Int = 4096, timeout: TimeInterval,
         retryDelay: TimeInterval, scheduleAfter: @escaping ScheduleAfter) {
        self.maxActive = max(1, maxActive)
        self.maxWaiting = max(0, maxWaiting)
        self.maxAttempts = max(1, maxAttempts)
        self.maxExhausted = max(1, maxExhausted)
        self.timeout = max(0, timeout)
        self.retryDelay = max(0, retryDelay)
        self.scheduleAfter = scheduleAfter
    }

    @discardableResult
    func submit(key: SyncUnknownReadRetryKey, work: @escaping Work) -> Bool {
        lock.lock()
        guard key.generation > (retiredThrough[Data(key.owner.utf8)] ?? 0) else {
            lock.unlock(); return false
        }
        if entries[key] != nil { lock.unlock(); return true }
        guard !exhausted.contains(key) else { lock.unlock(); return false }
        // Never evict an exhausted key and accidentally reopen its budget.
        // A saturated session must defer new work until its generation ends.
        let exhaustedInSession = exhausted.lazy.filter {
            $0.generation == key.generation && $0.owner.utf8.elementsEqual(key.owner.utf8)
        }.count
        let outstandingInSession = entries.keys.lazy.filter {
            $0.generation == key.generation && $0.owner.utf8.elementsEqual(key.owner.utf8)
        }.count
        guard exhaustedInSession + outstandingInSession < maxExhausted else { lock.unlock(); return false }
        guard entries.count < maxActive + maxWaiting else { lock.unlock(); return false }
        entries[key] = Entry(attempts: 0, state: .waiting, work: work)
        waiting.append(key)
        lock.unlock()
        drain()
        return true
    }

    /// Call only when this owner's monotonically allocated stream generation
    /// is permanently retired. Late callbacks from it become no-ops.
    func retire(owner: String, generation: UInt64) {
        lock.lock()
        let ownerKey = Data(owner.utf8)
        let frontier = max(retiredThrough[ownerKey] ?? 0, generation)
        retiredThrough[ownerKey] = frontier
        let retiredKeys = entries.keys.filter {
            $0.generation <= frontier && $0.owner.utf8.elementsEqual(owner.utf8)
        }
        for key in retiredKeys {
            if let entry = entries.removeValue(forKey: key), case .running = entry.state {
                running -= 1
            }
        }
        waiting.removeAll { $0.generation <= frontier && $0.owner.utf8.elementsEqual(owner.utf8) }
        exhausted = exhausted.filter { !($0.generation <= frontier && $0.owner.utf8.elementsEqual(owner.utf8)) }
        lock.unlock()
        drain()
    }

    private func drain() {
        while true {
            lock.lock()
            guard running < maxActive, !waiting.isEmpty else { lock.unlock(); return }
            let key = waiting.removeFirst()
            guard var entry = entries[key], case .waiting = entry.state else { lock.unlock(); continue }
            nextToken &+= 1
            let token = nextToken
            entry.attempts += 1
            entry.state = .running(token)
            entries[key] = entry
            running += 1
            lock.unlock()
            scheduleAfter(timeout) { [weak self] in self?.finish(key, token: token, outcome: .retry) }
            entry.work { [weak self] outcome in self?.finish(key, token: token, outcome: outcome) }
        }
    }

    private func finish(_ key: SyncUnknownReadRetryKey, token: UInt64, outcome: Outcome) {
        lock.lock()
        guard var entry = entries[key], case .running(let current) = entry.state,
              current == token else { lock.unlock(); return }
        running -= 1
        var retryToken: UInt64?
        switch outcome {
        case .resolved:
            entries.removeValue(forKey: key)
        case .retry where entry.attempts < maxAttempts:
            entry.state = .delayed(token)
            entries[key] = entry
            retryToken = token
        case .retry:
            entries.removeValue(forKey: key)
            exhausted.insert(key)
        }
        lock.unlock()
        if let retryToken {
            scheduleAfter(retryDelay) { [weak self] in self?.enqueueRetry(key, token: retryToken) }
        }
        drain()
    }

    private func enqueueRetry(_ key: SyncUnknownReadRetryKey, token: UInt64) {
        lock.lock()
        guard var entry = entries[key], case .delayed(let current) = entry.state,
              current == token else { lock.unlock(); return }
        entry.state = .waiting
        entries[key] = entry
        waiting.append(key)
        lock.unlock()
        drain()
    }
}
