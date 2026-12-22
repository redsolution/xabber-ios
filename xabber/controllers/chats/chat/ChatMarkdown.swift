import Foundation
import UIKit

/// Only explicitly marked archive ranges are parsed. The stored body and its
/// wire offsets remain unchanged for editing, forwarding and source copies.
enum ChatMarkdown {
    typealias Run = (ChatAttributedBodyReference, NSRange)
    private static let sourceKey = NSAttributedString.Key("xabber.markdownCopy")
    static let document = NSAttributedString.Key("xabber.markdownDocument")

    static func source(in text: NSAttributedString) -> String? {
        var parts: [String] = []
        text.enumerateAttribute(sourceKey, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let value = value as? [Int: String], let source = value.values.first { parts.append(source) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    @MainActor
    static func copyAction(in text: NSAttributedString) -> ContextMenuItemWithImage? {
        guard source(in: text) != nil else { return nil }
        return ContextMenuItemWithImage(
            title: L10n.text("chat__message_action__copy_markdown", fallback: "Copy Markdown"),
            image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"), value: "copy_markdown", danger: false)
    }

    static func isRendered(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(document, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    static func project(_ text: NSMutableAttributedString, runs: inout [Run],
                        attributes: [NSAttributedString.Key: Any], mode: ChatSpoilers.Mode) {
        guard mode != .editing else { return }
        let fragments = Set(runs.compactMap { $0.0.structure["markdown"] == nil ? nil : $0.1 })
        guard !fragments.isEmpty else { return }
        let hidden = ChatSpoilers.ranges(runs.compactMap { $0.0.structure["spoiler"] == nil ? nil : $0.1 }, in: text.string)
        var rendered: [Run] = []
        // Work backwards so source coordinates to the left never change. An
        // intersecting spoiler whose boundary is inside Markdown stays literal.
        for range in fragments.sorted(by: { $0.location > $1.location }) {
            let overlaps = hidden.filter { NSIntersectionRange($0, range).length > 0 }
            guard overlaps.allSatisfy({ NSIntersectionRange($0, range) == range }),
                  Range(range, in: text.string) != nil else { continue }
            let raw = (text.string as NSString).substring(with: range)
            var parser = Document()
            parser.parse(raw)
            guard !parser.body.isEmpty else { continue }
            let replacement = NSMutableAttributedString(string: parser.body, attributes: attributes)
            let full = NSRange(location: 0, length: replacement.length)
            replacement.addAttribute(document, value: true, range: full)
            if overlaps.isEmpty && mode == .timeline && !parser.onlyFence {
                // Keep adjacent identical fragments distinct without splitting a grapheme.
                replacement.addAttribute(sourceKey, value: [range.location: raw], range: full)
            }
            text.replaceCharacters(in: range, with: replacement)
            let delta = replacement.length - range.length
            func shift(_ run: Run) -> Run {
                var bounds = run.1
                if bounds.location >= NSMaxRange(range) { bounds.location += delta }
                else if NSMaxRange(bounds) >= NSMaxRange(range) { bounds.length += delta }
                return (run.0, bounds)
            }
            runs = runs.map(shift)
            rendered = rendered.map(shift)
            for (ref, local) in parser.runs {
                rendered.append((ref, NSRange(location: local.location + range.location, length: local.length)))
            }
        }
        runs += rendered
    }

    private struct Document {
        var body = ""
        var runs: [Run] = []
        var onlyFence = false
        private var length = 0

        private mutating func append(_ value: String) {
            body += value
            length += value.utf16.count
        }

        private mutating func mark(from start: Int, _ fields: [String: String] = [:],
                                   styles: [String] = [], link: String? = nil) {
            guard start < length else { return }
            runs.append((.markup(begin: start, end: length, styles: styles, structure: fields, destination: link),
                         NSRange(location: start, length: length - start)))
        }

        // Foundation also autolinks bare hosts. Only addresses explicitly
        // marked in the source are actionable in an archive fragment.
        private static let explicitLink = try! NSRegularExpression(
            pattern: #"\]\((https?://[^\s)]+)\)|<(https?://[^\s>]+)>"#, options: .caseInsensitive)

        private mutating func inline(_ line: String) {
            // Read only presentation intents. Never import attachments, HTML,
            // remote images or a non-web URL from the Markdown document.
            guard let parsed = try? AttributedString(markdown: line, options: .init(
                interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible
            )) else { append(line); return }
            let raw = line as NSString
            let targets = Set(Self.explicitLink.matches(in: line, range: NSRange(location: 0, length: raw.length)).compactMap { match -> URL? in
                let range = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
                return URL(string: raw.substring(with: range).replacingOccurrences(of: "&amp;", with: "&"))
            })
            for run in parsed.runs {
                let start = length
                append(String(parsed[run.range].characters))
                let intent = run.inlinePresentationIntent ?? []
                if intent.contains(.code) { mark(from: start, ["pre":""]); continue }
                var styles: [String] = []
                if intent.contains(.stronglyEmphasized) { styles.append("bold") }
                if intent.contains(.emphasized) { styles.append("italic") }
                if intent.contains(.strikethrough) { styles.append("strike") }
                var link: String?
                if let url = run.link, targets.contains(url), let scheme = url.scheme?.lowercased(),
                   ["http", "https"].contains(scheme), url.host?.isEmpty == false {
                    link = url.absoluteString
                    styles.append("uri")
                }
                if !styles.isEmpty { mark(from: start, styles: styles, link: link) }
            }
        }

        private static let prefix = try! NSRegularExpression(
            pattern: #"^(?:(#{1,6})[ \t]+|([-+*]|[0-9]{1,9}[.)])[ \t]+)"#)
        private static let fence = try! NSRegularExpression(pattern: #"^`{3,}\s*([a-zA-Z0-9+#._-]{0,32})\s*$"#)

        mutating func parse(_ raw: String) {
            let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            var index = 0
            var previousWasBlank = false
            while index < lines.count {
                var line = lines[index]
                index += 1
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { previousWasBlank = true; continue }
                let first = body.isEmpty
                if !first { append(previousWasBlank ? "\n\n" : "\n") }
                previousWasBlank = false
                onlyFence = false
                let start = length
                let quoted = trimmed.first == ">"
                if quoted {
                    line = String(trimmed.drop(while: { $0 == ">" || $0 == " " }))
                }
                let content = String(line.drop(while: { $0 == " " || $0 == "\t" }))
                let range = NSRange(location: 0, length: content.utf16.count)
                if let match = Self.fence.firstMatch(in: content, range: range) {
                    let language = (content as NSString).substring(with: match.range(at: 1))
                    var code: [String] = []
                    while index < lines.count {
                        var next = lines[index]
                        if quoted {
                            guard next.trimmingCharacters(in: .whitespaces).first == ">" else { break }
                            next = String(next.drop(while: { $0 == " " }).dropFirst())
                            if next.first == " " { next.removeFirst() }
                        }
                        index += 1
                        let close = next.trimmingCharacters(in: .whitespaces)
                        if close.count >= 3 && close.allSatisfy({ $0 == "`" }) { break }
                        code.append(next)
                    }
                    append(code.joined(separator: "\n"))
                    mark(from: start, ["pre":language, "fence":"1"])
                    onlyFence = first && !quoted
                } else if content.count >= 3, let first = content.first, "-*_".contains(first),
                          content.allSatisfy({ $0 == first }) {
                    append("────────")
                } else if let match = Self.prefix.firstMatch(in: content, range: range) {
                    let rest = (content as NSString).substring(from: match.range.length)
                    if match.range(at: 1).location != NSNotFound {
                        inline(rest)
                        mark(from: start, ["heading":String(match.range(at: 1).length)])
                    } else {
                        let marker = (content as NSString).substring(with: match.range(at: 2))
                        append(marker + " ")
                        inline(rest)
                        let depth = min(8, 1 + (line.utf16.count - content.utf16.count) / 2)
                        mark(from: start, ["li":String(depth), "listType":marker.first?.isNumber == true ? "ordered" : "bullet"])
                    }
                } else {
                    inline(line)
                }
                if quoted { mark(from: start, ["quote":"1"]) }
            }
        }
    }
}
