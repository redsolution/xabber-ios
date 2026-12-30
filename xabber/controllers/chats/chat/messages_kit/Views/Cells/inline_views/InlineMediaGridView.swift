import UIKit

/// A single message (or one forward) owns a single mosaic. The tile renderers
/// retain their existing download, consent, sensitive-content and reuse logic.
final class InlineMediaGridView: ModernContainerView {
    let imagesView = InlineImagesGridView()
    let videosView = InlineVideosGridView()
    private var items: [ChatMediaGridItem] = []
    private var grid = ChatMediaGridLayout.empty
    private var messagePrimary = ""
    private var owner = ""
    private weak var delegate: MessageCellDelegate?
    private var overflowButton: UIButton?

    var hasItems: Bool { !items.isEmpty }
    var needsGeometry: Bool {
        hasItems && (bounds.isEmpty || grid.frames.count != min(items.count, ChatMediaGridLayoutCalculator.visibleLimit))
    }

    func matches(_ layout: ChatMediaGridLayout, hasCaption: Bool) -> Bool {
        guard hasItems else { return layout.frames.isEmpty }
        let sizes = items.prefix(ChatMediaGridLayoutCalculator.visibleLimit).map(\.size)
        return layout.matches(sizes: sizes, maxWidth: nil, hasCaption: hasCaption)
    }

    var overflowCount: Int { max(0, items.count - ChatMediaGridLayoutCalculator.visibleLimit) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(imagesView)
        addSubview(videosView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The full-screen viewer and isolated previews supply their own bounds.
    static func standaloneFrames(sizes: [CGSize], bounds: CGRect) -> [CGRect] {
        if sizes.count == 1 { return [bounds] }
        let layout = ChatMediaGridLayoutCalculator.layout(sizes: sizes, maxWidth: bounds.width)
        guard !layout.frames.isEmpty else { return Array(repeating: .zero, count: min(sizes.count, ChatMediaGridLayoutCalculator.visibleLimit)) }
        let scale = min(1, bounds.height / layout.size.height)
        return layout.frames.map { $0.applying(CGAffineTransform(scaleX: scale, y: scale)) }
    }

    func resetState() {
        imagesView.resetState()
        videosView.resetState()
        items.removeAll()
        overflowButton?.removeFromSuperview()
        overflowButton = nil
        messagePrimary = ""
        owner = ""
        delegate = nil
        apply(.empty, frame: .zero)
    }

    /// UIKit can bind content either before or after it applies layout attributes.
    /// A zero frame defers thumbnail requests until the measured plan arrives.
    func bind(images: [ImageAttachment], videos: [VideoAttachment], primary: String, owner: String,
              allowsPhotos: Bool, delegate: MessageCellDelegate?) {
        self.messagePrimary = primary
        self.owner = owner
        self.delegate = delegate
        items = ChatMediaGridItem.ordered(images: images, videos: videos)
        imagesView.allowsAutomaticPhotos = allowsPhotos
        var photos: [ImageAttachment] = []
        var clips: [VideoAttachment] = []
        var photoFrames: [CGRect] = []
        var clipFrames: [CGRect] = []
        for (index, item) in items.prefix(ChatMediaGridLayoutCalculator.visibleLimit).enumerated() {
            let frame = grid.frames[safe: index] ?? (items.count == 1 ? bounds : .zero)
            switch item {
            case .image(let photo):
                photos.append(photo)
                photoFrames.append(frame)
            case .video(let clip):
                clips.append(clip)
                clipFrames.append(frame)
            }
        }
        imagesView.isHidden = photos.isEmpty
        videosView.isHidden = clips.isEmpty
        imagesView.updateContent(photos, representedBy: primary, owner: owner, frames: photoFrames)
        videosView.updateContent(clips, representedBy: primary, owner: owner, frames: clipFrames)
        updateContentMode()
        updateOverflow()
    }

    private func updateContentMode() {
        let fit = items.count == 1 && !grid.cropsSingleItem
        imagesView.views.first?.fitsWholeImage = fit
        videosView.views.first?.contentMode = fit ? .scaleAspectFit : .scaleAspectFill
    }

    func apply(_ layout: ChatMediaGridLayout, frame: CGRect) {
        self.frame = frame
        imagesView.frame = bounds
        videosView.frame = bounds
        guard grid != layout || (layout.frames.isEmpty && !items.isEmpty) else { return }
        grid = layout
        var imageIndex = 0
        var videoIndex = 0
        for (index, item) in items.prefix(ChatMediaGridLayoutCalculator.visibleLimit).enumerated() {
            let rect = grid.frames[safe: index] ?? (items.count == 1 ? bounds : .zero)
            switch item {
            case .image:
                imagesView.views[safe: imageIndex]?.frame = rect
                imageIndex += 1
            case .video:
                videosView.views[safe: videoIndex]?.frame = rect
                videoIndex += 1
            }
        }
        updateContentMode()
        imagesView.refreshThumbnailBindings()
        videosView.refreshThumbnailBindings()
        updateOverflow()
    }

    private func updateOverflow() {
        guard overflowCount > 0, let last = grid.frames.last else {
            overflowButton?.removeFromSuperview()
            overflowButton = nil
            return
        }
        let button: UIButton
        if let overflowButton {
            button = overflowButton
        } else {
            button = UIButton(type: .custom)
            button.backgroundColor = UIColor.black.withAlphaComponent(0.65)
            button.titleLabel?.font = .preferredFont(forTextStyle: .title2)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.accessibilityIdentifier = "chat.attachment.overflow"
            button.addTarget(self, action: #selector(openOverflow), for: .touchUpInside)
            addSubview(button)
            overflowButton = button
        }
        button.frame = last
        button.setTitle("+\(overflowCount)", for: .normal)
    }

    @objc private func openOverflow() {
        guard overflowCount > 0, let presenter = delegate as? UIViewController,
              delegate?.isInSelection() == false, presenter.presentedViewController == nil else { return }
        let viewer = ChatMediaOverflowViewController(
            items: items, initialIndex: ChatMediaGridLayoutCalculator.visibleLimit - 1,
            messagePrimary: messagePrimary, owner: owner,
            allowsAutomaticPhotos: imagesView.allowsAutomaticPhotos, delegate: delegate
        )
        presenter.present(viewer, animated: true)
    }

    /// The parent message cell delivers points in its content coordinates.
    func handleTouch(_ point: CGPoint) -> Bool {
        guard frame.contains(point) else { return false }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if overflowButton?.frame.contains(local) == true {
            openOverflow()
            return true
        }
        if imagesView.handleTouch(at: local, callback: { urls, url, primary, sensitive in
            self.delegate?.didTapOnPhoto(message: self.messagePrimary, urls: urls, url: url,
                                         referencePrimary: primary, isSensitive: sensitive)
        }) { return true }
        return videosView.handleTouch(at: local) { _, url, primary, sensitive in
            self.delegate?.didTapOnVideo(message: self.messagePrimary, url: url,
                                         referencePrimary: primary, isSensitive: sensitive)
        }
    }
}
