//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import UIKit
import MaterialComponents.MDCPalettes

/// Owned by one chat controller. No revealed state is written to Realm or the display cache.
final class ChatSpoilerReveals {
    struct Key: Hashable {
        let primary: String
        let revision: Int
    }
    private var entries: [Key: Set<NSRange>] = [:]

    func revealed(_ key: Key) -> Set<NSRange> { entries[key] ?? [] }

    func reveal(_ range: NSRange, for key: Key) {
        if entries.count >= 512, entries[key] == nil, let evicted = entries.keys.first {
            entries.removeValue(forKey: evicted)
        }
        entries[key, default: []].insert(range)
    }
}

open class MessageLabel: UILabel {
    private var spoilerReveals: ChatSpoilerReveals?
    private var spoilerPrimary = ""
    private var spoilerKey: ChatSpoilerReveals.Key?
    private var concealed: [NSRange] = []

    func bindMessage(_ text: NSAttributedString?, primary: String, reveals: ChatSpoilerReveals?) {
        spoilerPrimary = primary
        spoilerReveals = primary.isEmpty ? nil : reveals
        attributedText = text
    }

    private func configureSpoilers(_ text: NSAttributedString?) {
        let ranges = text.map(ChatSpoilers.markedRanges(in:)) ?? []
        guard let text, !ranges.isEmpty else {
            if spoilerKey != nil {
                accessibilityLabel = nil
                accessibilityHint = nil
                accessibilityTraits.remove(.button)
                accessibilityCustomActions = nil
            }
            concealed = []
            spoilerKey = nil
            return
        }
        var revision = Hasher()
        revision.combine(text.string)
        revision.combine(ranges)
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, range, _ in
            if let link { revision.combine(range); revision.combine(String(describing: link)) }
        }
        let key = ChatSpoilerReveals.Key(primary: spoilerPrimary, revision: revision.finalize())
        spoilerKey = key
        if spoilerReveals == nil { spoilerReveals = ChatSpoilerReveals() }
        let shown = spoilerReveals?.revealed(key) ?? []
        concealed = ranges.filter { !shown.contains($0) }
        accessibilityLabel = ChatSpoilers.masked(text.string, ranges: concealed)
        if concealed.isEmpty {
            accessibilityHint = nil
            accessibilityTraits.remove(.button)
            accessibilityCustomActions = nil
        } else {
            let action = L10n.text("chat__spoiler__reveal", fallback: "Reveal spoiler")
            accessibilityHint = action
            accessibilityTraits.insert(.button)
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: action) { [weak self] _ in
                self?.accessibilityActivate() ?? false
            }]
        }
    }

    open override func accessibilityActivate() -> Bool {
        guard let first = concealed.first else { return super.accessibilityActivate() }
        return reveal(first)
    }

    private func reveal(_ range: NSRange) -> Bool {
        if let segmentReveal { return segmentReveal(range) }
        guard let key = spoilerKey else { return false }
        spoilerReveals?.reveal(range, for: key)
        setTextStorage(attributedText, shouldParse: true)
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .layoutChanged, argument: self)
        }
        return true
    }

    private func overlapsSpoiler(_ range: NSRange) -> Bool {
        concealed.contains { NSIntersectionRange($0, range).length > 0 }
    }


    // Retain at most one empty card per label, regardless of the previous block count.
    private var reusableCard: ChatCodeBlockView?
    private var codeParts: [(view: UIView, label: MessageLabel)] = []
    /// Passive previews draw code in the text flow, without copy controls.
    var usesInteractiveCodeBlocks = true
    private var hasCodeBlocks = false
    private var codeWidth: CGFloat?
    private var segmentReveal: ((NSRange) -> Bool)?

    private func clearCodeParts() {
        guard codeWidth != nil else { return }
        for part in codeParts {
            part.view.removeFromSuperview()
            if reusableCard == nil, let card = part.view as? ChatCodeBlockView {
                part.label.segmentReveal = nil
                card.prepareForReuse()
                reusableCard = card
            }
        }
        codeParts.removeAll()
        codeWidth = nil
        isAccessibilityElement = true
        isUserInteractionEnabled = false
    }

    open override func layoutSubviews() {
        super.layoutSubviews()
        guard hasCodeBlocks, codeWidth != bounds.width, let text = attributedText else { return }
        clearCodeParts()
        guard let layout = ChatCodeLayout(text, width: bounds.width) else { return }
        codeWidth = bounds.width
        isUserInteractionEnabled = true
        isAccessibilityElement = false
        for part in layout.parts {
            let fragment = NSMutableAttributedString(attributedString: text.attributedSubstring(from: part.range))
            let full = NSRange(location: 0, length: fragment.length)
            let label: MessageLabel
            let view: UIView
            if let declared = part.language, let font = part.font {
                let hidden = overlapsSpoiler(part.range)
                let table = !hidden && ChatCodeSyntax.isWebTable(fragment.string, declaredLanguage: declared)
                let language = table ? "" : ChatCodeSyntax.language(declared, source: hidden ? "" : fragment.string)
                let source = hidden ? nil : ChatAttributedBodyFormatter.codeForCopy(in: text, at: part.range.location)
                let card: ChatCodeBlockView
                if let available = reusableCard {
                    reusableCard = nil
                    available.rebind(part: part, language: language, source: source)
                    card = available
                } else {
                    card = ChatCodeBlockView(part: part, language: language, source: source)
                }
                view = card
                label = card.sourceLabel
                fragment.removeAttribute(ChatAttributedBodyFormatter.codeBlock, range: full)
                fragment.removeAttribute(ChatAttributedBodyFormatter.quote, range: full)
                fragment.removeAttribute(.paragraphStyle, range: full)
                fragment.addAttribute(.font, value: font, range: full)
                fragment.enumerateAttribute(.backgroundColor, in: full) { color, range, _ in
                    if color as? UIColor == .tertiarySystemFill { fragment.removeAttribute(.backgroundColor, range: range) }
                }
                if table {
                    fragment.addAttribute(.foregroundColor, value: UIColor.label, range: full)
                } else {
                    ChatCodeSyntax.highlight(fragment, language: language)
                }
            } else {
                label = MessageLabel(frame: part.frame)
                view = label
                label.enabledDetectors = enabledDetectors
                label.urlAttributes = urlAttributes
            }
            // Offsets on the wire and in the parent remain unchanged. The nested
            // labels operate on substrings, including any inline code after a card.
            fragment.enumerateAttribute(ChatAttributedBodyFormatter.codeRange, in: full) { value, range, _ in
                if value != nil { fragment.addAttribute(ChatAttributedBodyFormatter.codeRange, value: NSValue(range: range), range: range) }
            }
            fragment.removeAttribute(ChatSpoilers.key, range: full)
            for hidden in concealed {
                let overlap = NSIntersectionRange(hidden, part.range)
                if overlap.length > 0 {
                    let local = NSRange(location: overlap.location - part.range.location, length: overlap.length)
                    fragment.addAttribute(ChatSpoilers.key, value: NSValue(range: local), range: local)
                }
            }
            label.segmentReveal = { [weak self] local in
                guard let self, let original = self.concealed.first(where: { $0.contains(part.range.location + local.location) }) else { return false }
                return self.reveal(original)
            }
            label.delegate = delegate
            label.attributedText = fragment
            addSubview(view)
            codeParts.append((view, label))
        }
    }

    // MARK: - Private Properties

    private lazy var layoutManager: NSLayoutManager = {
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(self.textContainer)
        return layoutManager
    }()

    private lazy var textContainer: NSTextContainer = {
        let textContainer = NSTextContainer()
        textContainer.lineFragmentPadding = 0
        textContainer.maximumNumberOfLines = self.numberOfLines
        textContainer.lineBreakMode = self.lineBreakMode
        textContainer.size = self.bounds.size
        return textContainer
    }()

    private lazy var textStorage: NSTextStorage = {
        let textStorage = NSTextStorage()
        textStorage.addLayoutManager(self.layoutManager)
        return textStorage
    }()

    private lazy var rangesForDetectors: [DetectorType: [(NSRange, MessageTextCheckingType)]] = [:]
    
    private var isConfiguring: Bool = false

    // MARK: - Public Properties

    open weak var delegate: MessageLabelDelegate?

    open var enabledDetectors: [DetectorType] = [] {
        didSet {
            setTextStorage(attributedText, shouldParse: true)
        }
    }

    open override var attributedText: NSAttributedString? {
        didSet {
            setTextStorage(attributedText, shouldParse: true)
        }
    }

    open override var text: String? {
        didSet {
            setTextStorage(attributedText, shouldParse: true)
        }
    }

    open override var font: UIFont! {
        didSet {
            setTextStorage(attributedText, shouldParse: false)
        }
    }

    open override var textColor: UIColor! {
        didSet {
            setTextStorage(attributedText, shouldParse: false)
        }
    }

    open override var lineBreakMode: NSLineBreakMode {
        didSet {
            textContainer.lineBreakMode = lineBreakMode
            if !isConfiguring { setNeedsDisplay() }
        }
    }

    open override var numberOfLines: Int {
        didSet {
            textContainer.maximumNumberOfLines = numberOfLines
            if !isConfiguring { setNeedsDisplay() }
        }
    }

    open override var textAlignment: NSTextAlignment {
        didSet {
            setTextStorage(attributedText, shouldParse: false)
        }
    }

    open var textInsets: UIEdgeInsets = .zero {
        didSet {
            if !isConfiguring { setNeedsDisplay() }
        }
    }
    
    internal var messageLabelFont: UIFont?

    private var attributesNeedUpdate = false

    public static var defaultAttributes: [NSAttributedString.Key: Any] = {
        return [
            NSAttributedString.Key.foregroundColor: UIColor.darkText,
            NSAttributedString.Key.underlineStyle: NSUnderlineStyle.single.rawValue,
            NSAttributedString.Key.underlineColor: UIColor.darkText
        ]
    }()

    public static var defaultURLAttributes: [NSAttributedString.Key: Any] = {
        return [
            NSAttributedString.Key.foregroundColor: MDCPalette.blue.tint900,
            NSAttributedString.Key.underlineStyle: NSUnderlineStyle.single.rawValue,
            NSAttributedString.Key.underlineColor: MDCPalette.blue.tint900,
        ]
    }()
    
    open internal(set) var addressAttributes: [NSAttributedString.Key: Any] = defaultAttributes

    open internal(set) var dateAttributes: [NSAttributedString.Key: Any] = defaultAttributes

    open internal(set) var phoneNumberAttributes: [NSAttributedString.Key: Any] = defaultAttributes

    open internal(set) var urlAttributes: [NSAttributedString.Key: Any] = defaultURLAttributes
    
    open internal(set) var transitInformationAttributes: [NSAttributedString.Key: Any] = defaultAttributes

    public func setAttributes(_ attributes: [NSAttributedString.Key: Any], detector: DetectorType) {
        switch detector {
        case .phoneNumber:
            phoneNumberAttributes = attributes
        case .address:
            addressAttributes = attributes
        case .date:
            dateAttributes = attributes
        case .url:
            urlAttributes = attributes
        case .transitInformation:
            transitInformationAttributes = attributes
        }
        if isConfiguring {
            attributesNeedUpdate = true
        } else {
            updateAttributes(for: [detector])
        }
    }

    // MARK: - Initializers

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.numberOfLines = 0
        self.lineBreakMode = .byWordWrapping
    }

    public required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Open Methods

    /// Use the same TextKit layout and spoiler visibility as drawText.
    /// A personal mention takes precedence over a group-wide mention.
    func visibleMentionRect(group: String, memberID: String?) -> CGRect? {
        if !codeParts.isEmpty {
            for part in codeParts {
                if let rect = part.label.visibleMentionRect(group: group, memberID: memberID) {
                    return part.label.convert(rect, to: self)
                }
            }
            return nil
        }
        guard let text = attributedText, text.length == textStorage.length,
              bounds.width > 0, bounds.height > 0 else { return nil }
        var target: NSRange?
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, run, stop in
            guard let value, let url = Self.url(from: value),
                  case .members(let jid, let member)? = ChatLinkTarget(url.absoluteString),
                  jid == group, !overlapsSpoiler(run),
                  text.attribute(ChatInlineLinks.mention, at: run.location, effectiveRange: nil) != nil else { return }
            if let member, let memberID {
                guard member == memberID else { return }
                target = run
                stop.pointee = true
            } else if target == nil {
                target = run
            }
        }
        guard let target else { return nil }
        let inset = bounds.inset(by: textInsets)
        textContainer.size = CGSize(width: inset.width, height: bounds.height)
        let glyphs = layoutManager.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        return rect.isEmpty ? nil : rect.offsetBy(dx: inset.minX, dy: inset.minY)
    }

    open override func drawText(in rect: CGRect) {

        guard codeParts.isEmpty else { return }
        let insetRect = rect.inset(by: textInsets)
        textContainer.size = CGSize(width: insetRect.width, height: rect.height)

        let origin = insetRect.origin
        let range = layoutManager.glyphRange(for: textContainer)

        drawContainers(in: range, origin: origin)
        layoutManager.drawBackground(forGlyphRange: range, at: origin)
        // Skip concealed glyphs completely, including emoji and attachments that ignore foregroundColor.
        var cursor = range.location
        for hidden in concealed {
            let glyphs = NSIntersectionRange(range, layoutManager.glyphRange(forCharacterRange: hidden, actualCharacterRange: nil))
            guard glyphs.length > 0 else { continue }
            if cursor < glyphs.location {
                layoutManager.drawGlyphs(forGlyphRange: NSRange(location: cursor, length: glyphs.location - cursor), at: origin)
            }
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
                UIColor.systemGray3.setFill()
                let mask = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0, dy: 1)
                UIBezierPath(roundedRect: mask, cornerRadius: 4).fill()
            }
            cursor = max(cursor, NSMaxRange(glyphs))
        }
        if cursor < NSMaxRange(range) {
            layoutManager.drawGlyphs(forGlyphRange: NSRange(location: cursor, length: NSMaxRange(range) - cursor), at: origin)
        }
    }

    private func drawContainers(in glyphs: NSRange, origin: CGPoint) {
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        textStorage.enumerateAttribute(ChatInlineLinks.mention, in: characters) { value, run, _ in
            guard let color = value as? UIColor, !overlapsSpoiler(run) else { return }
            let span = layoutManager.glyphRange(forCharacterRange: run, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: span,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
                let chip = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 0.5)
                color.setFill()
                UIBezierPath(roundedRect: chip, cornerRadius: 5).fill()
            }
        }
        textStorage.enumerateAttribute(ChatAttributedBodyFormatter.listMarker, in: characters) { value, run, _ in
            guard let marker = value as? String,
                  let style = textStorage.attribute(.paragraphStyle, at: run.location, effectiveRange: nil) as? NSParagraphStyle,
                  let font = textStorage.attribute(.font, at: run.location, effectiveRange: nil) as? UIFont else { return }
            var prefix = NSRange()
            if textStorage.attribute(ChatAttributedBodyFormatter.markerPrefix, at: run.location, longestEffectiveRange: &prefix,
                                     in: NSRange(location: 0, length: textStorage.length)) != nil,
               overlapsSpoiler(prefix) { return }
            let glyph = layoutManager.glyphIndexForCharacter(at: run.location)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = line.minY + layoutManager.location(forGlyphAt: glyph).y
            let rtl = style.baseWritingDirection == .rightToLeft
            let edge = style.headIndent - font.pointSize * 0.34
            let color = UIColor.label.withAlphaComponent(0.72)
            let radius = font.pointSize * 0.18
            let center = CGPoint(x: origin.x + (rtl ? textContainer.size.width - edge + radius : edge - radius),
                                 y: origin.y + baseline - font.xHeight / 2)
            let circle = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
            color.set()
            if marker == "•" {
                circle.fill()
            } else {
                circle.lineWidth = max(1, font.pointSize / 16)
                circle.stroke()
            }
        }
        for key in [ChatAttributedBodyFormatter.codeBlock, ChatAttributedBodyFormatter.quote] {
            textStorage.enumerateAttribute(key, in: characters) { value, run, _ in
                guard value != nil else { return }
                let span = layoutManager.glyphRange(forCharacterRange: run, actualCharacterRange: nil)
                var rect = layoutManager.boundingRect(forGlyphRange: span, in: textContainer)
                guard !rect.isEmpty else { return }
                rect.origin.x = origin.x
                rect.origin.y += origin.y
                let stripe = key == ChatAttributedBodyFormatter.quote
                rect.size.width = stripe ? 3 : textContainer.size.width
                let direction = (value as? Int).flatMap(NSWritingDirection.init(rawValue:)) ?? .natural
                if stripe && (direction == .rightToLeft || (direction == .natural && effectiveUserInterfaceLayoutDirection == .rightToLeft)) {
                    rect.origin.x += textContainer.size.width - rect.width
                }
                (stripe ? tintColor ?? UIColor.label : UIColor.tertiarySystemFill).setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: stripe ? 1.5 : 6).fill()
            }
        }
    }

    // MARK: - Public Methods
    
    public func configure(block: () -> Void) {
        isConfiguring = true
        block()
        if attributesNeedUpdate {
            updateAttributes(for: enabledDetectors)
        }
        attributesNeedUpdate = false
        isConfiguring = false
        setNeedsDisplay()
    }

    // MARK: - Private Methods

    func refreshMentionColors() {
        if !codeParts.isEmpty {
            codeParts.forEach { $0.label.refreshMentionColors() }
            return
        }
        guard let text = attributedText else { return }
        var hasMention = false
        text.enumerateAttribute(ChatInlineLinks.mention, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { hasMention = true; stop.pointee = true }
        }
        if hasMention { setTextStorage(text, shouldParse: false) }
    }

    private func setTextStorage(_ newText: NSAttributedString?, shouldParse: Bool) {

        if shouldParse {
            clearCodeParts()
            hasCodeBlocks = usesInteractiveCodeBlocks && (newText.map { !ChatCodeLayout.blocks(in: $0).isEmpty } ?? false)
            if hasCodeBlocks { setNeedsLayout() }
            rangesForDetectors.removeAll()
            configureSpoilers(newText)
        }

        guard let newText = newText, newText.length > 0 else {
            textStorage.setAttributedString(NSAttributedString())
            setNeedsDisplay()
            return
        }
        
        let range = NSRange(location: 0, length: newText.length)
        
        let mutableText = NSMutableAttributedString(attributedString: newText)
        // TextKit fills each line separately. Use the single rounded block below,
        // keeping search highlights and inline code backgrounds intact.
        newText.enumerateAttribute(ChatAttributedBodyFormatter.codeBlock, in: range) { value, block, _ in
            guard value != nil else { return }
            newText.enumerateAttribute(.backgroundColor, in: block) { color, run, _ in
                if (color as? UIColor) == .tertiarySystemFill {
                    mutableText.removeAttribute(.backgroundColor, range: run)
                }
            }
        }
        newText.enumerateAttribute(.paragraphStyle, in: range) { value, run, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.lineBreakMode = lineBreakMode
            style.alignment = textAlignment
            mutableText.addAttribute(.paragraphStyle, value: style, range: run)
        }
        
        for hidden in concealed {
            mutableText.removeAttribute(.backgroundColor, range: hidden)
        }
        if shouldParse {
            setAttributedLinkRanges(in: mutableText)
            let results = parse(text: mutableText)
            setRangesForDetectors(in: results)
        }
        
        for (detector, rangeTuples) in rangesForDetectors {
            if enabledDetectors.contains(detector) {
                let attributes = detectorAttributes(for: detector)
                rangeTuples.forEach { (range, _) in
                    guard newText.attribute(ChatInlineLinks.navigation, at: range.location, effectiveRange: nil) == nil,
                          newText.attribute(ChatInlineLinks.mention, at: range.location, effectiveRange: nil) == nil else { return }
                    mutableText.addAttributes(attributes, range: range)
                }
            }
        }

        newText.enumerateAttribute(.link, in: range) { value, run, _ in
            // The tap ranges already retain the URLs. TextKit would otherwise draw
            // all of these with its default blue underline over the semantic colors.
            guard value != nil else { return }
            if newText.attribute(ChatInlineLinks.navigation, at: run.location, effectiveRange: nil) != nil ||
                newText.attribute(ChatInlineLinks.mention, at: run.location, effectiveRange: nil) != nil {
                mutableText.removeAttribute(.link, range: run)
            }
            guard let url = Self.url(from: value), !overlapsSpoiler(run),
                  newText.attribute(ChatInlineLinks.mention, at: run.location, effectiveRange: nil) != nil,
                  let target = ChatLinkTarget(url.absoluteString) else { return }
            let colors = target.mentionColors(in: delegate as? ChatViewController)
            mutableText.addAttributes([.foregroundColor: colors.text, ChatInlineLinks.mention: colors.fill], range: run)
        }
        newText.enumerateAttribute(ChatAttributedBodyFormatter.markerPrefix, in: range) { value, prefix, _ in
            if value != nil { mutableText.addAttribute(.foregroundColor, value: UIColor.clear, range: prefix) }
        }
        let modifiedText = NSAttributedString(attributedString: mutableText)
        textStorage.setAttributedString(modifiedText)

        if !isConfiguring { setNeedsDisplay() }

    }
    
    private func updateAttributes(for detectors: [DetectorType]) {

        setTextStorage(attributedText, shouldParse: false)
    }

    private func detectorAttributes(for detectorType: DetectorType) -> [NSAttributedString.Key: Any] {

        switch detectorType {
        case .address:
            return addressAttributes
        case .date:
            return dateAttributes
        case .phoneNumber:
            return phoneNumberAttributes
        case .url:
            return urlAttributes
        case .transitInformation:
            return transitInformationAttributes
        }

    }

    private func detectorAttributes(for checkingResultType: NSTextCheckingResult.CheckingType) -> [NSAttributedString.Key: Any] {
        switch checkingResultType {
        case .address:
            return addressAttributes
        case .date:
            return dateAttributes
        case .phoneNumber:
            return phoneNumberAttributes
        case .link:
            return urlAttributes
        case .transitInformation:
            return transitInformationAttributes
        default:
            fatalError(MessageKitError.unrecognizedCheckingResult)
        }
    }

    // MARK: - Parsing Text

    private func parse(text: NSAttributedString) -> [NSTextCheckingResult] {
        guard enabledDetectors.isEmpty == false else { return [] }
        let checkingTypes = enabledDetectors.reduce(0) { $0 | $1.textCheckingType.rawValue }
        let detector = try? NSDataDetector(types: checkingTypes)
        let range = NSRange(location: 0, length: text.length)
        return detector?.matches(in: text.string, options: [], range: range).filter {
            ChatInlineLinks.allowsAutomaticLink($0, in: text.string) &&
            !overlapsSpoiler($0.range) && !ChatAttributedBodyFormatter.containsLinkAttribute(in: $0.range, string: text) &&
            !ChatAttributedBodyFormatter.suppressesDetection(in: text, range: $0.range)
        } ?? []
    }

    private func setRangesForDetectors(in checkingResults: [NSTextCheckingResult]) {

        guard checkingResults.isEmpty == false else { return }
        
        for result in checkingResults {

            switch result.resultType {
            case .address:
                var ranges = rangesForDetectors[.address] ?? []
                let tuple: (NSRange, MessageTextCheckingType) = (result.range, .addressComponents(result.addressComponents))
                ranges.append(tuple)
                rangesForDetectors.updateValue(ranges, forKey: .address)
            case .date:
                var ranges = rangesForDetectors[.date] ?? []
                let tuple: (NSRange, MessageTextCheckingType) = (result.range, .date(result.date))
                ranges.append(tuple)
                rangesForDetectors.updateValue(ranges, forKey: .date)
            case .phoneNumber:
                var ranges = rangesForDetectors[.phoneNumber] ?? []
                let tuple: (NSRange, MessageTextCheckingType) = (result.range, .phoneNumber(result.phoneNumber))
                ranges.append(tuple)
                rangesForDetectors.updateValue(ranges, forKey: .phoneNumber)
            case .link:
                if containsExistingURLRange(overlapping: result.range) {
                    continue
                }
                var ranges = rangesForDetectors[.url] ?? []
                let tuple: (NSRange, MessageTextCheckingType) = (result.range, .link(result.url))
                ranges.append(tuple)
                rangesForDetectors.updateValue(ranges, forKey: .url)
            case .transitInformation:
                var ranges = rangesForDetectors[.transitInformation] ?? []
                let tuple: (NSRange, MessageTextCheckingType) = (result.range, .transitInfoComponents(result.components))
                ranges.append(tuple)
                rangesForDetectors.updateValue(ranges, forKey: .transitInformation)

            default:
                fatalError("Received an unrecognized NSTextCheckingResult.CheckingType")
            }

        }

    }

    private func setAttributedLinkRanges(in text: NSAttributedString) {
        let fullRange = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.link, in: fullRange) { value, range, _ in
            guard !self.overlapsSpoiler(range), let url = Self.url(from: value) else { return }
            var ranges = rangesForDetectors[.url] ?? []
            ranges.append((range, .link(url)))
            rangesForDetectors[.url] = ranges
        }
    }

    private func containsExistingURLRange(overlapping candidate: NSRange) -> Bool {
        guard let ranges = rangesForDetectors[.url] else { return false }
        return ranges.contains { range, _ in
            NSIntersectionRange(range, candidate).length > 0
        }
    }

    private static func url(from value: Any?) -> URL? {
        switch value {
        case let url as URL:
            return url
        case let url as NSURL:
            return url as URL
        case let string as String:
            return URL(string: string)
        default:
            return nil
        }
    }

    // MARK: - Gesture Handling

    private func stringIndex(at location: CGPoint) -> Int? {
        guard textStorage.length > 0 else { return nil }

        var location = location

        let insetBounds = bounds.inset(by: textInsets)
        guard insetBounds.contains(location) else { return nil }
        textContainer.size = CGSize(
            width: max(0, insetBounds.width),
            height: max(0, insetBounds.height)
        )

        location.x -= textInsets.left
        location.y -= textInsets.top

        let index = layoutManager.glyphIndex(for: location, in: textContainer)

        let lineRect = layoutManager.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil)
        
        var characterIndex: Int?
        
        if lineRect.contains(location) {
            characterIndex = layoutManager.characterIndexForGlyph(at: index)
        }
        
        return characterIndex

    }

  internal func handleGesture(_ touchLocation: CGPoint) -> Bool {

        if !codeParts.isEmpty {
            guard let part = codeParts.first(where: { $0.view.frame.contains(touchLocation) }) else { return false }
            let point = convert(touchLocation, to: part.label)
            if part.view is ChatCodeBlockView {
                if part.label.bounds.contains(point), let index = part.label.stringIndex(at: point),
                   let hidden = part.label.concealed.first(where: { $0.contains(index) }) {
                    return part.label.reveal(hidden)
                }
                return true
            }
            return part.label.handleGesture(point)
        }
        guard let index = stringIndex(at: touchLocation) else { return false }

        if let hidden = concealed.first(where: { $0.contains(index) }) { return reveal(hidden) }
        if let codeRange = textStorage.attribute(ChatAttributedBodyFormatter.codeRange, at: index, effectiveRange: nil) as? NSValue,
           overlapsSpoiler(codeRange.rangeValue) { return true }
        if let code = ChatAttributedBodyFormatter.codeForCopy(in: textStorage, at: index), !code.isEmpty {
            UIPasteboard.general.string = code
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        }
        for (detectorType, ranges) in rangesForDetectors {
            for (range, value) in ranges {
                if range.contains(index) {
                    handleGesture(for: detectorType, value: value, range: range)
                    return true
                }
            }
        }
        return false
    }

    private func handleGesture(for detectorType: DetectorType, value: MessageTextCheckingType, range: NSRange) {
        
        switch value {
        case let .addressComponents(addressComponents):
            var transformedAddressComponents = [String: String]()
            guard let addressComponents = addressComponents else { return }
            addressComponents.forEach { (key, value) in
                transformedAddressComponents[key.rawValue] = value
            }
            handleAddress(transformedAddressComponents)
        case let .phoneNumber(phoneNumber):
            guard let phoneNumber = phoneNumber else { return }
            handlePhoneNumber(phoneNumber)
        case let .date(date):
            guard let date = date else { return }
            handleDate(date)
        case let .link(url):
            guard let url = url else { return }
            let displayText = range.location + range.length <= textStorage.length
                ? textStorage.attributedSubstring(from: range).string
                : ""
            if textStorage.attribute(ChatInlineLinks.mention, at: range.location, effectiveRange: nil) != nil {
                delegate?.didSelectMention(url)
            } else {
                handleURL(url, displayText: displayText)
            }
        case let .transitInfoComponents(transitInformation):
            var transformedTransitInformation = [String: String]()
            guard let transitInformation = transitInformation else { return }
            transitInformation.forEach { (key, value) in
                transformedTransitInformation[key.rawValue] = value
            }
            handleTransitInformation(transformedTransitInformation)
        }
    }
    
    private func handleAddress(_ addressComponents: [String: String]) {
        delegate?.didSelectAddress(addressComponents)
    }
    
    private func handleDate(_ date: Date) {
        delegate?.didSelectDate(date)
    }
    
    private func handleURL(_ url: URL, displayText: String) {
        delegate?.didSelectURL(url, displayText: displayText)
    }
    
    private func handlePhoneNumber(_ phoneNumber: String) {
        delegate?.didSelectPhoneNumber(phoneNumber)
    }
    
    private func handleTransitInformation(_ components: [String: String]) {
        delegate?.didSelectTransitInformation(components)
    }
    
}

private enum MessageTextCheckingType {
    case addressComponents([NSTextCheckingKey: String]?)
    case date(Date?)
    case phoneNumber(String?)
    case link(URL?)
    case transitInfoComponents([NSTextCheckingKey: String]?)
}
