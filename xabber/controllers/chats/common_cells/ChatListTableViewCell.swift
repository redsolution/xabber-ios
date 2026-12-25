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
import UIKit
import MaterialComponents.MDCPalettes
import Kingfisher

class ChatListTableViewCell: UITableViewCell {
    static let cellName = "ChatListTableViewCell"

    let miniAppBadge: UIView = {
        let view = UIView()
        view.layer.cornerRadius = 10
        view.layer.masksToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()

    let miniAppLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 13)
        label.textColor = .white
        label.textAlignment = .center
        label.isAccessibilityElement = false
        return label
    }()

    let miniAppButton: UIButton = {
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = "chat-list.bot-mini-app"
        button.accessibilityLabel = L10n.text("mini_app_open", fallback: "Open mini app")
        button.isHidden = true
        return button
    }()

    private var miniAppAction: (() -> Void)?

    func setMiniAppAction(color: UIColor? = nil, _ action: (() -> Void)?) {
        miniAppAction = action
        miniAppBadge.backgroundColor = color
        miniAppButton.isHidden = action == nil
    }

    @objc private func miniAppButtonTapped() {
        miniAppAction?()
    }

    private struct LocalizedFormatters {
        let revision: UInt64
        let time: DateFormatter
        let weekday: DateFormatter
        let monthDay: DateFormatter
        let fullDate: DateFormatter
    }

    private static let formatterLock = NSLock()
    private static var cachedLocalizedFormatters: LocalizedFormatters?

    private static var localizedFormatters: LocalizedFormatters {
        let factory = L10n.formatters
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if let cachedLocalizedFormatters,
           cachedLocalizedFormatters.revision == factory.revision {
            return cachedLocalizedFormatters
        }

        let time = factory.dateFormatter()
        time.setLocalizedDateFormatFromTemplate("j:mm")
        let weekday = factory.dateFormatter()
        weekday.setLocalizedDateFormatFromTemplate("E")
        let monthDay = factory.dateFormatter()
        monthDay.setLocalizedDateFormatFromTemplate("MMMdd")
        let fullDate = factory.dateFormatter()
        fullDate.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        let formatters = LocalizedFormatters(
            revision: factory.revision,
            time: time,
            weekday: weekday,
            monthDay: monthDay,
            fullDate: fullDate
        )
        cachedLocalizedFormatters = formatters
        return formatters
    }
    
    public var badgeColor : UIColor = UIColor(red: 0, green: 0.478, blue: 1, alpha: 1.0)
    public var badgeColorHighlighted : UIColor = .darkGray
    public var badgeFontSize : Float = 13.0
    public var badgeTextStyle: UIFont.TextStyle?
    public var badgeTextColor: UIColor?
    public var badgeRadius : Float = 20
    public var badgeOffset = CGPoint(x:12, y:10)
    public var subBadgeOffset: CGFloat = 30
    
    
    let stack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.distribution = .fill
        
        return stack
    }()
    
    let infoStack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .vertical
        stack.distribution = .fill
        stack.spacing = 0
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 2, bottom: 2, left: 96, right: 4)
        
        return stack
    }()
    
    let usernameStack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .horizontal
        stack.alignment = .trailing
        stack.spacing = 8
        
        return stack
    }()
    
    let topStack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .horizontal
        stack.spacing = 4
        stack.distribution = .fill
        stack.alignment = .center
        
        return stack
    }()
    
    let bottomStack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .horizontal
        stack.alignment = .top
        stack.spacing = 8
        stack.distribution = .fill
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 0, bottom: 0, left: 0, right: 8)

        return stack
    }()
    
    var badgeStack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.distribution = .fill
        
        return stack
    }()
    
    let labelsStack: UIStackView = {
        let stack = UIStackView()
        
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        
        return stack
    }()
    
    let userImageView: UIView = {
        let view = UIView()
        
        view.backgroundColor = .clear
        
        return view
    }()
    
    let avatarView: UIImageView = {
        let view = UIImageView()
        if let image = UIImage(named: AccountMasksManager.shared.mask56pt)?.upscale(dimension: 64), AccountMasksManager.shared.load() != "square" {
            view.mask = UIImageView(image: image)
        } else {
            view.mask = nil
        }
        view.contentMode = .scaleAspectFill
        
        view.backgroundColor = MDCPalette.grey.tint200
        
        return view
    }()
    
    let statusIndicator: RoundedStatusView = {
        let view = RoundedStatusView()

        view.border(1)
        view.setStatus(status: .offline, entity: .contact)
        
        return view
    }()
    
    let usernameLabel: UILabel = {
        let label = UILabel()
        
        label.textColor = .label//UIColor(red: 33/255, green: 33/255, blue: 33/255, alpha:1)

        label.font = UIFont.systemFont(ofSize: 17, weight: .medium)
        
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        
        return label
    }()
    
    let subtitleLabel: UILabel = {
        let label = UILabel()
        
        label.textColor = MDCPalette.grey.tint800
        label.font = UIFont.systemFont(ofSize: 14)
        
        return label
    }()
    
    let messageLabel: UILabel = {
        let label = UILabel()
        
//            label.backgroundColor = .white
        
        label.lineBreakMode = .byWordWrapping
        label.font = UIFont.systemFont(ofSize: 14, weight: .regular)
        label.textColor = UIColor(red: 33/255, green: 33/255, blue: 33/255, alpha:1)
        
        return label
    }()
    
    let dateLabel: UILabel = {
        let label = UILabel()
        
//            label.backgroundColor = .white
        label.textColor = UIColor(red:0.56, green:0.56, blue:0.58, alpha:1)
        label.font = UIFont.systemFont(ofSize: 14)
        label.textAlignment = .right
        
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        
        return label
    }()
    
    let unreadLabel: UILabel = {
        let label = UILabel()
        
        label.backgroundColor = MDCPalette.green.tint700 | .systemGreen//UIColor(red:0.11, green:0.37, blue:0.13, alpha:1)
        
        return label
    }()
    
    let syncedIndicator: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.image = imageLiteral( "smallcircle.filled.circle.fill")
        view.tintColor = MDCPalette.grey.tint500 | .systemGray
        
        return view
    }()
    
    let muteIndicator: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.image = imageLiteral( "speaker.slash.fill")
        view.tintColor = MDCPalette.grey.tint500 | .systemGray
        
        return view
    }()
    
    let encryptedIndicator: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.image = imageLiteral("lock.fill")
        view.tintColor = MDCPalette.green.tint700 | .systemGreen
        view.isHidden = true
        
        return view
    }()
    
    let deliveryIndicator: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        return view
    }()
    
    let pinnedIndicator: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.image = imageLiteral("pin.circle")
        view.tintColor = MDCPalette.grey.tint500 | .systemGray
        
        return view
    }()
    
    let errorIndicator: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.image = imageLiteral("exclamationmark.circle.fill")
        view.tintColor = MDCPalette.red.tint700 | .systemRed
        
        return view
    }()
    
    let accountIndicator: UIView = {
        let view = UIView()
        
        view.backgroundColor = .clear
        
        return view
    }()
    
    let badgeView: UIButton = {
        let view = UIButton()
        
        view.contentEdgeInsets = UIEdgeInsets(square: 4)
        view.layer.cornerRadius = 10
        view.backgroundColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        view.layer.masksToBounds = true
        view.setTitleColor(.white, for: .normal)
        view.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .regular)
        
        return view
    }()
    
    let subBadgeView: UIButton = {
        let view = UIButton()
        
        view.layer.cornerRadius = 10
        view.backgroundColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        view.layer.masksToBounds = true
        view.setTitleColor(.white, for: .normal)
        view.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .regular)
        
        return view
    }()

    let mentionBadgeView: UIButton = {
        let view = UIButton()

        let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
        view.setImage(UIImage(systemName: "at.circle.fill", withConfiguration: config), for: .normal)
        view.tintColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        view.contentEdgeInsets = .zero
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "chat-row-unread-mention-badge"

        return view
    }()
    
    let verificationBadgeView: UIButton = {
        let view = UIButton()
        
        view.layer.cornerRadius = 10
        view.layer.masksToBounds = true
        view.tintColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        
        return view
    }()
    
    public var badgeString: String = ""
    private var avatarRequestKey: String?
    private var appliedAvatarRequestKey: String?
    private var avatarIdentityKey: String?
    private var defaultAvatarImage: UIImage?
    private var statusIndicatorWidthConstraint: NSLayoutConstraint!
    private var statusIndicatorHeightConstraint: NSLayoutConstraint!
    private var statusIndicatorTrailingConstraint: NSLayoutConstraint!
    private var statusIndicatorBottomConstraint: NSLayoutConstraint!

    private func makeAvatarRequestKey(owner: String, jid: String, avatarUrl: String?, size: CGFloat) -> String {
        [owner, jid, avatarUrl ?? "", String(Int(size))].joined(separator: "|")
    }

    private func makeAvatarIdentityKey(owner: String, jid: String) -> String {
        [owner, jid].joined(separator: "|")
    }
    
    private static func formattedDate(from date: Date) -> String {
        let today = Date()
        if NSCalendar.current.isDateInToday(date) {
            return Self.localizedFormatters.time.string(from: date)
        } else if abs(today.timeIntervalSince(date)) < 12 * 60 * 60 {
            return Self.localizedFormatters.time.string(from: date)
        } else if (NSCalendar.current.dateComponents([.day], from: date, to: today).day ?? 0) <= 7 {
            return Self.localizedFormatters.weekday.string(from: date)
        } else if (NSCalendar.current.dateComponents([.year], from: date, to: today).year ?? 0) < 1 {
            return Self.localizedFormatters.monthDay.string(from: date)
        } else {
            return Self.localizedFormatters.fullDate.string(from: date)
        }
    }
    
    public final func configure(_ jid: String,
                                owner: String,
                                username: String,
                                attributedUsername: NSAttributedString?,
                                message: String,
                                formatting: ChatListFormatting? = nil,
                                date: Date?,
                                deliveryState: MessageStorageItem.MessageSendingState?,
                                isMute: Bool,
                                isSynced: Bool,
                                isGroupchat: Bool,
                                status: ResourceStatus,
                                entity: RosterItemEntity?,
                                conversationType: ClientSynchronizationManager.ConversationType,
                                unread: Int,
                                unreadString: String?,
                                hasUnreadMention: Bool = false,
                                indicator color: UIColor,
                                isDraft: Bool,
                                isAttachment: Bool,
                                groupchatNickname: String?,
                                groupchatAuthorColorKey: String? = nil,
                                isSystem: Bool,
                                isPinned: Bool = false,
                                subRequest: Bool,
                                avatarUrl: String?,
                                hasErrorInChat: Bool,
                                verAction: Bool) {

        setMiniAppAction(nil)
        miniAppLabel.text = L10n.text("common__action__open", fallback: "Open")
        usernameLabel.font = AppearanceTypography.currentFont(textStyle: .body, weight: .medium)
        subtitleLabel.font = AppearanceTypography.currentFont(textStyle: .subheadline)
        messageLabel.font = AppearanceTypography.currentFont(textStyle: .subheadline)
        dateLabel.font = AppearanceTypography.currentFont(textStyle: .subheadline)

        if conversationType == .saved || conversationType == .notifications {
            self.avatarRequestKey = nil
            self.appliedAvatarRequestKey = nil
            self.avatarIdentityKey = nil
            self.defaultAvatarImage = nil
            self.avatarView.image = conversationType == .notifications
                ? UIImage(systemName: "bell") : imageLiteral(XMPPFavoritesManagerStorageItem.imageName, dimension: 32)
            self.avatarView.contentMode = .center
            self.avatarView.tintColor = AccountColorManager.shared.palette(for: owner).tint900
            self.avatarView.backgroundColor = AccountColorManager.shared.palette(for: owner).tint100
        } else {
            self.avatarView.contentMode = .scaleAspectFill
            self.avatarView.tintColor = nil
            self.avatarView.backgroundColor = MDCPalette.grey.tint200
            let requestKey = makeAvatarRequestKey(owner: owner, jid: jid, avatarUrl: avatarUrl, size: 64)
            let identityKey = makeAvatarIdentityKey(owner: owner, jid: jid)
            let shouldKeepCurrentImageWhileLoading = self.avatarIdentityKey == identityKey && self.avatarView.image != nil
            let defaultAvatar = UIImageView.getDefaultAvatar(for: username, owner: owner, size: 64)
            self.defaultAvatarImage = defaultAvatar
            self.avatarIdentityKey = identityKey

            if self.appliedAvatarRequestKey == requestKey, let currentImage = self.avatarView.image {
                self.avatarRequestKey = requestKey
                self.avatarView.image = currentImage
            } else {
                self.avatarRequestKey = requestKey
                if let cachedAvatar = DefaultAvatarManager.shared.cachedAvatarImage(url: avatarUrl) {
                    self.appliedAvatarRequestKey = requestKey
                    self.avatarView.image = cachedAvatar
                } else {
                    if !shouldKeepCurrentImageWhileLoading {
                        self.avatarView.image = defaultAvatar
                    }
                    DefaultAvatarManager.shared.getAvatar(url: avatarUrl, jid: jid, owner: owner, size: 64) { [weak self] image in
                        guard let self = self, self.avatarRequestKey == requestKey else { return }
                        self.appliedAvatarRequestKey = requestKey
                        self.avatarView.image = image ?? self.defaultAvatarImage ?? defaultAvatar
                    }
                }
            }
        }
        
        messageLabel.layoutFor(
            message,
            formatting: formatting,
            isDraft: isDraft,
            groupchatNickname: groupchatNickname,
            color: nil,
            isSystem: isSystem
        )
        messageLabel.accessibilityLabel = nil
        
        if let attributedUsername = attributedUsername {
            usernameLabel.attributedText = attributedUsername
        } else {
            usernameLabel.attributedText = nil
            usernameLabel.text = username
        }
        usernameLabel.sizeToFit()
        
        subtitleLabel.text = groupchatNickname
        subtitleLabel.font = AppearanceTypography.currentFont(textStyle: .subheadline)
        if let groupchatNickname = groupchatNickname?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           groupchatNickname.isNotEmpty {
            let colorKey = groupchatAuthorColorKey?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let stableColorKey = colorKey?.isNotEmpty == true
                ? colorKey
                : nil
            subtitleLabel.textColor = ChatViewController
                .getUsernamePalette(for: stableColorKey ?? groupchatNickname)
                .tint500
        } else {
            subtitleLabel.textColor = MDCPalette.grey.tint800
        }
                
        if isPinned {
            self.pinnedIndicator.isHidden = false
        } else {
            self.pinnedIndicator.isHidden = true
        }
        
        if isGroupchat {
            messageLabel.numberOfLines = 1
        } else {
            messageLabel.numberOfLines = 2
        }
        if let date = date {
            dateLabel.text = Self.formattedDate(from: date)
        } else {
            dateLabel.text = nil
        }
        muteIndicator.isHidden = !isMute
        syncedIndicator.alpha = isSynced ? 0.0 : 0.87
        
        accountIndicator.backgroundColor = color

        updateStatusIndicatorLayout(
            isProminent: [.incognitoChat, .groupchat, .server, .privateChat, .issue, .bot].contains(entity)
        )
        
        statusIndicator.setStatus(status: status, entity: entity)
        
        badgeColor = isMute ? UIColor(red: 189/255, green: 189/255, blue: 189/255, alpha: 1.0) : UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        mentionBadgeView.tintColor = badgeColor
        mentionBadgeView.isHidden = !hasUnreadMention
        
        if let deliveryState = deliveryState {
            deliveryIndicator.isHidden = false
            badgeView.isHidden = true
            switch deliveryState {
                case .sending, .notSended, .uploading:
                    deliveryIndicator.image = imageLiteral("clock")
                    deliveryIndicator.tintColor = MDCPalette.blue.tint500 | .systemBlue
                case .sended:
                    deliveryIndicator.image = imageLiteral("xabber.checkmark")
                    deliveryIndicator.tintColor = MDCPalette.grey.tint500 | .systemGray
                case .deliver:
                    deliveryIndicator.image = imageLiteral("xabber.checkmark")
                    deliveryIndicator.tintColor = MDCPalette.green.tint700 | .systemGreen
                case .read:
                    deliveryIndicator.image = imageLiteral("xabber.checkmark.double")
                    deliveryIndicator.tintColor = MDCPalette.green.tint700 | .systemGreen
                case .error:
                    deliveryIndicator.image = imageLiteral("xmark")
                    deliveryIndicator.tintColor = MDCPalette.red.tint700 | .systemRed
                case .none:
                    deliveryIndicator.isHidden = true
                    break
            }
        } else {
            deliveryIndicator.isHidden = true
            if unread > 0 {
                badgeView.setTitle("\(unread)", for: .normal)
                if let size = badgeView.titleLabel?.frame.size {
                    badgeView.sizeThatFits(size) //sizeToFit() -  некорректно работает на старом iPad
                }
                badgeView.isHidden = false
            } else {
                badgeView.isHidden = true
            }
        }
        
        if hasErrorInChat {
//            self.contentView.backgroundColor = UIColor(red: 255/255, green: 235/255, blue: 238/255, alpha: 1.0)
            self.errorIndicator.isHidden = false
        } else {
            self.errorIndicator.isHidden = true
//            self.contentView.backgroundColor = .systemBackground
        }
        
        if subRequest {
            subBadgeView.setTitle("＋", for: .normal)
            subBadgeView.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .bold)
            subBadgeView.isHidden = false
            subBadgeView.tintColor = .white
        } else {
            subBadgeView.isHidden = true
        }
        
        if verAction {
            verificationBadgeView.setImage(UIImage(systemName: "lock.circle.fill"), for: .normal)
            verificationBadgeView.isHidden = false
        } else {
            verificationBadgeView.isHidden = true
        }
        
        badgeView.backgroundColor = badgeColor
        subBadgeView.backgroundColor = badgeColor
    }

    func applyStickerThumbnail(_ data: Data, accessibilityLabel: String) {
        guard let image = UIImage(data: data) else { return }
        let attachment = NSTextAttachment()
        attachment.image = image
        let size = ChatStickerLayoutPolicy.renderedSize(
            sourceSize: image.size, availableWidth: messageLabel.font.lineHeight
        )
        attachment.bounds = CGRect(
            x: 0, y: messageLabel.font.descender, width: size.width, height: size.height
        )
        messageLabel.attributedText = NSAttributedString(attachment: attachment)
        messageLabel.accessibilityLabel = accessibilityLabel
    }
    
    func setMask() {
        if let image = UIImage(named: AccountMasksManager.shared.mask56pt)?.upscale(dimension: 64), AccountMasksManager.shared.load() != "square" {
            avatarView.mask = UIImageView(image: image)
        } else {
            avatarView.mask = nil
        }
    }
    
    override func prepareForReuse() {
        super.prepareForReuse()
        setMiniAppAction(nil)
        deliveryIndicator.image = nil
        usernameLabel.textColor = .label//UIColor(red:0.13, green:0.13, blue:0.13, alpha:1)
        usernameLabel.text = nil
        usernameLabel.attributedText = nil
        muteIndicator.isHidden = true
        messageLabel.attributedText = nil
        messageLabel.text = nil
        messageLabel.accessibilityLabel = nil
        dateLabel.text = nil
        dateLabel.attributedText = nil
        deliveryIndicator.isHidden = true
        pinnedIndicator.isHidden = true
        encryptedIndicator.isHidden = true
        badgeView.isHidden = true
        subBadgeView.isHidden = true
        mentionBadgeView.isHidden = true
        verificationBadgeView.isHidden = true
        avatarRequestKey = nil
        appliedAvatarRequestKey = nil
        avatarIdentityKey = nil
        defaultAvatarImage = nil
        avatarView.image = nil
        avatarView.contentMode = .scaleAspectFill
        avatarView.tintColor = nil
        avatarView.backgroundColor = MDCPalette.grey.tint200
        avatarView.image = nil
        errorIndicator.isHidden = true
        self.avatarView.contentMode = .scaleAspectFill
        self.contentView.backgroundColor = .clear//.systemBackground
        
        badgeString = ""
        badgeView.setTitle(nil, for: .normal)
        mentionBadgeView.tintColor = UIColor(red: 0.2196, green: 0.5569, blue: 0.2353, alpha: 1.0)
        verificationBadgeView.setImage(nil, for: .normal)
        if bottomStack.layoutMargins.right > 8 {
            bottomStack.layoutMargins = UIEdgeInsets(top: 0, bottom: 0, left: 0, right: 8)
        }
        updateStatusIndicatorLayout(isProminent: false)
    }
    
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

//        self.layer.shouldRasterize = true
//        self.layer.rasterizationScale = UIScreen.main.scale
        
        contentView.addSubview(infoStack)
        infoStack.fillSuperviewWithOffset(top: 0, bottom: 0, left: 2, right: 0)
        
//        backgroundColor = .clear//.systemBackground
        
        
        contentView.addSubview(accountIndicator)
        contentView.addSubview(userImageView) 
        
        infoStack.addArrangedSubview(topStack)
        infoStack.addArrangedSubview(bottomStack)
        
        topStack.addArrangedSubview(encryptedIndicator)
        topStack.addArrangedSubview(usernameLabel)
        topStack.addArrangedSubview(muteIndicator)
        topStack.addArrangedSubview(UIStackView())
        topStack.addArrangedSubview(deliveryIndicator)
        topStack.addArrangedSubview(dateLabel)
        topStack.addArrangedSubview(syncedIndicator)
        
        topStack.setCustomSpacing(4, after: encryptedIndicator)
        
        labelsStack.addArrangedSubview(subtitleLabel)
        labelsStack.addArrangedSubview(messageLabel)
        bottomStack.addArrangedSubview(labelsStack)
        bottomStack.addArrangedSubview(badgeStack)
        bottomStack.addArrangedSubview(miniAppButton)
        miniAppButton.addTarget(self, action: #selector(miniAppButtonTapped), for: .touchUpInside)
        miniAppButton.addSubview(miniAppBadge)
        miniAppBadge.addSubview(miniAppLabel)
        
        badgeStack.addArrangedSubview(subBadgeView)
        badgeStack.addArrangedSubview(mentionBadgeView)
        badgeStack.addArrangedSubview(badgeView)
        badgeStack.addArrangedSubview(verificationBadgeView)
        badgeStack.addArrangedSubview(pinnedIndicator)
        badgeStack.addArrangedSubview(errorIndicator)
        
        userImageView.addSubview(avatarView)
        userImageView.addSubview(statusIndicator)
        
        deliveryIndicator.isHidden = true
        pinnedIndicator.isHidden = true
        encryptedIndicator.isHidden = true
        badgeView.isHidden = true
        subBadgeView.isHidden = true
        mentionBadgeView.isHidden = true
        verificationBadgeView.isHidden = true
        errorIndicator.isHidden = true
        
//        self.selectionStyle = .none
        separatorInset = UIEdgeInsets(top: 0, bottom: 0, left: 96, right: 0)
        activateConstraints()
        layoutIfNeeded()
    }
    
    override open func layoutSubviews() {
        super.layoutSubviews()
    }
    
    private func activateConstraints() {
        accountIndicator.translatesAutoresizingMaskIntoConstraints = false
        userImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        statusIndicator.translatesAutoresizingMaskIntoConstraints = false
        miniAppBadge.translatesAutoresizingMaskIntoConstraints = false
        miniAppLabel.translatesAutoresizingMaskIntoConstraints = false

        statusIndicatorWidthConstraint = statusIndicator.widthAnchor.constraint(equalToConstant: 12)
        statusIndicatorHeightConstraint = statusIndicator.heightAnchor.constraint(equalToConstant: 12)
        statusIndicatorTrailingConstraint = statusIndicator.trailingAnchor.constraint(equalTo: userImageView.trailingAnchor, constant: -3)
        statusIndicatorBottomConstraint = statusIndicator.bottomAnchor.constraint(equalTo: userImageView.bottomAnchor, constant: -3)

        let miniAppWidth = miniAppButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        miniAppWidth.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            accountIndicator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 0.5),
            accountIndicator.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            accountIndicator.widthAnchor.constraint(equalToConstant: 2),
            accountIndicator.heightAnchor.constraint(equalToConstant: 74),
            userImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            userImageView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            userImageView.widthAnchor.constraint(equalToConstant: 64),
            userImageView.heightAnchor.constraint(equalToConstant: 64),
            avatarView.leadingAnchor.constraint(equalTo: userImageView.leadingAnchor),
            avatarView.trailingAnchor.constraint(equalTo: userImageView.trailingAnchor),
            avatarView.topAnchor.constraint(equalTo: userImageView.topAnchor),
            avatarView.bottomAnchor.constraint(equalTo: userImageView.bottomAnchor),
            statusIndicatorWidthConstraint,
            statusIndicatorHeightConstraint,
            statusIndicatorTrailingConstraint,
            statusIndicatorBottomConstraint,
            bottomStack.heightAnchor.constraint(equalToConstant: 44),
            miniAppWidth,
            miniAppButton.heightAnchor.constraint(equalToConstant: 44),
            badgeStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            miniAppBadge.centerYAnchor.constraint(equalTo: badgeStack.centerYAnchor),
            miniAppBadge.leadingAnchor.constraint(equalTo: miniAppButton.leadingAnchor),
            miniAppBadge.trailingAnchor.constraint(equalTo: miniAppButton.trailingAnchor),
            miniAppBadge.heightAnchor.constraint(equalToConstant: 20),
            miniAppLabel.leadingAnchor.constraint(equalTo: miniAppBadge.leadingAnchor, constant: 4),
            miniAppLabel.trailingAnchor.constraint(equalTo: miniAppBadge.trailingAnchor, constant: -4),
            miniAppLabel.topAnchor.constraint(equalTo: miniAppBadge.topAnchor),
            miniAppLabel.bottomAnchor.constraint(equalTo: miniAppBadge.bottomAnchor),
            deliveryIndicator.widthAnchor.constraint(equalToConstant: 16),
//            deliveryIndicator.heightAnchor.constraint(equalToConstant: 16),
            pinnedIndicator.widthAnchor.constraint(equalToConstant: 24),
            pinnedIndicator.heightAnchor.constraint(equalToConstant: 24),
            muteIndicator.widthAnchor.constraint(equalToConstant: 16),
//            muteIndicator.heightAnchor.constraint(equalToConstant: 16),
            syncedIndicator.heightAnchor.constraint(equalToConstant: 4),
            syncedIndicator.widthAnchor.constraint(equalToConstant: 4),
            encryptedIndicator.widthAnchor.constraint(equalToConstant:  16),
//            encryptedIndicator.heightAnchor.constraint(equalToConstant: 16),
            
            badgeView.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            badgeView.heightAnchor.constraint(equalToConstant: 20),
            
            subBadgeView.widthAnchor.constraint(equalToConstant:  20),
            subBadgeView.heightAnchor.constraint(equalToConstant: 20),
            
            verificationBadgeView.widthAnchor.constraint(equalToConstant: 20),
//            verificationBadgeView.heightAnchor.constraint(equalToConstant: 20),
            
            errorIndicator.widthAnchor.constraint(equalToConstant: 24),
//            errorIndicator.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    private func updateStatusIndicatorLayout(isProminent: Bool) {
        statusIndicatorWidthConstraint?.constant = isProminent ? 16 : 12
        statusIndicatorHeightConstraint?.constant = isProminent ? 16 : 12
        statusIndicatorTrailingConstraint?.constant = isProminent ? -1 : -3
        statusIndicatorBottomConstraint?.constant = isProminent ? -1 : -3
        statusIndicator.border(1)
    }
    
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func awakeFromNib() {
        super.awakeFromNib()
        print("awaked from nib")
    }
    
    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
    }
}

fileprivate extension UILabel {

    func layoutFor(_ text: String, formatting: ChatListFormatting?, isDraft: Bool, groupchatNickname: String?, color: UIColor?, isSystem: Bool) {
        if #available(iOS 13.0, *) {
            self.textColor = .secondaryLabel
        } else {
            self.textColor = UIColor(red:0.56, green:0.56, blue:0.58, alpha:1)
        }
        var textString: NSMutableAttributedString
        if isSystem {
            textString = NSMutableAttributedString(string: text, attributes: [
                NSAttributedString.Key.font: AppearanceTypography.currentFont(textStyle: .subheadline).italic()
            ])
        } else {
            textString = NSMutableAttributedString(string: text, attributes: [
                NSAttributedString.Key.font: AppearanceTypography.currentFont(textStyle: .subheadline)
            ])
        }
        if isDraft {
            textString = NSMutableAttributedString(string: ["Draft".localizeString(id: "draft", arguments: []), text].joined(separator: "\n"), attributes: [
                NSAttributedString.Key.font: AppearanceTypography.currentFont(textStyle: .subheadline)
            ])
        }
        let textRange = NSRange(location: 0, length: textString.length)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 1.43
        textString.addAttribute(NSAttributedString.Key.paragraphStyle, value:paragraphStyle, range: textRange)
        textString.addAttribute(NSAttributedString.Key.kern, value: -0.22, range: textRange)
        if isDraft {
            let draftRange = NSRange(location: 0, length: NSString(string: "Draft".localizeString(id: "draft", arguments: [])).length)
            textString.addAttribute(.foregroundColor, value: MDCPalette.red.tint700, range: draftRange)
        }
        if let color = color, !isDraft {
            let fullRange = NSRange(location: 0, length: textString.length)
            textString.addAttribute(.foregroundColor, value: color, range: fullRange)
        }
        
        if !isDraft, !isSystem, let formatting {
            formatting.apply(to: textString, font: font, tint: tintColor)
        }
        self.attributedText = textString
    }
}

private extension ChatListFormatting {
    func apply(to text: NSMutableAttributedString, font: UIFont, tint: UIColor) {
        let bounds = 0..<text.length
        if isQuote { text.addAttribute(.foregroundColor, value: tint, range: NSRange(bounds)) }
        func applyFont(_ traits: UIFontDescriptor.SymbolicTraits, to indices: IndexSet) {
            let combined = font.fontDescriptor.symbolicTraits.union(traits)
            guard !indices.isEmpty, let descriptor = font.fontDescriptor.withSymbolicTraits(combined) else { return }
            let styled = UIFont(descriptor: descriptor, size: 0)
            for range in indices.rangeView(of: bounds) {
                text.addAttribute(.font, value: styled, range: NSRange(range))
            }
        }
        let slanted = isQuote ? IndexSet(integersIn: bounds) : italic
        applyFont(.traitBold, to: bold.subtracting(slanted))
        applyFont(.traitItalic, to: slanted.subtracting(bold))
        applyFont([.traitBold, .traitItalic], to: bold.intersection(slanted))
    }
}
