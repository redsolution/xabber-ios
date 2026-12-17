import UIKit

/// A sibling of the scroll view. Only the gradient moves, never the mask.
final class ChatSkeletonView: UIView {
    enum Tone: CaseIterable {
        case incoming, outgoing

        func color(in palette: AppearancePalette) -> UIColor {
            switch self {
            case .incoming: return palette.incomingBubble.uiColor
            case .outgoing: return palette.outgoingBubble.uiColor
            }
        }
    }

    struct Shape {
        enum Avatar { case recents, message }

        let frame: CGRect
        let path: CGPath?
        let avatar: Avatar?
        let tone: Tone

        init(_ frame: CGRect, radius: CGFloat = 6, avatar: Avatar? = nil,
             path: CGPath? = nil, tone: Tone = .outgoing) {
            self.frame = frame
            self.tone = tone
            self.avatar = avatar
            self.path = avatar != nil ? nil : path ?? UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: frame.size), cornerRadius: radius
            ).cgPath
        }
    }

    private(set) var recentsCards: [CALayer] = []
    private let surface = CALayer()
    private let fill = CALayer()
    private let gradient = CAGradientLayer()
    private var shimmerStart: CFTimeInterval?
    private var shimmerWidth: CGFloat = 0
    private var shimmerRTL = false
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
                     UIAccessibility.reduceMotionStatusDidChangeNotification, .appearanceDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged(_:)),
                                                   name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    static func viewport(of scroll: UIScrollView) -> CGRect {
        scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: scroll.superview)
    }

    func show(over scroll: UIScrollView, frame: CGRect, shapes: [Shape], cards: [CGRect] = []) {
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
        self.frame = frame
        recentsCards.forEach { $0.removeFromSuperlayer() }
        recentsCards = cards.enumerated().map { index, rect in
            let card = CALayer()
            card.frame = rect
            card.cornerRadius = LastChatsBannerStyle.cornerRadius
            card.cornerCurve = .continuous
            if index == cards.count - 1 {
                card.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            }
            layer.insertSublayer(card, below: surface)
            return card
        }
        drawMask()
        refreshAnimation()
    }

    func hide() {
        guard superview != nil || scrollView != nil else { return }
        gradient.removeAllAnimations()
        shimmerStart = nil
        if let originalInteraction, let scrollView {
            scrollView.isScrollEnabled = originalInteraction.scroll
            scrollView.isUserInteractionEnabled = originalInteraction.interaction
            scrollView.accessibilityElementsHidden = originalInteraction.accessibilityHidden
        }
        scrollView = nil
        originalInteraction = nil
        recentsCards.forEach { $0.removeFromSuperlayer() }
        recentsCards.removeAll()
        shapes.removeAll()
        fill.sublayers = nil
        silhouette.sublayers = nil
        removeFromSuperview()
    }

    private func drawMask() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        surface.frame = bounds
        fill.frame = bounds
        let document = AppearanceSettingsStore()?.load()
            ?? AppearanceSettingsDocument(profile: .default(accent: .systemBlue))
        let palette = AppearanceResolver.resolve(document: document, traitStyle: traitCollection.userInterfaceStyle).palette
        // Keep a visible difference even for white or black custom accents.
        let dark = traitCollection.userInterfaceStyle == .dark
        let accent = palette.accent
        func recentsColor(_ base: Double, _ weight: Double) -> CGColor {
            AppearanceColor(red: base + weight * accent.red, green: base + weight * accent.green,
                            blue: base + weight * accent.blue).uiColor.cgColor
        }
        if !recentsCards.isEmpty {
            let background = recentsColor(dark ? 0.09 : 0.92, 0.07)
            recentsCards.forEach { $0.backgroundColor = background }
        }
        // The shared mask clips all tints and the single highlight. A bubble and
        // its tail share a fill, so their overlap never gets a darker seam.
        fill.sublayers = Tone.allCases.compactMap { tone in
            let areas = CGMutablePath()
            for shape in shapes where shape.tone == tone { areas.addRect(shape.frame) }
            guard !areas.isEmpty else { return nil }
            let tint = CAShapeLayer()
            tint.frame = bounds
            tint.path = areas
            if recentsCards.isEmpty {
                tint.fillColor = tone.color(in: palette).cgColor
                tint.opacity = tone == .outgoing && dark ? 0.40 : 0.62
            } else {
                tint.fillColor = recentsColor(dark ? 0.32 : 0.57, 0.21)
            }
            return tint
        }
        silhouette.frame = bounds
        let waveWidth = bounds.width * 0.35
        gradient.frame = CGRect(x: -waveWidth, y: 0, width: waveWidth, height: bounds.height)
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
            let name = shape.avatar == .recents ? masks.mask56pt : masks.mask32pt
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
        refreshAnimation()
    }

    @objc private func environmentChanged(_ note: Notification) {
        if note.name == .appearanceDidChange {
            if isInstalled { drawMask() }
        } else if note.name == UIApplication.willResignActiveNotification {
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
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        guard animationCount == 0 || shimmerWidth != bounds.width || shimmerRTL != rtl else { return }
        shimmerWidth = bounds.width
        shimmerRTL = rtl
        let wave = CABasicAnimation(keyPath: "position.x")
        let start = -gradient.bounds.width / 2
        let end = bounds.width - start
        wave.fromValue = rtl ? end : start
        wave.toValue = rtl ? start : end
        wave.duration = 1.5
        wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let group = CAAnimationGroup()
        // Keep the same phase when navigation changes the viewport or reattaches the view.
        let startTime = shimmerStart ?? gradient.convertTime(CACurrentMediaTime(), from: nil)
        shimmerStart = startTime
        group.beginTime = startTime
        group.animations = [wave]
        group.duration = 1.8
        group.repeatCount = .infinity
        gradient.add(group, forKey: "chat.skeleton.shimmer")
    }

    static func recents(size: CGSize, sectionTop: CGFloat = 0, banners: [CGRect] = []) -> [Shape] {
        let width = size.width - 112
        guard width >= 64, size.height > sectionTop else { return [] }
        var result: [Shape] = []
        for banner in banners {
            let y = banner.minY
            let textWidth = size.width - 130
            result.append(Shape(CGRect(x: 24, y: y + 11, width: 32, height: 32), avatar: .recents))
            result.append(Shape(CGRect(x: 78, y: y + 10, width: textWidth * 0.68, height: 13)))
            result.append(Shape(CGRect(x: 78, y: y + 30, width: textWidth, height: 11)))
            result.append(Shape(CGRect(x: size.width - 40, y: y + 16, width: 22, height: 22), radius: 11))
        }
        let names: [CGFloat] = [0.64, 0.48, 0.8, 0.54, 0.72]
        let previews: [CGFloat] = [0.93, 0.7, 0.84, 0.56, 1]
        for row in 0..<Int(ceil((size.height - sectionTop) / 84)) {
            let y = sectionTop + CGFloat(row * 84)
            let i = row % names.count
            result.append(Shape(CGRect(x: 16, y: y + 10, width: 64, height: 64), avatar: .recents))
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

/// Historical rows remain anchored at the composer. Supplement only the gap
/// above the oldest measured row, including any date separator it already has.
struct ChatSkeletonComposition {
    let local: [ChatSkeletonRow]
    let rows: [ChatSkeletonRow]
    let bottom: CGFloat
    private let targetIndex: Int?

    /// Retain the measured heights until text has been reflowed. Rebuild only
    /// the supplemental rows and the placement of the original archive window.
    func resized(context: ChatDatasourceMappingContext, height: CGFloat,
                 section: UIEdgeInsets, alignment: ChatOpeningAlignmentPolicy) -> Self {
        Self(local: local.map { $0.fitting(width: context.layoutContext.width) },
             context: context, height: height, section: section,
             targetIndex: targetIndex, alignment: alignment)
    }

    init(local: [ChatSkeletonRow], context: ChatDatasourceMappingContext,
         height: CGFloat, section: UIEdgeInsets, targetIndex: Int? = nil,
         alignment: ChatOpeningAlignmentPolicy = .bottom) {
        self.local = local
        self.targetIndex = targetIndex
        if let index = targetIndex, local.indices.contains(index), alignment != .bottom {
            let below = local[index...].reduce(CGFloat.zero) { $0 + $1.height + section.vertical }
            let targetY = alignment.relativeY(height: height, targetHeight: local[index].height, insets: .zero)
            bottom = max(height, targetY + below - section.top)
        } else {
            bottom = height
        }
        let occupied = local.reduce(CGFloat.zero) { $0 + $1.height + section.vertical }
        guard occupied < bottom else {
            rows = local
            return
        }
        let oldest = local.first { $0.kind != .service }
        let older = ChatSkeletonRow.sample(context: context, height: bottom - occupied,
                                           section: section, before: oldest?.side)
        rows = older + local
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

    fileprivate func fitting(width: CGFloat) -> Self {
        let available = max(1, width - margin.horizontal - avatarWidth)
        guard containerSize.width > available else { return self }
        let fittedKind: Kind
        if case .sticker(let image) = kind {
            let scale = available / containerSize.width
            fittedKind = .sticker(image: image.applying(CGAffineTransform(scaleX: scale, y: scale)))
        } else {
            fittedKind = kind
        }
        return Self(kind: fittedKind, height: height,
                    containerSize: CGSize(width: available, height: containerSize.height),
                    margin: margin, side: side, tail: tail, radius: radius, image: image,
                    avatarWidth: avatarWidth, showsAvatar: showsAvatar, avatarPosition: avatarPosition)
    }

    static func local(_ mapped: ChatDatasourceMappingResult) -> [Self] {
        localWindow(mapped, target: nil).rows
    }

    static func localWindow(_ mapped: ChatDatasourceMappingResult, target: String?) -> (rows: [Self], index: Int?) {
        var index: Int?
        var count = 0
        let rows: [Self] = mapped.datasource.compactMap { item in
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
            if target == item.primary { index = count }
            count += 1
            return Self(kind: kind, height: layout.cellSize.height, containerSize: size,
                        margin: layout.messageContainerMargin, side: layout.side, tail: layout.tail,
                        radius: layout.cornerRadius, image: layout.isImageMessage,
                        avatarWidth: layout.avatarSize.width, showsAvatar: item.withAvatar,
                        avatarPosition: layout.avatarPosition)
        }
        return (rows, index)
    }

    /// The sample describes runs of messages, never text or fake datasource records.
    static func sample(context: ChatDatasourceMappingContext, height: CGFloat,
                       section: UIEdgeInsets = .zero, before side: MessageSide? = nil) -> [Self] {
        let config = context.layoutContext
        let group = context.conversationType == .group
        let top = config.avatarMode == "top"
        let line = (context.bodyTextAttributes[.font] as? UIFont)?.lineHeight ?? 20
        let sample: [(author: Int, fraction: CGFloat, lines: Int)] = [
            (0, 0.41, 1), (1, 0.53, 1), (1, 0.76, 2), (0, 0.67, 2),
            (0, 0.32, 1), (2, 0.62, 0), (1, 0.44, 1), (0, 0.81, 3),
            (2, 0.65, 2), (2, 0.39, 1), (0, 0.58, 1), (1, 0.72, 2)
        ]
        var rows: [Self] = []
        var remaining = height
        // Start on the opposite side to avoid joining a measured author run.
        let start = side == .right ? 1 : 0
        while remaining > 0 {
            let i = (start + rows.count) % sample.count
            let item = sample[i]
            let outgoing = item.author == 0
            let incomingGroup = group && !outgoing
            let avatar: CGFloat = incomingGroup ? 32 : 0
            // The archive groups only incoming messages from the same participant in a room.
            let separate = group && outgoing
            let last = separate || i == 0 || sample[i - 1].author != item.author
            let first = separate || i == sample.count - 1 || sample[i + 1].author != item.author
            let image = item.lines == 0
            let width = max(1, min(config.width - 64 - avatar, min(config.width, image ? 460 : 600) * item.fraction))
            let rowHeight = image ? (width * 0.7).rounded() + 8
                : line * CGFloat(item.lines) + 20 + (incomingGroup && first ? line : 0)
            rows.append(Self(kind: .bubble, height: rowHeight,
                containerSize: CGSize(width: width, height: rowHeight),
                margin: UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4),
                side: outgoing ? .right : .left, tail: (top ? first : last) ? config.messageStyle : "no_tail",
                radius: config.cornerRadius, image: image, avatarWidth: avatar,
                showsAvatar: incomingGroup && last,
                avatarPosition: AvatarPosition(horizontal: .cellLeading, vertical: top ? .messageTop : .cellBottom)))
            remaining -= rowHeight + section.vertical
        }
        return rows.reversed()
    }

    static func shapes(rows: [Self], size: CGSize, section: UIEdgeInsets, alignedBottom: CGFloat? = nil) -> [ChatSkeletonView.Shape] {
        var bottom = alignedBottom ?? size.height
        var result: [ChatSkeletonView.Shape] = []
        for row in rows.reversed() where bottom > 0 {
            let width = size.width - section.horizontal
            bottom -= row.height + section.bottom
            if bottom >= size.height {
                bottom -= section.top
                continue
            }
            let cell = CGSize(width: width, height: row.height)
            let frame = ChatMessageBubbleGeometry.containerFrame(width: width, size: row.containerSize,
                margin: row.margin, side: row.side, avatarWidth: row.avatarWidth)
            let placed = frame.offsetBy(dx: section.left, dy: bottom)
            let tone: ChatSkeletonView.Tone = row.side == .left ? .incoming : .outgoing
            switch row.kind {
            case .service:
                let rect = CGRect(x: (size.width - row.containerSize.width) / 2, y: bottom,
                                  width: row.containerSize.width, height: row.containerSize.height)
                result.append(.init(rect, radius: rect.height / 2, tone: .outgoing))
            case .sticker(let image):
                result.append(.init(image.offsetBy(dx: placed.minX, dy: placed.minY), radius: 12, tone: tone))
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
                result.append(.init(placed, path: path, tone: tone))
                if let tail = shape.drawTail(name: row.tail) {
                    result.append(.init(placed, path: tail.copy(using: &transform), tone: tone))
                }
            }
            if row.kind == .bubble && row.showsAvatar && row.avatarWidth > 0 {
                let avatar = ChatMessageBubbleGeometry.avatarFrame(cellSize: cell, size: CGSize(square: row.avatarWidth),
                    position: row.avatarPosition, bubble: frame)
                result.append(.init(avatar.offsetBy(dx: section.left, dy: bottom), avatar: .message, tone: tone))
            }
            bottom -= section.top
        }
        return result
    }
}
