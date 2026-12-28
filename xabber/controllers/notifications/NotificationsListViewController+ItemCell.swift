//
//  NotificationsListViewController+ItemCell.swift
//  xabber
//
//  Created by Игорь Болдин on 02.04.2024.
//  Copyright © 2024 Igor Boldin. All rights reserved.
//

import Foundation
import RealmSwift
import UIKit
import Kingfisher
import MaterialComponents.MDCPalettes

/// Value-only projection. Neither a live Realm object nor a link to concealed
/// text is handed to the reusable view.
struct MentionNotificationCard: Equatable {
    let group: String?
    let participantID: String?
    let avatar: String?
    let title: String
    var body: String
    let runs: [MentionNotificationPreview.Run]
    var source: MentionCardSource? = nil
    var isTruncated = false
    var supplement = ""
    var original: MentionOriginalRevision?
    var hasLocalOriginal: Bool { original != nil }
    var hasCopyableBody = true
    var maskSearchAddresses = false
    var canLoadOriginal = false
    var caption: String?
    var hasContact = false
    var hasForward = false

    /// Replace only the attachment labels that received their own view.
    /// Search and clipboard still use the original compact projection.
    func displayingAttachments(_ available: Bool, forwards: Bool = false) -> Self {
        guard available || (hasForward && forwards), let caption else { return self }
        var card = self
        let forward = L10n.text("chat_message_forwarded_message", fallback: "Forwarded message")
        var labels = [String]()
        if available {
            if hasForward && !forwards { labels.append(forward) }
            if hasContact { labels.append(L10n.text("chat_attachment_source_contact", fallback: "Contact")) }
        } else {
            labels = supplement.components(separatedBy: "\n").filter { $0 != forward }
        }
        card.supplement = labels.joined(separator: "\n")
        card.body = [caption, card.supplement].filter { !$0.isEmpty }.joined(separator: "\n")
        return card
    }

    func formattedTitle(for traits: UITraitCollection? = nil) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits),
            .foregroundColor: UIColor.label
        ])
    }

    func formattedBody(for traits: UITraitCollection? = nil, expanded: MentionExpandedBody? = nil,
                       showIncomplete: Bool = false, markup: MentionMarkup? = nil) -> NSAttributedString {
        var rendered = body
        if let expanded {
            rendered = [expanded.text, supplement].filter { !$0.isEmpty }.joined(separator: "\n")
        } else if showIncomplete && isTruncated {
            rendered += "\n" + L10n.text("notifications__mention__incomplete", fallback: "Only part of this message is available")
        }
        return ChatAttributedBodyFormatter.format(
            body: rendered,
            references: (expanded?.runs ?? runs).compactMap { run -> ChatAttributedBodyReference? in
                let source = rendered as NSString
                let end = min(run.end, textLength(expanded))
                guard run.begin >= 0, run.begin < end, end <= source.length else { return nil }
                let range = NSRange(location: run.begin, length: end - run.begin)
                guard source.rangeOfComposedCharacterSequences(for: range) == range else { return nil }
                return run.mention
                    ? .mention(begin: run.begin, end: end, destination: nil, color: .label)
                    : .markup(begin: run.begin, end: end, styles: run.styles,
                              structure: run.quote ? ["quote": "1"] : [:])
            } + (markup?.references(through: textLength(expanded)) ?? []),
            attributes: [
                .font: UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits),
                .foregroundColor: UIColor.secondaryLabel
            ],
            detectsPlainURLs: false,
            spoilerMode: .preview
        )
    }

    func textLength(_ expanded: MentionExpandedBody?) -> Int {
        if let expanded { return expanded.text.utf16.count }
        let text = caption ?? body
        return text.utf16.count - (isTruncated && text.hasSuffix("…") ? 1 : 0)
    }

    @MainActor
    func displayBody(for traits: UITraitCollection, expanded: MentionExpandedBody? = nil,
                     showIncomplete: Bool = false, tints: [Int: MentionCardTint] = [:],
                     markup: MentionMarkup? = nil) -> NSAttributedString {
        let base = formattedBody(for: traits, expanded: expanded, showIncomplete: showIncomplete, markup: markup)
        guard !tints.isEmpty else { return base }
        let text = NSMutableAttributedString(attributedString: base)
        for run in (expanded?.runs ?? runs) where run.mention {
            guard let tint = tints[run.begin], run.begin >= 0, run.begin < run.end, run.end <= text.length else { continue }
            let colors = GroupMentionAppearance.colors(key: tint.key, personal: tint.personal, owner: tint.owner)
            text.addAttributes([.foregroundColor: colors.text, .backgroundColor: colors.fill],
                               range: NSRange(location: run.begin, length: run.end - run.begin))
        }
        return text
    }
}

extension NotificationsListViewController {
    class NotificationItemCell: UITableViewCell {
        static let cellName = "NotificationItemCell"
        static let badgeSize: CGFloat = 16

        static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            return formatter
        }()

        private let avatarContainer = UIView()
        private let userImageView = UIView()
        let avatarView = UIImageView()
        let badgeIndicator: RoundedStatusView = {
            let view = RoundedStatusView()
            view.border(1)
            view.setCustomStatus(color: UIColor.red, iconName: nil)
            return view
        }()

        private let textStack: UIStackView = {
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .fill
            stack.distribution = .fill
            stack.spacing = 4
            return stack
        }()

        private let titleStack: UIStackView = {
            let stack = UIStackView()
            stack.axis = .horizontal
            stack.alignment = .firstBaseline
            stack.spacing = 8
            return stack
        }()

        let titleLabel: UILabel = {
            let label = UILabel()
            label.font = UIFont.systemFont(ofSize: 17, weight: .medium)
            label.numberOfLines = 0
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return label
        }()

        let dateLabel: UILabel = {
            let label = UILabel()
            label.font = UIFont.systemFont(ofSize: 14, weight: .regular)
            label.textColor = .secondaryLabel
            label.numberOfLines = 1
            label.textAlignment = .right
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            return label
        }()

        let messageLabel: UILabel = {
            let label = MessageLabel(frame: .zero)
            label.usesInteractiveCodeBlocks = false
            label.isUserInteractionEnabled = false
            label.font = UIFont.systemFont(ofSize: 14, weight: .regular)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            return label
        }()

        let mentionExpansionButton = UIButton(type: .system)
        private var mentionCard: MentionNotificationCard?
        private var searchQuery = ""
        private var isExpanded = false
        var copyActions: [UIAccessibilityCustomAction] = [] {
            didSet { updateAccessibleActions() }
        }
        private var expansionAction: UIAccessibilityCustomAction?

        private func updateAccessibleActions() {
            let actions = [expansionAction].compactMap { $0 } + copyActions
            accessibilityCustomActions = actions.isEmpty ? nil : actions
        }

        private var didToggle: ((Bool) -> Void)?
        private var measuredWidth: CGFloat = 0
        private let mediaStrip = MentionAttachmentStack()
        private let links = MentionLinkStack()
        private let forwardStack = MentionForwardStack()
        private var details: MentionCardDetails?
        private var observation: NotificationToken?
        private var expiry: DispatchWorkItem?
        private var resize: ((Bool) -> Void)?
        private var expandedLimit = MentionExpandedBody.pageSize
        let moreTextButton = UIButton(type: .system)
        private var observationID = UUID()
        let loadOriginalButton = UIButton(type: .system)
        private var originalRequest: Task<Void, Never>?
        private var copyObservation: NSObjectProtocol?

        private func resetOriginalRequest() {
            originalRequest?.cancel()
            originalRequest = nil
            loadOriginalButton.isHidden = true
            loadOriginalButton.isEnabled = true
            loadOriginalButton.setTitle(L10n.text("notifications__mention__load", fallback: "Load message"), for: .normal)
        }

        @objc private func loadOriginal() {
            guard let source = mentionCard?.source, mentionCard?.canLoadOriginal == true,
                  !loadOriginalButton.isHidden, loadOriginalButton.isUserInteractionEnabled,
                  details == nil, originalRequest == nil else { return }
            loadOriginalButton.isEnabled = false
            originalRequest = Task { [weak self] in
                let loaded = await source.loadOriginal()
                guard !Task.isCancelled, let self, self.mentionCard?.source == source else { return }
                self.originalRequest = nil
                self.loadOriginalButton.isEnabled = true
                if loaded {
                    self.resize?(true)
                } else if self.details == nil {
                    self.loadOriginalButton.setTitle(L10n.text("notifications__mention__load_retry",
                        fallback: "Retry loading message"), for: .normal)
                    self.resize?(false)
                }
            }
        }

        deinit {
            if let copyObservation { NotificationCenter.default.removeObserver(copyObservation) }
            originalRequest?.cancel()
        }

        func stopMentionDetails() {
            if let copyObservation { NotificationCenter.default.removeObserver(copyObservation) }
            copyObservation = nil
            resetOriginalRequest()
            resize = nil
            moreTextButton.isHidden = true
            if details?.expandedBody != nil {
                messageLabel.attributedText = nil
                messageLabel.accessibilityLabel = nil
            }
            observationID = UUID()
            observation?.invalidate()
            observation = nil
            expiry?.cancel()
            expiry = nil
            details = nil
            mediaStrip.reset()
            links.reset()
            forwardStack.show([], expanded: false) { false }
        }

        func observeMentionDetails(resize: @escaping (Bool) -> Void) {
            stopMentionDetails()
            self.resize = resize
            if let source = mentionCard?.source {
                copyObservation = NotificationCenter.default.addObserver(forName: MentionNotificationCopies.changed,
                    object: nil, queue: .main) { [weak self] note in
                    guard let self, note.object as? String == source.key.primary,
                          self.mentionCard?.source == source else { return }
                    if self.details?.copyID != nil {
                        self.details = nil
                        self.clearUnavailableMention()
                        self.updateDetails()
                    }
                    self.observeBody()
                }
            }
            observeBody()
        }

        func refreshMentionMembers() {
            guard mentionCard?.source != nil, resize != nil else { return }
            observeBody()
        }

        private func observeBody() {
            guard let source = mentionCard?.source, let resize else { return }
            observation?.invalidate()
            observationID = UUID()
            let id = observationID
            let limit = isExpanded ? expandedLimit : nil
            observation = MentionCardDetails.observe(source, expandedLimit: limit) { [weak self] value, changed in
                guard let self, self.observationID == id else { return }
                self.expiry?.cancel()
                let hadMedia = !self.mediaStrip.isHidden || !self.forwardStack.isHidden ||
                    self.details?.markup.isEmpty == false
                let hadSource = self.details != nil
                self.details = value?.valid(for: source) == true ? value : nil
                // A local original can disappear before the initial callback
                // of a newly expanded page. Never restore its cached preview.
                if self.details == nil && (changed || hadSource || value != nil ||
                    self.mentionCard?.hasLocalOriginal == true ||
                    (try? source.visibleReceipt(in: WRealm.safe())) == nil) {
                    self.clearUnavailableMention()
                    self.updateDetails()
                    resize(true)
                    return
                }
                let showLoad = self.details == nil && self.mentionCard?.canLoadOriginal == true
                let loadVisibilityChanged = self.loadOriginalButton.isHidden == showLoad
                if self.details != nil { self.resetOriginalRequest() }
                self.loadOriginalButton.isHidden = !showLoad
                self.renderBody()
                self.updateDetails()
                if let expires = self.details?.expires, expires.isFinite {
                    let expire = DispatchWorkItem { [weak self] in
                        guard let self, self.observationID == id else { return }
                        self.stopMentionDetails()
                        self.clearUnavailableMention()
                        resize(true)
                    }
                    self.expiry = expire
                    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expires - Date().timeIntervalSince1970), execute: expire)
                }
                if changed || self.isExpanded || hadMedia || !self.mediaStrip.isHidden || !self.forwardStack.isHidden ||
                    self.details?.markup.isEmpty == false || loadVisibilityChanged { resize(changed) }
            }
        }

        private func clearUnavailableMention() {
            resetOriginalRequest()
            messageLabel.attributedText = nil
            mentionExpansionButton.isHidden = true
            moreTextButton.isHidden = true
            messageLabel.accessibilityLabel = nil
            expansionAction = nil
            copyActions = []
        }

        private func renderBody() {
            guard let card = mentionCard else { return }
            let body = isExpanded ? details?.expandedBody : nil
            let display = card.displayingAttachments(details?.attachments.isEmpty == false,
                                                    forwards: details?.forwards.isEmpty == false)
            let text = display.displayBody(for: traitCollection, expanded: body,
                showIncomplete: isExpanded && body == nil, tints: details?.tints ?? [:], markup: details?.markup)
            messageLabel.isHidden = text.length == 0
            messageLabel.attributedText = NotificationSearchMatch.highlighted(
                text, query: searchQuery, maskAddresses: card.maskSearchAddresses)
            messageLabel.accessibilityLabel = card.maskSearchAddresses ? NotificationsSupport.maskAddresses(text.string) : nil
            moreTextButton.isHidden = body?.hasMore != true
        }

        @objc private func showMoreText() {
            guard isExpanded, let body = details?.expandedBody, body.hasMore else { return }
            expandedLimit = body.text.utf16.count + MentionExpandedBody.pageSize
            moreTextButton.isHidden = true
            observeBody()
        }

        private func updateDetails() {
            let items = details?.attachments ?? []
            let revision = observationID
            let valid: () -> Bool = { [weak self] in
                guard let self, self.observationID == revision,
                      let source = self.mentionCard?.source else { return false }
                return self.details?.valid(for: source) == true
            }
            mediaStrip.show(items, owner: mentionCard?.source?.key.owner ?? "", message: details?.primary ?? "",
                            expanded: isExpanded, searchQuery: searchQuery, valid: valid)
            let length = mentionCard?.textLength(isExpanded ? details?.expandedBody : nil) ?? 0
            let previews = details?.markup.cards(through: length) ?? []
            let resized: () -> Void = { [weak self] in self?.resize?(false) }
            links.show(previews, owner: mentionCard?.source?.key.owner ?? "", expanded: isExpanded,
                       maskAddresses: mentionCard?.maskSearchAddresses == true,
                       searchQuery: searchQuery, valid: valid, resize: resized)
            forwardStack.resize = resized
            forwardStack.show(details?.forwards ?? [], expanded: isExpanded, searchQuery: searchQuery, valid: valid)
            measuredWidth = 0
            updateExpansionVisibility(width: messageLabel.bounds.width)
        }

        let dimmedView: UIView = {
            let view = UIView()
            view.backgroundColor = MDCPalette.grey.tint50
            view.isUserInteractionEnabled = false
//            view.layer.cornerRadius = 16
            view.clipsToBounds = true
            return view
        }()

        private var avatarRequestKey: String?
        private var appliedAvatarRequestKey: String?
        private var mentionAvatarLoad: AvatarHTTPImageLoad?

        private func makeAvatarRequestKey(owner: String, jid: String, avatarUrl: String?, size: CGFloat) -> String {
            [owner, jid, avatarUrl ?? "", String(Int(size))].joined(separator: "|")
        }

        func configure(jid: String, owner: String, avatarUrl: String?, icon: String, title: NSAttributedString,
                       message: NSAttributedString?, date: Date, isRead: Bool,
                       mentionCard: MentionNotificationCard? = nil, isExpanded: Bool = false,
                       searchQuery: String = "", didToggle: ((Bool) -> Void)? = nil) {
            stopMentionDetails()
            copyActions = []
            messageLabel.accessibilityLabel = nil
            titleLabel.accessibilityLabel = mentionCard?.maskSearchAddresses == true
                ? NotificationsSupport.maskAddresses(title.string) : nil
            self.mentionCard = mentionCard
            self.searchQuery = searchQuery
            self.isExpanded = isExpanded
            expandedLimit = MentionExpandedBody.pageSize
            self.didToggle = mentionCard == nil ? nil : didToggle
            measuredWidth = 0
            let largeText = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            titleStack.axis = largeText ? .vertical : .horizontal
            titleStack.alignment = largeText ? .leading : .firstBaseline
            titleLabel.attributedText = NotificationSearchMatch.highlighted(
                mentionCard?.formattedTitle(for: traitCollection) ?? title, query: searchQuery,
                maskAddresses: mentionCard?.maskSearchAddresses == true)
            if mentionCard != nil {
                renderBody()
            } else {
                messageLabel.attributedText = message.map { NotificationSearchMatch.highlighted($0, query: searchQuery) }
            }
            messageLabel.isHidden = message == nil && mentionCard == nil
            dateLabel.text = Self.dateFormatter.string(from: date)
            NotificationSearchMatch.apply(to: dateLabel, query: searchQuery)
            applyExpansion()
            updateExpansionVisibility(width: contentView.bounds.width - 100)

            let palette = AccountColorManager.shared.palette(for: owner)
            dimmedView.backgroundColor = palette.tint50 | palette.tint900
            updateReadState(isRead, animated: false)
            badgeIndicator.setCustomStatus(color: AccountColorManager.shared.palette(for: owner).tint700, iconName: icon)
            badgeIndicator.layer.cornerRadius = Self.badgeSize / 2
            badgeIndicator.layer.masksToBounds = true

            let participant = mentionCard?.participantID
            let requestKey = makeAvatarRequestKey(owner: owner, jid: mentionCard?.group ?? jid, avatarUrl: avatarUrl, size: 56)
                + "|" + (participant ?? "")
            let defaultAvatar = UIImageView.getDefaultAvatar(for: participant ?? jid, owner: owner, size: 56)
            mentionAvatarLoad?.cancel()
            mentionAvatarLoad = nil

            if appliedAvatarRequestKey == requestKey, let currentImage = avatarView.image {
                avatarRequestKey = requestKey
                avatarView.image = currentImage
            } else {
                avatarRequestKey = requestKey
                avatarView.image = defaultAvatar
                let applyImage: (UIImage?) -> Void = { [weak self] image in
                    guard let self, self.avatarRequestKey == requestKey, let image else { return }
                    self.appliedAvatarRequestKey = requestKey
                    self.avatarView.image = image
                }
                if mentionCard?.group != nil {
                    if participant != nil, let value = MentionNotificationPreview.safeAvatar(avatarUrl),
                       let url = URL(string: value) {
                        // Keep a forwarded avatar out of roster and push caches.
                        // AvatarHTTPImageLoad routes cache misses through Privacy Proxy.
                        mentionAvatarLoad = AvatarHTTPImageLoad(
                            url: url, cacheKey: "mention-avatar:" + requestKey, owner: owner,
                            options: [
                                .processor(DownsamplingImageProcessor(size: CGSize(width: 56, height: 56))),
                                .scaleFactor(UIScreen.main.scale), .onlyLoadFirstFrame, .cacheMemoryOnly
                            ], completion: applyImage
                        )
                    }
                } else {
                    DefaultAvatarManager.shared.getAvatar(url: avatarUrl, jid: jid, owner: owner,
                                                          size: 56, callback: applyImage)
                }
            }
        }

        private func applyExpansion() {
            messageLabel.numberOfLines = mentionCard != nil && !isExpanded ? 4 : 0
            mentionExpansionButton.isHidden = mentionCard == nil
            expansionAction = nil
            defer { updateAccessibleActions() }
            guard mentionCard != nil else { return }
            let text = isExpanded
                ? L10n.text("notifications__mention__collapse", fallback: "Show less")
                : L10n.text("notifications__mention__expand", fallback: "Show more")
            mentionExpansionButton.setTitle(text, for: .normal)
            expansionAction = UIAccessibilityCustomAction(name: text) { [weak self] _ in
                guard let self, !self.mentionExpansionButton.isHidden else { return false }
                self.toggleMentionExpansion()
                return true
            }
        }

        private func updateExpansionVisibility(width: CGFloat) {
            guard mentionCard != nil, width > 0, width != measuredWidth,
                  let text = messageLabel.attributedText else { return }
            measuredWidth = width
            if isExpanded || mentionCard?.isTruncated == true ||
                (details?.markup.cards(through: mentionCard?.textLength(nil) ?? 0).count ?? 0) > 1 ||
                details?.attachments.contains(where: {
                switch $0 {
                case .sticker, .location, .file: return true
                default: return false
                }
            }) == true {
                if mentionExpansionButton.isHidden { applyExpansion() }
                return
            }
            // Count actual typeset lines, including mixed font runs, instead
            // of estimating from a fixed character count or one font height.
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.maximumNumberOfLines = 4
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let visible = layout.glyphRange(for: container)
            let overflows = NSMaxRange(visible) < layout.numberOfGlyphs || (details?.media.count ?? 0) > 3 || !forwardStack.isHidden
            if overflows && mentionExpansionButton.isHidden { applyExpansion() }
            if !overflows {
                mentionExpansionButton.isHidden = true
                expansionAction = nil
                updateAccessibleActions()
            }
        }

        override func systemLayoutSizeFitting(_ targetSize: CGSize,
                                             withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
                                             verticalFittingPriority: UILayoutPriority) -> CGSize {
            let margins = contentView.directionalLayoutMargins
            updateExpansionVisibility(width: targetSize.width - margins.leading - margins.trailing - 56 - 12)
            return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontalFittingPriority,
                                                 verticalFittingPriority: verticalFittingPriority)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateExpansionVisibility(width: messageLabel.bounds.width)
        }

        @objc private func toggleMentionExpansion() {
            guard mentionCard != nil, !mentionExpansionButton.isHidden else { return }
            isExpanded.toggle()
            expandedLimit = MentionExpandedBody.pageSize
            if !isExpanded { details?.expandedBody = nil }
            renderBody()
            observeBody()
            applyExpansion()
            updateDetails()
            didToggle?(isExpanded)
        }

        internal final func setMask() {
            if let image = UIImage(named: AccountMasksManager.shared.mask56pt), AccountMasksManager.shared.load() != "square" {
                avatarView.mask = UIImageView(image: image)
                userImageView.mask = UIImageView(image: image.upscale(dimension: 60))
            } else {
                avatarView.mask = nil
                userImageView.mask = nil
            }
        }

        private var searchHighlight: UIView?

        func setSearchHighlight(_ enabled: Bool) {
            searchHighlight?.removeFromSuperview()
            searchHighlight = nil
            guard enabled else { return }
            let overlay = UIView(frame: contentView.bounds)
            overlay.isUserInteractionEnabled = false
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.backgroundColor = tintColor.withAlphaComponent(0.18)
            overlay.layer.cornerRadius = 10
            contentView.addSubview(overlay)
            searchHighlight = overlay
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            setSearchHighlight(false)
            stopMentionDetails()
            avatarRequestKey = nil
            appliedAvatarRequestKey = nil
            mentionAvatarLoad?.cancel()
            mentionAvatarLoad = nil
            expansionAction = nil
            copyActions = []
            titleLabel.accessibilityLabel = nil
            messageLabel.accessibilityLabel = nil
            searchQuery = ""
            mentionCard = nil
            didToggle = nil
            isExpanded = false
            measuredWidth = 0
            mentionExpansionButton.isHidden = true
            mentionExpansionButton.setTitle(nil, for: .normal)
            messageLabel.numberOfLines = 0
            titleLabel.attributedText = nil
            messageLabel.attributedText = nil
            messageLabel.isHidden = false
            dateLabel.text = nil
            avatarView.image = nil
        }

        public final func updateReadState(_ state: Bool, animated: Bool) {
            let changes = {
                self.dimmedView.alpha = state ? 0.0 : 1.0
            }

            if animated {
                UIView.animate(
                    withDuration: 0.25,
                    delay: 0.0,
                    usingSpringWithDamping: 0.8,
                    initialSpringVelocity: 0.4,
                    options: [.curveEaseInOut],
                    animations: changes,
                    completion: nil
                )
            } else {
                changes()
            }
        }

        private func setupSubviews() {
            preservesSuperviewLayoutMargins = true
            contentView.preservesSuperviewLayoutMargins = true
            directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
//            backgroundColor = .clear
//            contentView.backgroundColor = .clear

            [dimmedView, avatarContainer, textStack, userImageView, avatarView, badgeIndicator, titleStack].forEach {
                $0.translatesAutoresizingMaskIntoConstraints = false
            }

            contentView.addSubview(dimmedView)
            contentView.addSubview(avatarContainer)
            contentView.addSubview(textStack)

            avatarContainer.addSubview(userImageView)
            userImageView.addSubview(avatarView)
            avatarContainer.addSubview(badgeIndicator)

            avatarView.contentMode = .scaleAspectFill
            avatarView.backgroundColor = MDCPalette.grey.tint200
            userImageView.backgroundColor = .clear
            badgeIndicator.layer.cornerRadius = Self.badgeSize / 2
            badgeIndicator.layer.masksToBounds = true

            titleStack.addArrangedSubview(titleLabel)
            titleStack.addArrangedSubview(dateLabel)
            textStack.addArrangedSubview(titleStack)
            textStack.addArrangedSubview(messageLabel)
            moreTextButton.accessibilityIdentifier = "notifications.mention.moreText"
            moreTextButton.setTitle(L10n.text("notifications__mention__expand", fallback: "Show more"), for: .normal)
            moreTextButton.contentHorizontalAlignment = .leading
            moreTextButton.titleLabel?.font = .preferredFont(forTextStyle: .callout)
            moreTextButton.titleLabel?.adjustsFontForContentSizeCategory = true
            moreTextButton.titleLabel?.numberOfLines = 0
            moreTextButton.addTarget(self, action: #selector(showMoreText), for: .touchUpInside)
            moreTextButton.isHidden = true
            textStack.addArrangedSubview(moreTextButton)
            let moreHeight = moreTextButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            moreHeight.priority = .defaultHigh
            moreHeight.isActive = true
            loadOriginalButton.accessibilityIdentifier = "notifications.mention.loadOriginal"
            loadOriginalButton.contentHorizontalAlignment = .leading
            loadOriginalButton.titleLabel?.font = .preferredFont(forTextStyle: .callout)
            loadOriginalButton.titleLabel?.adjustsFontForContentSizeCategory = true
            loadOriginalButton.titleLabel?.numberOfLines = 0
            loadOriginalButton.addTarget(self, action: #selector(loadOriginal), for: .touchUpInside)
            resetOriginalRequest()
            textStack.addArrangedSubview(loadOriginalButton)
            let loadHeight = loadOriginalButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            loadHeight.priority = .defaultHigh
            loadHeight.isActive = true
            mediaStrip.isHidden = true
            textStack.addArrangedSubview(mediaStrip)
            links.isHidden = true
            textStack.addArrangedSubview(links)
            forwardStack.isHidden = true
            textStack.addArrangedSubview(forwardStack)
            for label in [titleLabel, messageLabel, dateLabel] {
                label.adjustsFontForContentSizeCategory = true
            }
            dateLabel.font = .preferredFont(forTextStyle: .caption1)
            mentionExpansionButton.accessibilityIdentifier = "notifications.mention.expand"
            mentionExpansionButton.contentHorizontalAlignment = .leading
            mentionExpansionButton.titleLabel?.font = .preferredFont(forTextStyle: .callout)
            mentionExpansionButton.titleLabel?.adjustsFontForContentSizeCategory = true
            mentionExpansionButton.titleLabel?.numberOfLines = 0
            mentionExpansionButton.addTarget(self, action: #selector(toggleMentionExpansion), for: .touchUpInside)
            mentionExpansionButton.isHidden = true
            textStack.addArrangedSubview(mentionExpansionButton)
            let tapHeight = mentionExpansionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
            tapHeight.priority = .defaultHigh
            tapHeight.isActive = true

            separatorInset = UIEdgeInsets(top: 0, bottom: 0, left: 92, right: 16)

            NSLayoutConstraint.activate([
                dimmedView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 0),
                dimmedView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: 0),
                dimmedView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                dimmedView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

                avatarContainer.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
                avatarContainer.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
                avatarContainer.widthAnchor.constraint(equalToConstant: 56),
                avatarContainer.heightAnchor.constraint(equalToConstant: 56),
                avatarContainer.bottomAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.bottomAnchor),

                userImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
                userImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
                userImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
                userImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),

                avatarView.leadingAnchor.constraint(equalTo: userImageView.leadingAnchor),
                avatarView.trailingAnchor.constraint(equalTo: userImageView.trailingAnchor),
                avatarView.topAnchor.constraint(equalTo: userImageView.topAnchor),
                avatarView.bottomAnchor.constraint(equalTo: userImageView.bottomAnchor),

                badgeIndicator.widthAnchor.constraint(equalToConstant: Self.badgeSize),
                badgeIndicator.heightAnchor.constraint(equalToConstant: Self.badgeSize),
                badgeIndicator.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: -1),
                badgeIndicator.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor, constant: -1),

                textStack.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 12),
                textStack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
                textStack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
                textStack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
            ])

            setMask()
        }

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            setupSubviews()
        }

        required init?(coder aDecoder: NSCoder) {
            super.init(coder: aDecoder)
            setupSubviews()
        }

        override func awakeFromNib() {
            super.awakeFromNib()
            setupSubviews()
        }
    }
}
