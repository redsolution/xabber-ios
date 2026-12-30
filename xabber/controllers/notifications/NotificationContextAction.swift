import UIKit

enum NotificationContextAction: Equatable {
    case select
    case text(NotificationCopyAction)
    case delete

    var title: String {
        switch self {
        case .select: return L10n.text("common__action__select", fallback: "Select")
        case .text(let action): return action.title
        case .delete: return L10n.text("common__action__delete", fallback: "Delete")
        }
    }

    var symbol: String {
        switch self {
        case .select: return "checkmark.circle"
        case .text(let action): return action.symbol
        case .delete: return "trash"
        }
    }
}

extension NotificationContextTarget {
    var actions: [NotificationContextAction] {
        let textActions = copyTarget == nil ? [] : NotificationCopyAction.allCases.map(NotificationContextAction.text)
        return [.select] + textActions + [.delete]
    }

    @MainActor
    func preview() -> UIViewController {
        guard let copyTarget else { return Self.placeholderPreview() }
        return NotificationCopyAction.preview(copyTarget)
    }

    /// Returning nil allows UIKit to snapshot a reused or revoked cell.
    @MainActor
    static func placeholderPreview() -> UIViewController {
        let controller = UIViewController()
        let icon = UIImageView(image: UIImage(systemName: "bell"))
        icon.contentMode = .center
        icon.tintColor = .secondaryLabel
        icon.backgroundColor = .secondarySystemBackground
        controller.view = icon
        controller.preferredContentSize = CGSize(width: 120, height: 72)
        return controller
    }
}
