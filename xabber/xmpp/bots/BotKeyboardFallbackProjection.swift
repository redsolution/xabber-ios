import Foundation

/// Presentation-only projection. The stored body always retains its fallback.
enum BotKeyboardFallbackProjection {
    enum Profile {
        /// Use until the sender's offset convention has been established.
        case unverified
        /// Offsets are Unicode scalar positions in the decoded selected body.
        case decodedUnicodeScalars
    }

    struct Result: Equatable {
        let body: String
        let removedFallback: Bool
    }

    /// Conflict ranges must have been validated in the same offset profile and
    /// correspond to the same selected body. Unresolved conflicts must prevent
    /// the caller from setting willRender.
    static func project(
        body: String,
        bodyLanguage: String?,
        keyboard: BotKeyboard,
        profile: Profile,
        willRender: Bool,
        conflictingRanges: [Range<Int>]
    ) -> Result {
        let fallback = Result(body: body, removedFallback: false)
        guard case .decodedUnicodeScalars = profile,
              willRender, !keyboard.hasRejectedButtons,
              !keyboard.rows.isEmpty, keyboard.rows.allSatisfy({ !$0.isEmpty }),
              matchesLanguage(keyboard.language, bodyLanguage),
              keyboard.begin >= 0, keyboard.begin < keyboard.end else {
            return fallback
        }

        let scalars = body.unicodeScalars
        guard keyboard.end <= scalars.count,
              conflictingRanges.allSatisfy({ range in
                  range.lowerBound >= 0 && range.upperBound <= scalars.count &&
                  range.lowerBound <= range.upperBound &&
                  (range.upperBound <= keyboard.begin || range.lowerBound >= keyboard.end)
              }) else {
            return fallback
        }

        let start = scalars.index(scalars.startIndex, offsetBy: keyboard.begin)
        let end = scalars.index(scalars.startIndex, offsetBy: keyboard.end)
        // Never split a displayed extended grapheme cluster, even if its scalar
        // offsets are otherwise valid.
        guard (start == body.endIndex || body.indices.contains(start)),
              (end == body.endIndex || body.indices.contains(end)) else {
            return fallback
        }

        var result = body
        result.removeSubrange(start..<end)
        return Result(body: result, removedFallback: true)
    }

    private static func matchesLanguage(_ reference: String?, _ body: String?) -> Bool {
        switch (reference, body) {
        case (nil, nil):
            return true
        case let (reference?, body?):
            return !reference.isEmpty && !body.isEmpty &&
                reference.caseInsensitiveCompare(body) == .orderedSame
        default:
            return false
        }
    }
}
