import UIKit
import MaterialComponents.MDCPalettes

struct ChatAttributedBodyReference {
    enum Kind: Equatable {
        case markup
        case mention
    }

    let kind: Kind
    let begin: Int
    let end: Int
    let styles: [String]
    let structure: [String: String]
    let destination: String?
    let mentionColor: UIColor?

    private init(
        kind: Kind,
        begin: Int,
        end: Int,
        styles: [String],
        structure: [String: String] = [:],
        destination: String?,
        mentionColor: UIColor?
    ) {
        self.kind = kind
        self.begin = begin
        self.end = end
        self.styles = styles
        self.structure = structure
        self.destination = destination
        self.mentionColor = mentionColor
    }

    static func markup(
        begin: Int,
        end: Int,
        styles: [String],
        structure: [String: String] = [:],
        destination: String? = nil
    ) -> ChatAttributedBodyReference {
        ChatAttributedBodyReference(
            kind: .markup,
            begin: begin,
            end: end,
            styles: styles,
            structure: structure,
            destination: destination,
            mentionColor: nil
        )
    }

    static func mention(
        begin: Int,
        end: Int,
        destination: String?,
        color: UIColor? = nil
    ) -> ChatAttributedBodyReference {
        ChatAttributedBodyReference(
            kind: .mention,
            begin: begin,
            end: end,
            styles: [],
            destination: destination,
            mentionColor: color
        )
    }

    init(
        storageReference reference: MessageReferenceStorageItem,
        mentionColor: UIColor?
    ) {
        self.kind = reference.kind == .mention ? .mention : .markup
        self.begin = reference.begin
        self.end = reference.end
        let metadata = reference.metadata
        self.styles = metadata?["styles"] as? [String] ?? []
        self.structure = reference.kind == .quote ? ["quote": "1"] : MessageMarkup.fields(in: metadata)
        self.destination = metadata?["uri"] as? String ?? reference.url
        self.mentionColor = mentionColor
    }

    func intersectedRange(renderedUTF16Length: Int) -> NSRange? {
        guard begin < end, renderedUTF16Length > 0 else { return nil }
        let lowerBound = max(0, begin)
        let upperBound = min(renderedUTF16Length, end)
        guard lowerBound < upperBound else { return nil }
        return NSRange(location: lowerBound, length: upperBound - lowerBound)
    }
}

/// Only the interactive timeline keeps the original glyphs for layout.
/// All detached previews receive a string with no concealed text or targets.
enum ChatSpoilers {
    enum Mode { case preview, timeline, editing }
    static let key = NSAttributedString.Key("xabber.spoiler")

    static func ranges(_ ranges: [NSRange], in body: String) -> [NSRange] {
        let source = body as NSString
        var result: [NSRange] = []
        for raw in ranges.sorted(by: { $0.location < $1.location }) {
            guard raw.location >= 0, raw.length > 0, raw.location < source.length else { continue }
            let clipped = NSRange(location: raw.location, length: min(raw.length, source.length - raw.location))
            let range = source.rangeOfComposedCharacterSequences(for: clipped)
            if let last = result.last, NSMaxRange(last) > range.location {
                result[result.count - 1] = NSUnionRange(last, range)
            } else {
                result.append(range)
            }
        }
        return result
    }

    static func masked(_ body: String, ranges: [NSRange]) -> String {
        guard !ranges.isEmpty else { return body }
        let text = NSMutableString(string: body)
        for range in ranges.reversed() {
            text.replaceCharacters(in: range, with: String(repeating: "█", count: range.length))
        }
        return text as String
    }

    static func preview(_ body: String, references: [MessageReferenceStorageItem]) -> String {
        let hidden = references.compactMap { ref -> NSRange? in
            guard ref.kind == .markup, ref.begin >= 0, ref.end > ref.begin,
                  MessageMarkup.fields(in: ref.metadata)["spoiler"] != nil else { return nil }
            return ref.range
        }
        return masked(body, ranges: ranges(hidden, in: body))
    }

    static func markedRanges(in text: NSAttributedString) -> [NSRange] {
        var result: [NSRange] = []
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { result.append(range) }
        }
        return result
    }
}

enum ChatAttributedBodyFormatter {
    private static let plainURLDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    /// Attribute precedence is intentionally stable: base attributes, markup,
    /// mention presentation/destination, plain URL fill, then search background.
    /// Search is an overlay and never replaces semantic font, color, or link data.
    static func format(
        body: String,
        references: [ChatAttributedBodyReference],
        attributes: [NSAttributedString.Key: Any],
        searchedText: String? = nil,
        searchedTextColor: UIColor? = nil,
        detectsPlainURLs: Bool = true,
        spoilerMode: ChatSpoilers.Mode = .preview
    ) -> NSAttributedString {
        let string = NSMutableAttributedString(string: body)
        let fullRange = NSRange(location: 0, length: string.length)
        if fullRange.length > 0 {
            string.addAttributes(attributes, range: fullRange)
        }

        let runs = references.compactMap { reference -> (ChatAttributedBodyReference, NSRange)? in
            guard let range = reference.intersectedRange(renderedUTF16Length: string.length) else {
                return nil
            }
            return (reference, range)
        }
        let scope = MessageMarkup.SourceScope(runs.map { ($0.1, $0.0.structure) })
        let preparedReferences = runs.compactMap { reference, range -> (ChatAttributedBodyReference, NSRange)? in
            guard let fields = scope.permitted(reference.structure, in: range) else { return (reference, range) }
            guard !fields.isEmpty else { return nil }
            return (.markup(begin: range.location, end: NSMaxRange(range), styles: [], structure: fields), range)
        }

        if fullRange.length > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.allowsDefaultTighteningForTruncation = true
            string.addAttribute(.paragraphStyle, value: paragraph, range: fullRange)
        }

        // Containers precede inline traits independently of the order of XML children.
        for (reference, range) in preparedReferences where !reference.structure.isEmpty {
            applyStructure(reference.structure, range: range, to: string, attributes: attributes)
        }
        for (reference, range) in preparedReferences where reference.kind == .markup {
            applyMarkup(reference, range: range, to: string, fallbackAttributes: attributes)
        }
        for (reference, range) in preparedReferences where reference.kind == .mention {
            applyMention(reference, range: range, to: string, fallbackAttributes: attributes)
        }
        if detectsPlainURLs {
            applyPlainURLs(to: string)
        }
        if let searchedText, searchedText.isNotEmpty {
            applySearchHighlights(
                searchedText,
                color: searchedTextColor ?? MDCPalette.blue.tint200,
                to: string
            )
        }

        let hidden = ChatSpoilers.ranges(preparedReferences.compactMap { ref, range in
            ref.structure["spoiler"] == nil ? nil : range
        }, in: body)
        guard !hidden.isEmpty, spoilerMode != .editing else { return string }
        if spoilerMode == .timeline {
            for range in hidden {
                string.addAttribute(ChatSpoilers.key, value: NSValue(range: range), range: range)
            }
        } else {
            for range in hidden.reversed() {
                string.replaceCharacters(in: range, with: String(repeating: "█", count: range.length))
                string.setAttributes(attributes, range: range)
            }
        }
        return string
    }

    static func containsMatch(in body: String, query: String) -> Bool {
        guard query.isNotEmpty else { return false }
        return (body as NSString).range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive]
        ).location != NSNotFound
    }

    private static func applyMarkup(
        _ reference: ChatAttributedBodyReference,
        range: NSRange,
        to string: NSMutableAttributedString,
        fallbackAttributes: [NSAttributedString.Key: Any]
    ) {
        let styles = Set(reference.styles)
        var traits: UIFontDescriptor.SymbolicTraits = []
        if styles.contains("bold") { traits.insert(.traitBold) }
        if styles.contains("italic") { traits.insert(.traitItalic) }
        if !traits.isEmpty {
            updateFonts(string, range, fallbackAttributes) { font($0, adding: traits) }
        }
        if styles.contains("underline") {
            string.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        if styles.contains("strike") {
            string.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        if styles.contains("uri"), let destination = normalizedDestination(reference.destination) {
            string.addAttribute(.link, value: destination, range: range)
        }
    }

    private static func applyMention(
        _ reference: ChatAttributedBodyReference,
        range: NSRange,
        to string: NSMutableAttributedString,
        fallbackAttributes: [NSAttributedString.Key: Any]
    ) {
        updateFonts(string, range, fallbackAttributes) { font($0, adding: .traitBold) }
        if let mentionColor = reference.mentionColor {
            string.addAttribute(.foregroundColor, value: mentionColor, range: range)
        }
        if let destination = normalizedDestination(reference.destination) {
            string.addAttribute(.link, value: destination, range: range)
        }
    }

    private static func applyPlainURLs(to string: NSMutableAttributedString) {
        guard string.length > 0, let detector = plainURLDetector else { return }
        let fullRange = NSRange(location: 0, length: string.length)
        for result in detector.matches(in: string.string, options: [], range: fullRange) {
            guard let url = result.url,
                  !containsLinkAttribute(in: result.range, string: string),
                  !containsCode(in: string, range: result.range) else {
                continue
            }
            string.addAttribute(.link, value: url, range: result.range)
        }
    }

    private static func containsLinkAttribute(
        in range: NSRange,
        string: NSAttributedString
    ) -> Bool {
        var found = false
        string.enumerateAttribute(.link, in: range) { value, _, stop in
            guard value != nil else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    private static func applySearchHighlights(
        _ query: String,
        color: UIColor,
        to string: NSMutableAttributedString
    ) {
        let source = string.string as NSString
        var remaining = NSRange(location: 0, length: source.length)
        while remaining.length > 0 {
            let match = source.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: remaining
            )
            guard match.location != NSNotFound, match.length > 0 else { break }
            string.addAttribute(.backgroundColor, value: color, range: match)
            let nextLocation = NSMaxRange(match)
            remaining = NSRange(location: nextLocation, length: source.length - nextLocation)
        }
    }

    private static let markdownSource = NSAttributedString.Key("xabber.markdownSource")
    static let codeRange = NSAttributedString.Key("xabber.codeRange")
    static let codeBlock = NSAttributedString.Key("xabber.codeBlock")
    static let quote = NSAttributedString.Key("xabber.quote")

    static func containsCode(in text: NSAttributedString, range: NSRange) -> Bool {
        var found = false
        text.enumerateAttributes(in: range) { attributes, _, stop in
            if attributes[codeRange] != nil || attributes[markdownSource] != nil { found = true; stop.pointee = true }
        }
        return found
    }

    static func codeForCopy(in text: NSAttributedString, at index: Int) -> String? {
        guard index >= 0, index < text.length,
              let range = (text.attribute(codeRange, at: index, effectiveRange: nil) as? NSValue)?.rangeValue,
              range.contains(index), NSMaxRange(range) <= text.length else { return nil }
        let source = (text.string as NSString).substring(with: range)
        let clean = String(source.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ($0.value >= 32 && $0.value != 127)
        })
        return clean.hasSuffix("\n") ? String(clean.dropLast()) : clean
    }

    private static func updateFonts(
        _ text: NSMutableAttributedString, _ range: NSRange,
        _ attributes: [NSAttributedString.Key: Any], transform: (UIFont) -> UIFont
    ) {
        text.enumerateAttribute(.font, in: range) { value, run, _ in
            let base = value as? UIFont ?? attributes[.font] as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)
            text.addAttribute(.font, value: transform(base), range: run)
        }
    }

    private static func applyStructure(
        _ fields: [String: String], range: NSRange, to text: NSMutableAttributedString,
        attributes: [NSAttributedString.Key: Any]
    ) {
        let source = text.string as NSString
        let heading = fields["heading"].flatMap(Int.init)
        let depth = fields["li"].flatMap(Int.init)
        let quoted = fields["quote"] != nil
        if fields["markdown"] != nil {
            text.addAttribute(markdownSource, value: true, range: range)
        }
        var block = false
        if let language = fields["pre"] {
            let code = source.substring(with: range)
            block = !language.isEmpty || code.dropLast(code.last?.isNewline == true ? 1 : 0).contains(where: { $0.isNewline })
            text.addAttribute(codeRange, value: NSValue(range: range), range: range)
            text.addAttribute(.backgroundColor, value: UIColor.tertiarySystemFill, range: range)
            if block { text.addAttribute(codeBlock, value: language, range: range) }
        }
        if fields["pre"] != nil || fields["monospace"] != nil {
            updateFonts(text, range, attributes) { base in
                .monospacedSystemFont(ofSize: base.pointSize, weight: base.fontDescriptor.symbolicTraits.contains(.traitBold) ? .bold : .regular)
            }
        }
        if let heading {
            let scale: CGFloat = [1.55, 1.4, 1.25, 1.15, 1.08, 1][min(6, max(1, heading)) - 1]
            let size = (attributes[.font] as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)).pointSize * scale
            updateFonts(text, range, attributes) { font($0.withSize(size), adding: .traitBold) }
        }
        guard block || quoted || heading != nil || depth != nil else { return }
        let paragraphs = source.paragraphRange(for: range)
        if quoted { text.addAttribute(quote, value: true, range: paragraphs) }
        var inset: CGFloat = quoted ? 12 : 0
        if block { inset += 8 }
        var hanging: CGFloat = 0
        if let depth {
            inset += CGFloat(min(8, max(1, depth)) - 1) * 14
            // Web already includes the marker, including custom ordered numbers.
            let prefix = source.substring(with: range).prefix(16).prefix { !$0.isWhitespace }
            let marker = fields["listType"] == "ordered" ? String(prefix) : "-"
            let base = attributes[.font] as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)
            hanging = min(72, ceil(((marker + " ") as NSString).size(withAttributes: [.font: base]).width))
        }
        text.enumerateAttribute(.paragraphStyle, in: paragraphs) { value, run, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.firstLineHeadIndent += inset
            style.headIndent += inset + hanging
            if heading != nil {
                style.paragraphSpacingBefore = 4
                style.paragraphSpacing = 4
            } else if block {
                style.paragraphSpacingBefore = 2
                style.paragraphSpacing = 2
            }
            text.addAttribute(.paragraphStyle, value: style, range: run)
        }
    }

    private static func font(
        _ baseFont: UIFont,
        adding traits: UIFontDescriptor.SymbolicTraits
    ) -> UIFont {
        let combinedTraits = baseFont.fontDescriptor.symbolicTraits.union(traits)
        guard let descriptor = baseFont.fontDescriptor.withSymbolicTraits(combinedTraits) else {
            return baseFont
        }
        return UIFont(descriptor: descriptor, size: 0)
    }

    private static func normalizedDestination(_ destination: String?) -> String? {
        guard let destination = destination?.trimmingCharacters(in: .whitespacesAndNewlines),
              destination.isNotEmpty else {
            return nil
        }
        return destination
    }
}
