#if DEBUG
import UIKit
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

final class CallRecordingWriter {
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

    init() throws {
        // Xabber Web CC0 spoken notice converted to mono 48 kHz signed 16-bit PCM.
        guard let data = NSDataAsset(name: "CallRecordingNotice")?.data, !data.isEmpty else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        notice = CallRecordingNotice(samples: data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) })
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
                do {
                    try FileManager.default.moveItem(at: url, to: destination)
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

    func start() throws {
        guard !active else { return }
        let next = try CallRecordingWriter()
        lock.lock()
        writer = next
        lock.unlock()
    }

    func stop(completion: @escaping (URL?) -> Void) {
        lock.lock()
        let current = writer
        writer = nil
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
#endif
