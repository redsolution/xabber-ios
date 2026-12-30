import Foundation

struct ChatLinkPreview: Equatable {
    static let titleKey = "og:title"
    static let fields: Set<String> = [titleKey, "og:description", "og:image", "og:image:width", "og:image:height"]

    let url: URL
    let title: String
    let description: String
    let image: URL?
    let width: Int
    let height: Int
    var domain: String { url.host ?? url.absoluteString }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func links(in body: String) -> [String: [NSRange]] {
        var ranges: [String: [NSRange]] = [:]
        let source = body as NSString
        detector?.enumerateMatches(in: body, range: NSRange(location: 0, length: source.length)) { match, _, _ in
            guard let match, ChatInlineLinks.allowsAutomaticLink(match, in: body), let url = match.url else { return }
            let literal = source.substring(with: match.range)
            let key = httpURL(literal)?.absoluteString ?? url.absoluteString
            ranges[key, default: []].append(match.range)
        }
        return ranges
    }

    private static func httpURL(_ raw: String?) -> URL? {
        guard let raw, raw.utf8.count <= 4096,
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    init?(metadata: [String: Any]?, allowImages: Bool = true) {
        guard let metadata, let url = Self.httpURL(metadata["url"] as? String) else { return nil }
        self.url = url
        func field(_ key: String, limit: Int) -> String {
            let raw = (metadata[key] as? String) ?? ""
            // Keep the joiner inside composed emoji in display text only.
            let controls = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\u{200D}"))
            return raw.prefix(limit).components(separatedBy: controls)
                .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        title = field(Self.titleKey, limit: 256)
        description = field("og:description", limit: 1024)
        width = max(0, Int(metadata["og:image:width"] as? String ?? "") ?? 0)
        height = max(0, Int(metadata["og:image:height"] as? String ?? "") ?? 0)
        let tiny = width > 0 && height > 0 && max(width, height) <= 90
        image = allowImages && !tiny ? Self.httpURL(metadata["og:image"] as? String) : nil
        guard !title.isEmpty || !description.isEmpty || image != nil else { return nil }
    }

    static func cards(in kind: MessageKind, references: [ChatMessageReferenceSnapshot],
                      allowImages: @autoclosure () -> Bool = true) -> [Self] {
        cardsWithRanges(in: kind, references: references, allowImages: allowImages()).map(\.card)
    }

    static func cardsWithRanges(in kind: MessageKind, references: [ChatMessageReferenceSnapshot],
                                allowImages: @autoclosure () -> Bool = true) -> [(range: NSRange, card: Self)] {
        guard case .attributedText(let text) = kind else { return [] }
        let previews = references.filter { $0.kind == .ogp && !$0.isLocallyHiddenByReport }
        guard !previews.isEmpty else { return [] }
        let links = links(in: text.string)
        let images = allowImages()
        var seen = Set<URL>()
        var result: [(NSRange, Self)] = []
        for ref in previews.sorted(by: { $0.begin < $1.begin }) {
            guard let card = Self(metadata: ref.metadata, allowImages: images),
                  let range = links[card.url.absoluteString]?.first(where: {
                      $0.location == ref.begin && NSMaxRange($0) == ref.end
                  }), !ChatAttributedBodyFormatter.suppressesDetection(in: text, range: range) else { continue }
            var hidden = false
            text.enumerateAttributes(in: range) { attributes, _, stop in
                let link = attributes[.link]
                let target = (link as? URL)?.absoluteString ?? link as? String
                if attributes[ChatSpoilers.key] != nil || (link != nil && target != card.url.absoluteString) {
                    hidden = true
                    stop.pointee = true
                }
            }
            if !hidden, seen.insert(card.url).inserted { result.append((range, card)) }
        }
        return result
    }
}
