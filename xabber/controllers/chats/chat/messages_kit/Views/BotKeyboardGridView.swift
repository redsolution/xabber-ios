import UIKit

/// Presents already validated button labels. The owner resolves the opaque IDs
/// against the current message revision when a button is activated.
final class BotKeyboardGridView: UIView {
    struct Item: Equatable {
        let id: String
        let label: String
        var enabled: Bool = true
        var busy: Bool = false
    }

    private let spacing: CGFloat = 6
    private let minimumWidth: CGFloat = 88
    private let minimumHeight: CGFloat = 44
    private var rows: [[Item]] = []
    private var action: ((String) -> Void)?
    private(set) var buttons: [UIButton] = []
    private var previousWidth: CGFloat = 0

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
                button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
                button.backgroundColor = .secondarySystemBackground
                button.layer.cornerRadius = 8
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
        let maximumColumns = CGFloat(max(1, buttons.count))
        let columns = max(1, Int(min(maximumColumns, (width + spacing) / (minimumWidth + spacing))))
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var buttonIndex = 0
        var y: CGFloat = 0
        for row in rows {
            var remaining = row.count
            while remaining > 0 {
                let count = min(columns, remaining)
                let cellWidth = (width - CGFloat(count - 1) * spacing) / CGFloat(count)
                let rowButtons = Array(buttons[buttonIndex..<(buttonIndex + count)])
                let height = max(minimumHeight, rowButtons.map { button in
                    let text = button.title(for: .normal) ?? ""
                    let font = button.titleLabel?.font ?? .preferredFont(forTextStyle: .body)
                    let textWidth = max(1, cellWidth - button.contentEdgeInsets.left - button.contentEdgeInsets.right)
                    let textHeight = (text as NSString).boundingRect(
                        with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: [.font: font],
                        context: nil
                    ).height
                    return ceil(textHeight) + button.contentEdgeInsets.top + button.contentEdgeInsets.bottom
                }.max() ?? minimumHeight)
                if apply {
                    for (offset, button) in rowButtons.enumerated() {
                        let column = rtl ? count - 1 - offset : offset
                        button.frame = CGRect(x: CGFloat(column) * (cellWidth + spacing), y: y, width: cellWidth, height: height)
                    }
                }
                y += height + spacing
                buttonIndex += count
                remaining -= count
            }
        }
        return max(0, y - spacing)
    }
}
