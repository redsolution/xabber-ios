import UIKit

/// Display-only values, shared by group history, trusted XEN and first-level
/// forwards. A file or voice row never carries a download address.
enum MentionAttachment: Equatable {
    case visual(MentionCardMedia)
    case sticker(Data?, URL?)
    case voice(Int?, [Float])
    case location(Double, Double)
    case file(String?, Int64?, String)
    case caption(String)

    var visual: MentionCardMedia? {
        if case .visual(let media) = self { return media }
        return nil
    }

    static func items(_ refs: [MessageReferenceStorageItem], owner: String, message: String,
                      fromCopy: Bool = false) -> [Self] {
        var items: [Self] = []
        for ref in refs {
            guard !fromCopy || items.count < 16 else { break }
            guard !ref.isLocallyHiddenByReport, ref.owner.isEmpty || ref.owner == owner,
                  [.sticker, .geoloc, .voice, .media].contains(ref.kind) else { continue }
            let snapshot = ChatMessageReferenceSnapshot(ref)
            let fields = snapshot.metadata
            let allowed = !snapshot.isSensitive && snapshot.downloadDescriptor.state == .plaintext
            switch ref.kind {
            case .sticker:
                let thumb = allowed ? ChatStickerWireCodec.inlineThumbnail(metadata: fields) : nil
                let url = allowed && thumb == nil ? snapshot.downloadUrl.flatMap { url -> URL? in
                    guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
                          url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 2048 else { return nil }
                    return url
                } : nil
                items.append(.sticker(thumb, url))
            case .voice:
                let seconds = snapshot.duration.flatMap { $0 > 0 && $0 < 86400 ? $0 : nil }
                let levels = snapshot.meteringLevels.filter { $0.isFinite && $0 >= 0 }.map { min($0, 1) }
                let count = min(48, levels.count)
                let samples = (0..<count).map { levels[$0 * levels.count / count] }
                items.append(.voice(allowed ? seconds : nil, allowed ? samples : []))
            case .geoloc:
                func coordinate(_ key: String) -> Double? {
                    if let number = fields?[key] as? NSNumber { return number.doubleValue }
                    return (fields?[key] as? String).flatMap(Double.init)
                }
                if allowed, let lat = coordinate("lat"), let lon = coordinate("lon"),
                   (-90...90).contains(lat), (-180...180).contains(lon) {
                    items.append(.location(lat, lon))
                } else {
                    items.append(.caption(MessageStorageItem.locationDisplayText))
                }
            case .media:
                let kind = LastChatAttachmentPreviewFormatter.kind(referenceKindRaw: ref.kind_,
                    mimeType: ref.mimeType, mediaType: fields?["media-type"] as? String) ?? .file
                if allowed, kind == .file {
                    let name = safeName(snapshot.name) ?? safeName(snapshot.filename)
                    let size = (fields?["size"] as? NSNumber)?.int64Value
                    let symbol: String
                    switch (fields?["media-type"] as? String)?.lowercased() {
                    case "application/pdf": symbol = "doc.richtext"
                    case "application/zip", "application/gzip": symbol = "doc.zipper"
                    case let mime? where mime.hasPrefix("audio/"): symbol = "music.note"
                    default: symbol = "doc"
                    }
                    items.append(.file(name, size.flatMap { $0 >= 0 ? $0 : nil }, symbol))
                } else if allowed, let image = MentionCardMedia.items([ref], owner: owner, message: message).first,
                          !fromCopy || !image.url.isFileURL {
                    items.append(.visual(image))
                } else if let caption = LastChatAttachmentPreviewFormatter.text(for: [kind]) {
                    items.append(.caption(caption))
                }
            default: break
            }
        }
        return items
    }

    private static func safeName(_ raw: String?) -> String? {
        guard let raw, !raw.contains("://") else { return nil }
        let name = raw.split(whereSeparator: { $0 == "/" || $0.asciiValue == 92 }).last.map(String.init) ?? ""
        let safe = name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        }
        let leaf = String(safe).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leaf.isEmpty, leaf != ".", leaf != "..", !leaf.contains("@") else { return nil }
        return MentionNotificationPreview.bounded(leaf, bytes: 256)
    }
}

final class MentionAttachmentStack: UIStackView {
    var images: ChatThumbnailServing = ChatMediaThumbnailPipeline.shared
    var maps: ChatLocationSnapshotServing = ChatLocationSnapshotPipeline.shared
    // MapKit sends coordinates directly. Never bypass an active media proxy.
    var allowsMap: (String) -> Bool = { owner in
        DataStoragePreferences.shared.photos(DataStorageChatKind(conversationType: .group)) &&
            !PrivacyProxyMediaRouter.shared.restrictsRedirects(owner: owner)
    }
    private var cancellations = [() -> Void]()
    private var generation = UUID()

    deinit { cancellations.forEach { $0() } }

    func reset() {
        generation = UUID()
        cancellations.forEach { $0() }
        cancellations.removeAll()
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        isHidden = true
    }

    func show(_ items: [MentionAttachment], owner: String, message: String, expanded: Bool,
              searchQuery: String = "", valid: @escaping () -> Bool) {
        reset()
        guard !items.isEmpty else { return }
        isHidden = false
        axis = .vertical
        spacing = 6
        isUserInteractionEnabled = false
        let token = generation
        var pictures = [MentionCardMedia]()
        func flushPhotos() {
            guard !pictures.isEmpty else { return }
            let strip = MentionMediaStrip()
            strip.pipeline = images
            strip.show(pictures, expanded: expanded, valid: valid)
            cancellations.append { strip.show([], expanded: false) }
            addArrangedSubview(strip)
            pictures.removeAll()
        }
        for (index, item) in items.enumerated() {
            if let media = item.visual { pictures.append(media); continue }
            flushPhotos()
            let identity = "mention-\(index)"
            switch item {
            case .visual: break
            case .caption(let text):
                _ = line(text, icon: "paperclip", expanded: expanded, query: searchQuery)
            case let .file(name, size, symbol):
                let fallback = LastChatAttachmentPreviewFormatter.text(for: [.file])
                let sizeText = size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                _ = line([name ?? fallback, sizeText].compactMap { $0 }.joined(separator: " · "),
                         icon: symbol, expanded: expanded, query: searchQuery)
            case .voice(let duration, let levels):
                let text = [LastChatAttachmentPreviewFormatter.text(for: [.voice]),
                            duration.map { TimeInterval($0).minuteFormatedString }].compactMap { $0 }.joined(separator: " · ")
                let row = line(text, icon: "mic.fill", expanded: expanded, query: searchQuery)
                if !levels.isEmpty {
                    let waveform = MentionVoiceWaveform()
                    waveform.levels = levels
                    row.addArrangedSubview(waveform)
                }
            case .sticker(let data, let url):
                let text = L10n.text("chat_message_sticker", fallback: "Sticker")
                guard data != nil || url != nil else {
                    _ = line(text, icon: "face.smiling", expanded: expanded, query: searchQuery)
                    continue
                }
                let view = imageView(label: text, height: expanded ? 124 : 84)
                view.contentMode = .scaleAspectFit
                if let data, let image = UIImage(data: data) {
                    view.image = image
                } else if let url {
                    let request = ChatThumbnailRequest(url: url, displaySize: .init(width: 128, height: 128),
                        scale: Double(UIScreen.main.scale), traitStyle: .init(traitCollection.userInterfaceStyle),
                        owner: owner, allowsImageConsent: false, isSticker: true,
                        cacheOnly: !DataStoragePreferences.shared.photos(DataStorageChatKind(conversationType: .group)))
                    let consumer = ChatThumbnailConsumer(identity: .init(kind: .sticker, messagePrimary: message,
                        referencePrimary: identity), role: .visible(UUID()))
                    let sub = images.acquire(request, consumer: consumer) { [weak self, weak view] result in
                        DispatchQueue.main.async {
                            guard self?.generation == token, valid(), case .success(let delivery) = result else { return }
                            view?.image = delivery.image.images?.first ?? delivery.image
                            view?.subviews.forEach { $0.removeFromSuperview() }
                        }
                    }
                    cancellations.append { sub.cancel() }
                    let placeholder = UILabel()
                    placeholder.text = text
                    placeholder.font = .preferredFont(forTextStyle: .footnote)
                    placeholder.adjustsFontForContentSizeCategory = true
                    placeholder.textColor = .secondaryLabel
                    NotificationSearchMatch.apply(to: placeholder, query: searchQuery)
                    placeholder.frame = view.bounds
                    placeholder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    view.addSubview(placeholder)
                }
            case .location(let lat, let lon):
                let text = String(format: "%.6f, %.6f", locale: Locale.current, lat, lon)
                _ = line(text, icon: "mappin", expanded: expanded, query: searchQuery)
                guard allowsMap(owner) else { continue }
                let view = imageView(label: nil, height: expanded ? 128 : 76)
                let request = ChatLocationSnapshotRequest(latitude: lat, longitude: lon,
                    displaySize: .init(width: 300, height: 128), scale: Double(UIScreen.main.scale),
                    traitStyle: .init(traitCollection.userInterfaceStyle))
                let consumer = ChatLocationSnapshotConsumer(identity: .init(kind: .locationSnapshot,
                    messagePrimary: message, referencePrimary: identity), role: .visible(UUID()))
                let sub = maps.acquire(request, consumer: consumer) { [weak self, weak view] result in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token, valid() else { return }
                        guard self.allowsMap(owner), case .success(let delivery) = result else {
                            view?.isHidden = true
                            return
                        }
                        view?.image = delivery.image
                    }
                }
                cancellations.append { sub.cancel() }
            }
        }
        flushPhotos()
    }

    private func imageView(label: String?, height: CGFloat) -> UIImageView {
        let view = UIImageView()
        view.isAccessibilityElement = label != nil
        view.accessibilityLabel = label
        view.clipsToBounds = true
        view.contentMode = .scaleAspectFill
        view.backgroundColor = .tertiarySystemFill
        view.layer.cornerRadius = 8
        let size = view.heightAnchor.constraint(equalToConstant: height)
        size.priority = .defaultHigh
        size.isActive = true
        addArrangedSubview(view)
        return view
    }

    private func line(_ text: String, icon: String, expanded: Bool, query: String) -> UIStackView {
        let glyph = UIImageView(image: UIImage(systemName: icon))
        glyph.tintColor = .secondaryLabel
        glyph.contentMode = .scaleAspectFit
        glyph.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let label = UILabel()
        label.text = text
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = expanded ? 0 : 2
        NotificationSearchMatch.apply(to: label, query: query, maskAddresses: true)
        let row = UIStackView(arrangedSubviews: [glyph, label])
        row.alignment = .center
        row.spacing = 6
        row.isAccessibilityElement = true
        row.accessibilityLabel = text
        addArrangedSubview(row)
        return row
    }
}

private final class MentionVoiceWaveform: UIView {
    var levels = [Float]()
    override var intrinsicContentSize: CGSize { .init(width: 88, height: 24) }

    override func draw(_ rect: CGRect) {
        guard !levels.isEmpty, let context = UIGraphicsGetCurrentContext() else { return }
        let step = bounds.width / CGFloat(levels.count)
        context.setFillColor(UIColor.secondaryLabel.cgColor)
        for (index, level) in levels.enumerated() {
            let height = CGFloat(level) * bounds.height
            context.fill(CGRect(x: CGFloat(index) * step, y: (bounds.height - height) / 2,
                                width: step * 0.65, height: height))
        }
    }
}
