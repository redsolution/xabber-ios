import XCTest
import CocoaLumberjack
@testable import xabber

final class XMPPWireLoggingOwnershipTests: XCTestCase {
    #if DEBUG
    func testUnredactedStdoutRecordPreservesWholeMessageForEveryContext() {
        let message = "RECV: <message>Привет\n<value>fixture</value></message>"
        for context in [5222, 0, 42] {
            let expected = "[DD context=\(context)] " + message + "\n"
            XCTAssertEqual(UnredactedDiagnosticStdoutLogger.record(message: message, context: context), Data(expected.utf8))
        }
    }
    #endif

    func testUnredactedWireLoggingRequiresExplicitDebugOptIn() {
        XCTAssertTrue(AppLoggingPolicy.shouldRedactMiniAppWireLogs(isDebugBuild: true, environment: [:]))
        XCTAssertTrue(AppLoggingPolicy.shouldRedactMiniAppWireLogs(isDebugBuild: true, environment: ["XABBER_UNREDACTED_LOGS": "0"]))
        XCTAssertFalse(AppLoggingPolicy.shouldRedactMiniAppWireLogs(isDebugBuild: true, environment: ["XABBER_UNREDACTED_LOGS": "1"]))
        XCTAssertTrue(AppLoggingPolicy.shouldRedactMiniAppWireLogs(isDebugBuild: false, environment: ["XABBER_UNREDACTED_LOGS": "1"]))
    }

    func testDebugSinkAdmitsTheNativeFrameworkSendAndReceiveFlags() {
        let level = AppLoggingPolicy.osLogLevel(isRelease: false).rawValue
        // XMPPLogging.h uses its own SEND/RECV_POST bits, above DDLogFlag.debug.
        XCTAssertNotEqual(level & UInt(1 << 5), 0)
        XCTAssertNotEqual(level & UInt(1 << 7), 0)
    }

    func testAppConnectionDiagnosticsDoNotDuplicateFrameworkWireXML() {
        let line = ConnectionDiagnosticsLogger.line(
            event: "stanza_receive_iq", stream: .primary,
            jid: "owner@example.invalid", details: ["type": "result"],
            rawXML: "<iq type='result'><body>framework-wire-fixture</body></iq>",
            includeRawXML: true)

        XCTAssertTrue(line.contains("stanza_receive_iq"))
        XCTAssertFalse(line.contains("<iq"))
        XCTAssertFalse(line.contains("framework-wire-fixture"),
                       "XMPPFramework owns wire logging; the app must not serialize another copy")
    }

    func testRawXMLDoesNotForceSuppressedRoutineDiagnostic() {
        XCTAssertFalse(ConnectionDiagnosticsLogger.shouldLog(
            event: "primary_stream_iq_response_correlated", details: [:],
            rawXML: "<iq type='result'/>", error: nil))
    }

    func testMiniAppWireRedactionPreservesOrdinaryXML() {
        let fixtures = [
            "SEND: <message><webapp-data xmlns='https://xabber.com/protocol/webapp#data'>payload-secret</webapp-data></message>",
            "RECV: <message><webapp-launch xmlns='https://xabber.com/protocol/webapp'><url href='https://example.test?token=payload-secret'/></webapp-launch></message>",
            "RECV: <iq><query xmlns='jabber:iq:private'><data xmlns='urn:xabber:app:bot:game:state'>payload-secret</data></query></iq>"
        ]
        for fixture in fixtures {
            let result = MiniAppWireLogFormatter.redact(fixture, context: 5222)
            XCTAssertFalse(result.contains("payload-secret"))
            XCTAssertTrue(result.contains("redacted"))
        }
        let ordinary = "RECV: <message><body>ordinary</body></message>"
        XCTAssertEqual(MiniAppWireLogFormatter.redact(ordinary, context: 5222), ordinary)
        XCTAssertEqual(MiniAppWireLogFormatter.redact("plain application diagnostic", context: 0),
                       "plain application diagnostic")
    }

    func testAppLoggerDoesNotInstallAnXMLModifierAroundFrameworkMessages() {
        let name = DDOSLogger.sharedInstance.logFormatter.map {
            String(describing: type(of: $0))
        } ?? "none"
        XCTAssertFalse(name.contains("XMPPPrivatePayloadLogFormatter"),
                       "Leave the framework's simple logger unwrapped")
    }
}
