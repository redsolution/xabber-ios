////
////
////
////  This program is free software; you can redistribute it and/or
////  modify it under the terms of the GNU General Public License as
////  published by the Free Software Foundation; either version 3 of the
////  License.
////
////  This program is distributed in the hope that it will be useful,
////  but WITHOUT ANY WARRANTY; without even the implied warranty of
////  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
////  General Public License for more details.
////
////  You should have received a copy of the GNU General Public License along
////  with this program; if not, write to the Free Software Foundation, Inc.,
////  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
////
////
////

import UIKit

enum LastChatsSpecialMessageVisibilityPolicy {
    static func shouldShowSpecialMessageBanners(
        filter: LastChatsViewController.Filter,
        isSearchActive: Bool
    ) -> Bool {
        filter == .chats && !isSearchActive
    }
}

enum LastChatsBannerStyle {
    static let height: CGFloat = 54
    static let horizontalInset: CGFloat = 16
    static let topGap: CGFloat = 4
    static let spacing: CGFloat = 6
    static var cornerRadius: CGFloat {
        if #available(iOS 26.0, *) { return 26 }
        return 10
    }

    static func apply(to view: UIView) {
        view.backgroundColor = .systemBackground
        view.isOpaque = false
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.16
        view.layer.shadowOffset = CGSize(width: 0, height: 3)
        view.layer.shadowRadius = 8
    }

    static func updateShadowPath(for view: UIView) {
        view.layer.shadowPath = UIBezierPath(roundedRect: view.bounds, cornerRadius: view.layer.cornerRadius).cgPath
    }

    static func configureCloseButton(_ button: UIButton) {
        AudioPlayerBarIconButtonStyle.setSystemIcon(
            named: "xmark", pointSize: AudioPlayerBarIconButtonStyle.compactXmarkPointSize, on: button
        )
        button.tintColor = .secondaryLabel
    }
}

final class LastChatsNotificationBannerView: UIView {
    private let openButton = UIControl()
    private let closeButton = AudioPlayerBarIconButtonStyle.makeButton()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let avatarStrip = UIView()
    private let avatarStripWidth: CGFloat = 56
    private var displayedAvatars: [AvatarStructItem] = []
    private var displayedMask: String?

    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: LastChatsBannerStyle.height)
    }

    init(identifier: String) {
        super.init(frame: .zero)
        isHidden = true
        accessibilityIdentifier = "\(identifier).banner"
        openButton.accessibilityIdentifier = "\(identifier).open"
        closeButton.accessibilityIdentifier = "\(identifier).close"
        LastChatsBannerStyle.apply(to: self)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        LastChatsBannerStyle.updateShadowPath(for: self)
    }

    func configure(title: String, subtitle: String, avatars: [AvatarStructItem]) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        openButton.accessibilityLabel = [title, subtitle].joined(separator: ". ")
        closeButton.accessibilityLabel = "Close".localizeString(id: "close", arguments: [])
        updateAvatars(Array(avatars.prefix(3)))
        if isHidden { isHidden = false }
    }

    private func setup() {
        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.isAccessibilityElement = true
        openButton.accessibilityTraits = .button
        openButton.addTarget(self, action: #selector(open), for: .touchUpInside)
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        LastChatsBannerStyle.configureCloseButton(closeButton)

        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.font = UIFontMetrics(forTextStyle: .footnote)
            .scaledFont(for: .systemFont(ofSize: 12))
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 2
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let labels = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        labels.axis = .vertical
        labels.spacing = 1
        let content = UIStackView(arrangedSubviews: [avatarStrip, labels])
        content.translatesAutoresizingMaskIntoConstraints = false
        content.alignment = .center
        content.spacing = 10
        content.isUserInteractionEnabled = false

        addSubview(openButton)
        addSubview(closeButton)
        openButton.addSubview(content)

        // A hidden arranged view can collapse even when its labels need more room.
        let topPadding = content.topAnchor.constraint(greaterThanOrEqualTo: openButton.topAnchor, constant: 4)
        let bottomPadding = content.bottomAnchor.constraint(lessThanOrEqualTo: openButton.bottomAnchor, constant: -4)
        topPadding.priority = .defaultHigh
        bottomPadding.priority = .defaultHigh
        NSLayoutConstraint.activate([
            openButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            openButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor),
            openButton.topAnchor.constraint(equalTo: topAnchor),
            openButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: AudioPlayerBarIconButtonStyle.buttonSize),
            closeButton.heightAnchor.constraint(equalTo: closeButton.widthAnchor),
            content.leadingAnchor.constraint(equalTo: openButton.leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: openButton.trailingAnchor, constant: -4),
            content.centerYAnchor.constraint(equalTo: openButton.centerYAnchor),
            topPadding,
            bottomPadding,
            avatarStrip.widthAnchor.constraint(equalToConstant: avatarStripWidth),
            avatarStrip.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    private func updateAvatars(_ avatars: [AvatarStructItem]) {
        let maskName = AccountMasksManager.shared.load()
        guard displayedAvatars != avatars || displayedMask != maskName else { return }
        displayedAvatars = avatars
        displayedMask = maskName
        avatarStrip.subviews.forEach { $0.removeFromSuperview() }
        let visibleWidth = avatars.isEmpty ? 0 : 32 + CGFloat(avatars.count - 1) * 12
        let leadingOffset = (avatarStripWidth - visibleWidth) / 2
        let mask = maskName == "square" ? nil : UIImage(named: AccountMasksManager.shared.mask32pt)
        let outerMask = mask?.resize(targetSize: CGSize(square: 32))
        let innerMask = mask?.resize(targetSize: CGSize(square: 30))
        for (index, avatar) in avatars.enumerated().reversed() {
            let container = UIView(frame: CGRect(x: leadingOffset + CGFloat(index) * 12, y: 0, width: 32, height: 32))
            container.backgroundColor = .systemBackground
            if let outerMask { container.mask = UIImageView(image: outerMask) }
            let imageView = UIImageView(frame: container.bounds.insetBy(dx: 1, dy: 1))
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            if let innerMask { imageView.mask = UIImageView(image: innerMask) }
            imageView.image = UIImageView.getDefaultAvatar(for: avatar.name, owner: avatar.owner, size: 30)
            container.addSubview(imageView)
            avatarStrip.addSubview(container)

            let applyImage: (UIImage?) -> Void = { [weak imageView] image in
                if let image { imageView?.image = image }
            }
            if avatar.isGroup {
                DefaultAvatarManager.shared.getGroupAvatar(
                    url: avatar.url, userId: avatar.uuid, jid: avatar.jid, owner: avatar.owner,
                    size: 30, callback: applyImage
                )
            } else {
                DefaultAvatarManager.shared.getAvatar(
                    url: avatar.url, jid: avatar.jid, owner: avatar.owner, size: 30, callback: applyImage
                )
            }
        }
    }

    @objc private func open() { onOpen?() }
    @objc private func close() { onClose?() }
}

extension LastChatsViewController {
    var allowsPinnedNotificationBanners: Bool {
        !archivedMode && LastChatsSpecialMessageVisibilityPolicy.shouldShowSpecialMessageBanners(
            filter: filter.value,
            isSearchActive: bottomSearchHostView.isExpanded
        )
    }

    func installPinnedBannersIfNeeded() {
        guard pinnedBannerStack.superview == nil else { return }
        pinnedVoicePlayerView.delegate = self
        contactRequestBanner.onOpen = { [weak self] in
            self?.leftMenuSelectRootCategoryDelegate?.selectRootScreenAndCategory(
                screen: "contacts", category: "show_all_contacts"
            )
        }
        groupInviteBanner.onOpen = { [weak self] in
            self?.leftMenuSelectRootCategoryDelegate?.selectRootScreenAndCategory(
                screen: "groups", category: "show_all_invites"
            )
        }
        contactRequestBanner.onClose = { [weak self] in self?.dismissPinnedNotification(.contact) }
        groupInviteBanner.onClose = { [weak self] in self?.dismissPinnedNotification(.invite) }

        view.addSubview(pinnedBannerStack)
        let safeArea = view.safeAreaLayoutGuide
        let notificationWidth = contactRequestBanner.widthAnchor.constraint(
            equalTo: view.widthAnchor, constant: -2 * LastChatsBannerStyle.horizontalInset
        )
        notificationBannerWidthConstraint = notificationWidth
        NSLayoutConstraint.activate([
            pinnedBannerStack.topAnchor.constraint(equalTo: safeArea.topAnchor, constant: LastChatsBannerStyle.topGap),
            pinnedBannerStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pinnedVoicePlayerView.widthAnchor.constraint(
                equalTo: view.widthAnchor, constant: -2 * LastChatsBannerStyle.horizontalInset
            ),
            notificationWidth,
            groupInviteBanner.widthAnchor.constraint(equalTo: contactRequestBanner.widthAnchor)
        ])
        updatePinnedNotificationBanners()
    }

    func updatePinnedBannerGeometry(using cell: UITableViewCell? = nil) {
        guard pinnedBannerStack.superview != nil,
              let cell = cell ?? tableView.visibleCells.first,
              cell.bounds.width > 0 else { return }
        let frame = cell.convert(cell.bounds, to: view)
        notificationBannerWidthConstraint?.constant = frame.width - view.bounds.width
        if cell.layer.cornerRadius > 0 {
            for banner in pinnedBannerStack.arrangedSubviews where banner.layer.cornerRadius != cell.layer.cornerRadius {
                banner.layer.cornerRadius = cell.layer.cornerRadius
                banner.setNeedsLayout()
            }
        }
    }

    func updatePinnedNotificationBanners() {
        guard isViewLoaded, pinnedBannerStack.superview != nil else { return }
        let items = allowsPinnedNotificationBanners ? notificationBannerItems : []
        for banner in [contactRequestBanner, groupInviteBanner] {
            banner.alpha = datasourceShowsSkeleton ? 0 : 1
        }
        if datasourceShowsSkeleton {
            // Reserve the stack slots without loading names, avatars or actions.
            contactRequestBanner.isHidden = !items.contains { $0.specialMessageKind == .contact }
            groupInviteBanner.isHidden = !items.contains { $0.specialMessageKind == .invite }
            return
        }
        if let contact = items.first(where: { $0.specialMessageKind == .contact }) {
            configureNotificationBanner(contactRequestBanner, with: contact)
        } else {
            contactRequestBanner.isHidden = true
        }
        if let invite = items.first(where: { $0.specialMessageKind == .invite }) {
            configureNotificationBanner(groupInviteBanner, with: invite)
        } else {
            groupInviteBanner.isHidden = true
        }
    }

    var recentsSectionTop: CGFloat {
        guard tableView.style == .insetGrouped else { return 0 }
        // UIKit can omit the header rect before the first reload.
        let headerEnd = tableView.numberOfSections > 0 ? tableView.rectForHeader(inSection: 0).maxY : 0
        return headerEnd > 0 ? headerEnd : 35
    }

    func pinnedBannerBottomGap(height: CGFloat) -> CGFloat {
        height > 0 ? LastChatsBannerStyle.topGap + height + LastChatsBannerStyle.spacing : 0
    }

    func updateTableInsetsForPinnedBanners() {
        guard pinnedBannerStack.superview != nil else { return }
        let height = pinnedBannerStack.bounds.height
        let firstSection = (0..<tableView.numberOfSections).first { tableView.numberOfRows(inSection: $0) > 0 }
        let firstRowTop = firstSection.map {
            tableView.rectForRow(at: IndexPath(row: 0, section: $0)).minY
        } ?? (datasourceShowsSkeleton ? recentsSectionTop : 0)
        let topInset = max(0, pinnedBannerBottomGap(height: height) - firstRowTop)
        let insetDelta = topInset - tableView.contentInset.top
        if abs(insetDelta) > 0.5 {
            let previousY = tableView.contentOffset.y
            tableView.contentInset.top = topInset
            let minimumY = -tableView.adjustedContentInset.top
            let maximumY = max(
                minimumY,
                tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
            )
            tableView.contentOffset.y = LastChatsPinnedBannerInsetPolicy.adjustedContentOffsetY(
                currentY: previousY, insetDelta: insetDelta, minimumY: minimumY, maximumY: maximumY
            )
        }
        if tableView.verticalScrollIndicatorInsets.top != topInset {
            tableView.verticalScrollIndicatorInsets.top = topInset
        }
        updatePinnedBannerPosition()
    }

    func updatePinnedBannerPosition() {
        guard pinnedBannerStack.superview != nil else { return }
        // At the top the cards follow the list's rubber band. On upward scroll they stay under the bar.
        let displacement = max(0, -tableView.adjustedContentInset.top - tableView.contentOffset.y)
        if pinnedBannerStack.transform.ty != displacement {
            pinnedBannerStack.transform = CGAffineTransform(translationX: 0, y: displacement)
        }
    }
}
