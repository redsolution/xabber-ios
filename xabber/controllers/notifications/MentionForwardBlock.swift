import UIKit
import Kingfisher

/// An ephemeral first-level preview, excluded from XEN, search and copy.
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

    static func blocks(in message: MessageStorageItem, fromCopy: Bool = false) -> [Self] {
        guard !MentionNotificationPreview.unavailable(message) else { return [] }
        let limits = ChatForwardSnapshotLimits(maxDepth: 0, maxNodes: 1, maxBytes: 32 * 1024)
        return message.inlineForwards.prefix(16).compactMap { forward in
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
                name = nickname?.contains("@") == true ? nil : nickname
                avatar = ForwardCardSnapshot.hostedAvatarURL(member["avatar_uri"] as? String)
            } else if forward.forwardJid.isEmpty {
                name = nil
                avatar = nil
            } else {
                name = snapshot.authorName.contains("@") ? nil : snapshot.authorName
                avatar = snapshot.forwardCard?.avatarURL
            }
            let refs = forward.references.toArray()
            let safeBody = ChatSpoilers.preview(forward.body, references: refs)
            return Self(owner: message.owner,
                author: MentionNotificationPreview.safeFallback(name)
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
                attachments: MentionAttachment.items(refs, owner: message.owner, message: forward.primary, fromCopy: fromCopy))
        }
    }
}

final class MentionForwardStack: UIStackView {
    private var avatars = [AvatarHTTPImageLoad]()
    private var strips = [MentionAttachmentStack]()
    private var links = [MentionLinkStack]()
    var resize: (() -> Void)?

    func show(_ blocks: [MentionForwardBlock], expanded: Bool, valid: @escaping () -> Bool) {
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
        for block in blocks.prefix(expanded ? blocks.count : 1) {
            let group = UIStackView()
            group.axis = .vertical
            group.alignment = .fill
            group.spacing = 4
            group.isLayoutMarginsRelativeArrangement = true
            group.directionalLayoutMargins = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
            group.backgroundColor = .tertiarySystemFill
            group.layer.cornerRadius = 8
            let author = label(block.author, style: .footnote, color: .label)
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
            let header = UIStackView(arrangedSubviews: [avatar, author])
            header.spacing = 6
            header.alignment = .center
            group.addArrangedSubview(header)
            if !block.body.isEmpty {
                let text = MessageLabel(frame: .zero)
                text.usesInteractiveCodeBlocks = false
                text.isUserInteractionEnabled = false
                text.adjustsFontForContentSizeCategory = true
                text.attributedText = MentionNotificationCard(group: nil, participantID: nil, avatar: nil,
                    title: "", body: block.body, runs: block.runs).displayBody(
                        for: traitCollection, tints: block.tints, markup: block.markup)
                text.numberOfLines = expanded ? 0 : 4
                group.addArrangedSubview(text)
            }
            if !block.attachments.isEmpty {
                let strip = MentionAttachmentStack()
                strip.show(block.attachments, owner: block.owner, message: UUID().uuidString,
                           expanded: expanded, valid: valid)
                strips.append(strip)
                group.addArrangedSubview(strip)
            }
            let previews = block.markup.cards(through: block.body.utf16.count)
            if !previews.isEmpty {
                let stack = MentionLinkStack()
                stack.show(previews, owner: block.owner, expanded: expanded, maskAddresses: true,
                           valid: valid, resize: resize)
                links.append(stack)
                group.addArrangedSubview(stack)
            }
            if block.nestedCount > 0 {
                let text = block.nestedCount == 1
                    ? L10n.text("chat_message_forwarded_message", fallback: "Forwarded message")
                    : "%@ forwarded messages".localizeString(id: "chat_message_some_forwarded_messages",
                                                             arguments: [String(block.nestedCount)])
                group.addArrangedSubview(label(text, style: .caption1, color: .secondaryLabel))
            }
            addArrangedSubview(group)
        }
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.text = text
        label.textColor = color
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        return label
    }
}
