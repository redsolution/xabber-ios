import AVFoundation
import ImageIO
import QuickLook
import SwiftOGG
import UIKit

struct ScheduledMessageDisplayContent {
    let body: String
    let attachments: [ScheduledMessageAttachmentPresentation]
    private let references: [MessageReferenceStorageItem]

    init(item: ScheduledMessageListItem) {
        let content = ScheduledMessageContent.read(item)
        body = content?.previewBody ?? item.bodyPreview
        let allowsProtected = item.conversationType == .regular || item.protectedContentXML != nil
        let media = content?.attachments.map {
            ScheduledMessageAttachmentPresentation(reference: $0.reference, allowsProtected: allowsProtected)
        } ?? []
        let stickers = content?.references.filter { $0.kind == .sticker }.map {
            ScheduledMessageAttachmentPresentation(reference: $0)
        } ?? []
        attachments = media + stickers
        references = content?.references ?? []
    }

    func attributedBody(font: UIFont, color: UIColor, mentionColor: UIColor) -> NSAttributedString {
        let rendered = ChatAttributedBodyFormatter.format(
            body: body,
            references: references.compactMap { reference in
                guard [.markup, .mention, .quote].contains(reference.kind) else { return nil }
                return ChatAttributedBodyReference(storageReference: reference, mentionColor: mentionColor)
            },
            attributes: [.font: font, .foregroundColor: color]
        )
        let preview = NSMutableAttributedString(attributedString: rendered)
        rendered.enumerateAttribute(.link, in: NSRange(location: 0, length: rendered.length)) { destination, range, _ in
            guard destination != nil else { return }
            preview.addAttribute(.foregroundColor, value: mentionColor, range: range)
        }
        return preview
    }
}

struct ScheduledMessageAttachmentPresentation: Equatable {
    enum Kind: Equatable {
        case image, sticker, video, audio, voice, file

        var symbol: String {
            switch self {
            case .image, .sticker: return "photo"
            case .video: return "play.rectangle"
            case .audio, .voice: return "waveform"
            case .file: return "doc"
            }
        }
    }

    let kind: Kind
    let title: String
    let subtitle: String?
    let url: URL?
    let encryptedAttachment: ChatEncryptedAttachmentDescriptor?
    private let inlineThumbnail: String?

    init(reference: MessageReferenceStorageItem, allowsProtected: Bool = false) {
        let metadata = reference.metadata
        let mediaType = (metadata?["media-type"] as? String ?? reference.mimeType).lowercased()
        let source = reference.downloadUrl ?? MessageReferenceURLPolicy.url(from: reference.fileSharingURI)
        let descriptor = ChatEncryptedAttachmentDescriptor(
            metadata: metadata, url: source, owner: reference.owner, referenceIdentity: reference.primary
        )
        if let source, ["http", "https"].contains(source.scheme?.lowercased() ?? ""),
           source.host?.isEmpty == false, source.user == nil, source.password == nil, source.fragment == nil,
           descriptor.state == .plaintext || (allowsProtected && descriptor.state == .encrypted) {
            url = source
        } else {
            url = nil
        }
        encryptedAttachment = url != nil && descriptor.state == .encrypted ? descriptor : nil
        switch (reference.kind, mediaType.split(separator: "/").first) {
        case (.voice, _): kind = .voice
        case (.sticker, _): kind = .sticker
        case (_, "image"): kind = .image
        case (_, "video"): kind = .video
        case (_, "audio"): kind = .audio
        default: kind = .file
        }
        let name = [reference.filename, reference.name, url?.lastPathComponent]
            .compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if kind == .voice {
            title = L10n.text("chat_list__attachment_preview__voice_message", fallback: "Voice message")
        } else {
            title = name ?? L10n.text("scheduled_message_attachment", fallback: "Attachment")
        }
        if let duration = reference.duration, duration > 0, kind == .voice || kind == .audio {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.minute, .second]
            formatter.unitsStyle = .positional
            formatter.zeroFormattingBehavior = .pad
            subtitle = formatter.string(from: TimeInterval(duration))
        } else {
            subtitle = reference.sizeInBytes
        }

        let inlineURI = metadata?["thumbnail-uri"] as? String
        let data = inlineURI.flatMap { value -> String? in
            guard value.hasPrefix("data:image/"), let separator = value.firstIndex(of: ",") else { return nil }
            return String(value[value.index(after: separator)...])
        }
        inlineThumbnail = descriptor.state == .plaintext || (allowsProtected && descriptor.state == .encrypted)
            ? (reference.pendingMediaAttachment?.verySmallThumb ?? data
                ?? ChatStickerWireCodec.inlineThumbnail(metadata: metadata)?.base64EncodedString())
            : nil
    }

    func previewButton(action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.subtitle = subtitle
        configuration.image = thumbnail() ?? UIImage(systemName: kind.symbol)
        configuration.imagePadding = 9
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0)
        configuration.titleLineBreakMode = .byTruncatingTail
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.contentHorizontalAlignment = .leading
        button.accessibilityLabel = title
        button.accessibilityValue = subtitle
        button.accessibilityIdentifier = "chat.schedule.attachment.preview"
        button.isEnabled = url != nil
        let height = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        height.priority = .defaultHigh
        height.isActive = true
        return button
    }

    private func thumbnail() -> UIImage? {
        guard let inlineThumbnail, inlineThumbnail.utf8.count <= 64 * 1024,
              let data = Data(base64Encoded: inlineThumbnail),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64
              ] as CFDictionary) else { return nil }
        let scale = max(1, CGFloat(max(image.width, image.height)) / 32)
        return UIImage(cgImage: image, scale: scale, orientation: .up)
    }
}

extension ScheduledMessageContent {
    func editableCaption(context: ChatAttachmentFlowContext, senderRole: GroupMemberRole?) -> ChatAttachmentCaptionState {
        let text = NSMutableAttributedString(string: body)
        let group = GroupStorageKey.bareJID(context.jid)
        for reference in references where reference.kind == .mention {
            guard let id = GroupMessageMentionsCodec.memberID(from: reference),
                  let uri = reference.metadata?["uri"] as? String ?? reference.url,
                  uri.hasPrefix("xmpp:\(group)?"),
                  reference.begin >= 0, reference.end > reference.begin, reference.end <= text.length else { continue }
            let entity = ComposerMentionEntity(memberId: id, nickname: (body as NSString).substring(with: reference.range),
                uri: "xmpp:\(group)?members;id=\(id)", node: nil, jid: nil)
            text.addAttribute(.composerMention, value: entity, range: reference.range)
        }
        // The native serializer intentionally omits the decoration for @all.
        // Plain text alone can never create this token.
        if mentionIntent == .all, let range = ComposerMentionAllPolicy.explicitRange(in: text) {
            text.addAttribute(.composerMention, value: ComposerMentionCandidate.mentionAll(groupJID: group).mentionEntity,
                              range: range)
        }
        return ChatAttachmentCaptionState(attributedText: text,
            groupPrimary: GroupStorageKey.groupPrimary(owner: context.owner, groupJID: group), senderRole: senderRole)
    }
}

struct ScheduledMessageEditDraft {
    struct Attachment: Identifiable, Equatable {
        enum ID: Hashable {
            case retained(Int)
            case added(UUID)
        }

        let id: ID
        let presentation: ScheduledMessageAttachmentPresentation
        let xml: String?
    }

    private let originalBody: String
    private let originalIDs: [Attachment.ID]
    private let allowsProtected: Bool
    var body: String
    private var originalCaption: ChatAttachmentCaptionState?
    private(set) var caption: ChatAttachmentCaptionState?
    private(set) var attachments: [Attachment]

    init(content: ScheduledMessageContent, allowsProtected: Bool = false) {
        self.allowsProtected = allowsProtected
        originalBody = content.body
        body = content.body
        attachments = content.attachments.map {
            Attachment(id: .retained($0.id), presentation: ScheduledMessageAttachmentPresentation(
                reference: $0.reference, allowsProtected: allowsProtected
            ), xml: nil)
        }
        originalIDs = attachments.map(\.id)
    }

    mutating func prepareCaption(_ state: ChatAttachmentCaptionState) {
        guard caption == nil else { return }
        originalCaption = state
        caption = state
    }

    mutating func applyCaption(_ state: ChatAttachmentCaptionState) {
        body = state.rawText
        caption = state
    }

    func allowsMentionSubmission(as role: GroupMemberRole?) -> Bool {
        caption?.mentionsEveryone != true || ComposerMentionAllPolicy.canPresent(senderRole: role)
    }

    var canSave: Bool {
        let changed = body != originalBody || attachments.map(\.id) != originalIDs || caption != originalCaption
        return changed && (!body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    var action: ScheduledMessageAction {
        .editContent(
            body: body,
            retainedAttachmentIDs: attachments.compactMap {
                if case .retained(let id) = $0.id { return id }
                return nil
            },
            addedAttachmentXML: attachments.compactMap(\.xml),
            caption: caption == originalCaption ? nil : caption
        )
    }

    mutating func remove(_ id: Attachment.ID) {
        attachments.removeAll { $0.id == id }
    }

    mutating func add(_ references: [MessageReferenceStorageItem], replacing id: Attachment.ID?) -> Bool {
        guard !references.isEmpty,
              let xml = ScheduledMessageContent.attachmentXML(references),
              xml.count == references.count else { return false }
        if let id { remove(id) }
        attachments.append(contentsOf: zip(references, xml).map { reference, serialized in
            Attachment(id: .added(UUID()), presentation: ScheduledMessageAttachmentPresentation(
                reference: reference, allowsProtected: allowsProtected
            ), xml: serialized)
        })
        return true
    }
}

@MainActor
final class ScheduledAttachmentPreviewCoordinator: NSObject, QLPreviewControllerDataSource {
    private var task: Task<Void, Never>?
    private var previewURL: URL?

    func open(
        _ attachment: ScheduledMessageAttachmentPresentation,
        owner: String,
        from presenter: UIViewController,
        canPresent: @escaping () -> Bool
    ) {
        guard let url = attachment.url, task == nil, canPresent() else { return }
        task = Task { [weak self, weak presenter] in
            guard let self, let presenter else { return }
            let router = PrivacyProxyMediaRouter.shared
            do {
                let file: URL
                if let descriptor = attachment.encryptedAttachment {
                    if attachment.kind == .image { _ = try await router.resolveImage(url, owner: owner) }
                    file = try await self.downloadProtected(descriptor, image: attachment.kind == .image)
                } else if attachment.kind == .sticker {
                    file = try await router.downloadSticker(url, owner: owner)
                } else if attachment.kind == .image {
                    file = try await router.downloadImage(url, owner: owner)
                } else {
                    file = try await router.download(url, owner: owner)
                }
                let preview: URL
                if attachment.kind == .voice && ["ogg", "opus"].contains(file.pathExtension.lowercased()) {
                    preview = try await Task.detached(priority: .userInitiated) {
                        let audio = file.deletingLastPathComponent().appendingPathComponent("voice.m4a")
                        try OGGConverter.convertOpusOGGToM4aFile(src: file, dest: audio)
                        return audio
                    }.value
                } else {
                    preview = file
                }
                guard !Task.isCancelled else { return }
                task = nil
                guard canPresent(), presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
                present(preview, kind: attachment.kind, from: presenter)
            } catch PrivacyProxyMediaRouter.RoutingError.imageConsentRequired {
                guard !Task.isCancelled else { return }
                task = nil
                guard canPresent(), let view = presenter.viewIfLoaded else { return }
                ExternalImageConsent.present(for: url, owner: owner, from: view, shouldGrant: canPresent) { [weak self, weak presenter] in
                    guard let presenter else { return }
                    self?.open(attachment, owner: owner, from: presenter, canPresent: canPresent)
                }
            } catch {
                guard !Task.isCancelled else { return }
                task = nil
                if canPresent() { presentUnavailable(from: presenter) }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func downloadProtected(_ descriptor: ChatEncryptedAttachmentDescriptor, image: Bool) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let completion: (Result<ChatAuthenticatedAttachmentFile, ChatEncryptedAttachmentReceiveError>) -> Void = {
                continuation.resume(with: $0.map(\.fileURL))
            }
            if image {
                _ = ChatEncryptedAttachmentReceiver.shared.receiveImage(descriptor, completion: completion)
            } else {
                _ = ChatEncryptedAttachmentReceiver.shared.receive(descriptor, completion: completion)
            }
        }
    }

    private func present(_ url: URL, kind: ScheduledMessageAttachmentPresentation.Kind, from presenter: UIViewController) {
        switch kind {
        case .video, .audio, .voice:
            AVPlayerChatAttachmentPreviewVideoPresenter().presentVideo(playerItem: AVPlayerItem(url: url), from: presenter)
        case .image, .sticker, .file:
            guard QLPreviewController.canPreview(url as NSURL) else {
                presentUnavailable(from: presenter)
                return
            }
            previewURL = url
            let controller = QLPreviewController()
            controller.dataSource = self
            presenter.present(controller, animated: true)
        }
    }

    private func presentUnavailable(from presenter: UIViewController) {
        guard let view = presenter.viewIfLoaded, view.window != nil else { return }
        view.makeToast(L10n.text("chat_attachment_status_file_transfer_unavailable_title", fallback: "File transfer unavailable"))
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        previewURL.map { $0 as NSURL } ?? NSURL()
    }
}


@MainActor
final class ScheduledMessageEditViewController: UIViewController, UITextViewDelegate, @preconcurrency ChatAttachmentFlowCoordinatorDelegate {
    private let input = UITextView()
    private let captionInput = ChatAttachmentCaptionInputView()
    private let groupObserver = ChatGroupProjectionObserver()
    private var mentionSnapshot: ComposerMentionSnapshot?
    private let attachmentList = UIStackView()
    private let statusLabel = UILabel()
    private let addButton = UIButton(type: .system)
    private let preview = ScheduledAttachmentPreviewCoordinator()
    private let item: ScheduledMessageListItem
    private let display: ScheduledMessageDisplayContent
    private let onSave: (ScheduledMessageEditDraft, @escaping (Result<Void, ScheduledMessageActionFailure>) -> Void) -> Void
    private let errorText: (ScheduledMessageActionFailure) -> String
    private var draft: ScheduledMessageEditDraft
    private var attachmentPicker: ChatAttachmentFlowCoordinator?
    private var saving = false

    init(
        item: ScheduledMessageListItem,
        display: ScheduledMessageDisplayContent,
        draft: ScheduledMessageEditDraft,
        errorText: @escaping (ScheduledMessageActionFailure) -> String,
        onSave: @escaping (ScheduledMessageEditDraft, @escaping (Result<Void, ScheduledMessageActionFailure>) -> Void) -> Void
    ) {
        self.item = item
        self.display = display
        self.draft = draft
        self.errorText = errorText
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.text("common__action__edit", fallback: "Edit")
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .save,
            primaryAction: UIAction { [weak self] _ in self?.save() }
        )
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "chat.schedule.edit.save"

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        let editor: UIView = item.conversationType == .group ? captionInput : input
        let stack = UIStackView(arrangedSubviews: [editor, attachmentList, addButton, statusLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            addButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])

        if item.conversationType == .group {
            configureGroupCaption()
        } else {
            input.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
            input.font = .preferredFont(forTextStyle: .body)
            input.adjustsFontForContentSizeCategory = true
            input.isScrollEnabled = false
            if draft.body == display.body {
                input.attributedText = display.attributedBody(font: .preferredFont(forTextStyle: .body), color: .label, mentionColor: view.tintColor)
            } else {
                input.text = draft.body
            }
            input.delegate = self
        }
        let textView: UITextView = item.conversationType == .group ? captionInput.textView : input
        textView.accessibilityLabel = L10n.text("scheduled_message_edit_body", fallback: "Message text")
        textView.accessibilityIdentifier = "chat.schedule.edit.body"

        attachmentList.axis = .vertical
        attachmentList.spacing = 3
        var configuration = UIButton.Configuration.gray()
        configuration.image = UIImage(systemName: "plus")
        configuration.imagePadding = 6
        configuration.title = L10n.text("scheduled_message_add_attachments", fallback: "Add Attachments")
        addButton.configuration = configuration
        addButton.accessibilityIdentifier = "chat.schedule.edit.add-attachments"
        addButton.addAction(UIAction { [weak self] _ in self?.pickAttachments() }, for: .touchUpInside)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.numberOfLines = 0
        statusLabel.textColor = .secondaryLabel
        statusLabel.accessibilityIdentifier = "chat.schedule.edit.status"
        statusLabel.isHidden = true
        renderAttachments()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        preview.cancel()
    }

    private func configureGroupCaption() {
        let context = ChatAttachmentFlowContext(owner: item.owner, jid: item.conversation,
            conversationType: .group, forwardedMessageIds: [])
        captionInput.mentionSnapshotProvider = { [weak self] in self?.mentionSnapshot }
        captionInput.installMentionSuggestions(in: view, belowInput: true)
        if let realm = try? WRealm.safe() {
            try? groupObserver.observe(repository: GroupRepository(realm: realm), owner: item.owner,
                                       groupJID: item.conversation) { [weak self] state in
                guard let self else { return }
                self.mentionSnapshot = nil
                if state.isComposerActive, !state.isDeleted, state.parentJID?.isEmpty != false,
                   let member = state.selfMember, let role = member.role, role != .none {
                    self.mentionSnapshot = ComposerMentionSnapshot(owner: context.owner, groupJID: context.jid,
                        selfMemberID: member.id, senderRole: role, members: state.members, privacy: state.privacy)
                }
                self.captionInput.refreshMentionSuggestions()
            }
        }
        if let content = ScheduledMessageContent.read(item), draft.caption == nil {
            draft.prepareCaption(content.editableCaption(context: context, senderRole: mentionSnapshot?.senderRole))
        }
        captionInput.apply(draft.caption ?? ChatAttachmentCaptionState(rawText: draft.body))
        captionInput.onStateChanged = { [weak self] state in
            self?.draft.applyCaption(state)
            self?.refreshControls()
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        draft.body = textView.text ?? ""
        refreshControls()
    }

    private func renderAttachments() {
        attachmentList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for attachment in draft.attachments {
            let file = attachment.presentation.previewButton { [weak self] in
                guard let self else { return }
                preview.open(attachment.presentation, owner: item.owner, from: self) { [weak self] in
                    guard let self else { return false }
                    return !saving && draft.attachments.contains { $0.id == attachment.id }
                }
            }
            let more = UIButton(type: .system)
            more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
            more.accessibilityIdentifier = "chat.schedule.edit.attachment.actions"
            let replace = L10n.text("scheduled_message_replace_attachment", fallback: "Replace Attachment")
            let remove = L10n.text("chat_attachment_action_remove", fallback: "Remove")
            more.accessibilityLabel = attachment.presentation.title
            more.menu = UIMenu(children: [
                UIAction(title: replace, image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                    self?.pickAttachments(replacing: attachment.id)
                },
                UIAction(title: remove, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.remove(attachment.id)
                }
            ])
            more.showsMenuAsPrimaryAction = true
            more.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let row = UIStackView(arrangedSubviews: [file, more])
            row.spacing = 8
            attachmentList.addArrangedSubview(row)
        }
        attachmentList.isHidden = draft.attachments.isEmpty
        refreshControls()
    }

    private func remove(_ id: ScheduledMessageEditDraft.Attachment.ID) {
        guard !saving else { return }
        draft.remove(id)
        renderAttachments()
    }

    private func pickAttachments(replacing id: ScheduledMessageEditDraft.Attachment.ID? = nil) {
        guard !saving, attachmentPicker == nil else { return }
        view.endEditing(true)
        let context = ChatAttachmentFlowContext(
            owner: item.owner, jid: item.conversation, conversationType: item.conversationType, forwardedMessageIds: []
        )
        let coordinator = ChatAttachmentFlowCoordinator(
            presentingViewController: self,
            context: context,
            scheduledMode: .addToScheduledMessage { [weak self] references in
                guard let self else { return }
                attachmentPicker = nil
                if draft.add(references, replacing: id) {
                    showStatus(nil)
                } else {
                    showStatus(L10n.text("chat_attachment_status_file_transfer_unavailable_title", fallback: "File transfer unavailable"))
                }
                renderAttachments()
            }
        )
        coordinator.delegate = self
        attachmentPicker = coordinator
        refreshControls()
        coordinator.start()
    }

    private func save() {
        guard !saving, draft.canSave else { return }
        guard draft.allowsMentionSubmission(as: mentionSnapshot?.senderRole) else {
            showStatus(ComposerMentionAllPolicy.permissionError)
            return
        }
        saving = true
        view.endEditing(true)
        refreshControls()
        showStatus(L10n.text("scheduled_messages_working", fallback: "Updating scheduled messages…"))
        onSave(draft) { [weak self] result in
            guard let self else { return }
            saving = false
            refreshControls()
            switch result {
            case .success:
                dismiss(animated: true)
            case .failure(let failure) where failure.recovery != nil:
                dismiss(animated: true)
            case .failure(let failure):
                showStatus(errorText(failure))
            }
        }
    }

    private func refreshControls() {
        navigationItem.leftBarButtonItem?.isEnabled = !saving
        navigationItem.rightBarButtonItem?.isEnabled = draft.canSave && !saving && attachmentPicker == nil
        input.isEditable = !saving
        captionInput.textView.isEditable = !saving
        attachmentList.isUserInteractionEnabled = !saving
        addButton.isEnabled = !saving && attachmentPicker == nil
    }

    private func showStatus(_ text: String?) {
        statusLabel.text = text
        statusLabel.isHidden = text == nil
    }

    func chatAttachmentFlowCoordinatorDidSend(_ coordinator: ChatAttachmentFlowCoordinator) {}

    func chatAttachmentFlowCoordinatorDidDismiss(_ coordinator: ChatAttachmentFlowCoordinator) {
        guard attachmentPicker === coordinator else { return }
        attachmentPicker = nil
        refreshControls()
    }

    func chatAttachmentFlowCoordinator(
        _ coordinator: ChatAttachmentFlowCoordinator,
        didRequestPremiumFor owner: String
    ) {}

    func chatAttachmentFlowCoordinator(_ coordinator: ChatAttachmentFlowCoordinator, didFailWith error: ChatAttachmentFlowError) {
        guard attachmentPicker === coordinator, error == .missingPresenter || error == .presentationFailed else { return }
        attachmentPicker = nil
        showStatus(L10n.text("chat_attachment_status_file_transfer_unavailable_title", fallback: "File transfer unavailable"))
        refreshControls()
    }
}
