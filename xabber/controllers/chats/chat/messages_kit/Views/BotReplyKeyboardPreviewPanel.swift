#if DEBUG
import UIKit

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
