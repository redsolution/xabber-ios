import UIKit

/// Presents a pre-authorized reply snapshot. Selection returns only the opaque
/// ID supplied by the owner, which must revalidate it before sending.
final class BotReplyKeyboardPanel: UIView {
    let grid = BotKeyboardGridView()
    let scrollView = UIScrollView()
    let toggleButton = UIButton(type: .system)
    private(set) var placeholder: String?
    private(set) var isExpanded = true
    var onSizeChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        addSubview(toggleButton)
        addSubview(scrollView)
        scrollView.addSubview(grid)
        backgroundColor = .clear
        scrollView.backgroundColor = .secondarySystemBackground
        scrollView.layer.cornerRadius = 8
        let toggleSurface = UIVisualEffectView(frame: toggleButton.bounds)
        toggleSurface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        XabberGlassStyle.applySurface(to: toggleSurface, role: .clearInputSurface,
                                      cornerStyle: .fixed(XabberGlassStyle.cornerRadius), interactive: true)
        toggleSurface.isUserInteractionEnabled = false
        toggleSurface.isAccessibilityElement = false
        toggleButton.insertSubview(toggleSurface, at: 0)
        toggleButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        toggleButton.titleLabel?.adjustsFontForContentSizeCategory = true
        toggleButton.titleLabel?.numberOfLines = 0
        toggleButton.titleLabel?.textAlignment = .center
        toggleButton.addTarget(self, action: #selector(toggleExpanded), for: .touchUpInside)
        updateToggle()
    }

    func configure(rows: [[BotKeyboardGridView.Item]], placeholder: String?, onSelect: @escaping (String) -> Void) {
        self.placeholder = placeholder?.isEmpty == false ? placeholder : nil
        grid.configure(rows: rows, onTap: onSelect)
        setNeedsLayout()
        onSizeChange?()
    }

    @objc private func toggleExpanded() {
        isExpanded.toggle()
        updateToggle()
        setNeedsLayout()
        onSizeChange?()
    }

    private func updateToggle() {
        let label = isExpanded
            ? L10n.text("bot_reply_keyboard_collapse", fallback: "Hide keyboard")
            : L10n.text("bot_reply_keyboard_expand", fallback: "Show keyboard")
        toggleButton.setTitle(label, for: .normal)
        toggleButton.accessibilityLabel = label
        scrollView.isHidden = !isExpanded
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return .zero }
        let header = headerHeight(width: size.width)
        guard isExpanded else { return CGSize(width: size.width, height: min(header, size.height)) }
        let gridSize = grid.sizeThatFits(CGSize(width: size.width, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: size.width, height: min(size.height, header + gridSize.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let headerHeight = min(headerHeight(width: bounds.width), bounds.height)
        toggleButton.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        scrollView.frame = CGRect(x: 0, y: headerHeight, width: bounds.width,
                                  height: max(0, bounds.height - headerHeight))
        let size = grid.sizeThatFits(CGSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude))
        grid.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory != previousTraitCollection?.preferredContentSizeCategory {
            setNeedsLayout()
            onSizeChange?()
        }
    }

    private func headerHeight(width: CGFloat) -> CGFloat {
        let title = toggleButton.title(for: .normal) ?? ""
        let font = toggleButton.titleLabel?.font ?? .preferredFont(forTextStyle: .body)
        let text = (title as NSString).boundingRect(
            with: CGSize(width: max(1, width - 16), height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
        )
        return max(44, ceil(text.height) + 16)
    }
}

#if DEBUG
/// A disabled visual fixture until reply admission and action routing are ready.
final class BotReplyKeyboardPreviewPanel: UIScrollView {
    let grid = BotKeyboardGridView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(grid)
        showsVerticalScrollIndicator = true
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 8
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addSubview(grid)
    }

    func configure(rows: [[String]]) {
        let items = rows.enumerated().map { rowIndex, row in
            row.enumerated().map { columnIndex, label in
                BotKeyboardGridView.Item(id: "\(rowIndex)-\(columnIndex)", label: label, enabled: false)
            }
        }
        grid.configure(rows: items, onTap: { _ in })
        setNeedsLayout()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let gridSize = grid.sizeThatFits(size)
        return CGSize(width: size.width, height: min(size.height, gridSize.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = grid.sizeThatFits(CGSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude))
        grid.frame = CGRect(origin: .zero, size: size)
        contentSize = size
    }
}
#endif
