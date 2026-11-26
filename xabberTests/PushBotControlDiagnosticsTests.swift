import Foundation
import XCTest
@testable import xabber

final class PushBotControlDiagnosticsTests: XCTestCase {
    func testUnredactedLoggingOptInDoesNotChangeBotPayloadDetector() {
        let xml = "<message><webapp-data xmlns='https://xabber.com/protocol/webapp#data'>fixture-secret</webapp-data></message>"
        XCTAssertFalse(PushExtensionDiagnostics.prepareBotControlForLogging(xml, environment: [:]).contains("fixture-secret"))
        #if DEBUG
        XCTAssertEqual(PushExtensionDiagnostics.prepareBotControlForLogging(xml, environment: ["XABBER_UNREDACTED_LOGS": "1"]), xml)
        #else
        XCTAssertFalse(PushExtensionDiagnostics.prepareBotControlForLogging(xml, environment: ["XABBER_UNREDACTED_LOGS": "1"]).contains("fixture-secret"))
        #endif
        XCTAssertNotEqual(PushExtensionDiagnostics.redactBotControl(xml), xml)
    }

    func testRedactsMiniAppDataAndPrivateStorage() {
        for xml in [
            "<message><webapp-data xmlns='https://xabber.com/protocol/webapp#data'>payload-secret</webapp-data></message>",
            "<iq><query xmlns='jabber:iq:private'><data>payload-secret</data></query></iq>"
        ] {
            XCTAssertFalse(PushExtensionDiagnostics.redactBotControl(xml).contains("payload-secret"))
        }
    }
    func testFullPayloadDiagnosticRedactsBotControlAndPreservesOrdinaryPayload() throws {
        let secret = "bot-answer-marker-4321"
        let xml = "<message type='headline'><callback-answer xmlns='https://xabber.com/protocol/bot-ui' text='\(secret)'/></message>"
        let safe = PushExtensionDiagnostics.redactBotControl(xml)
        XCTAssertFalse(safe.contains(secret))
        XCTAssertTrue(safe.contains("redacted"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("push.log")
        var console: [String] = []
        let logger = PushExtensionDiagnostics(fileURL: path, console: { console.append($0) })
        logger.record("event=payload_decrypted \(xml)")
        XCTAssertFalse(try String(contentsOf: path, encoding: .utf8).contains(secret))
        XCTAssertFalse(console.joined().contains(secret))
        let ordinary = "<message><body>ordinary</body></message>"
        XCTAssertEqual(PushExtensionDiagnostics.redactBotControl(ordinary), ordinary)
    }

    func testHTTPChunkDiagnosticsCannotLeakControlDataSplitAcrossChunks() {
        let first = Data("<message><callback-answer xmlns='https://xabber.com/protocol/".utf8)
        let second = Data("bot-ui' text='http-secret-marker'/></message>".utf8)
        let firstDiagnostic = PushArchiveHTTPClient.responseChunkDiagnostic(attempt: 1, offset: 0, data: first)
        let secondDiagnostic = PushArchiveHTTPClient.responseChunkDiagnostic(attempt: 1, offset: first.count, data: second)
        XCTAssertFalse(firstDiagnostic.contains("<message>"))
        XCTAssertFalse(secondDiagnostic.contains("http-secret-marker"))
        XCTAssertTrue(secondDiagnostic.contains("bytes=\(second.count)"))
        let complete = String(decoding: first + second, as: UTF8.self)
        XCTAssertFalse(PushExtensionDiagnostics.redactBotControl(complete).contains("http-secret-marker"))
        XCTAssertFalse(PushArchiveHTTPClient.diagnosticBody(first + second).contains("http-secret-marker"))
        XCTAssertTrue(PushArchiveHTTPClient.diagnosticBody(Data("ordinary".utf8)).contains("ordinary"))
    }
}
