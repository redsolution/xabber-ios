import UIKit

/// Pure geometry shared by collection layout preparation and the visible view.
/// The height callback must measure the button at the supplied width without
/// constructing or touching views, so this function can run off the main queue.
enum BotKeyboardGridGeometry {
    struct Layout {
        let frames: [CGRect]
        let height: CGFloat
    }

    static let spacing: CGFloat = 6
    static let minimumWidth: CGFloat = 88
    static let minimumHeight: CGFloat = 44
    static let contentInset: CGFloat = 8

    static func buttonHeight(label: String, width: CGFloat, font: UIFont) -> CGFloat {
        let textWidth = max(1, width - contentInset * 2)
        let textHeight = (label as NSString).boundingRect(
            with: CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil
        ).height
        return ceil(textHeight) + contentInset * 2
    }

    static func layout(rowCounts: [Int], width: CGFloat, rightToLeft: Bool,
                       buttonHeight: (Int, CGFloat) -> CGFloat) -> Layout {
        guard width.isFinite, width > 0, rowCounts.allSatisfy({ $0 >= 0 }) else {
            return Layout(frames: [], height: 0)
        }
        let maxRowCount = rowCounts.max() ?? 0
        guard maxRowCount > 0 else { return Layout(frames: [], height: 0) }
        let columns = max(1, Int(min(CGFloat(maxRowCount), (width + spacing) / (minimumWidth + spacing))))
        var frames: [CGRect] = []
        var index = 0
        var y: CGFloat = 0
        for rowCount in rowCounts {
            var remaining = rowCount
            while remaining > 0 {
                let count = min(columns, remaining)
                let cellWidth = (width - CGFloat(count - 1) * spacing) / CGFloat(count)
                let heights = (index..<(index + count)).map { buttonHeight($0, cellWidth) }
                let height = max(minimumHeight, heights.filter { $0.isFinite && $0 >= 0 }.max() ?? minimumHeight)
                for offset in 0..<count {
                    let column = rightToLeft ? count - 1 - offset : offset
                    frames.append(CGRect(x: CGFloat(column) * (cellWidth + spacing), y: y, width: cellWidth, height: height))
                }
                y += height + spacing
                index += count
                remaining -= count
            }
        }
        return Layout(frames: frames, height: max(0, y - spacing))
    }
}

/// Presents already validated button labels. The owner resolves the opaque IDs
/// against the current message revision when a button is activated.
final class BotKeyboardGridView: UIView {
    enum Style {
        case standard
        case inlineGlass
    }

    struct InlineCornerRadii: Equatable {
        var topLeft: CGFloat = 16
        var topRight: CGFloat = 16
        var bottomLeft: CGFloat = 16
        var bottomRight: CGFloat = 16
    }

    struct Item: Equatable {
        let id: String
        let label: String
        var enabled: Bool = true
        var busy: Bool = false
    }

    private var rows: [[Item]] = []
    private var action: ((String) -> Void)?
    private(set) var buttons: [UIButton] = []
    private var previousWidth: CGFloat = 0
    private let style: Style
    private var inlineSurface: UIVisualEffectView?
    private let inlineSurfaceMask = CAShapeLayer()
    private let inlineSeparators = CAShapeLayer()
    private(set) var inlineCornerRadii = InlineCornerRadii()

    init(frame: CGRect = .zero, style: Style = .standard) {
        self.style = style
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        style = .standard
        super.init(coder: coder)
    }

    private func setupInlineSurfaceIfNeeded() {
        guard case .inlineGlass = style, inlineSurface == nil else { return }
        let surface = UIVisualEffectView(frame: bounds)
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.isUserInteractionEnabled = false
        surface.isAccessibilityElement = false
        XabberGlassStyle.applySurface(to: surface, cornerStyle: .fixed(0))
        insertSubview(surface, at: 0)
        inlineSurface = surface

        inlineSeparators.fillColor = UIColor.clear.cgColor
        inlineSeparators.strokeColor = UIColor.separator.withAlphaComponent(0.4).cgColor
        layer.addSublayer(inlineSeparators)
    }

    func setInlineCornerRadii(topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) {
        func validRadius(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        inlineCornerRadii = InlineCornerRadii(topLeft: validRadius(topLeft), topRight: validRadius(topRight),
                                             bottomLeft: validRadius(bottomLeft), bottomRight: validRadius(bottomRight))
        setNeedsLayout()
    }

    func configure(rows: [[Item]], onTap: @escaping (String) -> Void) {
        buttons.forEach {
            $0.removeTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
            $0.removeFromSuperview()
        }
        self.rows = rows.filter { !$0.isEmpty }
        action = self.rows.isEmpty ? nil : onTap
        if !self.rows.isEmpty { setupInlineSurfaceIfNeeded() }
        buttons = self.rows.flatMap { row in
            row.map { item in
                let button = UIButton(type: .system)
                button.setTitle(item.label, for: .normal)
                button.accessibilityLabel = item.label
                button.titleLabel?.font = .preferredFont(forTextStyle: .body)
                button.titleLabel?.adjustsFontForContentSizeCategory = true
                button.titleLabel?.numberOfLines = 0
                button.titleLabel?.textAlignment = .center
                let inset = BotKeyboardGridGeometry.contentInset
                button.contentEdgeInsets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
                switch style {
                case .standard:
                    button.backgroundColor = .secondarySystemBackground
                    button.layer.cornerRadius = 8
                case .inlineGlass:
                    button.backgroundColor = .clear
                    button.tintColor = .label
                }
                button.isEnabled = item.enabled && !item.busy
                button.addTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
                if item.busy {
                    let indicator = UIActivityIndicatorView(style: .medium)
                    indicator.isUserInteractionEnabled = false
                    indicator.isAccessibilityElement = false
                    indicator.translatesAutoresizingMaskIntoConstraints = false
                    button.addSubview(indicator)
                    NSLayoutConstraint.activate([
                        indicator.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
                        indicator.centerYAnchor.constraint(equalTo: button.centerYAnchor)
                    ])
                    indicator.startAnimating()
                }
                addSubview(button)
                return button
            }
        }
        accessibilityElements = buttons
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        guard bounds.width > 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        return CGSize(width: UIView.noIntrinsicMetric, height: sizeThatFits(bounds.size).height)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        guard size.width.isFinite, size.width > 0 else { return .zero }
        return CGSize(width: size.width, height: arrange(width: size.width, apply: false))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        updateInlineSurfaceCorners()
        if previousWidth != bounds.width {
            previousWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        _ = arrange(width: bounds.width, apply: true)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            inlineSeparators.strokeColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.4).cgColor
        }
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory {
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    @objc private func buttonTapped(_ sender: UIButton) {
        guard sender.isEnabled, let index = buttons.firstIndex(of: sender) else { return }
        let items = rows.flatMap { $0 }
        guard items.indices.contains(index) else { return }
        action?(items[index].id)
    }

    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        let layout = BotKeyboardGridGeometry.layout(
            rowCounts: rows.map(\.count), width: width,
            rightToLeft: effectiveUserInterfaceLayoutDirection == .rightToLeft
        ) { index, cellWidth in
            let button = buttons[index]
            return BotKeyboardGridGeometry.buttonHeight(
                label: button.title(for: .normal) ?? "", width: cellWidth,
                font: button.titleLabel?.font ?? .preferredFont(forTextStyle: .body)
            )
        }
        if apply {
            for (button, frame) in zip(buttons, layout.frames) { button.frame = frame }
            updateInlineSeparators(frames: layout.frames, width: width)
        }
        return layout.height
    }

    private func updateInlineSurfaceCorners() {
        guard let surface = inlineSurface else { return }
        surface.frame = bounds
        let radii = inlineCornerRadii
        if #available(iOS 26.0, *) {
            surface.cornerConfiguration = .corners(topLeftRadius: .fixed(Double(radii.topLeft)),
                                                   topRightRadius: .fixed(Double(radii.topRight)),
                                                   bottomLeftRadius: .fixed(Double(radii.bottomLeft)),
                                                   bottomRightRadius: .fixed(Double(radii.bottomRight)))
        } else {
            let maxRadius = max(0, min(bounds.width, bounds.height) / 2)
            let tl = min(radii.topLeft, maxRadius)
            let tr = min(radii.topRight, maxRadius)
            let bl = min(radii.bottomLeft, maxRadius)
            let br = min(radii.bottomRight, maxRadius)
            let w = bounds.width, h = bounds.height
            let path = UIBezierPath()
            path.move(to: CGPoint(x: tl, y: 0))
            path.addLine(to: CGPoint(x: w - tr, y: 0))
            path.addQuadCurve(to: CGPoint(x: w, y: tr), controlPoint: CGPoint(x: w, y: 0))
            path.addLine(to: CGPoint(x: w, y: h - br))
            path.addQuadCurve(to: CGPoint(x: w - br, y: h), controlPoint: CGPoint(x: w, y: h))
            path.addLine(to: CGPoint(x: bl, y: h))
            path.addQuadCurve(to: CGPoint(x: 0, y: h - bl), controlPoint: CGPoint(x: 0, y: h))
            path.addLine(to: CGPoint(x: 0, y: tl))
            path.addQuadCurve(to: CGPoint(x: tl, y: 0), controlPoint: .zero)
            path.close()
            inlineSurfaceMask.frame = surface.bounds
            inlineSurfaceMask.path = path.cgPath
            surface.layer.mask = inlineSurfaceMask
        }
    }

    private func updateInlineSeparators(frames: [CGRect], width: CGFloat) {
        guard inlineSurface != nil else { return }
        let path = UIBezierPath()
        let rows = Dictionary(grouping: frames, by: { $0.minY }).sorted { $0.key < $1.key }
        for (index, entry) in rows.enumerated() {
            let row = entry.value.sorted { $0.minX < $1.minX }
            for (left, right) in zip(row, row.dropFirst()) {
                let x = (left.maxX + right.minX) / 2
                path.move(to: CGPoint(x: x, y: left.minY))
                path.addLine(to: CGPoint(x: x, y: left.maxY))
            }
            if index + 1 < rows.count, let first = row.first {
                let y = (first.maxY + rows[index + 1].key) / 2
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: width, y: y))
            }
        }
        inlineSeparators.frame = bounds
        inlineSeparators.lineWidth = 1 / max(1, traitCollection.displayScale)
        inlineSeparators.path = path.cgPath
    }
}
