import Foundation

/// UTF-16 offsets into the final, masked caption. Safe to persist alongside a sync preview.
struct ChatListFormatting: Hashable, Codable, Sendable {
    var isQuote = false
    var bold = IndexSet()
    var italic = IndexSet()

    func clipped(to text: String) -> Self? {
        let bounds = IndexSet(integersIn: 0..<text.utf16.count)
        let result = Self(isQuote: isQuote, bold: bold.intersection(bounds), italic: italic.intersection(bounds))
        return result == Self() ? nil : result
    }

    static func caption(
        _ body: String, references: [ChatAttributedBodyReference], fallbackURIs: Set<String>
    ) -> (text: String, formatting: Self?)? {
        guard !body.isEmpty else { return nil }
        if references.isEmpty, fallbackURIs.isEmpty, body.rangeOfCharacter(from: .newlines) == nil {
            let plain = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return plain.isEmpty ? nil : (plain, nil)
        }
        let length = body.utf16.count
        let runs = references.compactMap { ref -> (ChatAttributedBodyReference, NSRange)? in
            guard ref.begin >= 0, let range = ref.intersectedRange(renderedUTF16Length: length) else { return nil }
            return (ref, range)
        }
        let scope = MessageMarkup.SourceScope(runs.map { ($0.1, $0.0.structure) })
        var source = Self()
        var quoteEnd: Int?
        for (ref, range) in runs {
            let allowed = scope.permitted(ref.structure, in: range)
            if range.location == 0, (allowed ?? ref.structure)["quote"] != nil {
                quoteEnd = min(quoteEnd ?? length, range.length)
            }
            guard allowed == nil else { continue }
            let bounds = range.location..<NSMaxRange(range)
            if ref.styles.contains("bold") { source.bold.insert(integersIn: bounds) }
            if ref.styles.contains("italic") { source.italic.insert(integersIn: bounds) }
        }

        // Quote markers have already been stripped by the reference parser.
        let end = quoteEnd.flatMap { String.Index(utf16Offset: $0, in: body).samePosition(in: body) }
        let slice = body[..<(end ?? body.endIndex)]
        let fallbacks = Set(fallbackURIs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        var output = Self(isQuote: end != nil)
        var text = ""
        var offset = 0
        for line in slice.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !fallbacks.contains(value) else { continue }
            if text.isEmpty && output.isQuote { text = "» "; offset = 2 }
            else if !text.isEmpty { text += " "; offset += 1 }
            if !source.bold.isEmpty || !source.italic.isEmpty,
               let range = line.range(of: value, options: .literal) {
                let original = NSRange(range, in: body)
                let bounds = original.location..<NSMaxRange(original)
                let shift = offset - original.location
                for run in source.bold.rangeView(of: bounds) {
                    output.bold.insert(integersIn: (run.lowerBound + shift)..<(run.upperBound + shift))
                }
                for run in source.italic.rangeView(of: bounds) {
                    output.italic.insert(integersIn: (run.lowerBound + shift)..<(run.upperBound + shift))
                }
            }
            text += value
            offset += value.utf16.count
        }
        guard !text.isEmpty else { return nil }
        return (text, output == Self() ? nil : output)
    }
}
