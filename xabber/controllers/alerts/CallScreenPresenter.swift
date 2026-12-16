//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import Foundation
import XMPPFramework
import UIKit

struct CallScreenPresenter {
    let jid: String
    let owner: String
    let hideAppTabBar: Bool

    public func asyncGetPresenter() -> UIViewController? {
        UIApplication.getTopMostViewController()
    }

    func present(animated: Bool, initiallyMuted: Bool = false, connectedAt: Date? = nil,
                 completion: (() -> Void)?) -> CallScreenViewController? {
        guard let presenter = asyncGetPresenter(), presenter.viewIfLoaded?.window != nil,
              !presenter.isBeingDismissed else { return nil }
        let vc = CallScreenViewController()
        vc.owner = owner
        vc.jid = jid
        vc.micEnabled.accept(!initiallyMuted)
        vc.startCallDate = connectedAt
        vc.modalPresentationStyle = .fullScreen
        vc.shouldHideAppTabBar = hideAppTabBar
        presenter.present(vc, animated: animated, completion: completion)
        return vc
    }
}

final class AudioCallDock: UIView {
    let avatar = UIImageView()
    let name = UILabel()
    let duration = UILabel()
    let dot = UIView()
    let mic = UIButton(type: .system)
    let restore = UIButton(type: .system)
    let hangup = UIButton(type: .system)
    private let info = UIButton(type: .system)
    private var position = CGPoint(x: 1, y: 0)

    init(screen: CallScreenViewController) {
        super.init(frame: .zero)
        accessibilityIdentifier = "call.dock"
        backgroundColor = UIColor(red: 0.08, green: 0.28, blue: 0.25, alpha: 0.97)
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        layer.shadowOpacity = 0.24
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        avatar.contentMode = .scaleAspectFill
        avatar.clipsToBounds = true
        avatar.layer.cornerRadius = 20
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        duration.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        name.textColor = .white
        duration.textColor = .white
        dot.backgroundColor = .systemRed
        dot.layer.cornerRadius = 5
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.borderWidth = 1.5
        dot.isHidden = true
        dot.accessibilityIdentifier = "call.dock.recording"
        dot.isAccessibilityElement = true
        for item in [avatar, name, duration, dot, info, mic, restore, hangup] as [UIView] {
            addSubview(item)
        }
        for button in [mic, restore, hangup] {
            button.tintColor = .white
            button.layer.cornerRadius = 22
            button.backgroundColor = UIColor.white.withAlphaComponent(0.13)
        }
        mic.accessibilityIdentifier = "call.dock.mic"
        mic.accessibilityLabel = L10n.text("calls__recording__microphone", fallback: "Microphone")
        restore.accessibilityIdentifier = "call.dock.restore"
        restore.accessibilityLabel = L10n.text("open", fallback: "Open")
        restore.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        hangup.accessibilityIdentifier = "call.dock.end"
        hangup.accessibilityLabel = L10n.text("stop", fallback: "Stop")
        hangup.backgroundColor = .systemRed
        hangup.setImage(UIImage(systemName: "phone.down.fill"), for: .normal)
        mic.addTarget(screen, action: #selector(screen.toggleDockMic), for: .touchUpInside)
        hangup.addTarget(screen, action: #selector(screen.endDockCall), for: .touchUpInside)
        for button in [info, restore] {
            button.addTarget(screen, action: #selector(screen.restoreAudioCall), for: .touchUpInside)
        }
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateMic(enabled: Bool) {
        mic.setImage(UIImage(systemName: enabled ? "mic.fill" : "mic.slash.fill"), for: .normal)
        mic.isSelected = enabled
        mic.backgroundColor = enabled ? UIColor.white.withAlphaComponent(0.13) : .white
        mic.tintColor = enabled ? .white : .black
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        avatar.frame = CGRect(x: 10, y: 12, width: 40, height: 40)
        let end = bounds.width - 148
        name.frame = CGRect(x: 58, y: 11, width: max(0, end - 62), height: 21)
        dot.frame = CGRect(x: 58, y: 39, width: 10, height: 10)
        duration.frame = CGRect(x: 72, y: 34, width: max(0, end - 74), height: 20)
        duration.adjustsFontSizeToFitWidth = true
        info.frame = CGRect(x: 0, y: 0, width: end, height: 64)
        for (index, button) in [mic, restore, hangup].enumerated() {
            button.frame = CGRect(x: end + CGFloat(index * 48), y: 10, width: 44, height: 44)
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        reposition()
    }

    private var area: CGRect {
        guard let host = superview else { return .zero }
        return host.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 8, dy: 8)
    }

    func reposition() {
        let rect = area
        guard rect.width > 0 else { return }
        let width = min(328, rect.width)
        let next = CGRect(x: rect.minX + position.x * (rect.width - width),
                          y: rect.minY + position.y * max(0, rect.height - 64), width: width, height: 64)
        if frame != next { frame = next }
    }

    func move(by delta: CGPoint) {
        let rect = area
        position.x = min(1, max(0, position.x + delta.x / max(1, rect.width - bounds.width)))
        position.y = min(1, max(0, position.y + delta.y / max(1, rect.height - bounds.height)))
        reposition()
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        move(by: gesture.translation(in: superview))
        gesture.setTranslation(.zero, in: superview)
    }
}
