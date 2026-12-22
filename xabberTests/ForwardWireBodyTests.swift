import XCTest
import XMPPFramework
@testable import xabber

final class ForwardWireBodyTests: XCTestCase {
    func testEscapingIncludesSymbolsAfterNonBMPCharacter() {
        let body = "😀>&<\"'"

        let escaped = body.xmlEscaping(reverse: false)

        XCTAssertEqual(escaped, "😀&gt;&amp;&lt;&quot;&apos;")
        XCTAssertEqual(escaped.unicodeScalars.count, 26)
    }

    func testEscapingIncludesSymbolsAfterCombiningSequence() {
        let body = "e\u{301}>&"

        let escaped = body.xmlEscaping(reverse: false)

        XCTAssertEqual(escaped, "e\u{301}&gt;&amp;")
        XCTAssertEqual(escaped.unicodeScalars.count, 11)
    }

    func testReverseEscapingDecodesOnceAndIncludesTrailingEntityAfterEmoji() {
        let escaped = "😀&gt; &amp;lt;"

        let body = escaped.xmlEscaping(reverse: true)

        XCTAssertEqual(body, "😀> &lt;")
    }

    func testLiteralEntityTextRoundTripsWithoutBecomingMarkup() {
        let body = "😀 &lt; &amp; &quot;"

        let escaped = body.xmlEscaping(reverse: false)

        XCTAssertEqual(escaped, "😀 &amp;lt; &amp;amp; &amp;quot;")
        XCTAssertEqual(escaped.xmlEscaping(reverse: true), body)
    }

    func testScalarDecorationMayEndInsideDecomposedGrapheme() throws {
        let message = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='alice@example.test' to='romeo@example.test' id='decomposed'>
          <body>a\u{301}b</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='1'>
            <bold xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """)

        let reference = try XCTUnwrap(parseReferences(message, primary: "decomposed", jid: "alice@example.test",
            owner: "romeo@example.test").first)

        XCTAssertEqual(reference.kind, .markup)
        XCTAssertEqual(reference.begin, 0)
        XCTAssertEqual(reference.end, 1, "The scalar prefix ending before the combining mark is exactly a")
    }

    func testScalarDecorationMayBeginInsideDecomposedGrapheme() throws {
        let message = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='alice@example.test' to='romeo@example.test' id='decomposed'>
          <body>a\u{301}b</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='1' end='3'>
            <italic xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """)

        let reference = try XCTUnwrap(parseReferences(message, primary: "decomposed", jid: "alice@example.test",
            owner: "romeo@example.test").first)

        XCTAssertEqual(reference.kind, .markup)
        XCTAssertEqual(reference.begin, 1, "Display offset counts the scalar prefix a in UTF16")
        XCTAssertEqual(reference.end, 3)
    }

    func testScalarFallbackElisionCanRemoveBaseWithoutRemovingCombiningMark() throws {
        let reference = try DDXMLElement(xmlString: """
        <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='1'/>
        """)

        let display = "a\u{301}b".excludeFromBody([reference], groupchat: nil)

        XCTAssertEqual(Array(display.unicodeScalars), Array("\u{301}b".unicodeScalars))
    }
}

final class ChatFormattingInteropTests: XCTestCase {
    private func parse(_ body: String, _ begin: Int, _ end: Int, _ tag: String,
                       resource: String = "") throws -> (String, [MessageReferenceStorageItem]) {
        let message = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='a@example.test\(resource)' type='chat'>
          <body>\(body.xmlEscaping(reverse: false))</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='\(begin)' end='\(end)'>
            \(tag)
          </reference>
        </message>
        """)
        return (MessageStorageItem().normalizedIncomingTextBody(from: message),
                parseReferences(message, primary: "p", jid: "a@example.test", owner: "b@example.test"))
    }

    private let bold = "<bold xmlns='https://xabber.com/protocol/markup'/>"
    private let link = "<link xmlns='https://xabber.com/protocol/markup'>https://example.test</link>"

    func testWebAndNativeOffsetsAfterEmoji() throws {
        for (start, resource) in [(3, "/xabber-web.0123456789abcdef"), (2, "/phone")] {
            let (body, refs) = try parse("🙂 AB", start, start + 1, bold, resource: resource)
            let range = try XCTUnwrap(refs.first?.range)
            XCTAssertEqual((body as NSString).substring(with: range), "A")
        }
        XCTAssertEqual(try parse("😀 & A", 9, 10, bold).1.first?.begin, 5)
    }

    func testAmbiguousLinkWithoutResourceDoesNotBindToWrongText() throws {
        XCTAssertTrue(try parse("🙂 AB", 3, 4, link).1.isEmpty)
    }

    func testQuoteOnlyRemovesLineMarkers() throws {
        let body = "> a > b\n> end"
        let (display, refs) = try parse(body, 0, body.xmlEscaping(reverse: false).unicodeScalars.count,
                                       "<quote xmlns='https://xabber.com/protocol/markup'/>")
        XCTAssertEqual(display, "a > b\nend")
        XCTAssertEqual(refs.first?.end, display.utf16.count)
    }

    func testChangedLabelCannotTransferToRepeatedWord() throws {
        let (text, refs) = try parse("go go", 0, 2, bold + link)
        let draft = ComposerDecorationDraft(body: text, references: refs)
        let result = try XCTUnwrap(draft.projected(onto: "hi go").first)
        XCTAssertNil(result.metadata?["uri"])
        XCTAssertEqual(result.range, NSRange(location: 0, length: 2))
    }

    func testRichDraftRestoresDisplayRangesAndDropsChangedDestination() throws {
        let (text, refs) = try parse("a & Help", 8, 12, bold + link)
        let draft = ComposerDecorationDraft(body: text, references: refs)
        let restored = try XCTUnwrap(ComposerDecorationDraft.decode(draft.data, body: text))
        XCTAssertNil(ComposerDecorationDraft.decode(draft.data, body: "different"))
        let projected = restored.projected(onto: "🙂 a & Help")
        let ref = try XCTUnwrap(projected.first)
        XCTAssertEqual(ref.range, NSRange(location: 7, length: 4))
        XCTAssertEqual(ref.metadata?["uri"] as? String, "https://example.test")
        let changed = try XCTUnwrap(restored.projected(onto: "a & Held").first)
        XCTAssertNil(changed.metadata?["uri"])
        XCTAssertEqual(changed.metadata?["styles"] as? [String], ["bold"])
    }

    func testQuoteAndCodeRoundTripAcrossEditAndPrefixInsertion() throws {
        let xml = """
        <message xmlns="jabber:client" type="chat" from="a@example.test">
          <body>&gt; a &gt; b</body>
          <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="0" end="13">
            <quote xmlns="https://xabber.com/protocol/markup"/>
          </reference>
          <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="5" end="6">
            <pre xmlns="https://xabber.com/protocol/markup" lang="swift"/>
          </reference>
        </message>
        """
        let original = try XMPPMessage(xmlString: xml)
        let refs = parseReferences(original, primary: "p", jid: "a@example.test", owner: "b@example.test")
        let draft = ComposerDecorationDraft(body: "a > b", references: refs)
        let payload = draft.outgoing(.init(body: "🙂 &\na > b", references: []))
        let item = MessageStorageItem()
        item.references.append(objectsIn: payload.references)
        let edited = try MessageManager.messageByEditingForwardComment(original, body: payload.body,
                                                                       references: item.createReferences())
        XCTAssertEqual(edited.body, "🙂 &\n> a > b")
        XCTAssertTrue(edited.xmlString.contains("lang=\"swift\""))
        let parsed = parseReferences(edited, primary: "p", jid: "a@example.test", owner: "b@example.test")
        let code = try XCTUnwrap(parsed.first { $0.kind == .markup })
        XCTAssertEqual(code.range, NSRange(location: 5, length: 1))
        XCTAssertEqual(item.normalizedIncomingTextBody(from: edited), "🙂 &\na > b")
    }

    func testWebMarkupAfterFileFallbackAndWhitespace() throws {
        let message = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" from="a@example.test/xabber-web.0123456789abcdef" type="chat">
          <body>🙂\nword</body>
          <reference xmlns="https://xabber.com/protocol/references" type="mutable" begin="0" end="2"/>
          <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="3" end="7">
            <bold xmlns="https://xabber.com/protocol/markup"/>
          </reference>
        </message>
        """)
        let item = MessageStorageItem()
        item.configureIncomingMessage(message, owner: "b@example.test", opponent: "a@example.test",
                                      outgoing: false, isRead: true, date: Date())
        XCTAssertEqual(item.body, "word")
        XCTAssertEqual(item.references.first?.range, NSRange(location: 0, length: 4))
    }
}
