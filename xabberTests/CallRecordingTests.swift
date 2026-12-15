#if DEBUG
import XCTest
@testable import xabber

final class CallRecordingTests: XCTestCase {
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
