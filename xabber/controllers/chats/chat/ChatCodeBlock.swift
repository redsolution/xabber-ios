import UIKit

/// The prewarmer and the visible label must agree on line breaks. Only the
/// timeline presentation is segmented. Message storage keeps the original text.
struct ChatCodeLayout {
    struct Part {
        let range: NSRange
        let frame: CGRect
        let language: String?
        let font: UIFont?
        let sourceWidth: CGFloat
    }

    static let header: CGFloat = 44
    static let inset: CGFloat = 12
    let parts: [Part]
    let size: CGSize

    static func blocks(in text: NSAttributedString) -> [NSRange] {
        var ranges: [NSRange] = []
        text.enumerateAttribute(ChatAttributedBodyFormatter.codeRange, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil, text.attribute(ChatAttributedBodyFormatter.codeBlock, at: range.location, effectiveRange: nil) != nil {
                ranges.append(range)
            }
        }
        return ranges
    }

    init?(_ text: NSAttributedString, width: CGFloat) {
        let blocks = Self.blocks(in: text)
        guard !blocks.isEmpty, width > 0 else { return nil }
        let body = text.string as NSString
        var output: [Part] = []
        var y: CGFloat = 0
        func append(_ range: NSRange, height: CGFloat, language: String? = nil, font: UIFont? = nil, sourceWidth: CGFloat = 0) {
            if !output.isEmpty { y += 8 }
            let frame = CGRect(x: 0, y: y, width: width, height: ceil(height))
            output.append(Part(range: range, frame: frame, language: language, font: font, sourceWidth: sourceWidth))
            y = frame.maxY
        }
        func prose(_ start: Int, _ end: Int) {
            var lower = start, upper = end
            if lower > 0 && lower < upper && body.character(at: lower) == 10 && body.character(at: lower - 1) != 10 { lower += 1 }
            if upper < body.length && upper > lower && body.character(at: upper - 1) == 10 { upper -= 1 }
            guard lower < upper else { return }
            let range = NSRange(location: lower, length: upper - lower)
            let rect = text.attributedSubstring(from: range).boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            append(range, height: rect.height)
        }
        var cursor = 0
        for range in blocks {
            prose(cursor, range.location)
            let language = text.attribute(ChatAttributedBodyFormatter.codeBlock, at: range.location, effectiveRange: nil) as? String ?? ""
            let base = text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            let font = UIFont.monospacedSystemFont(ofSize: max(12, (base?.pointSize ?? 17) - 2), weight: .regular)
            let source = body.substring(with: range)
            let rect = (source as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
            append(range, height: Self.header + 2 * Self.inset + max(font.lineHeight, rect.height),
                   language: language, font: font, sourceWidth: ceil(rect.width) + 2)
            cursor = NSMaxRange(range)
        }
        prose(cursor, text.length)
        parts = output
        size = CGSize(width: width, height: y)
    }
}

enum ChatCodeSyntax {
    private static let titles = [
        "swift": "Swift", "py": "Python", "python": "Python", "js": "JavaScript", "javascript": "JavaScript",
        "ts": "TypeScript", "typescript": "TypeScript", "kotlin": "Kotlin", "kt": "Kotlin", "java": "Java",
        "json": "JSON", "html": "HTML", "xml": "XML", "go": "Go", "rust": "Rust", "rs": "Rust",
        "c": "C", "cpp": "C++", "c++": "C++", "cs": "C#", "c#": "C#", "sql": "SQL",
        "bash": "Bash", "sh": "Shell", "shell": "Shell", "md": "Markdown", "markdown": "Markdown",
        "ruby": "Ruby", "rb": "Ruby", "php": "PHP", "css": "CSS", "yaml": "YAML"
    ]

    static func language(_ declared: String, source: String) -> String {
        if !declared.isEmpty { return titles[declared.lowercased()] ?? declared }
        let sample = source.prefix(1024).trimmingCharacters(in: .whitespacesAndNewlines)
        if sample.hasPrefix("def ") || sample.hasPrefix("from ") && sample.contains(" import ") { return "Python" }
        if sample.hasPrefix("func ") || sample.hasPrefix("import Swift") || sample.hasPrefix("import UIKit") ||
            sample.hasPrefix("let ") && sample.contains("print(") { return "Swift" }
        if sample.hasPrefix("function ") || sample.contains("console.log(") { return "JavaScript" }
        if sample.hasPrefix("<?xml") { return "XML" }
        if sample.hasPrefix("#!") && sample.contains("sh") { return "Shell" }
        if sample.hasPrefix("{") && sample.contains("\"") && sample.contains(":") { return "JSON" }
        if sample.uppercased().hasPrefix("SELECT ") { return "SQL" }
        return L10n.text("chat__code__title", fallback: "Code")
    }

    private static let keywords = Set("""
    let var func function def return class struct enum public private static final override async await throws try catch
    guard if else elif for while in break continue switch case default do as is import from const export extends new
    self this true false nil null True False None and or not lambda with yield raise pass type interface protocol
    package fun val void int float double char bool string fn pub mut use match select where insert into update
    delete join on group by order limit values create table set distinct having desc asc end then fi echo
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    // Bounded input and disjoint alternatives keep tokenization local to a visible block.
    private static let tokens = try? NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`[^`\n]*`|//[^\n]*|#[^\n]*|--[^\n]*|/\*[\s\S]*?\*/|\b[0-9]+(?:\.[0-9]+)?\b|[A-Za-z_][A-Za-z_0-9]*"#)

    static func highlight(_ text: NSMutableAttributedString, language: String) {
        let full = NSRange(location: 0, length: text.length)
        text.addAttribute(.foregroundColor, value: UIColor.label, range: full)
        guard text.length <= 32_768 else { return }
        let source = text.string as NSString
        tokens?.enumerateMatches(in: text.string, range: full) { match, _, _ in
            guard let range = match?.range else { return }
            let word = source.substring(with: range)
            let color: UIColor
            switch word.first {
            case "\"", "'", "`": color = stringColor
            case "/", "#", "-": color = .secondaryLabel
            default:
                if keywords.contains(language == "SQL" ? word.lowercased() : word) { color = keywordColor }
                else if word.first?.isNumber == true { color = .systemPurple }
                else if NSMaxRange(range) < source.length && source.character(at: NSMaxRange(range)) == 40 { color = functionColor }
                else if word.first?.isUppercase == true { color = .systemTeal }
                else { return }
            }
            text.addAttribute(.foregroundColor, value: color, range: range)
        }
    }
}

final class ChatCodeBlockView: UIView, UIScrollViewDelegate {
    private let header = UIView()
    private let divider = UIView()
    private let title = UILabel()
    private let button = CopyButton(type: .custom)
    private let scroll = UIScrollView()
    let sourceLabel = MessageLabel()
    private var sourceWidth: CGFloat
    private var source: String?
    private var reset: DispatchWorkItem?
    var copyText: (String) -> Void = { UIPasteboard.general.string = $0 }

    init(part: ChatCodeLayout.Part, language: String, source: String?) {
        self.source = source
        sourceWidth = part.sourceWidth
        super.init(frame: part.frame)
        clipsToBounds = true
        layer.cornerRadius = 11
        layer.cornerCurve = .continuous
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemBackground : UIColor(white: 0.977, alpha: 1) }
        header.backgroundColor = .quaternarySystemFill
        divider.backgroundColor = .separator
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.text = language
        title.accessibilityIdentifier = "chat.code.language"
        button.accessibilityIdentifier = "chat.code.copy"
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        button.addTarget(self, action: #selector(copySource), for: .touchUpInside)
        button.isEnabled = source?.isEmpty == false
        scroll.accessibilityIdentifier = "chat.code.scroll"
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.semanticContentAttribute = .forceLeftToRight
        scroll.delegate = self
        sourceLabel.accessibilityIdentifier = "chat.code.source"
        sourceLabel.textAlignment = .left
        sourceLabel.clipsToBounds = true
        addSubview(header)
        addSubview(divider)
        header.addSubview(title)
        header.addSubview(button)
        addSubview(scroll)
        scroll.addSubview(sourceLabel)
        showConfirmation(false)
    }

    func prepareForReuse() {
        reset?.cancel()
        reset = nil
        source = nil
        button.isEnabled = false
        button.accessibilityValue = nil
        title.text = nil
        copyText = { UIPasteboard.general.string = $0 }
        sourceLabel.delegate = nil
        sourceLabel.bindMessage(nil, primary: "", reveals: nil)
        scroll.isScrollEnabled = false
        scroll.setContentOffset(.zero, animated: false)
    }

    func rebind(part: ChatCodeLayout.Part, language: String, source: String?) {
        self.source = source
        sourceWidth = part.sourceWidth
        frame = part.frame
        title.text = language
        button.isEnabled = source?.isEmpty == false
        showConfirmation(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = ChatCodeLayout.inset
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ChatCodeLayout.header)
        divider.frame = CGRect(x: 0, y: header.frame.maxY - 0.5, width: bounds.width, height: 0.5)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let width = min(max(44, ceil(button.intrinsicContentSize.width) + 10), max(44, bounds.width - 80))
        button.frame = CGRect(x: rtl ? 4 : bounds.width - width - 4, y: 0, width: width, height: header.bounds.height)
        title.frame = CGRect(x: rtl ? button.frame.maxX + 6 : inset, y: 0,
                             width: max(0, bounds.width - width - inset - 10), height: header.bounds.height)
        scroll.frame = CGRect(x: inset, y: header.frame.maxY + inset,
                              width: max(0, bounds.width - 2 * inset), height: max(0, bounds.height - header.frame.maxY - 2 * inset))
        scroll.contentSize = CGSize(width: max(sourceWidth, scroll.bounds.width), height: scroll.bounds.height)
        scroll.isScrollEnabled = scroll.contentSize.width > scroll.bounds.width
        scrollViewDidScroll(scroll)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Keep the backing store viewport-sized even for a very long unbroken line.
        sourceLabel.frame = scroll.bounds
        let x = scroll.contentOffset.x
        sourceLabel.textInsets = UIEdgeInsets(top: 0, left: -x, bottom: 0,
                                             right: scroll.bounds.width - scroll.contentSize.width + x)
    }

    private func showConfirmation(_ copied: Bool) {
        let caption = copied ? L10n.text("chat__code__copied", fallback: "Copied") : L10n.text("common__action__copy", fallback: "Copy")
        button.accessibilityLabel = caption
        button.accessibilityValue = title.text
        let color = UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return copied ? .systemGreen : UIColor(red: 0.39, green: 0.73, blue: 1, alpha: 1)
            }
            return copied ? UIColor(red: 0.03, green: 0.45, blue: 0.18, alpha: 1)
                : UIColor(red: 0, green: 0.35, blue: 0.8, alpha: 1)
        }
        button.tintColor = button.isEnabled ? color : .tertiaryLabel
        button.setTitleColor(color, for: .normal)
        button.setTitleColor(.tertiaryLabel, for: .disabled)
        button.setTitleColor(color.withAlphaComponent(0.55), for: .highlighted)
        button.setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.setTitle("  " + caption, for: .normal)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.75
        setNeedsLayout()
    }

    final class CopyButton: UIButton {}

    @objc private func copySource() {
        guard let source, button.isEnabled else { return }
        copyText(source)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showConfirmation(true)
        UIAccessibility.post(notification: .announcement, argument: button.accessibilityLabel)
        reset?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.showConfirmation(false) }
        reset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
}

private extension ChatCodeSyntax {
    static let keywordColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.47, blue: 0.76, alpha: 1)
            : UIColor(red: 0.65, green: 0.02, blue: 0.49, alpha: 1)
    }
    static let stringColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.56, blue: 0.49, alpha: 1)
            : UIColor(red: 0.73, green: 0.12, blue: 0.09, alpha: 1)
    }
    static let functionColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.49, green: 0.78, blue: 1, alpha: 1)
            : UIColor(red: 0.12, green: 0.2, blue: 0.76, alpha: 1)
    }
}

extension ChatCodeSyntax {
    /// Web's markdownToRuns._tableRunEnd emits one unlabelled pre per table.
    /// Inspect only that entire range, leaving ordinary text and declared code alone.
    static func isWebTable(_ source: String, declaredLanguage: String) -> Bool {
        guard declaredLanguage.isEmpty, source.utf8.contains(0x7C) else { return false }
        var rows = 0
        var hasDelimiter = false
        for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            guard line.contains("|") else { return false }
            rows += 1
            if !hasDelimiter, line.contains("-"),
               line.allSatisfy({ $0.isWhitespace || $0 == "|" || $0 == ":" || $0 == "-" }) {
                hasDelimiter = true
            }
        }
        return rows > 1 && hasDelimiter
    }
}
