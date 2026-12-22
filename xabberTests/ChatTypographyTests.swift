import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatTypographyTests: XCTestCase {
    private func render(_ rows: [(String, [String: String])], size: CGFloat = 17) -> NSAttributedString {
        let body = rows.map { $0.0 }.joined(separator: "\n")
        var cursor = 0
        let refs = rows.map { line, fields -> ChatAttributedBodyReference in
            defer { cursor += line.utf16.count + 1 }
            return .markup(begin: cursor, end: cursor + line.utf16.count, styles: [], structure: fields)
        }
        return ChatAttributedBodyFormatter.format(body: body, references: refs,
            attributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.label], spoilerMode: .timeline)
    }

    private func style(_ text: NSAttributedString, _ token: String) throws -> NSParagraphStyle {
        let index = (text.string as NSString).range(of: token).location
        return try XCTUnwrap(text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
    }

    func testCompactHeadingScaleAndSpacingFollowBodyFont() throws {
        for base: CGFloat in [17, 26] {
            for (index, scale) in [1.15, 1.08, 1.02, 1, 1, 1].enumerated() {
                let text = render([("Body", [:]), ("Title", ["heading": String(index + 1)])], size: base)
                let font = try XCTUnwrap(text.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)
                XCTAssertEqual(font.pointSize, base * scale, accuracy: 0.1)
                XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
                XCTAssertGreaterThan(try style(text, "Title").paragraphSpacingBefore, 4)
            }
        }
        XCTAssertEqual(try style(render([("Title", ["heading": "1"])]), "Title").paragraphSpacingBefore, 0)
    }

    func testOrderedColumnsRespectSenderNumbersAndWrapping() throws {
        let fields = ["li": "1", "listType": "ordered"]
        let text = render([("9. One", fields), ("10. Two", fields), ("123) Three", fields)])
        let first = try style(text, "One")
        let second = try style(text, "Two")
        let last = try style(text, "Three")
        XCTAssertGreaterThan(first.firstLineHeadIndent, second.firstLineHeadIndent)
        XCTAssertEqual(first.headIndent, second.headIndent)
        XCTAssertEqual(second.headIndent, last.headIndent)
        XCTAssertEqual(text.string, "9. One\n10. Two\n123) Three")
    }

    func testQuotesUseSecondaryColorAndFollowParagraphDirection() throws {
        let text = render([("Встреча", ["quote":"1"]), ("مرحبا بالعالم", ["quote":"1"]), ("After", [:])])
        let color = try XCTUnwrap(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(color.cgColor.alpha, 0.8, accuracy: 0.01)
        XCTAssertEqual(try style(text, "مرحبا").baseWritingDirection, .rightToLeft)
        XCTAssertEqual(try style(text, "Встреча").baseWritingDirection, .leftToRight)
        XCTAssertEqual(try style(text, "After").headIndent, 0)
        XCTAssertEqual(text.attribute(.foregroundColor, at: text.length - 1, effectiveRange: nil) as? UIColor, .label)
    }

    func testApprovedTypographyInLightDarkAndRightToLeft() {
        let ordered = ["li": "1", "listType": "ordered"]
        let rows = [
            ("Поход в субботу", ["heading": "1"]), ("Встречаемся в 8:30 у вокзала.", [:]),
            ("Что взять", ["heading": "2"]), ("- Вода и перекус", ["li": "1"]),
            ("- Запасная одежда", ["li": "1"]), ("* тёплая кофта", ["li": "2"]),
            ("+ сухие носки", ["li": "2"]), ("Маршрут", ["heading": "2"]),
            ("1. Доехать до станции Озёрная.", ordered),
            ("2. Пройти по лесной тропе до смотровой площадки.", ordered),
            ("3. Вернуться к закату.", ordered),
            ("После дождя на тропе скользко.\nЛучше надеть треккинговые ботинки.", ["quote": "1"])
        ]
        let arabic = [("خطة الرحلة", ["heading":"1"]), ("- الماء والطعام", ["li":"1"]),
                      ("9. نلتقي عند المحطة في الصباح الباكر", ordered), ("10. العودة قبل الغروب", ordered),
                      ("الطريق زلق بعد المطر", ["quote":"1"])]
        for (name, text, appearance) in [("Hike-Light", render(rows), UIUserInterfaceStyle.light),
                                         ("Hike-Dark", render(rows), .dark),
                                         ("Hike-RTL", render(arabic, size: 23), .light)] {
            let width: CGFloat = 310
            let rect = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                         options: [.usesLineFragmentOrigin], context: nil)
            let label = MessageLabel(frame: CGRect(x: 12, y: 12, width: width, height: ceil(rect.height)))
            let window = UIWindow(frame: label.frame.insetBy(dx: -12, dy: -12))
            window.overrideUserInterfaceStyle = appearance
            window.addSubview(label)
            window.isHidden = false
            defer { window.isHidden = true }
            XCTAssertEqual(label.traitCollection.userInterfaceStyle, appearance)
            label.tintColor = .systemBlue
            label.bindMessage(text, primary: name, reveals: nil)
            label.traitCollection.performAsCurrent {
                let image = UIGraphicsImageRenderer(size: CGSize(width: width + 24, height: label.bounds.height + 24)).image { ctx in
                    (appearance == .light ? UIColor(red: 0.84, green: 1, blue: 0.73, alpha: 1) : UIColor(white: 0.14, alpha: 1)).setFill()
                    ctx.fill(CGRect(origin: .zero, size: CGSize(width: width + 24, height: label.bounds.height + 24)))
                    ctx.cgContext.translateBy(x: 12, y: 12)
                    label.layer.render(in: ctx.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}

extension ChatTypographyTests {
    func testListMarkerOnlyReplacesARealPrefixForDisplay() throws {
        let text = render([("- first", ["li":"1"]), ("+ nested", ["li":"2"]),
                           ("10) last", ["li":"1", "listType":"ordered"]), ("unaltered", ["li":"1"])])
        XCTAssertEqual(text.string, "- first\n+ nested\n10) last\nunaltered")
        for (start, marker) in [("- first", "•"), ("+ nested", "◦"), ("unaltered", "•")] {
            let at = (text.string as NSString).range(of: start).location
            XCTAssertEqual(text.attribute(ChatAttributedBodyFormatter.listMarker, at: at, effectiveRange: nil) as? String, marker)
            let prefix = text.attribute(ChatAttributedBodyFormatter.markerPrefix, at: at, effectiveRange: nil)
            XCTAssertEqual(prefix != nil, start != "unaltered")
        }
    }

    func testListInQuoteKeepsInlineTraitsAndLinkOffsets() throws {
        let body = "- 📍 маршрут"
        let range = (body as NSString).range(of: "маршрут")
        let refs: [ChatAttributedBodyReference] = [
            .markup(begin: 0, end: body.utf16.count, styles: [], structure: ["quote":"1"]),
            .markup(begin: 0, end: body.utf16.count, styles: [], structure: ["li":"2"]),
            .markup(begin: range.location, end: NSMaxRange(range), styles: ["bold", "uri"], destination: "https://example.test")
        ]
        for order in [refs, Array(refs.reversed())] {
            let text = ChatAttributedBodyFormatter.format(body: body, references: order,
                                                          attributes: [.font: UIFont.systemFont(ofSize: 17)])
            XCTAssertEqual(text.string, body)
            XCTAssertGreaterThan(try style(text, "маршрут").headIndent, 30)
            let font = try XCTUnwrap(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitBold))
            var effective = NSRange()
            XCTAssertNotNil(text.attribute(.link, at: range.location, effectiveRange: &effective))
            XCTAssertEqual(effective, range)
        }
    }
}

extension ChatTypographyTests {
    func testMultilineQuoteSpacingIsOutsideTheQuote() throws {
        let text = render([("Intro", [:]), ("First\nLast", ["quote":"1"])])
        let first = try style(text, "First")
        let last = try style(text, "Last")
        XCTAssertGreaterThan(first.paragraphSpacingBefore, 0)
        XCTAssertEqual(first.paragraphSpacing, 0)
        XCTAssertEqual(last.paragraphSpacingBefore, 0)
        XCTAssertGreaterThan(last.paragraphSpacing, 0)
    }
}

extension ChatTypographyTests {
    func testPartiallyHiddenNumberCannotBeRecoveredFromPreviewMarker() {
        let text = ChatAttributedBodyFormatter.format(body: "42. Date", references: [
            .markup(begin: 0, end: 8, styles: [], structure: ["li":"1", "listType":"ordered"]),
            .markup(begin: 1, end: 2, styles: [], structure: ["spoiler":"1"])
        ], attributes: [.font: UIFont.systemFont(ofSize: 17)])
        XCTAssertEqual(text.string, "4█. Date")
        XCTAssertNil(text.attribute(ChatAttributedBodyFormatter.listMarker, at: 0, effectiveRange: nil))
    }
}
