import Foundation

/// Prepared once for the current membership projection. Only the public
/// fields of a suggestion reach this index, including in incognito groups.
struct MentionSearchIndex {
    private struct Field {
        let folded: String
        let loose: String
        let words: [Substring]
        let outlines: [String]

        init(_ text: String) {
            folded = MentionSearchIndex.fold(text)
            loose = MentionSearchIndex.transliterate(folded)
            words = loose.split(whereSeparator: MentionSearchIndex.separator)
            outlines = words.map(MentionSearchIndex.outline)
        }
    }

    private struct Entry {
        let candidate: ComposerMentionCandidate
        let fields: [Field]

        init(_ candidate: ComposerMentionCandidate) {
            self.candidate = candidate
            // A bare JID already covers its login as a prefix and as a word.
            fields = [candidate.nickname, candidate.jid].compactMap { $0 }.map(Field.init)
        }

        func rank(_ query: Field, outline: String?) -> Int? {
            if fields.contains(where: { $0.folded.hasPrefix(query.folded) }) { return 0 }
            if fields.contains(where: { $0.folded.contains(query.folded) }) { return 1 }
            guard !query.loose.isEmpty else { return nil }
            if fields.contains(where: { field in
                field.loose.hasPrefix(query.loose) || field.words.contains { $0.hasPrefix(query.loose) }
            }) { return 2 }
            if let outline, fields.contains(where: { field in
                field.outlines.contains { $0.hasPrefix(outline) }
            }) { return 3 }
            return nil
        }
    }

    private let entries: [Entry]

    init(_ candidates: [ComposerMentionCandidate]) {
        entries = candidates.sorted { lhs, rhs in
            let order = lhs.nickname.localizedCaseInsensitiveCompare(rhs.nickname)
            return order == .orderedSame ? lhs.memberId < rhs.memberId : order == .orderedAscending
        }.map(Entry.init)
    }

    func results(for text: String) -> [ComposerMentionCandidate] {
        let limit = 50
        let query = Field(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.folded.isEmpty else { return entries.prefix(limit).map(\.candidate) }
        let outline = query.loose.filter { !$0.isWhitespace }.count >= 4 && !query.outlines.isEmpty
            ? query.outlines.joined(separator: " ") : nil
        var ranks = Array(repeating: [ComposerMentionCandidate](), count: 4)
        for entry in entries {
            guard let rank = entry.rank(query, outline: outline) else { continue }
            if ranks[rank].count < limit { ranks[rank].append(entry.candidate) }
        }
        return Array(ranks.joined().prefix(limit))
    }

    private static func separator(_ ch: Character) -> Bool {
        ch.isWhitespace || "@._-+()[]/,".contains(ch)
    }

    private static func outline(_ word: Substring) -> String {
        String(word.prefix(1)) + word.dropFirst().filter { !"aeiou".contains($0) }
    }

    static func fold(_ text: String) -> String {
        let scalars = text.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars
        return String(scalars.filter { !CharacterSet.nonBaseCharacters.contains($0) })
    }

    // Same loose spellings and word boundaries as Web searchMatch.js.
    private static let latin: [Character: String] = [
        "а":"a", "б":"b", "в":"v", "г":"g", "д":"d", "е":"e", "ж":"zh", "з":"z", "и":"i",
        "к":"k", "л":"l", "м":"m", "н":"n", "о":"o", "п":"p", "р":"r", "с":"s", "т":"t",
        "у":"u", "ф":"f", "х":"h", "ц":"ts", "ч":"ch", "ш":"sh", "щ":"sh", "ъ":"", "ы":"y",
        "ь":"", "э":"e", "ю":"yu", "я":"ya", "і":"i", "є":"e", "ґ":"g"
    ]

    private static func transliterate(_ text: String) -> String {
        var result = ""
        var remaining = text.reduce(into: "") { $0 += latin[$1] ?? String($1) }[...]
        while let letter = remaining.first {
            let sound: String
            var length = 1
            switch letter {
            case "s" where remaining.hasPrefix("shch"): sound = "sh"; length = 4
            case "s" where remaining.hasPrefix("sch"): sound = "sh"; length = 3
            case "d" where remaining.hasPrefix("dzh"): sound = "zh"; length = 3
            case "d" where remaining.hasPrefix("dj"), "z" where remaining.hasPrefix("zh"):
                sound = "zh"; length = 2
            case "k" where remaining.hasPrefix("kh"): sound = "h"; length = 2
            case "c" where remaining.hasPrefix("ck"): sound = "k"; length = 2
            case "c" where !remaining.hasPrefix("ch"), "q": sound = "k"
            case "x": sound = "ks"
            case "t" where remaining.hasPrefix("tz"): sound = "ts"; length = 2
            case "p" where remaining.hasPrefix("ph"): sound = "f"; length = 2
            case "w": sound = "v"
            case "y" where remaining.hasPrefix("ye") && (result.last.map(separator) ?? true):
                sound = "e"; length = 2
            case "y", "j": sound = "i"
            default: sound = String(letter)
            }
            for ch in sound where result.last != ch { result.append(ch) }
            remaining = remaining.dropFirst(length)
        }
        return result
    }
}
