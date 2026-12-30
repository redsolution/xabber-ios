//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//

import Foundation
import UIKit

/// The bubble body excludes the space reserved for its tail, even for the
/// no-tail style. Incoming bubbles mirror this space to the leading edge.
enum ChatMessageBubbleGeometry {
    static let avatarSize = CGSize(square: NativeGlassBarStyle.buttonSize)
    static let avatarInset = NativeGlassBarStyle.horizontalInset
    static let tailPadding: CGFloat = 8

    static func bodyFrame(in frame: CGRect, side: MessageSide) -> CGRect {
        let inset = min(tailPadding, max(0, frame.width))
        return CGRect(x: frame.minX + (side == .left ? inset : 0), y: frame.minY,
                      width: max(0, frame.width - inset), height: frame.height)
    }
}

enum ChatMessageLayoutCalculator {
    private static let messageContainerMargin = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
    private static let messageContainerPadding = UIEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)

    static func mediaMaxWidth(itemWidth: CGFloat, reservesAvatarSpace: Bool) -> CGFloat {
        let inset = reservesAvatarSpace
            ? ChatMessageBubbleGeometry.avatarInset + ChatMessageBubbleGeometry.avatarSize.width + 28
            : 64
        return max(1, min(420, itemWidth - messageContainerMargin.horizontal - messageContainerPadding.horizontal - inset))
    }

    static func measure(
        _ message: ChatViewController.Datasource,
        _ context: ChatMessageLayoutContext
    ) -> ChatMessageLayout {
        measure(message as MessageType, context: context)
    }

    static func measure(
        _ message: MessageType,
        context: ChatMessageLayoutContext
    ) -> ChatMessageLayout {
        switch message.kind {
        case .attributedText, .emoji:
            return Worker(context: context, reservesAvatarSpace: message.reservesAvatarSpace).commonLayout(for: message)
        case .system, .date, .unread, .call:
            return Worker(context: context, reservesAvatarSpace: message.reservesAvatarSpace).systemLayout(for: message)
        case .initial:
            return Worker(context: context, reservesAvatarSpace: message.reservesAvatarSpace).initialLayout(for: message)
        case .sticker:
            return Worker(context: context, reservesAvatarSpace: message.reservesAvatarSpace).stickerLayout(for: message)
        }
    }

    private struct Worker {
        private let context: ChatMessageLayoutContext
        private let messageLabelInsets = UIEdgeInsets(top: 0, left: 6, bottom: 2, right: 6)
        private let timeMarkerInsets = UIEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        private let availableWidth: CGFloat
        private let inlineContainerSizePadding = UIEdgeInsets(top: 2, left: 2, bottom: 0, right: 2)

        init(context: ChatMessageLayoutContext, reservesAvatarSpace: Bool) {
            availableWidth = ChatMessageLayoutCalculator.mediaMaxWidth(
                itemWidth: context.normalizedWidth, reservesAvatarSpace: reservesAvatarSpace
            )
            self.context = context
        }

        func commonLayout(for message: MessageType) -> ChatMessageLayout {
            let maxWidth = messageContainerMaxWidth()
            let timeMarkerSize = labelSize(
                for: message.timeMarkerText,
                maxWidth: maxWidth
            ).margin(width: message.indicator == .none ? 10 : 24, height: 2)
            // Keep the text insets inside the same width as the media block.
            let hasCaption = message.hasMediaCaption
            let textWidth = hasCaption ? max(1, maxWidth - messageLabelInsets.horizontal) : maxWidth
            let authorSize = labelSize(
                for: message.attributedAuthor,
                maxWidth: textWidth
            ).margin(width: messageLabelInsets.horizontal, height: messageLabelInsets.vertical)
            let labelSize = inlineLabelSize(for: message, maxWidth: textWidth)
            let cards = message.linkPreviews.map {
                ChatLinkPreviewLayout($0, width: textWidth, category: UIContentSizeCategory(rawValue: context.contentSizeCategory))
            }
            let cardsSize = CGSize(width: cards.isEmpty ? 0 : textWidth + messageLabelInsets.horizontal,
                                   height: cards.reduce(0) { $0 + $1.height + ChatLinkPreviewLayout.spacing })
            let maxFilesWidth = max(labelSize.width, CommonMessageSizeCalculator.inlineFileViewWidth)
            let maxContactsWidth = max(labelSize.width, CommonMessageSizeCalculator.inlineContactViewWidth)
            let maxAudioWidth = max(labelSize.width, 320)
            let audioSize = inlineAudioSize(
                count: message.audios.count,
                maxWidth: maxAudioWidth
            )
            let contactsSize = inlineFixedRowsSize(
                count: message.contacts.count,
                rowHeight: CommonMessageSizeCalculator.inlineFileViewHeight,
                maxWidth: maxContactsWidth,
                addsTrailingPadding: true
            )
            let filesSize = inlineFixedRowsSize(
                count: message.files.count,
                rowHeight: CommonMessageSizeCalculator.inlineFileViewHeight,
                maxWidth: maxFilesWidth,
                addsTrailingPadding: true
            )
            let media = mediaLayout(images: message.images, videos: message.videos, width: maxWidth - 4,
                                    hasCaption: hasCaption)
            let mediaSize = media.size.margin(width: 4, height: 4)
            let locationsSize = ChatLocationAttachmentLayoutPolicy.inlineSize(
                for: message.locations,
                max: CGSize(width: maxWidth, height: maxWidth)
            )
            let warningSize = warningLabelSize(
                text: message.messageWarningText,
                maxWidth: maxWidth
            )
            let keyboardRows = message.botKeyboardPreviewRows.filter { !$0.isEmpty }
            let forwards = attachmentLayouts(message.forwards, insideCaptionedMedia: hasCaption)
            let isImageMessage = message.images.isNotEmpty ||
                message.videos.isNotEmpty || message.locations.isNotEmpty
            let timeMarkerWithBackplate = isImageMessage &&
                message.files.isEmpty && message.contacts.isEmpty && message.audios.isEmpty &&
                messageText(message).isEmpty

            var paddedLabelSize: CGSize = .zero
            if labelSize != .zero {
                paddedLabelSize = CGSize(
                    width: labelSize.width + messageLabelInsets.horizontal,
                    height: labelSize.height + messageLabelInsets.vertical
                )
            }

            let totalSizes = [
                authorSize,
                mediaSize,
                locationsSize,
                contactsSize,
                filesSize,
                audioSize,
                paddedLabelSize,
                cardsSize,
                warningSize
            ] + forwards.map {
                $0.messageContainer.margin(width: 0, height: inlineContainerSizePadding.vertical)
            }
            var container = CGSize(
                width: totalSizes.map(\.width).max() ?? maxWidth,
                height: totalSizes.map(\.height).reduce(0, +) +
                    messageContainerPadding.vertical + messageContainerMargin.vertical
            )

            if warningSize != .zero || !cards.isEmpty {
                container.height += timeMarkerSize.height + (cards.isEmpty ? 0 : 4)
            } else if container.height < (message.withAuthor ? 58 : 38) {
                if container.width + timeMarkerSize.width >= maxWidth {
                    container.height += 20
                } else {
                    container.width += timeMarkerSize.width
                }
            } else if case .attributedText(let text) = message.kind {
                let lastLineSize = lastLineLabelSize(for: text, size: paddedLabelSize)
                if container.width - lastLineSize.width < timeMarkerSize.width {
                    container.height += timeMarkerSize.height
                }
                if text.string.isEmpty, forwards.isNotEmpty {
                    container.height += 16
                }
            }

            container.width += messageContainerPadding.horizontal + CommonMessageSizeCalculator.tailWidth
            let keyboardFont: UIFont?
            if keyboardRows.isEmpty {
                keyboardFont = nil
            } else {
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(rawValue: context.contentSizeCategory))
                let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
                keyboardFont = font
                let maximumBodyWidth = max(1, maxWidth + messageContainerPadding.horizontal +
                                           CommonMessageSizeCalculator.tailWidth - ChatMessageBubbleGeometry.tailPadding)
                let keyboardWidth = inlineKeyboardPreferredWidth(rows: keyboardRows, font: font,
                                                                 maximumWidth: maximumBodyWidth)
                container.width = max(container.width, keyboardWidth + ChatMessageBubbleGeometry.tailPadding)
            }
            container.width = max(
                container.width,
                timeMarkerSize.width + CommonMessageSizeCalculator.tailWidth +
                    timeMarkerInsets.right + messageContainerPadding.right +
                    messageContainerMargin.right + (timeMarkerWithBackplate ? 3 : 0)
            )
            container.height = max(
                container.height,
                timeMarkerSize.height + timeMarkerInsets.bottom +
                    messageContainerPadding.bottom + messageContainerMargin.bottom +
                    (timeMarkerWithBackplate ? 7 : 2)
            )
            // Apply body padding after deciding whether the time fits on the same line.
            var bodyInsets = messageLabelInsets
            if labelSize != .zero {
                bodyInsets.top += 2
                bodyInsets.bottom += 2
                container.height += bodyInsets.vertical - messageLabelInsets.vertical
            }
            let keyboardSize: CGSize
            if let font = keyboardFont {
                let keyboardWidth = max(0, container.width - ChatMessageBubbleGeometry.tailPadding)
                let labels = keyboardRows.flatMap { $0 }
                let keyboardLayout = BotKeyboardGridGeometry.layout(
                    rowCounts: keyboardRows.map(\.count), width: keyboardWidth, rightToLeft: false
                ) { index, width in
                    BotKeyboardGridGeometry.buttonHeight(label: labels[index], width: width, font: font)
                }
                keyboardSize = CGSize(width: keyboardWidth, height: keyboardLayout.height)
            } else {
                keyboardSize = .zero
            }
            let forwardsContainer = message.forwards.isEmpty
                ? .zero
                : CGSize(
                    width: max(forwards.map { $0.messageContainer.width }.max() ?? maxWidth, 64),
                    height: forwards.map {
                        $0.messageContainer.height + inlineContainerSizePadding.vertical
                    }.reduce(0, +)
                )
            var layout = ChatMessageLayout.empty(
                cellSize: CGSize(width: context.normalizedWidth,
                                 height: container.height + (keyboardSize.height > 0 ? keyboardSize.height + 4 : 0))
            )
            layout.messagePrimary = message.primary
            layout.messageContainerSize = container
            layout.messageContainerMargin = messageContainerMargin
            layout.messageContainerPadding = messageContainerPadding
            layout.messageLabelInsets = bodyInsets
            layout.forwardsContainerViewSize = forwardsContainer
            layout.forwardsInlineViewSize = forwards
            layout.audioInlineViewSize = audioSize
            layout.mediaGrid = media
            // The existing vertical stack must reserve the shared block exactly once.
            if message.images.isEmpty {
                layout.videosInlineViewSize = mediaSize
            } else {
                layout.imagesInlineViewSize = mediaSize
            }
            layout.locationsInlineViewSize = locationsSize
            layout.contactsInlineViewSize = contactsSize
            layout.filesInlineViewSize = filesSize
            layout.linkPreviewLayouts = cards
            // Premeasure both variants so a failed image never measures text during scrolling.
            for (index, card) in message.linkPreviews.enumerated() where card.image != nil {
                layout.linkPreviewFallbacks[index] = ChatLinkPreviewLayout(
                    card, width: textWidth, category: UIContentSizeCategory(rawValue: context.contentSizeCategory),
                    showImage: false
                )
            }
            layout.textInlineViewSize = labelSize
            layout.warningInlineViewSize = warningSize
            layout.botKeyboardInlineViewSize = keyboardSize
            layout.authorInlineSize = authorSize
            layout.side = message.isOutgoing ? .right : .left
            layout.tail = message.tailed ? context.messageStyle : "no_tail"
            layout.cornerRadius = context.cornerRadius
            layout.tailWidth = CommonMessageSizeCalculator.tailWidth
            layout.timeMarkerSize = timeMarkerSize
            layout.timeMarkerIndicator = message.indicator
            layout.timeMarkerRadius = 7
            layout.timeMarkerInsets = timeMarkerInsets
            layout.inlineContainerSizePadding = inlineContainerSizePadding
            layout.avatarPosition = context.avatarMode == "top"
                ? AvatarPosition(horizontal: .cellLeading, vertical: .messageTop)
                : AvatarPosition(horizontal: .cellLeading, vertical: .cellBottom)
            layout.isImageMessage = isImageMessage
            layout.timeMarkerWithBackplate = timeMarkerWithBackplate
            layout.reserveAvatarSpaceIfNeeded(for: message)
            return layout
        }

        func systemLayout(for message: MessageType) -> ChatMessageLayout {
            let attributedText: NSAttributedString
            switch message.kind {
            case .call(let call):
                let text: String
                if call.incoming {
                    text = call.missed
                        ? L10n.text("chat_message_missed_call", fallback: "Missed call")
                        : L10n.text("chat_message_incoming", fallback: "Incoming call")
                } else {
                    text = L10n.text("chat_message_outgoing", fallback: "Outgoing call")
                }
                attributedText = NSAttributedString(
                    string: text,
                    attributes: [
                        .font: UIFont.preferredFont(forTextStyle: .caption1),
                        .foregroundColor: UIColor.white
                    ]
                )
            case .system(let text), .date(let text), .unread(let text):
                attributedText = text
            default:
                attributedText = NSAttributedString()
            }
            let insets = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
            var textSize = labelSize(for: attributedText, maxWidth: messageContainerMaxWidth())
            textSize.width = max(112, textSize.width + insets.horizontal)
            textSize.height += insets.vertical
            var layout = ChatMessageLayout.empty(
                cellSize: CGSize(width: context.normalizedWidth, height: textSize.height)
            )
            layout.messagePrimary = message.primary
            layout.messageContainerSize = CGSize(width: context.normalizedWidth, height: textSize.height)
            layout.messageLabelInsets = insets
            layout.textInlineViewSize = textSize
            if message.callRecording != nil {
                layout.messageContainerSize.height += 50
                layout.cellSize.height += 50
            }
            if case .system = message.kind {
                let warningSize = warningLabelSize(text: message.messageWarningText,
                    maxWidth: messageContainerMaxWidth())
                layout.warningInlineViewSize = warningSize
                layout.messageContainerSize.height += warningSize.height
                layout.cellSize.height += warningSize.height
            }
            return layout
        }

        func initialLayout(for message: MessageType) -> ChatMessageLayout {
            let description: NSAttributedString
            if case .initial(let value) = message.kind {
                description = value
            } else {
                description = NSAttributedString()
            }
            let maxWidth = messageContainerMaxWidth()
            let size = CGSize(
                width: maxWidth,
                height: 104 + labelSize(for: description, maxWidth: maxWidth).height
            )
            var layout = ChatMessageLayout.empty(
                cellSize: CGSize(width: context.normalizedWidth, height: size.height)
            )
            layout.messagePrimary = message.primary
            layout.messageContainerSize = size
            layout.messageLabelInsets = UIEdgeInsets(top: 10, left: 24, bottom: 10, right: 24)
            return layout
        }

        func stickerLayout(for message: MessageType) -> ChatMessageLayout {
            let sourceSize: CGSize
            if case .sticker(let attachment) = message.kind {
                sourceSize = attachment.size
            } else {
                sourceSize = CGSize(square: ChatStickerLayoutPolicy.maximumSide)
            }
            let maxWidth = messageContainerMaxWidth()
            let renderedSize = ChatStickerLayoutPolicy.renderedSize(
                sourceSize: sourceSize,
                availableWidth: maxWidth
            )
            let margin = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
            let hasTimeMarker = message.timeMarkerText.length > 0 || message.indicator != .none
            let markerInset: CGFloat = hasTimeMarker ? 3 : 0
            let timeMarkerInsets = UIEdgeInsets(top: markerInset, left: markerInset, bottom: markerInset, right: markerInset)
            let timeMarkerSize: CGSize
            if hasTimeMarker {
                let horizontalPadding: CGFloat = message.indicator == .none ? 10 : 24
                let markerMaxWidth = max(1, maxWidth - timeMarkerInsets.horizontal)
                let label = labelSize(for: TimeMarkerView.backplateText(message.timeMarkerText),
                                      maxWidth: max(1, markerMaxWidth - horizontalPadding))
                timeMarkerSize = CGSize(width: min(markerMaxWidth, label.width + horizontalPadding),
                                        height: max(16, label.height + 2))
            } else {
                timeMarkerSize = .zero
            }
            let warningSize = warningLabelSize(text: message.messageWarningText, maxWidth: maxWidth)
            let stickerSize = ChatStickerLayoutPolicy.overlayArea(
                imageSize: renderedSize, markerSize: timeMarkerSize, insets: timeMarkerInsets
            )
            let containerSize = CGSize(
                width: max(stickerSize.width, warningSize.width),
                height: stickerSize.height + warningSize.height
            )
            var layout = ChatMessageLayout.empty(
                cellSize: CGSize(
                    width: context.normalizedWidth,
                    height: containerSize.height + margin.vertical
                )
            )
            layout.messagePrimary = message.primary
            layout.imagesInlineViewSize = renderedSize
            layout.warningInlineViewSize = warningSize
            layout.messageContainerSize = containerSize
            layout.messageContainerMargin = margin
            layout.messageContainerPadding = .zero
            layout.messageLabelInsets = .zero
            layout.side = message.isOutgoing ? .right : .left
            layout.tail = message.tailed ? context.messageStyle : "no_tail"
            layout.cornerRadius = context.cornerRadius
            layout.isImageMessage = true
            layout.timeMarkerSize = timeMarkerSize
            layout.timeMarkerIndicator = message.indicator
            layout.timeMarkerInsets = timeMarkerInsets
            layout.timeMarkerWithBackplate = hasTimeMarker
            layout.reserveAvatarSpaceIfNeeded(for: message)
            return layout
        }

        private func attachmentLayouts(
            _ attachments: [MessageAttachment], insideCaptionedMedia: Bool
        ) -> [MessageAttachmentSizes] {
            let quotedWidth = messageContainerMaxWidth(inlineLevel: 1)
            return attachments.map { attachment in
                let hasCaption = (!attachment.images.isEmpty || !attachment.videos.isEmpty)
                    && (attachment.textMessage?.length ?? 0) > 0
                // The quote adds 12 points outside its contents, including 8 for indentation.
                let maxWidth = insideCaptionedMedia || hasCaption ? max(1, quotedWidth - 4) : quotedWidth
                let textWidth = hasCaption ? max(1, maxWidth - 4) : maxWidth
                let timeMarker = labelSize(
                    for: attachment.timeMarker,
                    maxWidth: maxWidth
                ).margin(width: 8, height: 2)
                let author = labelSize(
                    for: attachment.attributedAuthor,
                    maxWidth: textWidth
                ).margin(width: 4, height: 2)
                let text = labelSize(
                    for: attachment.textMessage,
                    maxWidth: textWidth
                ).margin(width: 4, height: 0)
                let media = mediaLayout(images: attachment.images, videos: attachment.videos, width: maxWidth,
                                        hasCaption: hasCaption)
                let mediaSize = media.size.margin(width: 0, height: CommonMessageSizeCalculator.attachmentPadding.vertical)
                let locations = ChatLocationAttachmentLayoutPolicy.inlineSize(
                    for: attachment.locations,
                    max: CGSize(width: maxWidth, height: maxWidth)
                ).margin(width: 0, height: CommonMessageSizeCalculator.attachmentPadding.vertical)
                let contacts = inlineFixedRowsSize(
                    count: attachment.contacts.count,
                    rowHeight: CommonMessageSizeCalculator.inlineFileViewHeight,
                    maxWidth: CommonMessageSizeCalculator.inlineContactViewWidth,
                    addsTrailingPadding: true
                ).margin(width: 0, height: CommonMessageSizeCalculator.attachmentPadding.vertical)
                let files = inlineFixedRowsSize(
                    count: attachment.files.count,
                    rowHeight: CommonMessageSizeCalculator.inlineFileViewHeight,
                    maxWidth: CommonMessageSizeCalculator.inlineFileViewWidth,
                    addsTrailingPadding: true
                ).margin(width: 0, height: CommonMessageSizeCalculator.attachmentPadding.vertical)
                let audios = inlineAudioSize(
                    count: attachment.audios.count,
                    maxWidth: min(320, maxWidth)
                ).margin(width: 0, height: CommonMessageSizeCalculator.attachmentPadding.vertical)
                let paddedText = text == .zero ? .zero : text
                let components = [author, paddedText, mediaSize, locations, contacts, files, audios]
                var container = CGSize(
                    width: components.map(\.width).max() ?? maxWidth,
                    height: components.map(\.height).reduce(0, +)
                )
                if container.height < 60 {
                    if container.width + timeMarker.width >= maxWidth {
                        container.height += timeMarker.height
                    } else {
                        container.width += timeMarker.width
                    }
                } else if text.height > 0 {
                    let lastLine = lastLineLabelSize(for: attachment.textMessage, size: paddedText)
                    if container.width - lastLine.width < timeMarker.width {
                        container.height += timeMarker.height
                    }
                } else if audios.height == 0 && contacts.height == 0 && files.height == 0 {
                    container.height += timeMarker.height
                }
                container.width = max(container.width, timeMarker.width + timeMarkerInsets.right)
                return MessageAttachmentSizes(
                    textLabelSize: text,
                    mediaGrid: media,
                    imagesContainerSize: attachment.images.isEmpty ? .zero : mediaSize,
                    videosContainerSize: attachment.images.isEmpty ? mediaSize : .zero,
                    locationsContainerSize: locations,
                    contactsContainerSize: contacts,
                    filesContainerSize: files,
                    audiosContainerSize: audios,
                    containerSize: container,
                    authorSize: author,
                    messageContainer: container.margin(width: 12, height: 10),
                    timeMarker: timeMarker
                )
            }
        }

        private func inlineLabelSize(for message: MessageType, maxWidth: CGFloat) -> CGSize {
            switch message.kind {
            case .attributedText(let text):
                guard text.string.isNotEmpty else { return .zero }
                return labelSize(for: text, maxWidth: maxWidth)
            default:
                return .zero
            }
        }

        private func warningLabelSize(text: String?, maxWidth: CGFloat) -> CGSize {
            guard let text, text.isNotEmpty else { return .zero }
            let insets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
            let attributed = NSAttributedString(
                string: text,
                attributes: [.font: UIFont.systemFont(ofSize: 12, weight: .medium)]
            )
            let size = labelSize(for: attributed, maxWidth: max(1, maxWidth - insets.horizontal))
            guard size != .zero else { return .zero }
            return CGSize(
                width: min(maxWidth, size.width + insets.horizontal),
                height: size.height + insets.vertical
            )
        }

        private func mediaLayout(images: [ImageAttachment], videos: [VideoAttachment],
                                 width: CGFloat, hasCaption: Bool) -> ChatMediaGridLayout {
            guard !images.isEmpty || !videos.isEmpty else { return .empty }
            let items = ChatMediaGridItem.ordered(images: images, videos: videos)
            return ChatMediaGridLayoutCalculator.layout(
                sizes: items.prefix(ChatMediaGridLayoutCalculator.visibleLimit).map(\.size),
                maxWidth: max(1, width),
                hasCaption: hasCaption
            )
        }

        private func inlineFixedRowsSize(
            count: Int,
            rowHeight: CGFloat,
            maxWidth: CGFloat,
            addsTrailingPadding: Bool
        ) -> CGSize {
            guard count > 0 else { return .zero }
            return CGSize(
                width: maxWidth,
                height: rowHeight * CGFloat(count) +
                    (addsTrailingPadding ? CommonMessageSizeCalculator.inlineSubviewPadding : 0)
            )
        }

        private func inlineAudioSize(count: Int, maxWidth: CGFloat) -> CGSize {
            guard count > 0 else { return .zero }
            return CGSize(
                width: maxWidth,
                height: CGFloat(count) * (
                    CommonMessageSizeCalculator.inlineAudioViewHeight +
                    CommonMessageSizeCalculator.inlineSubviewPadding
                )
            )
        }

        private func messageContainerMaxWidth(inlineLevel: Int = 0) -> CGFloat {
            max(1, availableWidth - CGFloat(8 * inlineLevel))
        }

        /// Rows use equal-width columns; make the bubble wide enough for the
        /// widest label in each row where the available space permits it.
        private func inlineKeyboardPreferredWidth(rows: [[String]], font: UIFont, maximumWidth: CGFloat) -> CGFloat {
            let availableWidth = max(1, maximumWidth)
            return rows.reduce(CGFloat.zero) { result, row in
                guard !row.isEmpty else { return result }
                let widestLabel = row.map { label in
                    (label as NSString).boundingRect(
                        with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: [.font: font], context: nil
                    ).width
                }.max() ?? 0
                let buttonWidth = max(BotKeyboardGridGeometry.minimumWidth,
                                      ceil(widestLabel) + BotKeyboardGridGeometry.contentInset * 2)
                let rowWidth = buttonWidth * CGFloat(row.count) + BotKeyboardGridGeometry.spacing * CGFloat(row.count - 1)
                return max(result, min(availableWidth, rowWidth))
            }
        }

        private func labelSize(for text: NSAttributedString?, maxWidth: CGFloat) -> CGSize {
            guard let text else { return .zero }
            if let layout = ChatCodeLayout(text, width: maxWidth) { return layout.size }
            let rect = text.boundingRect(
                with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin],
                context: nil
            ).standardized
            // The glyph bounds exclude the leading space reserved by TextKit.
            // Dropping that space when fitting the bubble can wrap the last word
            // onto a line for which the original measurement reserved no height.
            var indent: CGFloat = 0
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                guard let style = value as? NSParagraphStyle else { return }
                indent = max(indent, style.firstLineHeadIndent, style.headIndent)
            }
            let width = indent > 0 ? min(maxWidth, ceil(rect.width + indent)) : ceil(rect.width)
            return width == 0 ? .zero : CGSize(width: width, height: ceil(rect.height))
        }

        private func lastLineLabelSize(for text: NSAttributedString?, size: CGSize) -> CGSize {
            guard size.width > 0 else { return .zero }
            // The final card occupies the whole line. Keep the time below it.
            if let text, !ChatCodeLayout.blocks(in: text).isEmpty { return size }
            return labelSize(for: text?.splitIntoLines(for: size).last, maxWidth: size.width)
        }

        private func messageText(_ message: MessageType) -> String {
            guard case .attributedText(let text) = message.kind else { return "" }
            return text.string
        }
    }
}
