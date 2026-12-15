#if DEBUG
import XCTest
import Alamofire
@testable import xabber

final class CallRecordingTests: XCTestCase {
    func testRecordingLinksSurviveRestartAndSelectLatestAttemptPerAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = CallRecordingIndex(directory: directory)
        var job = CallRecordingUpload(owner: "a", gallery: "g", sid: "same", peer: "b/device",
                                      outgoing: true, started: 100, duration: 12)
        let primary = MessageStorageItem.messageIdForVoIPCall(owner: "a", jid: "b", callId: "same")
        XCTAssertNil(index.link(owner: "a", primary: primary))
        index.store(job, filename: "first.ogg")
        job.started = 200
        index.store(job, remote: URL(string: "https://gallery.test/latest"))
        index.store(job, filename: "second.ogg")
        job.started = 100
        index.store(job, remote: URL(string: "https://gallery.test/old"))
        let restored = CallRecordingIndex(directory: directory)
        let link = try XCTUnwrap(restored.link(owner: "a", primary: primary))
        XCTAssertEqual(link.filename, "second.ogg")
        XCTAssertEqual(link.remote?.lastPathComponent, "latest")
        XCTAssertEqual(link.descriptor.referencePrimary, "recording:" + primary + ":200")
        XCTAssertEqual(link.descriptor.containerMessagePrimary, primary)
        XCTAssertEqual(link.descriptor.duration, 12)
        XCTAssertNil(restored.link(owner: "c", primary: primary))
        restored.remove(owner: "a")
        XCTAssertNil(CallRecordingIndex(directory: directory).link(owner: "a", primary: primary))
    }

    func testLocalOnlyRecordingPlaysPausesSeeksAndStopsForIncomingCall() throws {
        let job = CallRecordingUpload(owner: UUID().uuidString, gallery: "", sid: "local",
                                      peer: "b/device", outgoing: false)
        defer { CallRecordingIndex.shared.remove(owner: job.owner) }
        let writer = try CallRecordingWriter(upload: job)
        let saved = expectation(description: "Local recording linked")
        var url: URL?
        writer.enqueue(Array(repeating: 0, count: 48000), local: true)
        writer.finish {
            url = $0
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)
        let source = try XCTUnwrap(url)
        defer { try? FileManager.default.removeItem(at: source) }
        let key = MessageStorageItem.messageIdForVoIPCall(owner: job.owner, jid: "b", callId: job.sid)
        let descriptor = try XCTUnwrap(CallRecordingIndex.shared.link(owner: job.owner, primary: key)).descriptor
        XCTAssertNil(descriptor.remoteURL)
        XCTAssertEqual(descriptor.pcm.count, 64)
        XCTAssertEqual(descriptor.recordingFile, source)
        let player = AudioManagerVoiceMessagePlayer()
        let coordinator = VoiceMessagePlaybackCoordinator(downloader: URLSessionVoiceMessageDownloader(), player: player)
        defer { coordinator.stopPlayback() }
        let started = expectation(description: "Decoded and started from one tap")
        let observer = coordinator.addObserver { change in
            if case .playing = change.state { started.fulfill() }
            if case .failed(let reason) = change.state { XCTFail(reason) }
        }
        coordinator.handleTap(descriptor)
        wait(for: [started], timeout: 5)
        coordinator.removeObserver(observer)
        XCTAssertGreaterThan(player.duration, 0)
        coordinator.handleTap(descriptor)
        XCTAssertFalse(player.isPlaying)
        let position = coordinator.seek(referencePrimary: descriptor.referencePrimary, percentage: 0.5)
        XCTAssertEqual(position, player.duration / 2, accuracy: 0.01)
        coordinator.handleTap(descriptor)
        XCTAssertTrue(coordinator.hasActivePlayback)
        coordinator.interruptRecordingPlayback()
        XCTAssertFalse(coordinator.hasActivePlayback)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRecordingPlayerClearsBindingWhenReused() {
        let player = CallRecordingPlayerView()
        let job = CallRecordingUpload(owner: "a", gallery: "", sid: "sid", peer: "b",
                                      outgoing: false, started: 1, duration: 65)
        player.bind(CallRecordingLink(job: job, filename: "test.ogg", remote: nil))
        XCTAssertFalse(player.isHidden)
        XCTAssertEqual(player.time.text, "01:05")
        player.bind(nil)
        XCTAssertTrue(player.isHidden)
        XCTAssertNil(player.time.text)
    }

    func testWaveformNormalizesAudioAndSerializesWebMeters() throws {
        var meter = CallRecordingMeter()
        meter.append(Array(repeating: Int16.min, count: 12000)[...])
        meter.append(Array(repeating: Int16(0), count: 12000)[...])
        var job = CallRecordingUpload(owner: "a", gallery: "g", sid: "1", peer: "b", outgoing: false)
        job.levels = meter.levels
        XCTAssertEqual(job.levels?.count, 64)
        XCTAssertEqual(job.levels?.first, 1)
        XCTAssertEqual(job.levels?.last, 0)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: job.metadata) as? [String: Any])
        let values = try XCTUnwrap(json["meters"] as? String).split(separator: " ")
        XCTAssertEqual(values.count, 64)
        XCTAssertEqual(values.first, "1.00")
        XCTAssertEqual(values.last, "0.00")
    }

    func testGalleryMetadataUsesWebTypesAndPinsAccount() throws {
        let job = CallRecordingUpload(owner: "a", gallery: "one", sid: "123", peer: "b/resource",
                                      outgoing: true, started: 123000)
        XCTAssertTrue(job.matches(owner: "a", gallery: "one", encrypted: false))
        XCTAssertFalse(job.matches(owner: "b", gallery: "one", encrypted: false))
        XCTAssertFalse(job.matches(owner: "a", gallery: "two", encrypted: false))
        XCTAssertFalse(job.matches(owner: "a", gallery: "one", encrypted: true))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: job.metadata) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "call-recording")
        XCTAssertEqual(json["callSid"] as? String, "123")
        XCTAssertEqual(json["peer"] as? String, "b")
        XCTAssertEqual(json["direction"] as? String, "outgoing")
        XCTAssertEqual(json["ts"] as? Int, 123000)
        XCTAssertEqual(json["v"] as? Int, 1)
        XCTAssertNotNil(json["duration"] as? Double)
        XCTAssertNil(json["owner"])
    }

    func testRetryMatchesOnlySameAttemptInBothMetadataFormats() throws {
        let job = CallRecordingUpload(owner: "a", gallery: "one", sid: "123", peer: "b",
                                      outgoing: false, started: 123000)
        let metadata = try job.metadata
        XCTAssertTrue(job.identifies(["metadata": try JSONSerialization.jsonObject(with: metadata)]))
        XCTAssertTrue(job.identifies(["metadata": String(decoding: metadata, as: UTF8.self)]))
        XCTAssertFalse(job.identifies(["metadata": ["type": "call-recording", "callSid": "123", "ts": 124000]]))
        XCTAssertFalse(job.identifies(["metadata": "bad json"]))
    }

    func testMultipartIncludesOggAndOmitsContextOnlyForFallback() throws {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: audio) }
        try Data("OggS".utf8).write(to: audio)
        for fallback in [false, true] {
            let form = MultipartFormData()
            AlamofireCloudStorageQuotaAPIClient.appendRecording(to: form, audio: audio, size: 4,
                filename: "call.ogg", metadata: Data("{}".utf8), asFile: fallback)
            let body = String(decoding: try form.encode(), as: UTF8.self)
            XCTAssertTrue(body.contains("Content-Type: audio/ogg"))
            XCTAssertTrue(body.contains("name=\"media_type\"\r\n\r\naudio/ogg"))
            XCTAssertTrue(body.contains("name=\"size\"\r\n\r\n4"))
            XCTAssertTrue(body.contains("name=\"metadata\"\r\n\r\n{}"))
            XCTAssertEqual(body.contains("name=\"context\""), !fallback)
            if !fallback { XCTAssertTrue(body.contains("\r\n\r\ncall\r\n")) }
            XCTAssertFalse(body.contains("+voice"))
        }
    }

    func testGalleryResponseRequiresFileAndLimitsFallback() {
        for code in [400, 422] {
            XCTAssertTrue(CallRecordingUpload.retryAsFile(.failure(statusCode: code, error: nil)))
        }
        for code in [401, 403, 409, 413, 429, 500] {
            XCTAssertFalse(CallRecordingUpload.retryAsFile(.failure(statusCode: code, error: nil)))
        }
        XCTAssertFalse(CallRecordingUpload.saved(.failure(statusCode: nil, error: URLError(.notConnectedToInternet))))
        XCTAssertFalse(CallRecordingUpload.saved(.response(statusCode: 200, value: [:])))
        XCTAssertTrue(CallRecordingUpload.saved(.response(statusCode: 201, value: ["file": "https://gallery.test/f"])))
    }

    func testHangupSavesOnceEvenAfterCaptureIsReleased() throws {
        let writer = try CallRecordingWriter()
        let finished = expectation(description: "Saved after hangup")
        var capture: CallRecordingCapture? = CallRecordingCapture(writer: writer)
        writer.callbacks.enter()
        capture?.stop { url in
            defer { finished.fulfill() }
            guard let url else { return XCTFail("Missing recording") }
            defer { try? FileManager.default.removeItem(at: url) }
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            XCTAssertEqual(url.deletingLastPathComponent().path,
                           documents.appendingPathComponent("Call Recordings").path)
            XCTAssertEqual(url.pathExtension, "ogg")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: writer.url.path))
        }
        XCTAssertFalse(try XCTUnwrap(capture).active)
        capture?.stop { _ in XCTFail("Duplicate finalization") }
        capture = nil
        writer.enqueue([100, 200], local: true)
        writer.callbacks.leave()
        wait(for: [finished], timeout: 5)
    }

    func testStopBeforeFirstCallbackDiscardsEmptyFile() throws {
        let writer = try CallRecordingWriter()
        let finished = expectation(description: "Empty recording discarded")
        writer.finish { url in
            XCTAssertNil(url)
            XCTAssertFalse(FileManager.default.fileExists(atPath: writer.url.path))
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }

    func testShortRecordingContainsOpusAndCanBeDecoded() throws {
        let writer = try CallRecordingWriter()
        let finished = expectation(description: "Finalized Ogg")
        for _ in 0..<10 {
            writer.enqueue(Array(repeating: 500, count: 480), local: true)
            writer.enqueue(Array(repeating: -200, count: 480), local: false)
        }
        writer.finish { url in
            defer { finished.fulfill() }
            guard let url else { return XCTFail("Missing audio") }
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let data = try Data(contentsOf: url)
                XCTAssertEqual(data.prefix(4), Data("OggS".utf8))
                XCTAssertNotNil(data.range(of: Data("OpusHead".utf8)))
                let decoded = try AudioMessageReceiver.shared.decode(url: url, temporary: true)
                defer { try? FileManager.default.removeItem(at: decoded) }
                XCTAssertGreaterThan(try Data(contentsOf: decoded).count, 0)
            } catch {
                XCTFail("Decode failed: \(error)")
            }
        }
        wait(for: [finished], timeout: 5)
    }

    func testMixesBothDirectionsAndClampsOverload() {
        let mixer = CallRecordingMixer()
        mixer.append([100, 0, 32000], local: true)
        mixer.append([0, -200, 3000], local: false)
        XCTAssertEqual(mixer.drain(), [100, -200, 32767])
    }

    func testLateRemoteAndFinalPartialBuffer() {
        let mixer = CallRecordingMixer()
        mixer.append([1, 2], local: true)
        XCTAssertTrue(mixer.drain().isEmpty)
        mixer.append([10], local: false)
        XCTAssertEqual(mixer.drain(), [11])
        XCTAssertEqual(mixer.drain(final: true), [2])
        XCTAssertTrue(mixer.drain(final: true).isEmpty)
    }

    func testMutedMicrophoneAndNotice() {
        let notice = CallRecordingNotice(samples: [100, 200, 300])
        XCTAssertEqual(notice.process(10, rate: 48000, muted: true), 0)
        XCTAssertEqual(notice.process(10, rate: 24000, muted: false), 110)
        XCTAssertEqual(notice.process(10, rate: 24000, muted: false), 310)
        XCTAssertEqual(notice.process(10, rate: 48000, muted: false), 10)
    }
}
#endif
