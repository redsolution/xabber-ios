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

    init(frame: CGRect = .zero, style: Style = .standard) {
        self.style = style
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        style = .standard
        super.init(coder: coder)
    }

    func configure(rows: [[Item]], onTap: @escaping (String) -> Void) {
        buttons.forEach {
            $0.removeTarget(self, action: #selector(buttonTapped(_:)), for: .touchUpInside)
            $0.removeFromSuperview()
        }
        self.rows = rows.filter { !$0.isEmpty }
        action = onTap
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
                    let surface = UIVisualEffectView(frame: button.bounds)
                    surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    surface.isUserInteractionEnabled = false
                    surface.isAccessibilityElement = false
                    XabberGlassStyle.applySurface(to: surface, cornerStyle: .fixed(12))
                    button.insertSubview(surface, at: 0)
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
        if previousWidth != bounds.width {
            previousWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        _ = arrange(width: bounds.width, apply: true)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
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
        }
        return layout.height
    }
}
