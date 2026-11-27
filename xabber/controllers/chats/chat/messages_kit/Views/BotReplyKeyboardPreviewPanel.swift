import UIKit

/// Presents a pre-authorized reply snapshot. Selection returns only the opaque
/// ID supplied by the owner, which must revalidate it before sending.
final class BotReplyKeyboardPanel: UIView {
    let grid = BotKeyboardGridView()
    let scrollView = UIScrollView()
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
        addSubview(scrollView)
        scrollView.addSubview(grid)
        backgroundColor = .clear
        scrollView.backgroundColor = .secondarySystemBackground
        scrollView.layer.cornerRadius = 8
    }

    func configure(rows: [[BotKeyboardGridView.Item]], placeholder: String?, onSelect: @escaping (String) -> Void) {
        self.placeholder = placeholder?.isEmpty == false ? placeholder : nil
        grid.configure(rows: rows, onTap: onSelect)
        setNeedsLayout()
        onSizeChange?()
    }

    func toggleExpanded() {
        setExpanded(!isExpanded)
    }

    func resetExpansion() {
        setExpanded(true)
    }

    private func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        scrollView.isHidden = !expanded
        setNeedsLayout()
        onSizeChange?()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        guard isExpanded, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return .zero }
        let gridSize = grid.sizeThatFits(CGSize(width: size.width, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: size.width, height: min(size.height, gridSize.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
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
