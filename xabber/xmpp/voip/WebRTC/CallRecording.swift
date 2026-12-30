import UIKit
import UserNotifications
import CryptoKit
import WebRTC
import SwiftOGG

final class CallRecordingMixer {
    private var microphone = [Int16]()
    private var peer = [Int16]()

    func append(_ samples: [Int16], local: Bool) {
        if local {
            microphone.append(contentsOf: samples)
        } else {
            peer.append(contentsOf: samples)
        }
    }

    func drain(final: Bool = false) -> [Int16] {
        // Allow up to 50 ms of skew before filling a missing direction with silence.
        let longest = max(microphone.count, peer.count)
        let paired = min(microphone.count, peer.count)
        let count = final ? longest : max(paired, longest - 2400)
        let output = (0..<count).map { index -> Int16 in
            let local = index < microphone.count ? Int(microphone[index]) : 0
            let remote = index < peer.count ? Int(peer[index]) : 0
            return Int16(clamping: local + remote)
        }
        microphone.removeFirst(min(count, microphone.count))
        peer.removeFirst(min(count, peer.count))
        return output
    }
}

final class CallRecordingNotice {
    private let samples: [Int16]
    private var position = 0.0

    init(samples: [Int16]) {
        self.samples = samples
    }

    func process(_ sample: Int16, rate: Int, muted: Bool) -> Int16 {
        guard !muted else { return 0 }
        guard position < Double(samples.count) else { return sample }
        defer { position += 48000 / Double(rate) }
        return Int16(clamping: Int(sample) + Int(samples[Int(position)]))
    }
}

struct CallRecordingLink: Codable {
    let job: CallRecordingUpload
    var filename: String?
    var remote: URL?

    var primary: String {
        MessageStorageItem.messageIdForVoIPCall(owner: job.owner,
            jid: String(job.peer.prefix { $0 != "/" }), callId: job.sid)
    }

    var descriptor: VoiceMessageDescriptor {
        let local = filename.flatMap { name -> URL? in
            guard name == (name as NSString).lastPathComponent, name.hasSuffix(".ogg") else { return nil }
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Call Recordings").appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        let selected = AccountGalleryConfiguration(owner: job.owner).currentGalleryIdentity == job.gallery
        let attempt = job.started == 0 ? (remote?.absoluteString ?? "").sha256Data.hexEncodedString() : String(job.started)
        return VoiceMessageDescriptor(referencePrimary: "recording:" + primary + ":" + attempt,
            containerMessagePrimary: primary, remoteURL: selected ? remote : nil,
            decodedURL: nil, duration: job.duration, downloaded: false, pcm: job.levels ?? [],
            sentDate: Date(timeIntervalSince1970: Double(job.started) / 1000), owner: job.owner,
            recordingFile: local, isCallRecording: true)
    }
}

// Private playback bindings never enter XMPP messages, forwards or the share sheet.
final class CallRecordingIndex {
    static let shared = CallRecordingIndex(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CallRecordingLinks", isDirectory: true))
    static let changed = Notification.Name("CallRecordingIndexChanged")
    private let queue = DispatchQueue(label: "com.xabber.call.links")
    private let directory: URL
    private var links: [String: CallRecordingLink] = [:]

    init(directory: URL) {
        self.directory = directory
        queue.async {
            let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for url in files ?? [] where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url),
                      let link = try? JSONDecoder().decode(CallRecordingLink.self, from: data) else { continue }
                self.links[link.primary] = link
            }
        }
    }

    private func path(_ primary: String) -> URL {
        directory.appendingPathComponent(primary.sha256Data.hexEncodedString() + ".json")
    }

    func receive(_ signal: RecordingSignal, owner: String, gallery: String) {
        let job = CallRecordingUpload(owner: owner, gallery: gallery, sid: signal.sid, peer: "",
            outgoing: false, started: signal.started, duration: signal.duration,
            levels: signal.levels, fileID: signal.fileID)
        store(job, remote: signal.url)
    }

    func link(owner: String, primary: String, peer: String = "") -> CallRecordingLink? {
        queue.sync {
            let local = links[primary].flatMap { $0.job.owner == owner ? $0 : nil }
            guard !peer.isEmpty else { return local }
            // Web sends no peer. Resolve against the exact VoIP event prefix, keeping underscores in the SID.
            let prefix = MessageStorageItem.messageIdForVoIPCall(owner: owner, jid: peer, callId: "")
            guard primary.hasPrefix(prefix) else { return local }
            let sid = String(primary.dropFirst(prefix.count))
            let pending = MessageStorageItem.messageIdForVoIPCall(owner: owner, jid: "", callId: sid)
            guard let sibling = links[pending], sibling.job.owner == owner, sibling.job.sid == sid,
                  sibling.job.peer.isEmpty else { return local }
            if let local, local.job.started >= sibling.job.started { return local }
            var job = sibling.job
            job.peer = peer
            return CallRecordingLink(job: job, filename: nil, remote: sibling.remote)
        }
    }

    func store(_ job: CallRecordingUpload, filename: String? = nil, remote: URL? = nil) {
        guard !job.sid.isEmpty, filename != nil || remote != nil else { return }
        queue.sync {
            var link = CallRecordingLink(job: job, filename: filename, remote: remote)
            let key = link.primary
            if let old = links[key] {
                guard old.job.started <= job.started else { return }
                if old.job.started == job.started {
                    if job.peer.isEmpty {
                        if old.remote == remote { return }
                        if let previous = Int64(old.job.fileID ?? ""), let next = Int64(job.fileID ?? ""),
                           previous >= next { return }
                    }
                    link.filename = filename ?? old.filename
                    link.remote = remote ?? old.remote
                }
            }
            do {
                var folder = directory
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try JSONEncoder().encode(link).write(to: path(key), options: [.atomic, .completeFileProtectionUnlessOpen])
            } catch {
                NSLog("Unable to persist call recording link")
            }
            links[key] = link
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.changed, object: nil,
                    userInfo: ["owner": job.owner, "primary": key, "sid": job.sid])
            }
        }
    }

    func remove(owner: String? = nil) {
        queue.sync {
            for (key, link) in links where owner == nil || link.job.owner == owner {
                try? FileManager.default.removeItem(at: path(key))
                links.removeValue(forKey: key)
            }
        }
    }
}

extension MessageType {
    var callRecording: CallRecordingLink? {
        guard case .call = kind else { return nil }
        return CallRecordingIndex.shared.link(owner: owner, primary: primary, peer: jid)
    }
}

// Peak amplitude per quarter second, normalized into the Web player's 64 bars.
struct CallRecordingMeter {
    private var peaks: [Float] = []
    private var peak: UInt16 = 0
    private var samples = 0

    mutating func append(_ buffer: ArraySlice<Int16>) {
        for sample in buffer {
            peak = max(peak, sample.magnitude)
            samples += 1
            if samples == 12000 {
                peaks.append(Float(peak))
                peak = 0
                samples = 0
            }
        }
    }

    var levels: [Float] {
        let values = samples == 0 ? peaks : peaks + [Float(peak)]
        guard !values.isEmpty else { return [] }
        let bars = (0..<64).map { index -> Float in
            let start = index * values.count / 64
            let end = max(start + 1, (index + 1) * values.count / 64)
            return values[start..<end].reduce(0, +) / Float(end - start)
        }
        let maximum = max(1, bars.max() ?? 0)
        return bars.map { $0 / maximum }
    }
}

struct RecordingPreferences {
    let owner: String
    private let defaults: UserDefaults

    init(owner: String, defaults: UserDefaults = .standard) {
        self.owner = owner
        self.defaults = defaults
    }

    private var prefix: String { "callRecording." + owner.sha256Data.hexEncodedString() + "." }
    // Previously enabled settings already represent an informed choice on this device.
    var needsHint: Bool { !defaults.bool(forKey: prefix + "hintSeen") && !automatic && !announce }

    private func update(_ value: Bool, key: String) {
        defaults.set(value, forKey: prefix + key)
        defaults.set(true, forKey: prefix + "hintSeen")
    }

    var automatic: Bool {
        get { defaults.bool(forKey: prefix + "automatic") }
        nonmutating set { update(newValue, key: "automatic") }
    }
    var announce: Bool {
        get { defaults.bool(forKey: prefix + "announce") }
        nonmutating set { update(newValue, key: "announce") }
    }
    var shouldAutoStart: Bool { automatic && CallRecordingCapture.canStart(owner: owner) }
}

struct CallRecordingUpload: Codable {
    static func forCall(owner: String, sid: String, peer: String, outgoing: Bool) -> Self {
        let gallery = AccountGalleryConfiguration(owner: owner)
        let upload = gallery.currentGalleryURL != nil &&
            !SettingManager.shared.encryptRegularChatAttachments(for: owner)
        return Self(owner: owner, gallery: upload ? gallery.currentGalleryIdentity : "",
                    sid: sid, peer: peer, outgoing: outgoing)
    }

    let owner: String
    let gallery: String
    let sid: String
    var peer: String
    let outgoing: Bool
    var started: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    var duration = 0.0
    var levels: [Float]?
    var fileID: String?

    func matches(owner: String, gallery: String, encrypted: Bool) -> Bool {
        !encrypted && self.owner == owner && self.gallery == gallery && !sid.isEmpty
    }

    var metadata: Data {
        get throws {
            var fields: [String: Any] = [
                "type": "call-recording", "v": 1, "callSid": sid,
                "peer": String(peer.prefix { $0 != "/" }),
                "direction": outgoing ? "outgoing" : "incoming",
                "duration": duration, "ts": started
            ]
            if let levels, !levels.isEmpty {
                fields["meters"] = levels.map {
                    String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0)
                }.joined(separator: " ")
            }
            return try JSONSerialization.data(withJSONObject: fields)
        }
    }

    func identifies(_ item: NSDictionary) -> Bool {
        let raw = item["metadata"]
        let value: Any?
        if let string = raw as? String {
            value = try? JSONSerialization.jsonObject(with: Data(string.utf8))
        } else {
            value = raw
        }
        guard let fields = value as? [String: Any],
              fields["type"] as? String == "call-recording",
              fields["callSid"] as? String == sid else { return false }
        return (fields["ts"] as? NSNumber)?.int64Value == started
    }

    static func retryAsFile(_ response: CloudStorageQuotaAPIResponse) -> Bool {
        guard case .failure(let status, _, _) = response else { return false }
        return status == 400 || status == 422
    }

    static func saved(_ response: CloudStorageQuotaAPIResponse) -> Bool {
        guard case .response(let status?, let value, _) = response, (200..<300).contains(status),
              let file = (value as? [String: Any])?["file"] as? String,
              let url = URL(string: file), url.host != nil else { return false }
        return url.scheme == "https" || url.scheme == "http"
    }
}

extension CallRecordingUpload {
    var notificationID: String {
        let key = [owner, gallery, sid, String(started)].joined(separator: "\u{0}")
        return "recording." + key.sha256Data.hexEncodedString()
    }
}

enum RecordingUploadNotification {
    case saved, failed, retrying, queueFailed

    private var message: String {
        switch self {
        case .saved:
            return L10n.text("calls__recording__saved", fallback: "Recording saved to your gallery.")
        case .failed:
            return L10n.text("calls__recording__upload_failed", fallback: "Upload failed. We’ll retry when you reconnect.")
        case .retrying:
            return L10n.text("calls__recording__retrying", fallback: "Retrying upload to your gallery…")
        case .queueFailed:
            return L10n.text("calls__recording__queue_failed", fallback: "Could not queue recording for upload")
        }
    }

    static func presentation(for request: UNNotificationRequest) -> UNNotificationPresentationOptions? {
        guard request.trigger == nil, request.content.categoryIdentifier == NotifyManager.recordingUploadCategory else {
            return nil
        }
        return [.banner, .list]
    }

    @MainActor
    func request(for job: CallRecordingUpload) -> UNNotificationRequest? {
        guard !job.gallery.isEmpty else { return nil }
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = NotifyManager.recordingUploadCategory
        content.title = L10n.text("calls__recording__title", fallback: "Call recording")
        content.body = message
        if let icon = Self.phoneIcon() { content.attachments = [icon] }
        return UNNotificationRequest(identifier: job.notificationID, content: content, trigger: nil)
    }

    @MainActor
    private static func phoneIcon() -> UNNotificationAttachment? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let data = renderer.pngData { _ in
            UIColor(red: 0.91, green: 0.19, blue: 0.16, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 64, height: 64), cornerRadius: 15).fill()
            let symbol = UIImage(systemName: "phone.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal)
            symbol?.draw(in: CGRect(x: 13, y: 14, width: 36, height: 36))
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 39, y: 13, width: 12, height: 12)).fill()
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        do {
            try data.write(to: url, options: .atomic)
            return try UNNotificationAttachment(identifier: "call", url: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    // Keep retry and completion ordered, even for an immediate HTTP response.
    @MainActor private static var pending: Task<Void, Never>?

    func post(for job: CallRecordingUpload) {
        DispatchQueue.main.async {
            let previous = Self.pending
            Self.pending = Task { @MainActor in
                await previous?.value
                guard let request = self.request(for: job) else { return }
                defer {
                    for icon in request.content.attachments { try? FileManager.default.removeItem(at: icon.url) }
                }
                do { try await UNUserNotificationCenter.current().add(request) }
                catch { NSLog("Could not deliver call recording notification") }
            }
        }
    }
}

// A preflight failure needs a retry, but only a possible POST needs server reconciliation.
struct RecordingUploadAttempt {
    private let marker: URL
    private let failure: URL

    init(audio: URL) {
        marker = audio.appendingPathExtension("attempt")
        failure = audio.appendingPathExtension("failed")
    }

    var needsReconciliation: Bool { FileManager.default.fileExists(atPath: marker.path) }

    func beforeSend() throws -> RecordingUploadNotification? {
        let retry = needsReconciliation || FileManager.default.fileExists(atPath: failure.path)
        try Data().write(to: marker, options: .atomic)
        return retry ? .retrying : nil
    }

    func finish(saved: Bool) -> RecordingUploadNotification {
        if saved {
            discard()
            return .saved
        }
        if !needsReconciliation { try? Data().write(to: failure, options: .atomic) }
        return .failed
    }

    func discard() {
        try? FileManager.default.removeItem(at: marker)
        try? FileManager.default.removeItem(at: failure)
    }
}

// Only private snapshots made before export may be uploaded. Files in Documents
// can be replaced by the user or a file provider between attempts.
enum CallRecordingOutbox {
    private struct ManifestOwner: Decodable { let owner: String }
    private static let queue = DispatchQueue(label: "com.xabber.call.outbox", qos: .utility)
    private static var active = Set<URL>()
    private static let sessionLock = NSLock()
    private static var sessions: [String: UUID] = [:]
    private static var pendingLogout = Set<String>()
    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PendingCallRecordings", isDirectory: true)
    }

    // Recording finalization and gallery callbacks can arrive after a new login with the same JID.
    static func session(for owner: String) -> UUID {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        guard !pendingLogout.contains(owner) else { return UUID() }
        if let current = sessions[owner] { return current }
        let current = UUID()
        sessions[owner] = current
        return current
    }

    private static func isCurrent(_ session: UUID, owner: String) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return sessions[owner] == session
    }

    static func stage(_ job: CallRecordingUpload, from source: URL, session: UUID, in directory: URL = root) throws -> Bool {
        try queue.sync {
            guard isCurrent(session, owner: job.owner) else { return false }
            let fm = FileManager.default
            var directory = directory
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let audio = directory.appendingPathComponent(source.lastPathComponent)
            try fm.copyItem(at: source, to: audio)
            do {
                try JSONEncoder().encode(job).write(to: audio.appendingPathExtension("json"),
                                                    options: [.atomic, .completeFileProtectionUnlessOpen])
                return true
            } catch {
                try? fm.removeItem(at: audio)
                throw error
            }
        }
    }

    static func discard(owner: String) {
        do { try discardForLogout(owner: owner) }
        catch { NSLog("Could not discard queued call recordings") }
    }

    static func discardForLogout(owner: String, in directory: URL = root,
                                 remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        try queue.sync {
            sessionLock.lock()
            pendingLogout.insert(owner)
            sessions.removeValue(forKey: owner)
            sessionLock.unlock()
            let files: [URL]
            do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
            catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { files = [] }
            for manifest in files where manifest.pathExtension == "json" {
                let data = try Data(contentsOf: manifest)
                guard let job = try? JSONDecoder().decode(ManifestOwner.self, from: data),
                      job.owner == owner else { continue }
                active.remove(manifest)
                let audio = manifest.deletingPathExtension()
                // Remove the upload source first. Leave proof of ownership until cleanup is complete.
                for file in [audio, audio.appendingPathExtension("attempt"), audio.appendingPathExtension("failed"), manifest] {
                    do { try remove(file) }
                    catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile { continue }
                }
            }
            // A failed cleanup stays blocked until the durable logout journal retries it.
            sessionLock.lock()
            pendingLogout.remove(owner)
            sessionLock.unlock()
        }
    }

    static func resume(owner: String) {
        let generation = session(for: owner)
        queue.async {
            let fm = FileManager.default
            guard isCurrent(generation, owner: owner),
                  let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
            for manifest in files where manifest.pathExtension == "json" {
                guard let data = try? Data(contentsOf: manifest),
                      let job = try? JSONDecoder().decode(CallRecordingUpload.self, from: data),
                      job.owner == owner else { continue }
                let audio = manifest.deletingPathExtension()
                let attempt = RecordingUploadAttempt(audio: audio)
                guard active.insert(manifest).inserted else { continue }
                let finish: (Bool) -> Void = { saved in
                    queue.async {
                        guard active.remove(manifest) != nil, isCurrent(generation, owner: owner),
                              fm.fileExists(atPath: manifest.path) else { return }
                        attempt.finish(saved: saved).post(for: job)
                        if saved {
                            try? fm.removeItem(at: manifest)
                            try? fm.removeItem(at: audio)
                        }
                    }
                }
                do {
                    let handle = try FileHandle(forReadingFrom: audio)
                    defer { try? handle.close() }
                    var digest = CryptoKit.SHA256()
                    var size = 0
                    while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                        digest.update(data: chunk)
                        size += chunk.count
                    }
                    let hash = Data(digest.finalize()).hexEncodedString()
                    let byteCount = size
                    let retry = attempt.needsReconciliation
                    DispatchQueue.main.async {
                        guard isCurrent(generation, owner: owner),
                              let account = AccountManager.shared.find(for: owner),
                              job.matches(owner: owner, gallery: AccountGalleryConfiguration(owner: owner).currentGalleryIdentity,
                                          encrypted: SettingManager.shared.encryptRegularChatAttachments(for: owner)) else {
                            queue.async { active.remove(manifest) }
                            return
                        }
                        account.cloudStorage.uploadRecording(job, audio: audio, size: byteCount, hash: hash,
                            retry: retry, beforeSend: { ready in
                                queue.async {
                                    guard isCurrent(generation, owner: owner), fm.fileExists(atPath: manifest.path) else {
                                        DispatchQueue.main.async { ready(false) }
                                        return
                                    }
                                    do {
                                        try attempt.beforeSend()?.post(for: job)
                                        DispatchQueue.main.async { ready(isCurrent(generation, owner: owner)) }
                                    } catch {
                                        DispatchQueue.main.async { ready(false) }
                                    }
                                }
                            }, completion: finish)
                    }
                } catch {
                    finish(false)
                }
            }
        }
    }
}

final class CallRecordingWriter {
    private var upload: CallRecordingUpload?
    private let uploadSession: UUID?
    private var sampleCount = 0
    private var meter = CallRecordingMeter()
    let callbacks = DispatchGroup()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ogg")
    private let destination: URL
    let notice: CallRecordingNotice
    private let mixer = CallRecordingMixer()
    private let encoder: OGGEncoder
    private let file: FileHandle
    private var remainder = [Int16]()
    private var failed = false
    private var encodedAudio = false
    private let queue = DispatchQueue(label: "com.xabber.call.recording")
    private let capacity = DispatchSemaphore(value: 32)

    init(upload: CallRecordingUpload? = nil, announce: Bool = true) throws {
        self.upload = upload
        self.uploadSession = upload.map { CallRecordingOutbox.session(for: $0.owner) }
        if announce {
            guard let data = NSDataAsset(name: "CallRecordingNotice")?.data, !data.isEmpty else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            notice = CallRecordingNotice(samples: data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) })
        } else {
            notice = CallRecordingNotice(samples: [])
        }
        encoder = try OGGEncoder(pcmRate: 48000, pcmChannels: 1, pcmBytesPerFrame: 2,
                                 opusRate: 48000, application: .voip)
        let manager = FileManager.default
        var directory = try manager.url(for: .documentDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true)
            .appendingPathComponent("Call Recordings", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        destination = directory.appendingPathComponent("\(timestamp) \(url.lastPathComponent)")
        try Data().write(to: url, options: .completeFileProtectionUnlessOpen)
        file = try FileHandle(forWritingTo: url)
    }

    func enqueue(_ samples: [Int16], local: Bool) {
        guard capacity.wait(timeout: .now()) == .success else { return }
        queue.async { [self] in
            defer { capacity.signal() }
            guard !failed else { return }
            mixer.append(samples, local: local)
            write(final: false)
        }
    }

    private func write(final: Bool) {
        guard !failed else { return }
        remainder.append(contentsOf: mixer.drain(final: final))
        // SwiftOGG consumes 20 ms frames. Pad the last frame before flushing.
        if final && remainder.count % 960 != 0 {
            remainder.append(contentsOf: repeatElement(0, count: 960 - remainder.count % 960))
        }
        let count = remainder.count / 960 * 960
        do {
            if count > 0 {
                try remainder.withUnsafeBytes { try encoder.encode(pcm: Data($0.prefix(count * 2))) }
                meter.append(remainder.prefix(count))
                sampleCount += count
                encodedAudio = true
                remainder.removeFirst(count)
            }
            let pages = encoder.bitstream(flush: final)
            if !pages.isEmpty { try file.write(contentsOf: pages) }
        } catch {
            failed = true
        }
    }

    func finish(_ completion: @escaping (URL?) -> Void) {
        callbacks.notify(queue: queue) { [self] in
            write(final: true)
            do { try file.close() } catch { failed = true }
            let result: URL?
            if encodedAudio && !failed {
                if var job = upload {
                    job.duration = Double(sampleCount) / 48000
                    job.levels = meter.levels
                    upload = job
                    do {
                        if !job.gallery.isEmpty, let uploadSession,
                           try CallRecordingOutbox.stage(job, from: url, session: uploadSession) {
                            CallRecordingOutbox.resume(owner: job.owner)
                        }
                    } catch {
                        RecordingUploadNotification.queueFailed.post(for: job)
                    }
                }
                do {
                    try FileManager.default.moveItem(at: url, to: destination)
                    if let upload { CallRecordingIndex.shared.store(upload, filename: destination.lastPathComponent) }
                    result = destination
                } catch {
                    // Preserve the finalized temporary file if the folder was removed mid-call.
                    result = nil
                }
            } else {
                try? FileManager.default.removeItem(at: url)
                result = nil
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

final class CallRecordingCapture {
    private final class Input: NSObject, RTCAudioCustomProcessingDelegate {
        weak var capture: CallRecordingCapture?
        let local: Bool
        var rate = 0

        init(local: Bool) { self.local = local }

        func audioProcessingInitialize(sampleRate: Int, channels: Int) { rate = sampleRate }
        func audioProcessingRelease() { rate = 0 }

        func audioProcessingProcess(audioBuffer: RTCAudioBuffer) {
            guard rate > 0, audioBuffer.channels > 0, audioBuffer.frames > 0 else { return }
            capture?.receive(audioBuffer, rate: rate, local: local)
        }
    }

    private let microphone = Input(local: true)
    private let peer = Input(local: false)
    private let lock = NSLock()
    private var writer: CallRecordingWriter?
    private var startedAt: TimeInterval?

    var elapsed: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return startedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
    }
    private var muted = false
    let module: RTCDefaultAudioProcessingModule

    init(writer: CallRecordingWriter? = nil) {
        self.writer = writer
        module = RTCDefaultAudioProcessingModule(config: nil, capturePostProcessingDelegate: microphone,
                                                 renderPreProcessingDelegate: peer)
        microphone.capture = self
        peer.capture = self
    }

    var active: Bool {
        lock.lock()
        defer { lock.unlock() }
        return writer != nil
    }

    func setMuted(_ value: Bool) {
        lock.lock()
        muted = value
        lock.unlock()
    }

    enum StartError: Error { case premiumRequired }

    static func canStart(owner: String) -> Bool {
        guard !owner.isEmpty else { return false }
        return !CommonConfigManager.shared.config.isPremiumFeature(.callRecording)
            || SubscribtionsManager.shared.hasActiveSubsription(for: owner)
    }

    private var announcementStarted = false

    func willAnnounce(owner: String) -> Bool {
        !announcementStarted && RecordingPreferences(owner: owner).announce
    }

    func start(upload: CallRecordingUpload, announce requestedNotice: Bool? = nil) throws {
        guard !active else { return }
        guard Self.canStart(owner: upload.owner) else { throw StartError.premiumRequired }
        let announce = !announcementStarted && (requestedNotice ?? RecordingPreferences(owner: upload.owner).announce)
        let next = try CallRecordingWriter(upload: upload, announce: announce)
        if announce { announcementStarted = true }
        lock.lock()
        writer = next
        startedAt = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    func stop(completion: @escaping (URL?) -> Void) {
        lock.lock()
        let current = writer
        writer = nil
        startedAt = nil
        lock.unlock()
        guard let current else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "Finish call recording")
        current.finish { url in
            defer {
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            }
            completion(url)
        }
    }

    private func receive(_ buffer: RTCAudioBuffer, rate: Int, local: Bool) {
        // WebRTC owns the channel memory only for this callback. Never wait for disk I/O.
        guard lock.try() else { return }
        let current = writer
        let muted = self.muted
        current?.callbacks.enter()
        lock.unlock()
        guard let writer = current else { return }
        defer { writer.callbacks.leave() }
        let channel = buffer.rawBuffer(forChannel: 0)
        var samples = [Int16]()
        samples.reserveCapacity(buffer.frames * 48000 / rate)
        for index in 0..<buffer.frames {
            let original = Int16(max(-32768, min(32767, channel[index])))
            let sample = local ? writer.notice.process(original, rate: rate, muted: muted) : original
            if local && !muted && sample != original {
                for c in 0..<buffer.channels { buffer.rawBuffer(forChannel: c)[index] = Float(sample) }
            }
            let copies = (index + 1) * 48000 / rate - index * 48000 / rate
            for _ in 0..<copies { samples.append(sample) }
        }
        writer.enqueue(samples, local: local)
    }
}
