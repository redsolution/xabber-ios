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
    let media: [MentionCardMedia]

    static func blocks(in message: MessageStorageItem) -> [Self] {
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
            let kinds = refs.compactMap { ref in
                LastChatAttachmentPreviewFormatter.kind(referenceKindRaw: ref.kind.rawValue,
                    mimeType: ref.mimeType, mediaType: ref.metadata?["media-type"] as? String)
            }
            let body = [safeBody, LastChatAttachmentPreviewFormatter.text(for: kinds)]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            return Self(owner: message.owner,
                author: MentionNotificationPreview.safeFallback(name)
                    ?? L10n.text("notifications__mention__unknown_author", fallback: "Unknown author"),
                avatar: avatar, body: body,
                runs: refs.compactMap { ref in
                    guard [.markup, .mention, .quote].contains(ref.kind) else { return nil }
                    return MentionNotificationPreview.Run(.init(storageReference: ref, mentionColor: nil),
                                                          length: safeBody.utf16.count)
                },
                tints: MentionCardTint.resolve(refs, owner: forward.owner,
                    group: forward.attribution.sourceGroupJID, in: message.realm),
                nestedCount: forward.subforwards.count,
                media: MentionCardMedia.items(refs, owner: message.owner, message: forward.primary))
        }
    }
}

final class MentionForwardStack: UIStackView {
    private var avatars = [AvatarHTTPImageLoad]()
    private var strips = [MentionMediaStrip]()

    func show(_ blocks: [MentionForwardBlock], expanded: Bool, valid: @escaping () -> Bool) {
        avatars.forEach { $0.cancel() }
        avatars.removeAll()
        strips.forEach { $0.show([], expanded: false) }
        strips.removeAll()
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
                let text = label(block.body, style: .subheadline, color: .secondaryLabel)
                text.attributedText = MentionNotificationCard(group: nil, participantID: nil, avatar: nil,
                    title: "", body: block.body, runs: block.runs).displayBody(for: traitCollection, tints: block.tints)
                text.numberOfLines = expanded ? 0 : 4
                group.addArrangedSubview(text)
            }
            if !block.media.isEmpty {
                let strip = MentionMediaStrip()
                strip.show(block.media, expanded: expanded, valid: valid)
                strips.append(strip)
                group.addArrangedSubview(strip)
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
