import UIKit
import RealmSwift
import Kingfisher

/// A first-level preview excluded from persistent storage, search and copy.
struct MentionForwardBlock {
    let owner: String
    let author: String
    let avatar: URL?
    let body: String
    let runs: [MentionNotificationPreview.Run]
    let tints: [Int: MentionCardTint]
    let nestedCount: Int
    let markup: MentionMarkup
    let attachments: [MentionAttachment]
    private(set) var attribution: MentionForwardAttribution
    private(set) var remaining = 0

    func resolved(in realm: Realm) -> Self {
        var block = self
        block.attribution = attribution.resolved(in: realm)
        return block
    }

    static func blocks(in message: MessageStorageItem, fromCopy: Bool = false, total: Int? = nil) -> [Self] {
        guard !MentionNotificationPreview.unavailable(message) else { return [] }
        let limits = ChatForwardSnapshotLimits(maxDepth: 0, maxNodes: 1, maxBytes: 32 * 1024)
        var blocks: [Self] = message.inlineForwards.prefix(16).compactMap { forward -> Self? in
            guard forward.owner == message.owner,
                  !forward.references.contains(where: {
                      $0.isLocallyHiddenByReport || (!$0.owner.isEmpty && $0.owner != message.owner)
                  }) else { return nil }
            let snapshot = ChatMessageForwardSnapshot(forward, limits: limits)
            guard !snapshot.isTruncated || snapshot.truncationReason == "depth limit" else { return nil }

            // The address book cannot reveal the person behind a group alias.
            let member = forward.references.first(where: { $0.kind == .groupchat })?.metadata
            let name: String?
            let avatar: URL?
            if let member {
                let nickname = member["nickname"] as? String
                name = nickname
                avatar = ForwardCardSnapshot.hostedAvatarURL(member["avatar_uri"] as? String)
            } else if forward.forwardJid.isEmpty || snapshot.forwardCard?.kind == .group {
                name = nil
                avatar = nil
            } else {
                name = snapshot.authorName
                avatar = snapshot.forwardCard?.avatarURL
            }
            let refs = forward.references.toArray()
            let safeBody = ChatSpoilers.preview(forward.body, references: refs)
            let block = Self(owner: message.owner,
                author: MentionForwardAttribution.displayName(name)
                    ?? L10n.text("notifications__mention__unknown_author", fallback: "Unknown author"),
                avatar: avatar, body: safeBody,
                runs: refs.compactMap { ref in
                    guard [.markup, .mention, .quote].contains(ref.kind) else { return nil }
                    return MentionNotificationPreview.Run(.init(storageReference: ref, mentionColor: nil),
                                                          length: safeBody.utf16.count)
                },
                tints: MentionCardTint.resolve(refs, owner: forward.owner,
                    group: forward.attribution.sourceGroupJID, in: message.realm),
                nestedCount: forward.subforwards.count,
                markup: MentionMarkup(body: safeBody, references: refs, owner: message.owner),
                attachments: MentionAttachment.items(refs, owner: message.owner, message: forward.primary, fromCopy: fromCopy),
                attribution: MentionForwardAttribution(snapshot, member: member))
            return message.realm.map { block.resolved(in: $0) } ?? block
        }
        if !blocks.isEmpty {
            blocks[blocks.count - 1].remaining = max(0, (total ?? message.inlineForwards.count) - 16)
        }
        return blocks
    }
}

final class MentionForwardStack: UIStackView {
    private var avatars = [AvatarHTTPImageLoad]()
    private var strips = [MentionAttachmentStack]()
    private var links = [MentionLinkStack]()
    var resize: (() -> Void)?

    func show(_ blocks: [MentionForwardBlock], expanded: Bool, searchQuery: String = "",
              valid: @escaping () -> Bool) {
        avatars.forEach { $0.cancel() }
        avatars.removeAll()
        strips.forEach { $0.reset() }
        strips.removeAll()
        links.forEach { $0.reset() }
        links.removeAll()
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        isHidden = blocks.isEmpty
        axis = .vertical
        spacing = 8
        isUserInteractionEnabled = false
        guard !blocks.isEmpty else { return }
        let calendar = Calendar.autoupdatingCurrent
        let today = L10n.formatters.dateFormatter(timeStyle: .short)
        let older = L10n.formatters.dateFormatter(dateStyle: .short, timeStyle: .short)
        today.timeZone = calendar.timeZone
        older.timeZone = calendar.timeZone
        let visible = blocks.prefix(expanded ? blocks.count : 1)
        var previous: MentionForwardBlock?
        for block in visible {
            let mask = block.attribution.privacy != .publicGroup
            let group = UIStackView()
            group.axis = .vertical
            group.alignment = .fill
            group.spacing = 4
            group.isLayoutMarginsRelativeArrangement = true
            group.directionalLayoutMargins = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
            group.backgroundColor = .tertiarySystemFill
            group.layer.cornerRadius = 8
            if let previous, block.author == previous.author,
               block.attribution.sharesHeader(with: previous.attribution, calendar: calendar) {
                group.directionalLayoutMargins.top = 4
            } else {
                group.addArrangedSubview(header(for: block, query: searchQuery, valid: valid))
            }
            previous = block
            if !block.body.isEmpty {
                let text = MessageLabel(frame: .zero)
                text.usesInteractiveCodeBlocks = false
                text.isUserInteractionEnabled = false
                text.adjustsFontForContentSizeCategory = true
                text.attributedText = MentionNotificationCard(group: nil, participantID: nil, avatar: nil,
                    title: "", body: block.body, runs: block.runs).displayBody(
                        for: traitCollection, tints: block.tints, markup: block.markup)
                text.numberOfLines = expanded ? 0 : 4
                NotificationSearchMatch.apply(to: text, query: searchQuery, maskAddresses: mask)
                group.addArrangedSubview(text)
            }
            if !block.attachments.isEmpty {
                let strip = MentionAttachmentStack()
                strip.show(block.attachments, owner: block.owner, message: UUID().uuidString,
                           expanded: expanded, searchQuery: searchQuery, valid: valid)
                strips.append(strip)
                group.addArrangedSubview(strip)
            }
            let previews = block.markup.cards(through: block.body.utf16.count)
            if !previews.isEmpty {
                let stack = MentionLinkStack()
                stack.show(previews, owner: block.owner, expanded: expanded, maskAddresses: mask,
                           searchQuery: searchQuery, valid: valid, resize: resize)
                links.append(stack)
                group.addArrangedSubview(stack)
            }
            if block.nestedCount > 0 {
                let text = forwardedCount(block.nestedCount)
                group.addArrangedSubview(label(text, style: .caption1, color: .secondaryLabel, query: searchQuery))
            }
            if let date = block.attribution.date {
                let formatter = calendar.isDateInToday(date) ? today : older
                let time = label(formatter.string(from: date), style: .caption2, color: .secondaryLabel, query: searchQuery)
                time.accessibilityIdentifier = "notifications.mention.forward.time"
                group.addArrangedSubview(time)
            }
            addArrangedSubview(group)
        }
        let remaining = blocks.count - visible.count + (blocks.last?.remaining ?? 0)
        if remaining > 0 {
            let count = L10n.formatters.numberFormatter(style: .decimal).string(from: NSNumber(value: remaining))
            let more = label("+" + (count ?? String(remaining)), style: .caption1, color: .secondaryLabel, query: searchQuery)
            more.accessibilityLabel = forwardedCount(remaining)
            addArrangedSubview(more)
        }
    }

    private func forwardedCount(_ count: Int) -> String {
        count == 1
            ? L10n.text("chat_message_forwarded_message", fallback: "Forwarded message")
            : L10n.format("chat_message_some_forwarded_messages", fallback: "%@ forwarded messages",
                          arguments: [String(count)])
    }

    private func header(for block: MentionForwardBlock, query: String, valid: @escaping () -> Bool) -> UIView {
        let author = label(block.author, style: .footnote, color: .label, query: query)
        let avatar = UIImageView()
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = 12
        avatar.image = UIImageView.getDefaultAvatar(for: block.author, owner: block.owner, size: 24)
        if let url = block.avatar {
            avatars.append(AvatarHTTPImageLoad(url: url,
                cacheKey: "mention-forward:" + block.owner + "|" + url.absoluteString, owner: block.owner,
                options: [.processor(DownsamplingImageProcessor(size: CGSize(width: 24, height: 24))),
                          .scaleFactor(UIScreen.main.scale), .onlyLoadFirstFrame, .cacheMemoryOnly]
            ) { [weak avatar] image in
                if let image, valid() { avatar?.image = image }
            })
        }
        NSLayoutConstraint.activate([avatar.widthAnchor.constraint(equalToConstant: 24),
                                     avatar.heightAnchor.constraint(equalToConstant: 24)])
        let identity = UIStackView(arrangedSubviews: [author])
        identity.axis = .vertical
        identity.spacing = 2
        if let source = block.attribution.sourceTitle {
            let title = label(source, style: .caption1, color: .secondaryLabel, query: query)
            title.accessibilityIdentifier = "notifications.mention.forward.source"
            identity.addArrangedSubview(title)
        }
        let header = UIStackView(arrangedSubviews: [avatar, identity])
        header.spacing = 6
        header.alignment = .center
        return header
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor, query: String) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.text = text
        label.textColor = color
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        NotificationSearchMatch.apply(to: label, query: query, maskAddresses: true)
        return label
    }
}
