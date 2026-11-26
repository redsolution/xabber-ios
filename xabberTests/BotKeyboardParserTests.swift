import XCTest
import XMPPFramework
@testable import xabber

final class BotKeyboardParserTests: XCTestCase {
    private var documents: [DDXMLDocument] = []

    private func parse(_ xml: String) throws -> BotKeyboard? {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        documents.append(document)
        return BotKeyboardParser.parse(reference: try XCTUnwrap(document.rootElement()))
    }

    func testPrefixedReferencePreservesActionsAndStableOrder() throws {
        let keyboard = try XCTUnwrap(parse("""
        <r:reference xmlns:r='https://xabber.com/protocol/references' type='mutable' begin='0' end='12'>
          <b:keyboard xmlns:b='https://xabber.com/protocol/bot-ui' columns='2'>
            <b:button type='send' label='C' data='C' />
            <b:button order='1' type='command' label='A' data='/help  city' />
            <b:button order='1' type='callback' id='b' label='B' data='&amp;data' />
          </b:keyboard>
        </r:reference>
        """))
        XCTAssertEqual(keyboard.kind, .inline)
        XCTAssertEqual(keyboard.rows.map { $0.map(\.label) }, [["A", "B"], ["C"]])
        XCTAssertEqual(keyboard.rows[0][0].action, .command("/help  city"))
        XCTAssertEqual(keyboard.rows[0][1].action, .callback("&data"))
        XCTAssertEqual(keyboard.begin, 0)
        XCTAssertEqual(keyboard.end, 12)
    }

    func testReplyIgnoresInvalidButtonsAndPreservesOneTimeState() throws {
        let keyboard = try XCTUnwrap(parse("""
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='2' end='6'>
          <keyboard xmlns='https://xabber.com/protocol/bot-ui' type='reply' one-time='true' placeholder='City'>
            <row><button type='send' label='Paris' data='Paris' /><button type='callback' label='No' data='x'/></row>
            <row><button type='url' label='No' data='https://example.org'/></row>
          </keyboard>
        </reference>
        """))
        XCTAssertEqual(keyboard.kind, .reply)
        XCTAssertTrue(keyboard.oneTime)
        XCTAssertEqual(keyboard.placeholder, "City")
        XCTAssertEqual(keyboard.rows.flatMap { $0 }.map(\.label), ["Paris"])
        XCTAssertTrue(keyboard.hasRejectedButtons)
    }

    func testRejectsInvalidEnvelopeAndSlashActions() throws {
        let refs = [
            "<reference xmlns='wrong' type='mutable' begin='0' end='1'><keyboard xmlns='https://xabber.com/protocol/bot-ui'/></reference>",
            "<reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='1'><keyboard xmlns='https://xabber.com/protocol/bot-ui'/></reference>",
            "<reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='1' end='0'><keyboard xmlns='https://xabber.com/protocol/bot-ui'/></reference>",
            "<reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='1'><container><keyboard xmlns='https://xabber.com/protocol/bot-ui'/></container></reference>"
        ]
        for xml in refs { XCTAssertNil(try parse(xml)) }
        for data in ["/", "/ help", "//example.org", "help"] {
            let xml = "<reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='1'><keyboard xmlns='https://xabber.com/protocol/bot-ui'><button type='command' label='Go' data='\(data)'/></keyboard></reference>"
            XCTAssertNil(try parse(xml), data)
        }
    }

    func testRowsOverrideColumnsAndDuplicateCallbackIdentifiersAreRejected() throws {
        let keyboard = try XCTUnwrap(parse("""
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='5'>
          <keyboard xmlns='https://xabber.com/protocol/bot-ui' columns='2'>
            <button type='send' label='Ignored' data='ignored'/>
            <row order='2'><button id='same' type='callback' label='One' data='1'/><button type='send' label='OK' data='ok'/></row>
            <row order='1'><button id='same' type='callback' label='Two' data='2'/></row>
          </keyboard>
        </reference>
        """))
        XCTAssertEqual(keyboard.rows.map { $0.map(\.label) }, [["OK"]])
        XCTAssertTrue(keyboard.hasRejectedButtons)
    }

    func testEmptyRowPreservesFallbackForPartiallyValidKeyboard() throws {
        let keyboard = try XCTUnwrap(parse("""
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='4'>
          <keyboard xmlns='https://xabber.com/protocol/bot-ui'>
            <row><button type='send' label='Go' data='Go'/></row>
            <row/>
          </keyboard>
        </reference>
        """))
        XCTAssertEqual(keyboard.rows.map { $0.map(\.label) }, [["Go"]])
        XCTAssertTrue(keyboard.hasRejectedButtons)
        let result = BotKeyboardFallbackProjection.project(body: "Pick", bodyLanguage: nil,
            keyboard: keyboard, profile: .decodedUnicodeScalars, willRender: true, conflictingRanges: [])
        XCTAssertEqual(result.body, "Pick")
        XCTAssertFalse(result.removedFallback)
    }
}
