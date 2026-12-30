import RealmSwift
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

    func testArchiveMarkdownEditPreservesLanguageAndEscapedRangeOnSync() throws {
        let body = "# Header\n> default:lang\n```json\n{\"lat\":61.7}\n```"
        let end = body.xmlEscaping(reverse: false).unicodeScalars.count
        let original = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' default:lang='ru' type='chat'>
          <body>\(body.xmlEscaping(reverse: false))</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='\(end)'>
            <markdown xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """)
        let refs = parseReferences(original, primary: "p", jid: "a@example.test", owner: "b@example.test")
        let changed = body.replacingOccurrences(of: "Header", with: "🙂 & Header")
        let payload = ComposerDecorationDraft(body: body, references: refs).outgoing(.init(body: changed, references: []))
        let projection = MessageStorageItem()
        projection.references.append(objectsIn: payload.references)
        let edited = try MessageManager.messageByEditingForwardComment(original, body: changed,
                                                                       references: projection.createReferences())
        let operation = RewriteV3.replace(conversation: "a@example.test", target: .init(id: "1", by: "b@example.test"),
                                           origin: nil, message: edited)
        let wire = operation.xmlString
        XCTAssertFalse(wire.contains("default:lang="))
        XCTAssertTrue(wire.contains("xml:lang=\"ru\""))
        XCTAssertTrue(wire.contains("> default:lang") || wire.contains("&gt; default:lang"))
        let parsed = try XCTUnwrap(DDXMLDocument(xmlString: wire, options: 0).rootElement())
        let wrapper = try XCTUnwrap(parsed.element(forName: "replacement"))
        let synced = XMPPMessage(from: try XCTUnwrap(wrapper.element(forName: "message")))
        XCTAssertEqual(synced.body, changed)
        let result = parseReferences(synced, primary: "p", jid: "a@example.test", owner: "b@example.test")
        XCTAssertEqual(result.first?.range, NSRange(location: 0, length: changed.utf16.count))
        XCTAssertNotNil(MessageMarkup.fields(in: result.first?.metadata)["markdown"])
    }

    func testReopeningLocalMessageForEditingUsesDisplayOffsetsWithoutChangingRetry() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let body = "🙂 & text"
        let row = MessageStorageItem()
        row.conversationType = .regular
        let bold = MessageReferenceStorageItem()
        bold.kind = .markup
        bold.begin = 8
        bold.end = 12
        bold.metadata = ["styles": ["bold"]]
        row.configureOutgoingMessage(body, legacy: body, messageId: "local", owner: "a@example.test",
                                     opponent: "b@example.test", references: [bold], inlineForwards: [])
        let xml = """
        <message xmlns='jabber:client' from='a@example.test/phone' to='b@example.test' type='chat' id='local'>
          <body>🙂 &amp; text</body>
          <origin-id xmlns='urn:xmpp:sid:0' id='local'/>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='8' end='12'>
            <bold xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """
        let stored = MessageStanzaStorageItem()
        stored.set(row.messageId, for: row.owner, with: xml, at: Date(), primary: row.primary)
        try realm.write { realm.add(row); realm.add(stored) }
        let draft = ComposerDecorationDraft(body: body, references: row.referencesForEditing())
        XCTAssertEqual(draft.projected(onto: body).first?.range, NSRange(location: 5, length: 4))
        XCTAssertEqual(draft.outgoing(.init(body: body, references: [])).references.first?.end, 12)
        XCTAssertEqual(row.references.first?.end, 12)
        try realm.write { stored.stanza = xml.replacingOccurrences(of: "text", with: "else") }
        XCTAssertEqual(row.referencesForEditing().first?.end, 12)
    }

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

@MainActor
final class ChatStructuredMarkupTests: XCTestCase {
    private let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16)]

    private func message(_ body: String, _ runs: [(String, String)]) throws -> MessageStorageItem {
        let xml = runs.map { text, markup in
            let range = (body as NSString).range(of: text)
            return """
            <reference xmlns="https://xabber.com/protocol/references" type="decoration" begin="\(range.location)" end="\(NSMaxRange(range))">
              <\(markup) xmlns="https://xabber.com/protocol/markup"/>
            </reference>
            """
        }.joined()
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" type="chat" from="a@example.test"><body>\(body)</body>\(xml)</message>
        """)
        let item = MessageStorageItem()
        item.owner = "b@example.test"
        item.opponent = "a@example.test"
        item.conversationType = .regular
        item.references.append(objectsIn: parseReferences(stanza, primary: "p", jid: item.opponent, owner: item.owner))
        item.body = item.normalizedIncomingTextBody(from: stanza, alignReferences: true)
        return item
    }

    func testHeadingAndNestedListKeepCodeAcrossDisplayPaths() throws {
        let body = "Title pwd\n- first\n10. next"
        let item = try message(body, [("pwd", "pre"), ("Title pwd", "heading level='2'"),
                                      ("- first", "li type='bullet'"), ("10. next", "li level='2' type='ordered'"),
                                      ("next", "bold")])
        let presentation = SavedMessageDisplayPolicy.presentation(for: item, currentUserJid: item.owner)
        let snapshot = ChatMessageDisplaySnapshot(item: item, presentation: presentation)
        let forward = MessageForwardsInlineStorageItem()
        forward.owner = item.owner
        forward.body = body
        forward.references.append(objectsIn: item.references)
        for text in [item.createRefBody(attributes), snapshot.attributedBody(attributes: attributes),
                     SavedMessageDisplayPolicy.attributedBody(for: presentation, attributes: attributes),
                     forward.createRefBody(attributes),
                     ChatMessageDisplaySnapshot.attributedForwardBody(body: body, references: item.references.map { ChatMessageReferenceSnapshot($0) },
                                                                     attributes: attributes, authorJid: item.owner)] {
            XCTAssertEqual(text.string, body)
            let title = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let code = try XCTUnwrap(text.attribute(.font, at: 6, effectiveRange: nil) as? UIFont)
            XCTAssertGreaterThan(title.pointSize, 16)
            XCTAssertEqual(code.pointSize, title.pointSize)
            XCTAssertTrue(code.fontDescriptor.symbolicTraits.contains([.traitMonoSpace, .traitBold]))
            let first = try XCTUnwrap(text.attribute(.paragraphStyle, at: 10, effectiveRange: nil) as? NSParagraphStyle)
            let nested = try XCTUnwrap(text.attribute(.paragraphStyle, at: 18, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertGreaterThan(first.headIndent, first.firstLineHeadIndent)
            XCTAssertGreaterThan(nested.firstLineHeadIndent, first.firstLineHeadIndent)
            XCTAssertGreaterThan(nested.headIndent, nested.firstLineHeadIndent)
            XCTAssertTrue((text.attribute(.font, at: 22, effectiveRange: nil) as? UIFont)?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        }
    }

    func testPrePreservesIndentationAndCanonicalizesLanguage() throws {
        let body = "  let a = 1\n    https://example.test\n"
        let item = try message(body, [(body, "pre language='swift'")])
        XCTAssertEqual(item.body, body)
        let text = item.createRefBody(attributes)
        XCTAssertNotNil(text.attribute(.backgroundColor, at: 2, effectiveRange: nil))
        XCTAssertNil(text.attribute(.link, at: 18, effectiveRange: nil))
        XCTAssertTrue(item.createReferences().first?.xmlString.contains("lang=\"swift\"") == true)
    }

    func testOverlappingTraitsDoNotLeakOutsideIntersection() throws {
        let text = try message("abcdef", [("abc", "bold"), ("bcdef", "italic")]).createRefBody(attributes)
        let last = try XCTUnwrap(text.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)
        XCTAssertFalse(last.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertTrue(last.fontDescriptor.symbolicTraits.contains(.traitItalic))
    }
}

extension ChatStructuredMarkupTests {
    func testQuotationContainsInlineCodeAndCopyUsesOnlyItsSource() throws {
        let item = try message("try pwd", [("try pwd", "quote"), ("pwd", "pre")])
        let text = item.createRefBody(attributes)
        let paragraph = try XCTUnwrap(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(paragraph.firstLineHeadIndent, 0)
        XCTAssertEqual(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 5), "pwd")
        XCTAssertNil(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 0))
        let block = try message("  x\n\ty\n", [("  x\n\ty\n", "pre")]).createRefBody(attributes)
        XCTAssertEqual(ChatAttributedBodyFormatter.codeForCopy(in: block, at: 5), "  x\n\ty")
    }

    func testListDepthChangesContentSignature() throws {
        let first = try message("- item", [("- item", "li type='bullet'")])
        let nested = try message("- item", [("- item", "li type='bullet' level='3'")])
        XCTAssertNotEqual(ChatAttributedTextContentSignature(first.createRefBody(attributes)),
                          ChatAttributedTextContentSignature(nested.createRefBody(attributes)))
    }
}

extension ChatStructuredMarkupTests {
    func testOlderPlaintextRowRecoversOnlyMatchingDisplayMarkup() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let item = try message("pwd", [])
        item.messageId = "stored"
        item.displayAs = .text
        item.updatePrimary()
        let stored = MessageStanzaStorageItem()
        let xml = """
        <message xmlns='jabber:client' from='a@example.test' to='b@example.test' type='chat'>
          <body>pwd</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='3'>
            <pre xmlns='https://xabber.com/protocol/markup'/>
            <link xmlns='https://xabber.com/protocol/markup'>https://example.test</link>
          </reference>
        </message>
        """
        stored.set(item.messageId, for: item.owner, with: xml, at: Date(), primary: item.primary)
        try realm.write {
            realm.add(item)
            realm.add(stored)
        }
        func rendered() -> NSAttributedString {
            let display = SavedMessageDisplayPolicy.presentation(for: item, currentUserJid: item.owner)
            return ChatMessageDisplaySnapshot(item: item, presentation: display).attributedBody(attributes: attributes)
        }
        let text = rendered()
        XCTAssertEqual(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 1), "pwd")
        XCTAssertNil(text.attribute(.link, at: 1, effectiveRange: nil))
        XCTAssertTrue(item.references.isEmpty)
        try realm.write { item.body = "old" }
        XCTAssertNil(ChatAttributedBodyFormatter.codeForCopy(in: rendered(), at: 1))
    }

    func testOnlyDeclaredMarkupProducesCodeAndDepthIsBounded() throws {
        let item = try message("x", [("x", "li type='bullet' level='999999'")])
        let style = try XCTUnwrap(item.createRefBody(attributes).attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertLessThan(style.headIndent, 110)
        XCTAssertTrue(MessageMarkup.fields(in: ["markupLeaves": ["<pre xmlns='urn:unknown'/>"]]).isEmpty)
        XCTAssertEqual(MessageMarkup.fields(in: ["markupLeaves": ["<pre xmlns='https://xabber.com/protocol/markup' language='js'/>"]])["pre"], "js")
    }
}

extension ChatStructuredMarkupTests {
    func testMessageLabelPreservesSecondParagraphIndentForTouches() throws {
        let item = try message("one\n- second", [("- second", "li type='bullet' level='3'")])
        let content = NSMutableAttributedString(attributedString: item.createRefBody(attributes))
        content.addAttribute(.link, value: "https://example.test", range: NSRange(location: 4, length: 8))
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 220, height: 100))
        label.attributedText = content
        XCTAssertFalse(label.handleGesture(CGPoint(x: 3, y: 29)))
        XCTAssertTrue(label.handleGesture(CGPoint(x: 33, y: 29)))
    }
}

extension ChatStructuredMarkupTests {
    func testScheduledCodeRetainsWhitespace() throws {
        let xml = """
        <message xmlns='jabber:client' from='a@example.test' type='chat'>
          <body>  pwd\n</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='6'>
            <pre xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """
        let content = try XCTUnwrap(ScheduledMessageContent.read(messageXML: xml, owner: "a@example.test", conversation: "b@example.test"))
        XCTAssertEqual(content.body, "  pwd\n")
        XCTAssertEqual(content.references.first?.range, NSRange(location: 0, length: 6))
    }
}

extension ChatStructuredMarkupTests {
    func testRenderStructuredMessageInLightAndDarkAppearance() throws {
        let code = "if ready {\n    run()\n}"
        let body = "Запуск проекта\n- Откройте терминал\n- Введите pwd\n10. Проверьте путь\nВажно сохранить отступы\n" + code
        let item = try message(body, [
            ("Запуск проекта", "heading level='2'"), ("- Откройте терминал", "li type='bullet'"),
            ("- Введите pwd", "li type='bullet' level='2'"), ("pwd", "pre"),
            ("10. Проверьте путь", "li type='ordered'"), ("путь", "italic"),
            ("Важно сохранить отступы", "quote"), ("Важно", "bold"), (code, "pre lang='swift'")
        ])
        for appearance in [UIUserInterfaceStyle.light, .dark] {
            UITraitCollection(userInterfaceStyle: appearance).performAsCurrent {
                let text = item.createRefBody([.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label])
                let size = text.boundingRect(with: CGSize(width: 285, height: 1000),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).integral.size
                let label = MessageLabel(frame: CGRect(origin: .zero, size: CGSize(width: 285, height: size.height)))
                label.overrideUserInterfaceStyle = appearance
                label.attributedText = text
                let image = UIGraphicsImageRenderer(size: CGSize(width: 317, height: size.height + 32)).image { context in
                    UIColor.systemBackground.setFill()
                    context.fill(CGRect(origin: .zero, size: CGSize(width: 317, height: size.height + 32)))
                    context.cgContext.translateBy(x: 16, y: 16)
                    label.drawText(in: label.bounds)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = appearance == .light ? "Light" : "Dark"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTAssertGreaterThan(size.height, 8 * 17)
            }
        }
    }
}

@MainActor
final class ChatSpoilerTests: XCTestCase {
    private let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 17)]
    private func item(_ body: String = "secret end") throws -> MessageStorageItem {
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='a@example.test' type='chat'>
          <body>\(body)</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='6'>
            <spoiler xmlns='https://xabber.com/protocol/markup'/>
            <bold xmlns='https://xabber.com/protocol/markup'/>
            <link xmlns='https://xabber.com/protocol/markup'>https://example.test</link>
          </reference>
        </message>
        """)
        let row = MessageStorageItem()
        row.primary = "one"
        row.owner = "b@example.test"
        row.opponent = "a@example.test"
        row.body = body
        row.legacyBody = body
        row.references.append(objectsIn: parseReferences(stanza, primary: row.primary, jid: row.opponent, owner: row.owner))
        return row
    }

    func testPreviewsAndClipboardHideSpoilerWithoutMutatingSource() throws {
        let row = try item()
        XCTAssertEqual(row.displayedBody(), "██████ end")
        XCTAssertEqual(row.copyableBodyText(), "██████ end")
        XCTAssertEqual(row.createRefBody(attributes).string, "██████ end")
        XCTAssertEqual(row.body, "secret end")
        XCTAssertTrue(row.createReferences().first?.xmlString.contains("spoiler") == true)
    }
}

extension ChatSpoilerTests {
    private func timeline(_ row: MessageStorageItem) -> NSAttributedString {
        let display = SavedMessageDisplayPolicy.presentation(for: row, currentUserJid: row.owner)
        return ChatMessageDisplaySnapshot(item: row, presentation: display).attributedBody(attributes: attributes)
    }

    func testRevealSurvivesReuseOnlyForSameMessageAndUneditedText() throws {
        let state = ChatSpoilerReveals()
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 300, height: 75))
        let text = timeline(try item())
        label.bindMessage(text, primary: "one", reveals: state)
        XCTAssertFalse(label.accessibilityLabel?.contains("secret") ?? true)
        XCTAssertTrue(label.handleGesture(CGPoint(x: 5, y: 10)))
        XCTAssertEqual(label.accessibilityLabel, "secret end")
        label.bindMessage(text, primary: "two", reveals: state)
        XCTAssertFalse(label.accessibilityLabel?.contains("secret") ?? true)
        label.bindMessage(text, primary: "one", reveals: state)
        XCTAssertEqual(label.accessibilityLabel, "secret end")
        label.bindMessage(timeline(try item("edited end")), primary: "one", reveals: state)
        XCTAssertFalse(label.accessibilityLabel?.contains("edited") ?? true)
        XCTAssertTrue(label.accessibilityActivate())
        XCTAssertEqual(label.accessibilityLabel, "edited end")
        label.attributedText = nil
        XCTAssertNil(label.accessibilityLabel)
    }

    func testForwardAndSavedPreviewStayMaskedAndEditableSourceSurvives() throws {
        let row = try item()
        row.conversationType = .saved
        let presentation = SavedMessageDisplayPolicy.presentation(for: row, currentUserJid: row.owner)
        let preview = SavedMessageDisplayPolicy.attributedBody(for: presentation, attributes: attributes)
        XCTAssertEqual(preview.string, "██████ end")
        XCTAssertNil(preview.attribute(.link, at: 2, effectiveRange: nil))
        let forward = ChatMessageDisplaySnapshot.attributedForwardBody(
            body: row.body, references: row.references.map { ChatMessageReferenceSnapshot($0) },
            attributes: attributes, authorJid: row.owner)
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 300, height: 75))
        label.bindMessage(forward, primary: "fwd", reveals: ChatSpoilerReveals())
        XCTAssertFalse(label.accessibilityLabel?.contains("secret") ?? true)
        XCTAssertTrue(label.accessibilityActivate())
        XCTAssertEqual(label.accessibilityLabel, row.body)
        XCTAssertTrue((forward.attribute(.font, at: 1, effectiveRange: nil) as? UIFont)?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        XCTAssertEqual(row.displayedBody(), "██████ end")
    }

    func testIndependentRangesAndEmoji() {
        let body = "👩‍💻 A B"
        let emoji = (body as NSString).range(of: "👩‍💻")
        let b = (body as NSString).range(of: "B")
        let text = ChatAttributedBodyFormatter.format(body: body, references: [
            .markup(begin: 0, end: emoji.length, styles: [], structure: ["spoiler": "1"]),
            .markup(begin: b.location, end: NSMaxRange(b), styles: [], structure: ["spoiler": "1"])
        ], attributes: attributes, spoilerMode: .timeline)
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 300, height: 75))
        label.bindMessage(text, primary: "emoji", reveals: ChatSpoilerReveals())
        XCTAssertEqual(label.accessibilityLabel, "█████ A █")
        XCTAssertTrue(label.accessibilityActivate())
        XCTAssertEqual(label.accessibilityLabel, "👩‍💻 A █")
        XCTAssertTrue(label.accessibilityActivate())
        XCTAssertEqual(label.accessibilityLabel, body)
    }

    func testSynchronizedPreviewMasksAfterEscaping() throws {
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='a@example.test' type='chat'>
          <body>A &amp; secret</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='8' end='14'>
            <spoiler xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """)
        let preview = LastChatListSyncPreviewParser.projection(owner: "b@example.test", conversationPrimary: "chat",
                                                              lastMessageID: "one", messageElement: stanza)
        XCTAssertEqual(preview?.text, "A & ██████")
    }
}

extension ChatSpoilerTests {
    func testSpoilerRenderingKeepsLayoutAndRestoresNestedStyles() {
        let hidden = "зелёный 🟢"
        let body = "Ответ — " + hidden + "\nПродолжение следует"
        let range = (body as NSString).range(of: hidden)
        let text = ChatAttributedBodyFormatter.format(body: body, references: [
            .markup(begin: range.location, end: NSMaxRange(range), styles: ["bold"], structure: ["spoiler": "1"])
        ], attributes: attributes, searchedText: "зелёный", spoilerMode: .timeline)
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 270, height: 65))
        label.overrideUserInterfaceStyle = .light
        label.bindMessage(text, primary: "image", reveals: ChatSpoilerReveals())
        func render(_ name: String) -> UIImage {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 302, height: 85)).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 302, height: 85))
                context.cgContext.translateBy(x: 16, y: 16)
                label.drawText(in: label.bounds)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            return image
        }
        let before = render("Concealed")
        let size = label.intrinsicContentSize
        XCTAssertTrue(label.accessibilityActivate())
        XCTAssertEqual(label.intrinsicContentSize, size)
        XCTAssertNotEqual(before.pngData(), render("Revealed").pngData())
    }

    func testAmbiguousEmojiLinkDoesNotDiscardSpoiler() throws {
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='a@example.test' type='chat'>
          <body>🙂 AB</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='3' end='4'>
            <spoiler xmlns='https://xabber.com/protocol/markup'/>
            <link xmlns='https://xabber.com/protocol/markup'>https://example.test</link>
          </reference>
        </message>
        """)
        let refs = parseReferences(stanza, primary: "id", jid: "a@example.test", owner: "b@example.test")
        XCTAssertEqual(ChatSpoilers.preview("🙂 AB", references: refs), "🙂 ██")
        XCTAssertNil(refs.first?.url)
    }
}

extension ChatSpoilerTests {
    func testOlderRowWithOnlyStoredXMLAlsoMasksPreview() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let row = try item()
        row.messageId = "stored"
        row.conversationType = .regular
        row.displayAs = .text
        let stored = MessageStanzaStorageItem()
        let xml = """
        <message xmlns='jabber:client' from='a@example.test' to='b@example.test' type='chat'>
          <body>secret end</body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='6'>
            <spoiler xmlns='https://xabber.com/protocol/markup'/>
          </reference>
        </message>
        """
        row.references.removeAll()
        stored.set(row.messageId, for: row.owner, with: xml, at: Date(), primary: row.primary)
        try realm.write { realm.add(row); realm.add(stored) }
        XCTAssertEqual(row.previewBody, "██████ end")
        XCTAssertEqual(row.copyableBodyText(), "██████ end")
        XCTAssertEqual(row.createRefBody(attributes).string, "██████ end")
        XCTAssertTrue(row.references.isEmpty)
    }
}

@MainActor
final class ChatMarkupPriorityTests: XCTestCase {
    private let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16)]
    private let markup = "https://xabber.com/protocol/markup"
    private let link = "<link xmlns='https://xabber.com/protocol/markup'>https://example.test</link>"

    private func tag(_ name: String) -> String { "<\(name) xmlns='\(markup)'/>" }

    private func parse(_ body: String, _ runs: [(Int, Int, String)]) throws -> MessageStorageItem {
        let xml = runs.map { start, end, children in
            "<reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='\(start)' end='\(end)'>\(children)</reference>"
        }.joined()
        let message = try XMPPMessage(xmlString: """
        <message xmlns='jabber:client' from='a@example.test/xabber-web.0123456789abcdef' type='chat'>
          <body>\(body.xmlEscaping(reverse: false))</body>\(xml)
        </message>
        """)
        let row = MessageStorageItem()
        row.owner = "b@example.test"
        row.references.append(objectsIn: parseReferences(message, primary: "p", jid: "a@example.test", owner: row.owner))
        row.body = row.normalizedIncomingTextBody(from: message, alignReferences: true)
        return row
    }

    func testCodeRejectsInternalAndPartialDecorationsButPreservesOuterAndAdjacentOnes() throws {
        for source in ["pre", "markdown"] {
            let runs = [(2, 6, tag(source)), (3, 5, link), (0, 3, tag("italic")),
                        (0, 2, tag("underline")), (0, 7, tag("li type='ordered'"))]
            for ordered in [runs, Array(runs.reversed())] {
                let row = try parse("1. abcd", ordered)
                let text = row.createRefBody(attributes)
                XCTAssertEqual(row.references.count, 3)
                XCTAssertNil(text.attribute(.link, at: 4, effectiveRange: nil))
                XCTAssertNotNil(text.attribute(.underlineStyle, at: 0, effectiveRange: nil))
                let paragraph = try XCTUnwrap(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertGreaterThan(paragraph.headIndent, 0)
                let font = try XCTUnwrap(text.attribute(.font, at: 1, effectiveRange: nil) as? UIFont)
                XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.traitItalic))
            }
        }
    }

    func testMarkdownOwnsSourceWithoutLosingSpoilerOrWhitespace() throws {
        let source = "  > abc\n"
        let row = try parse(source, [(0, 11, tag("quote") + tag("pre") + tag("markdown") + tag("bold") + link),
                                     (2, 6, tag("spoiler"))])
        XCTAssertEqual(row.body, source)
        XCTAssertEqual(row.previewBody, "  > abc\n".replacingOccurrences(of: ">", with: "█"))
        let text = row.createRefBody(attributes)
        XCTAssertNil(text.attribute(.link, at: 1, effectiveRange: nil))
        XCTAssertNil(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 1))
        XCTAssertTrue(row.createReferences().contains { $0.xmlString.contains("markdown") })
    }

    func testSeparateMarkdownWinsOverPreRegardlessOfOrder() throws {
        let runs = [(0, 3, tag("pre")), (0, 3, tag("markdown")), (0, 3, tag("bold"))]
        for ordered in [runs, Array(runs.reversed())] {
            let row = try parse("abc", ordered)
            XCTAssertEqual(row.references.count, 1)
            let first = try XCTUnwrap(row.references.first)
            XCTAssertNotNil(MessageMarkup.fields(in: first.metadata)["markdown"])
            XCTAssertNil(ChatAttributedBodyFormatter.codeForCopy(in: row.createRefBody(attributes), at: 0))
        }
    }

    func testConflictingQuoteDoesNotStripCodeAndSpoilerSurvives() throws {
        let row = try parse("x\n> pwd", [(2, 10, tag("quote")), (0, 10, tag("pre")), (7, 10, tag("spoiler") + link)])
        XCTAssertEqual(row.body, "x\n> pwd")
        XCTAssertEqual(row.previewBody, "x\n> ███")
        XCTAssertFalse(row.references.contains { $0.url != nil })
    }

    func testCombinedQuoteAndMentionPreserveSiblingStyles() throws {
        let row = try parse("> Bob", [(0, 8, tag("quote") + tag("bold")),
                                      (5, 8, "<mention xmlns='\(markup)'>xmpp:b@example.test</mention>" + tag("italic"))])
        XCTAssertEqual(row.body, "Bob")
        let text = row.createRefBody(attributes)
        let font = try XCTUnwrap(text.attribute(.font, at: 1, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains([.traitBold, .traitItalic]))
        XCTAssertEqual(text.attribute(.link, at: 1, effectiveRange: nil) as? String, "xmpp:b@example.test")
        XCTAssertEqual(row.references.filter { $0.kind == .markup }.count, 2)
        XCTAssertEqual(row.references.filter { $0.kind == .mention }.count, 1)
    }

    func testAttributeValidationAndCanonicalSerialization() throws {
        func fields(_ element: String) throws -> [String: String] {
            let row = try parse("abc", [(0, 3, tag(element))])
            return MessageMarkup.fields(in: row.references.first?.metadata)
        }
        for element in ["heading", "heading level='99'", "heading level='0'", "heading level='2x'"] {
            XCTAssertEqual(try fields(element)["heading"], "3")
        }
        XCTAssertEqual(try fields("li type='other' level='9'")["li"], "1")
        XCTAssertEqual(try fields("li type='other'")["listType"], "bullet")
        XCTAssertEqual(try fields("li level='8'")["li"], "8")
        XCTAssertEqual(try fields("pre lang='' language='C++'")["pre"], "C++")
        XCTAssertEqual(try fields("pre lang=' c# ' language='go'")["pre"], "c#")
        for bad in ["bad name", "bad/name", String(repeating: "a", count: 33)] {
            let row = try parse("abc", [(0, 3, tag("pre lang='\(bad)'"))])
            XCTAssertEqual(MessageMarkup.fields(in: row.references.first?.metadata)["pre"], "")
            XCTAssertFalse(try XCTUnwrap(row.createReferences().first).xmlString.contains("lang="))
        }
    }

    func testInvalidEntityBoundariesAndEmptyRangesAreIgnored() throws {
        let row = try parse("a&b", [(2, 4, link), (0, 0, tag("bold")), (6, 7, tag("italic"))])
        XCTAssertEqual(row.references.count, 1)
        XCTAssertEqual(row.references.first?.range, NSRange(location: 2, length: 1))
    }

    func testLegacyMonospaceKeepsEmphasisWithoutCodeBlockActions() throws {
        let row = try parse("abc", [(0, 3, tag("monospace") + tag("bold"))])
        let text = row.createRefBody(attributes)
        let font = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains([.traitMonoSpace, .traitBold]))
        XCTAssertNil(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 0))
    }

    func testStoredMarkdownBlocksAutomaticAndExplicitLinks() throws {
        let body = "https://example.test"
        let fields = MessageMarkup.fields(in: ["structure": [String: String](), "markupLeaves": [tag("markdown")]])
        let rendered = ChatAttributedBodyFormatter.format(body: body, references: [
            .markup(begin: 0, end: body.utf16.count, styles: [], structure: fields),
            .markup(begin: 1, end: 4, styles: ["uri"], destination: "https://other.test")
        ], attributes: attributes)
        XCTAssertNil(rendered.attribute(.link, at: 2, effectiveRange: nil))
        XCTAssertNil(rendered.attribute(.link, at: 10, effectiveRange: nil))
        XCTAssertNil(ChatAttributedBodyFormatter.codeForCopy(in: rendered, at: 2))
    }

    func testWebRangesAfterEmojiKeepCodeAndSiblingEmphasisSeparate() throws {
        let row = try parse("🙂abc", [(2, 4, tag("pre")), (2, 3, tag("italic")), (4, 5, tag("bold"))])
        let text = row.createRefBody(attributes)
        XCTAssertEqual(ChatAttributedBodyFormatter.codeForCopy(in: text, at: 2), "ab")
        XCTAssertEqual(row.references.count, 2)
        let font = try XCTUnwrap(text.attribute(.font, at: 4, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    func testScheduledMarkdownPreservesQuotedSourceAndWhitespace() throws {
        let xml = """
        <message xmlns='jabber:client' type='chat'>
          <body>&gt; abc </body>
          <reference xmlns='https://xabber.com/protocol/references' type='decoration' begin='0' end='9'>
            \(tag("quote"))\(tag("markdown"))
          </reference>
        </message>
        """
        let scheduled = try XCTUnwrap(ScheduledMessageContent.read(messageXML: xml, owner: "b@example.test", conversation: "a@example.test"))
        XCTAssertEqual(scheduled.body, "> abc ")
        XCTAssertEqual(scheduled.references.first?.range, NSRange(location: 0, length: 6))
    }

    func testDuplicateQuoteCannotDiscardSiblingSpoiler() throws {
        for children in [[tag("quote"), tag("quote") + tag("spoiler")], [tag("quote") + tag("spoiler"), tag("quote")]] {
            let row = try parse("> abc", children.map { (0, 8, $0) })
            XCTAssertEqual(row.body, "abc")
            XCTAssertEqual(row.previewBody, "███")
            XCTAssertEqual(row.references.filter { $0.kind == .quote }.count, 1)
        }
    }
}
