import UIKit

/// A sibling of the scroll view. Only the gradient moves, never the mask.
final class ChatSkeletonView: UIView {
    struct Shape {
        let frame: CGRect
        let path: CGPath?
        let isAvatar: Bool

        init(_ frame: CGRect, radius: CGFloat = 6, isAvatar: Bool = false, path: CGPath? = nil) {
            self.frame = frame
            self.isAvatar = isAvatar
            self.path = isAvatar ? nil : path ?? UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: frame.size), cornerRadius: radius
            ).cgPath
        }
    }

    private let surface = CALayer()
    private let fill = CALayer()
    private let gradient = CAGradientLayer()
    private let silhouette = CALayer()
    private weak var scrollView: UIScrollView?
    private var originalInteraction: (scroll: Bool, interaction: Bool, accessibilityHidden: Bool)?
    private(set) var shapes: [Shape] = []
    private(set) var generation = 0
    var screenActive = true { didSet { refreshAnimation() } }
    var isInstalled: Bool {
        superview != nil && !isHidden && !bounds.isEmpty && !shapes.isEmpty
    }
    var animationCount: Int { gradient.animationKeys()?.count ?? 0 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityIdentifier = "chat.loading.skeleton"
        accessibilityLabel = L10n.text("placeholder_loading", fallback: "Loading…")
        // The controller owns its wallpaper, including any shared split-view backdrop.
        isOpaque = false
        backgroundColor = .clear
        layer.addSublayer(surface)
        surface.mask = silhouette
        surface.addSublayer(fill)
        surface.addSublayer(gradient)
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)),
                                                   name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    static func viewport(of scroll: UIScrollView) -> CGRect {
        scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: scroll.superview)
    }

    func show(over scroll: UIScrollView, frame: CGRect, shapes: [Shape]) {
        guard let parent = scroll.superview, !frame.isEmpty, !shapes.isEmpty else { return }
        if scrollView !== scroll {
            hide()
            originalInteraction = (scroll.isScrollEnabled, scroll.isUserInteractionEnabled,
                                   scroll.accessibilityElementsHidden)
            scrollView = scroll
            scroll.setContentOffset(scroll.contentOffset, animated: false)
            scroll.isScrollEnabled = false
            scroll.isUserInteractionEnabled = false
            scroll.accessibilityElementsHidden = true
            parent.insertSubview(self, aboveSubview: scroll)
            generation += 1
        }
        self.shapes = shapes
        if bounds.size != frame.size { gradient.removeAllAnimations() }
        self.frame = frame
        drawMask()
        refreshAnimation()
    }

    func hide() {
        guard superview != nil || scrollView != nil else { return }
        gradient.removeAllAnimations()
        if let originalInteraction, let scrollView {
            scrollView.isScrollEnabled = originalInteraction.scroll
            scrollView.isUserInteractionEnabled = originalInteraction.interaction
            scrollView.accessibilityElementsHidden = originalInteraction.accessibilityHidden
        }
        scrollView = nil
        originalInteraction = nil
        shapes.removeAll()
        silhouette.sublayers = nil
        removeFromSuperview()
    }

    private func drawMask() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        surface.frame = bounds
        // Keep patterned wallpaper from overwhelming the fill inside the shapes.
        surface.backgroundColor = UIColor.systemBackground.resolvedColor(with: traitCollection)
            .withAlphaComponent(0.62).cgColor
        fill.frame = bounds
        silhouette.frame = bounds
        let waveWidth = bounds.width * 0.35
        gradient.frame = CGRect(x: -waveWidth, y: 0, width: waveWidth, height: bounds.height)
        fill.backgroundColor = UIColor.systemFill.resolvedColor(with: traitCollection).cgColor
        let highlight = UIColor.white.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.32 : 0.48)
        let edge = highlight.withAlphaComponent(0).cgColor
        gradient.colors = [edge, highlight.cgColor, edge]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.locations = [0, 0.5, 1]
        let masks = AccountMasksManager.shared
        let square = masks.load() == "square"
        silhouette.sublayers = shapes.map { shape in
            if let path = shape.path {
                let item = CAShapeLayer()
                item.frame = shape.frame
                item.path = path
                return item
            }
            let avatar = CALayer()
            avatar.frame = shape.frame
            let name = shape.frame.width > 32 ? masks.mask56pt : masks.mask32pt
            if !square, let image = UIImage(named: name)?.cgImage {
                avatar.contents = image
            } else {
                avatar.backgroundColor = UIColor.black.cgColor
            }
            return avatar
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshAnimation()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard isInstalled else { return }
        drawMask()
        gradient.removeAllAnimations()
        refreshAnimation()
    }

    @objc private func environmentChanged(_ note: Notification) {
        if note.name == UIApplication.willResignActiveNotification {
            gradient.removeAllAnimations()
        } else {
            refreshAnimation()
        }
    }

    private func refreshAnimation() {
        updateAnimation(active: screenActive && window != nil && UIApplication.shared.applicationState == .active,
                        reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    func updateAnimation(active: Bool, reduceMotion: Bool) {
        guard active, isInstalled, !reduceMotion else {
            gradient.removeAllAnimations()
            return
        }
        guard animationCount == 0 else { return }
        let wave = CABasicAnimation(keyPath: "position.x")
        let start = -gradient.bounds.width / 2
        let end = bounds.width - start
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        wave.fromValue = rtl ? end : start
        wave.toValue = rtl ? start : end
        wave.duration = 1.5
        wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let group = CAAnimationGroup()
        group.animations = [wave]
        group.duration = 1.8
        group.repeatCount = .infinity
        gradient.add(group, forKey: "chat.skeleton.shimmer")
    }

    static func recents(size: CGSize) -> [Shape] {
        let width = size.width - 112
        guard width >= 64, size.height > 0 else { return [] }
        var result: [Shape] = []
        let names: [CGFloat] = [0.64, 0.48, 0.8, 0.54, 0.72]
        let previews: [CGFloat] = [0.93, 0.7, 0.84, 0.56, 1]
        for row in 0..<Int(ceil(size.height / 84)) {
            let y = CGFloat(row * 84)
            let i = row % names.count
            result.append(Shape(CGRect(x: 16, y: y + 10, width: 64, height: 64), isAvatar: true))
            result.append(Shape(CGRect(x: 96, y: y + 13, width: (width - 48) * names[i], height: 15)))
            result.append(Shape(CGRect(x: size.width - 52, y: y + 15, width: 36, height: 11)))
            result.append(Shape(CGRect(x: 96, y: y + 38, width: width * previews[i], height: 12)))
            if i.isMultiple(of: 2) {
                result.append(Shape(CGRect(x: 96, y: y + 56, width: width * names[i], height: 12)))
            }
        }
        return result
    }
}

/// Geometry only. Neither message identifiers nor content cross the preparation boundary.
struct ChatSkeletonRow {
    enum Kind: Equatable { case bubble, service, sticker(image: CGRect) }
    let kind: Kind
    let height: CGFloat
    let containerSize: CGSize
    let margin: UIEdgeInsets
    let side: MessageSide
    let tail: String
    let radius: String
    let image: Bool
    let avatarWidth: CGFloat
    let showsAvatar: Bool
    let avatarPosition: AvatarPosition

    static func local(_ mapped: ChatDatasourceMappingResult) -> [Self] {
        mapped.datasource.compactMap { item in
            guard let layout = mapped.layoutSnapshot.layout(forPrimary: item.primary) else { return nil }
            let kind: Kind
            var size = layout.messageContainerSize
            switch item.kind {
            case .initial: return nil
            case .system, .date, .unread, .call:
                kind = .service
                size = layout.textInlineViewSize
            case .sticker:
                let image = layout.imagesInlineViewSize == .zero ? size : layout.imagesInlineViewSize
                let area = ChatStickerLayoutPolicy.overlayArea(imageSize: image, markerSize: layout.timeMarkerSize,
                                                               insets: layout.timeMarkerInsets)
                let x = layout.side == .right ? size.width - area.width : 0
                kind = .sticker(image: CGRect(origin: CGPoint(x: x, y: 0), size: image))
            case .attributedText, .emoji: kind = .bubble
            }
            return Self(kind: kind, height: layout.cellSize.height, containerSize: size,
                        margin: layout.messageContainerMargin, side: layout.side, tail: layout.tail,
                        radius: layout.cornerRadius, image: layout.isImageMessage,
                        avatarWidth: layout.avatarSize.width, showsAvatar: item.withAvatar,
                        avatarPosition: layout.avatarPosition)
        }
    }

    /// The sample describes runs of messages, never text or fake datasource records.
    static func sample(context: ChatDatasourceMappingContext, height: CGFloat) -> [Self] {
        let config = context.layoutContext
        let group = context.conversationType == .group
        let top = config.avatarMode == "top"
        let line = (context.bodyTextAttributes[.font] as? UIFont)?.lineHeight ?? 20
        let sample: [(author: Int, fraction: CGFloat, lines: Int)] = [
            (0, 0.41, 1), (1, 0.83, 2), (1, 0.62, 1), (0, 0.77, 2),
            (0, 0.36, 1), (2, 0.7, 0), (1, 0.56, 1), (0, 0.86, 3), (2, 0.65, 2)
        ]
        var rows: [Self] = []
        var remaining = height
        while remaining > 0 {
            let i = rows.count % sample.count
            let item = sample[i]
            let outgoing = item.author == 0
            let incomingGroup = group && !outgoing
            let avatar: CGFloat = incomingGroup ? 32 : 0
            // The archive groups only incoming messages from the same participant in a room.
            let separate = group && outgoing
            let last = separate || i == 0 || sample[i - 1].author != item.author
            let first = separate || i == sample.count - 1 || sample[i + 1].author != item.author
            let width = max(1, min(config.width - 64 - avatar, config.width * item.fraction))
            let image = item.lines == 0
            let rowHeight = image ? min(width, 230) + 8
                : line * CGFloat(item.lines) + 20 + (incomingGroup && first ? line : 0)
            rows.append(Self(kind: .bubble, height: rowHeight,
                containerSize: CGSize(width: width, height: rowHeight),
                margin: UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4),
                side: outgoing ? .right : .left, tail: (top ? first : last) ? config.messageStyle : "no_tail",
                radius: config.cornerRadius, image: image, avatarWidth: avatar,
                showsAvatar: incomingGroup && last,
                avatarPosition: AvatarPosition(horizontal: .cellLeading, vertical: top ? .messageTop : .cellBottom)))
            remaining -= rowHeight
        }
        return rows.reversed()
    }

    static func shapes(rows: [Self], size: CGSize, section: UIEdgeInsets) -> [ChatSkeletonView.Shape] {
        var bottom = size.height
        var result: [ChatSkeletonView.Shape] = []
        for row in rows.reversed() where bottom > 0 {
            let width = size.width - section.horizontal
            bottom -= row.height + section.bottom
            let cell = CGSize(width: width, height: row.height)
            let frame = ChatMessageBubbleGeometry.containerFrame(width: width, size: row.containerSize,
                margin: row.margin, side: row.side, avatarWidth: row.avatarWidth)
            let placed = frame.offsetBy(dx: section.left, dy: bottom)
            switch row.kind {
            case .service:
                let rect = CGRect(x: (size.width - row.containerSize.width) / 2, y: bottom,
                                  width: row.containerSize.width, height: row.containerSize.height)
                result.append(.init(rect, radius: rect.height / 2))
            case .sticker(let image):
                result.append(.init(image.offsetBy(dx: placed.minX, dy: placed.minY), radius: 12))
            case .bubble:
                let radius = ChatMessageBubbleGeometry.radius(tail: row.tail, cornerRadius: row.radius,
                                                              isImageMessage: row.image)
                let shape = ChatBubbleShape(bounds: CGRect(origin: .zero, size: frame.size),
                    radius1: radius.leftUpper, radius2: radius.rightUpper,
                    radius3: radius.rightBottom, radius4: radius.leftBottom,
                    paddingr: ChatMessageBubbleGeometry.tailPadding,
                    side: row.side, topCorner: row.avatarPosition.vertical == .messageTop)
                var transform = shape.transform
                transform.tx = transform.a < 0 ? frame.width : 0
                transform.ty = transform.d < 0 ? frame.height : 0
                let path = CGMutablePath()
                path.addPath(shape.drawPath().cgPath, transform: transform)
                result.append(.init(placed, path: path))
                if let tail = shape.drawTail(name: row.tail) {
                    result.append(.init(placed, path: tail.copy(using: &transform)))
                }
            }
            if row.kind == .bubble && row.showsAvatar && row.avatarWidth > 0 {
                let avatar = ChatMessageBubbleGeometry.avatarFrame(cellSize: cell, size: CGSize(square: row.avatarWidth),
                    position: row.avatarPosition, bubble: frame)
                result.append(.init(avatar.offsetBy(dx: section.left, dy: bottom), isAvatar: true))
            }
            bottom -= section.top
        }
        return result
    }
}
