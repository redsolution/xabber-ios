import AVFoundation
import UIKit

/// Browses the complete message in sending order. Each page reuses the inline
/// renderer so that paging alone never grants consent or opens the source.
final class ChatMediaOverflowViewController: UINavigationController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private let items: [ChatMediaGridItem]
    private let messagePrimary: String
    private let owner: String
    private let allowsAutomaticPhotos: Bool
    private weak var mediaDelegate: MessageCellDelegate?
    private let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: nil)

    init(items: [ChatMediaGridItem], initialIndex: Int, messagePrimary: String, owner: String,
         allowsAutomaticPhotos: Bool, delegate: MessageCellDelegate?) {
        self.items = items
        self.messagePrimary = messagePrimary
        self.owner = owner
        self.allowsAutomaticPhotos = allowsAutomaticPhotos
        self.mediaDelegate = delegate
        super.init(rootViewController: pager)

        modalPresentationStyle = .fullScreen
        pager.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        pager.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: L10n.text("common__action__open", fallback: "Open"), style: .plain, target: self, action: #selector(openCurrent))
        pager.dataSource = self
        pager.delegate = self
        if let page = page(at: max(0, min(initialIndex, items.count - 1))) {
            pager.setViewControllers([page], direction: .forward, animated: false, completion: nil)
            updateTitle()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func page(at index: Int) -> Page? {
        guard items.indices.contains(index) else { return nil }
        return Page(index: index, viewer: self)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let current = viewController as? Page else { return nil }
        return page(at: current.index - 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController,
                            viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let current = viewController as? Page else { return nil }
        return page(at: current.index + 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        if completed { updateTitle() }
    }

    private func updateTitle() {
        guard let page = pager.viewControllers?.first as? Page else { return }
        pager.title = L10n.format("photo_gallery__page_count_format", fallback: "%1$lld of %2$lld",
                                  arguments: [page.index + 1, items.count])
    }

    @objc private func close() { dismiss(animated: true) }

    @objc private func openCurrent() {
        guard let page = pager.viewControllers?.first as? Page, !isBeingDismissed, presentedViewController == nil else { return }
        let item = items[page.index]
        page.open { [weak self] _, url, primary, sensitive in
            guard let self, primary == item.primary else { return }
            dismiss(animated: true) { [weak delegate = mediaDelegate, messagePrimary] in
                switch item {
                case .image:
                    delegate?.didTapOnPhoto(message: messagePrimary, urls: [url], url: url,
                                            referencePrimary: primary, isSensitive: sensitive)
                case .video:
                    delegate?.didTapOnVideo(message: messagePrimary, url: url,
                                            referencePrimary: primary, isSensitive: sensitive)
                }
            }
        }
    }

    private final class Page: UIViewController {
        let index: Int
        private weak var viewer: ChatMediaOverflowViewController?
        private let grid: InlineAttachmentView

        init(index: Int, viewer: ChatMediaOverflowViewController) {
            self.index = index
            self.viewer = viewer
            switch viewer.items[index] {
            case .image:
                let images = InlineImagesGridView()
                images.allowsAutomaticPhotos = viewer.allowsAutomaticPhotos
                grid = images
            case .video:
                grid = InlineVideosGridView()
            }
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            view.addSubview(grid)
            grid.addGestureRecognizer(UITapGestureRecognizer(target: viewer, action: #selector(ChatMediaOverflowViewController.openCurrent)))
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let bounds = view.bounds.inset(by: view.safeAreaInsets)
            guard let viewer, !bounds.isEmpty else { return }
            let item = viewer.items[index]
            let size = item.size
            let valid = size.width > 0 && size.height > 0 && size.width.isFinite && size.height.isFinite
            let frame = AVMakeRect(aspectRatio: valid ? size : CGSize(width: 1, height: 1), insideRect: bounds)
            guard grid.frame != frame else { return }
            grid.frame = frame
            switch item {
            case .image(let image):
                (grid as? InlineImagesGridView)?.updateContent([image], representedBy: viewer.messagePrimary, owner: viewer.owner)
            case .video(let video):
                (grid as? InlineVideosGridView)?.updateContent([video], representedBy: viewer.messagePrimary, owner: viewer.owner)
            }
        }

        func open(_ callback: @escaping ([URL], URL, String, Bool) -> Void) {
            let center = CGPoint(x: grid.bounds.midX, y: grid.bounds.midY)
            if let images = grid as? InlineImagesGridView {
                _ = images.handleTouch(at: center, callback: callback)
            } else if let videos = grid as? InlineVideosGridView {
                _ = videos.handleTouch(at: center, callback: callback)
            }
        }
    }
}
