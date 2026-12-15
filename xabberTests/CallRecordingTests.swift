#if DEBUG
import XCTest
import Alamofire
@testable import xabber

final class CallRecordingTests: XCTestCase {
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
