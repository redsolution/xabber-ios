import UIKit
import Kingfisher

struct ChatLinkPreviewLayout: Equatable {
    enum Style: String { case banner, thumbnail, text }
    static let spacing: CGFloat = 6
    let style: Style
    let width: CGFloat
    let height: CGFloat
    let imageFrame: CGRect
    let titleFrame: CGRect
    let descriptionFrame: CGRect
    let domainFrame: CGRect
    let titleFont: UIFont
    let descriptionFont: UIFont
    let domainFont: UIFont

    init(_ card: ChatLinkPreview, width: CGFloat, category: UIContentSizeCategory, showImage: Bool = true) {
        self.width = width
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        func font(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
            UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: size, weight: weight), compatibleWith: traits)
        }
        titleFont = font(16, .semibold)
        descriptionFont = font(14)
        domainFont = font(13)
        let ratio = card.height > 0 && card.width > 0 ? CGFloat(card.width) / CGFloat(card.height) : 1.91
        let compact = ratio < 1.4 && width >= 240 && !category.isAccessibilityCategory
        style = !showImage || card.image == nil ? .text : (compact ? .thumbnail : .banner)
        let side = style == .thumbnail ? min(96, floor(width * 0.32)) : 0
        let banner = style == .banner ? ceil(width / min(3, max(1.4, ratio))) : 0
        let x = side > 0 ? side + 20 : 10
        let available = max(1, width - x - 10)
        var y: CGFloat = 0
        func measure(_ text: String, _ font: UIFont, lines: Int) -> CGRect {
            guard !text.isEmpty else { return .zero }
            if y > 0 { y += 4 }
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: available, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
            let frame = CGRect(x: x, y: y, width: available,
                               height: ceil(min(bounds.height, font.lineHeight * CGFloat(lines))))
            y = frame.maxY
            return frame
        }
        let title = measure(card.title, titleFont, lines: 2)
        let detail = measure(card.description, descriptionFont, lines: 3)
        let domain = measure(card.domain, domainFont, lines: 1)
        height = banner + max(y, side) + 20
        let top = banner + 10 + floor(max(0, side - y) / 2)
        titleFrame = title.offsetBy(dx: 0, dy: top)
        descriptionFrame = detail.offsetBy(dx: 0, dy: top)
        domainFrame = domain.offsetBy(dx: 0, dy: top)
        imageFrame = side > 0 ? CGRect(x: 10, y: floor((height - side) / 2), width: side, height: side)
            : CGRect(x: 0, y: 0, width: width, height: banner)
    }
}

final class ChatLinkPreviewView: UIView {
    let card: ChatLinkPreview
    private let owner: String?
    private let cover = UIImageView()
    private let title = UILabel()
    private let detail = UILabel()
    private let domain = UILabel()
    private var request: Task<Void, Never>?
    private var requestID: UUID?
    private var finished = false
    private let resolveImage: (URL, String) async throws -> URL
    var acceptsDelivery: (() -> Bool)?
    var onImageFailure: (() -> Void)?
    var openLink: (() -> Bool)?

    init(card: ChatLinkPreview, outgoing: Bool, owner: String?,
         resolveImage: @escaping (URL, String) async throws -> URL = {
             try await PrivacyProxyMediaRouter.shared.resolveLinkPreviewImage($0, owner: $1)
         }) {
        self.resolveImage = resolveImage
        self.card = card
        self.owner = owner
        super.init(frame: .zero)
        clipsToBounds = true
        layer.cornerRadius = 10
        backgroundColor = outgoing ? .secondarySystemBackground : UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.secondarySystemBackground.resolvedColor(with: traits) : .white.withAlphaComponent(0.65)
        }
        cover.clipsToBounds = true
        cover.backgroundColor = .tertiarySystemFill
        cover.tintColor = .secondaryLabel
        title.numberOfLines = 2
        title.text = card.title
        detail.numberOfLines = 3
        detail.text = card.description
        detail.textColor = UIColor { traits in
            UIColor.label.resolvedColor(with: traits).withAlphaComponent(0.72)
        }
        domain.text = card.domain
        domain.textColor = .systemBlue
        domain.lineBreakMode = .byTruncatingMiddle
        [cover, title, detail, domain].forEach { addSubview($0) }
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "chat.linkPreview"
        accessibilityTraits = .link
        accessibilityLabel = [card.title, card.description, card.domain].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityActivate() -> Bool { openLink?() ?? false }

    func transformPreviewText(_ transform: (String) -> String) {
        title.text = transform(card.title)
        detail.text = transform(card.description)
        accessibilityLabel = accessibilityLabel.map(transform)
    }

    func formatPreviewLabels(_ format: (UILabel) -> Void) {
        [title, detail, domain].forEach(format)
    }

    func apply(_ layout: ChatLinkPreviewLayout) {
        title.font = layout.titleFont
        detail.font = layout.descriptionFont
        domain.font = layout.domainFont
        title.frame = layout.titleFrame
        detail.frame = layout.descriptionFrame
        domain.frame = layout.domainFrame
        cover.isHidden = layout.style == .text
        cover.frame = layout.imageFrame
        cover.layer.cornerRadius = layout.style == .thumbnail ? 7 : 0
    }

    func cancel() {
        requestID = nil
        request?.cancel()
        request = nil
        cover.kf.cancelDownloadTask()
    }

    private func fail(_ id: UUID) {
        guard requestID == id else { return }
        requestID = nil
        request = nil
        finished = true
        cover.image = nil
        cover.isHidden = true
        onImageFailure?()
    }

    func resume() {
        guard let owner, let image = card.image, requestID == nil, !finished else { return }
        let id = UUID()
        requestID = id
        cover.contentMode = .center
        cover.image = UIImage(systemName: "photo")
        request = Task { [weak self, resolveImage] in
            let resolved: URL
            do {
                try Task.checkCancellation()
                resolved = try await resolveImage(image, owner)
            } catch {
                self?.fail(id)
                return
            }
            guard let self, self.requestID == id else { return }
            guard self.acceptsDelivery?() != false else { self.cancel(); return }
            guard let redirects = PrivacyProxyMediaRouter.redirectHandler(
                for: image, resolvedURL: resolved, owner: owner, force: true
            ) else {
                self.fail(id)
                return
            }
            self.cover.kf.setImage(with: resolved, placeholder: self.cover.image, options: [
                .downloader(PrivacyProxyMediaRouter.protectedImageDownloader), .redirectHandler(redirects),
                .processor(DownsamplingImageProcessor(size: CGSize(width: 1024, height: 1024))),
                .cacheMemoryOnly, .onlyLoadFirstFrame
            ]) { [weak self] result in
                guard let self, self.requestID == id else { return }
                guard self.acceptsDelivery?() != false else {
                    self.cover.image = nil
                    self.cancel()
                    return
                }
                switch result {
                case .success:
                    self.requestID = nil
                    self.request = nil
                    self.finished = true
                    self.cover.contentMode = .scaleAspectFill
                case .failure:
                    self.fail(id)
                }
            }
        }
    }
}
