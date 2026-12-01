import XCTest
@testable import xabber

final class BotKeyboardFallbackProjectionTests: XCTestCase {
    private func keyboard(begin: Int, end: Int, language: String? = nil, partial: Bool = false) -> BotKeyboard {
        BotKeyboard(kind: .inline, begin: begin, end: end, language: language,
                    oneTime: false, placeholder: nil,
                    rows: [[BotKeyboard.Button(id: nil, label: "Go", action: .send("Go"), documentIndex: 0)]],
                    hasRejectedButtons: partial)
    }

    func testConfirmedProfileRemovesOnlySelectedUnicodeScalarRange() {
        let result = BotKeyboardFallbackProjection.project(
            body: "a😀button fin", bodyLanguage: nil,
            keyboard: keyboard(begin: 2, end: 8), profile: .decodedUnicodeScalars,
            willRender: true, conflictingRanges: []
        )
        XCTAssertEqual(result.body, "a😀 fin")
        XCTAssertTrue(result.removedFallback)
    }

    func testRetainsTextForUnavailableOrIncompleteRendering() {
        for (profile, render, partial) in [
            (BotKeyboardFallbackProjection.Profile.unverified, true, false),
            (.decodedUnicodeScalars, false, false),
            (.decodedUnicodeScalars, true, true)
        ] {
            let result = BotKeyboardFallbackProjection.project(
                body: "Go now", bodyLanguage: nil, keyboard: keyboard(begin: 0, end: 2, partial: partial),
                profile: profile, willRender: render, conflictingRanges: []
            )
            XCTAssertEqual(result.body, "Go now")
            XCTAssertFalse(result.removedFallback)
        }
    }

    func testRejectsWrongLanguageOverlapsAndInvalidBounds() {
        let cases: [(BotKeyboard, String?, [Range<Int>])] = [
            (keyboard(begin: 0, end: 2, language: "ru"), "en", []),
            (keyboard(begin: 0, end: 2), "en", []),
            (keyboard(begin: 0, end: 2), nil, [1..<3]),
            (keyboard(begin: 0, end: 99), nil, []),
            (keyboard(begin: 2, end: 2), nil, [])
        ]
        for (item, language, conflicts) in cases {
            let result = BotKeyboardFallbackProjection.project(
                body: "Go now", bodyLanguage: language, keyboard: item,
                profile: .decodedUnicodeScalars, willRender: true, conflictingRanges: conflicts
            )
            XCTAssertEqual(result.body, "Go now")
            XCTAssertFalse(result.removedFallback)
        }
    }

    func testKeepsWholeTextWhenRangeCutsGraphemeCluster() {
        for (body, end) in [("e\u{301} rest", 1), ("👩‍💻 rest", 1)] {
            let result = BotKeyboardFallbackProjection.project(
                body: body, bodyLanguage: nil, keyboard: keyboard(begin: 0, end: end),
                profile: .decodedUnicodeScalars, willRender: true, conflictingRanges: []
            )
            XCTAssertEqual(result.body, body)
            XCTAssertFalse(result.removedFallback)
        }
    }

    func testMatchingLanguageIsCaseInsensitiveAndEntitiesRemainLiteral() {
        let result = BotKeyboardFallbackProjection.project(
            body: "a&button<b", bodyLanguage: "RU-ru",
            keyboard: keyboard(begin: 2, end: 8, language: "ru-RU"),
            profile: .decodedUnicodeScalars, willRender: true, conflictingRanges: []
        )
        XCTAssertEqual(result.body, "a&<b")
        XCTAssertTrue(result.removedFallback)
    }
}
