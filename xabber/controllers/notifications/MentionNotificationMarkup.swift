import UIKit

/// Display-only additions to the compact runs. Indices always refer to the
/// masked display body, never to the XML, a file fallback or a UI caption.
struct MentionMarkup {
    private let structures: [ChatAttributedBodyReference]
    private let previews: [(end: Int, card: ChatLinkPreview)]
    var isEmpty: Bool { structures.isEmpty && previews.isEmpty }

    init(body: String, references: [MessageReferenceStorageItem], owner: String) {
        let source = body as NSString
        let length = source.length
        let admitted = references.filter {
            !$0.isLocallyHiddenByReport && ($0.owner.isEmpty || $0.owner == owner) &&
                $0.begin >= 0 && $0.begin < $0.end && $0.end <= length &&
                source.rangeOfComposedCharacterSequences(for: $0.range) == $0.range
        }
        let ogp = admitted.filter { $0.kind == .ogp && !$0.isSensitive }.map { ChatMessageReferenceSnapshot($0) }
        let detection = ogp.isEmpty ? nil : NSMutableAttributedString(string: body)
        var runs = [ChatAttributedBodyReference]()
        for ref in admitted where ref.kind == .markup || ref.kind == .mention {
            let item = ChatAttributedBodyReference(storageReference: ref, mentionColor: nil)
            let fields = item.structure
            if item.kind == .mention || MessageMarkup.isSource(fields) || fields["spoiler"] != nil {
                detection?.addAttribute(ChatInlineLinks.reserved, value: true, range: ref.range)
            } else if item.styles.contains("uri") {
                detection?.addAttribute(.link, value: item.destination ?? "", range: ref.range)
            }
            guard item.kind == .markup else { continue }
            // Never project arbitrary Markdown links or enable a destination.
            let safe = fields.filter {
                ["heading", "li", "listType", "pre", "fence", "monospace", "spoiler"].contains($0.key)
                    && $0.value.utf8.count <= 32
            }
            let styles = item.styles.contains("uri") ? ["underline"] : []
            if !safe.isEmpty || !styles.isEmpty {
                runs.append(.markup(begin: ref.begin, end: ref.end, styles: styles, structure: safe))
            }
        }
        structures = runs
        guard let detection else { previews = []; return }
        let cards = ChatLinkPreview.cardsWithRanges(in: .attributedText(detection), references: ogp)
        previews = cards.prefix(16).map { (NSMaxRange($0.range), $0.card) }
    }

    func references(through limit: Int) -> [ChatAttributedBodyReference] {
        structures.compactMap {
            guard $0.begin < limit else { return nil }
            return .markup(begin: $0.begin, end: min(limit, $0.end), styles: $0.styles, structure: $0.structure)
        }
    }

    func cards(through limit: Int) -> [ChatLinkPreview] {
        previews.compactMap { $0.end <= limit ? $0.card : nil }
    }
}

final class MentionLinkStack: UIStackView {
    var imagesAllowed: (String) -> Bool = { owner in
        DataStoragePreferences.shared.photos(DataStorageChatKind(conversationType: .group)) &&
            PrivacyProxyMediaRouter.shared.canResolveImagesThroughProxy(owner: owner)
    }
    var makeView: (ChatLinkPreview, String) -> ChatLinkPreviewView = {
        ChatLinkPreviewView(card: $0, outgoing: false, owner: $1)
    }
    private var entries: [(view: ChatLinkPreviewView, height: NSLayoutConstraint, image: Bool)] = []
    private var lastWidth: CGFloat = 0
    private var lastCategory: UIContentSizeCategory?
    private var onResize: (() -> Void)?

    func reset() {
        for entry in entries {
            entry.view.cancel()
            entry.view.removeFromSuperview()
        }
        entries.removeAll()
        lastWidth = 0
        onResize = nil
        isHidden = true
    }

    func show(_ cards: [ChatLinkPreview], owner: String, expanded: Bool, maskAddresses: Bool = false,
              searchQuery: String = "", valid: @escaping () -> Bool, resize: (() -> Void)? = nil) {
        reset()
        guard !cards.isEmpty, valid() else { return }
        axis = .vertical
        spacing = ChatLinkPreviewLayout.spacing
        isUserInteractionEnabled = false
        isHidden = false
        onResize = resize
        let allow = imagesAllowed(owner)
        for card in cards.prefix(expanded ? cards.count : 1) {
            let view = makeView(card, owner)
            view.accessibilityIdentifier = "notifications.mention.linkPreview"
            view.accessibilityTraits = .staticText
            if maskAddresses { view.transformPreviewText(NotificationsSupport.maskAddresses) }
            addArrangedSubview(view)
            let height = view.heightAnchor.constraint(equalToConstant: 1)
            height.priority = .defaultHigh
            height.isActive = true
            let image = allow && card.image != nil
            entries.append((view, height, image))
            guard image else { continue }
            view.acceptsDelivery = valid
            view.onImageFailure = { [weak self, weak view] in
                guard let self, valid(), let index = self.entries.firstIndex(where: { $0.view === view }) else { return }
                self.entries[index].image = false
                self.lastWidth = 0
                self.measure()
                self.onResize?()
            }
            view.resume()
        }
        measure()
        if !searchQuery.isEmpty {
            for entry in entries {
                entry.view.formatPreviewLabels {
                    NotificationSearchMatch.apply(to: $0, query: searchQuery, maskAddresses: maskAddresses)
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        measure()
    }

    private func measure() {
        let width = bounds.width > 0 ? bounds.width : 260
        let category = traitCollection.preferredContentSizeCategory
        guard !entries.isEmpty, lastWidth != width || lastCategory != category else { return }
        let shouldResize = lastWidth > 0
        lastWidth = width
        lastCategory = category
        var changed = false
        for entry in entries {
            let layout = ChatLinkPreviewLayout(entry.view.card, width: width, category: category, showImage: entry.image)
            entry.view.apply(layout)
            if entry.height.constant != layout.height {
                entry.height.constant = layout.height
                changed = true
            }
        }
        if changed && shouldResize { onResize?() }
    }
}
