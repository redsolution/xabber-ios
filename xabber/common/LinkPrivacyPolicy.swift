import Foundation

/// Removes tracking query parameters (`utm_*`, `fbclid`, `gclid`, …) from links.
/// Applied to links the user opens and to links pasted into a message when the
/// "Remove tracking from links" setting is enabled.
enum LinkTrackingSanitizer {
    private static let exactTrackingNames: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "wbraid", "gbraid", "msclkid",
        "igshid", "mc_cid", "mc_eid", "mkt_tok", "yclid", "ysclid", "_openstat",
        "hsctatracking", "_hsenc", "_hsmi", "vero_id", "oly_enc_id", "oly_anon_id",
        "rb_clickid", "s_cid", "twclid", "ttclid", "li_fat_id"
    ]

    private static func isTrackingParameter(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasPrefix("utm_") || exactTrackingNames.contains(lowered)
    }

    static func stripTracking(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let items = components.queryItems, !items.isEmpty else { return url }
        let kept = items.filter { !isTrackingParameter($0.name) }
        guard kept.count != items.count else { return url }
        components.queryItems = kept.isEmpty ? nil : kept
        return components.url ?? url
    }

    static func stripTracking(inText text: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return text }
        let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var result = text
        for match in matches.reversed() {
            guard let url = match.url, let range = Range(match.range, in: result) else { continue }
            let cleaned = stripTracking(from: url)
            guard cleaned != url else { continue }
            result.replaceSubrange(range, with: cleaned.absoluteString)
        }
        return result
    }
}

/// Detects links whose visible text looks like a web address but whose destination
/// leads to a different domain. Used by the open-link confirmation when the
/// "Warn when a link leads somewhere other than it says" setting is enabled.
enum LinkDisplayPolicy {
    static func mismatchWarning(displayText: String, destination: URL) -> String? {
        guard let displayed = displayedHost(displayText),
              let actual = normalizedHost(destination.host),
              displayed != actual else { return nil }
        return L10n.format(
            "chat__link_mismatch_warning",
            fallback: "The link text looks like an address (%1$@), but the link opens a different site (%2$@).",
            arguments: [displayed, actual]
        )
    }

    /// Returns the normalized host when the given link text itself looks like a URL or host.
    static func displayedHost(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" "), !trimmed.contains("\n") else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let host = components.host,
              host.contains("."),
              components.user == nil, components.password == nil else { return nil }
        return normalizedHost(host)
    }

    private static func normalizedHost(_ host: String?) -> String? {
        guard var host = host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }
}
