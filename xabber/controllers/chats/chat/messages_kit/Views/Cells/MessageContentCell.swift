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

/// A subclass of `MessageCollectionViewCell` used to display text, media, and location messages.
public class MessageContentCell: MessageCollectionViewCell {

    static func makeMessageWarningLabel() -> InsetLabel {
        let label = InsetLabel()
        label.numberOfLines = 0
        label.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .systemOrange
        label.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)
        label.textInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        label.isHidden = true
        label.accessibilityIdentifier = "message.warning"
        return label
    }

    let deliveryIndicatorSize: CGSize = CGSize(square: 16)
    
    private var initialFrame = CGRect()
    private var reachedReplyState: Bool = false
    
    open var avatarView = AvatarView()
    var panGesture = UIPanGestureRecognizer()


    var messageContainerView: ModernMessageContainerView = {
        let containerView = ModernMessageContainerView()
        containerView.setup()
        return containerView
    }()
    
    var containerView: ModernContainerView = {
        let view = ModernContainerView()
        
//        stack.axis = .vertical
//        stack.spacing = 0
//        stack.alignment = .leading
//        stack.distribution = .fill
//        stack.backgroundColor = .systemMint
        
//        view.backgroundColor = .systemMint
        
        return view
    }()
    
    var cellTopLabelBackplateView: UIView = {
        let view = UIView()
        
        view.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        view.layer.cornerRadius = 12
        view.layer.masksToBounds = true
        
        return view
    }()
    
    var cellTopLabel: InsetLabel = {
        let label = InsetLabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        return label
    }()
    
    var messageTopLabel: InsetLabel = {
        let label = InsetLabel()
        label.numberOfLines = 0
        return label
    }()

    var messageBottomLabel: InsetLabel = {
        let label = InsetLabel()
        label.numberOfLines = 0
        return label
    }()
    
    var messageDeliveryIndicator: UIImageView = {
        let view = UIImageView()
//        view.isHidden = true
        return view
    }()
    
    let messageErrorButton: UIButton = {
        let button = UIButton(frame: CGRect(square: 16))//24
        button.backgroundColor = .clear
        button.setImage(imageLiteral("exclamationmark.circle.fill"), for: .normal)
        button.tintColor = MDCPalette.red.tint700
        
        return button
    }()
    
    let errorButtonBackgroundView: UIView = {
        let view = UIView(frame: CGRect(square: 30))
        
        view.layer.cornerRadius = 15
        view.layer.masksToBounds = true
        view.backgroundColor = .clear
        let blurEffect = UIBlurEffect(style: UIBlurEffect.Style.regular)
        let blurEffectView = UIVisualEffectView(effect: blurEffect)
        blurEffectView.frame = view.bounds
        blurEffectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(blurEffectView, at: 0)
        
        return view
    }()
    
    let backgroundContentView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        
        return view
    }()
    
    let replyIcon: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.image = imageLiteral("arrowshape.turn.up.left.fill")
        view.tintColor = .white
        view.alpha = 0
        
        return view
    }()
    
    var replyIconBackground: UIView = {
        let view = UIView()
        
        view.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        view.layer.cornerRadius = 18
        view.layer.masksToBounds = true
        view.alpha = 0
        
        return view
    }()
    
    weak var delegate: MessageCellDelegate?
    
    var canPerformAction: Bool = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        panGesture = UIPanGestureRecognizer(target: self, action: #selector(onPanGesture))
        panGesture.delegate = self
        
//        contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        setupSubviews()
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setupSubviews() {
        contentView.addSubview(backgroundContentView)
        backgroundContentView.addSubview(avatarView)
        backgroundContentView.addSubview(messageContainerView)
        backgroundContentView.addSubview(replyIconBackground)
        backgroundContentView.addSubview(replyIcon)
        
        messageContainerView.addSubview(containerView)
        
        self.contentView.addGestureRecognizer(panGesture)
    }

    private var unreadTint: UIView?
    private var unreadPrimary: String?

    func stopUnreadTint() {
        unreadTint?.layer.removeAllAnimations()
        unreadTint?.removeFromSuperview()
        unreadTint = nil
        unreadPrimary = nil
    }

    /// The tint is decorative. Its lifetime never advances the read boundary.
    func showUnreadTint(primary: String, color: UIColor, faded: @escaping (String) -> Void) {
        guard unreadPrimary != primary else { return }
        stopUnreadTint()
        unreadPrimary = primary
        let tint = UIView(frame: contentView.bounds)
        tint.isUserInteractionEnabled = false
        tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tint.backgroundColor = color.withAlphaComponent(0.13)
        contentView.insertSubview(tint, at: 0)
        unreadTint = tint
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak tint] in
            guard let self, let tint, self.unreadTint === tint, self.window != nil,
                  UIApplication.shared.applicationState == .active else { return }
            faded(primary)
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
                tint.alpha = 0
            } completion: { [weak self] _ in
                if self?.unreadTint === tint { self?.stopUnreadTint() }
            }
        }
    }

    public override func prepareForReuse() {
        stopUnreadTint()
        super.prepareForReuse()
        accessibilityIdentifier = nil
        isSelectedMessage = false
        drawSelectionMode()
        ChatAnchorHighlightOverlay.remove(from: self)
        cellTopLabel.text = nil
        messageTopLabel.text = nil
        messageBottomLabel.text = nil
        canPerformAction = true
        error = false
        avatarView.isHidden = false
        self.messageErrorButton.isHidden = true
        self.errorButtonBackgroundView.isHidden = true
        avatarView.image = nil
        self.replyIcon.frame = .zero
        self.replyIconBackground.frame = .zero
    }
    
    var error: Bool = false
    var canPinMessages: Bool = false
    var canEditMessage: Bool = false
    var canDeleteMessage: Bool = false

    var isBurnedMessage: Bool = false
    
    public override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        backgroundContentView.frame = contentView.bounds
        
        guard let attributes = layoutAttributes as? MessagesCollectionViewLayoutAttributes else { return }
        
        layoutMessageContainerView(with: attributes)
        layoutContainerView(with: attributes)
        layoutReplyIcon()
        layoutAvatarView(with: attributes)
        
        self.initialFrame = self.backgroundContentView.frame
    }

    @objc
    func onMessageErrorButtonTouchUp(_ sender: UIButton) {
        self.delegate?.didTapErrorButton(cell: self)
    }

    private func applyBaseContent(with message: MessageType, at indexPath: IndexPath, and messagesCollectionView: MessagesCollectionView) {
        if unreadPrimary != message.primary { stopUnreadTint() }
        accessibilityIdentifier = "chat.message.\(Data(message.messageId.utf8).base64EncodedString()).\(Data(message.primary.utf8).base64EncodedString())"
        guard let dataSource = messagesCollectionView.messagesDataSource else {
            fatalError(MessageKitError.nilMessagesDataSource)
        }
        self.isSelectedMessage = self.delegate?.isSelected(primary: message.primary) ?? false

        delegate = messagesCollectionView.messageCellDelegate
        canPerformAction = dataSource.canPerformAction()
//        let topCellLabelText: NSAttributedString? = dataSource.cellTopLabelAttributedText(for: message, at: indexPath)
//        let topMessageLabelText = dataSource.messageTopLabelAttributedText(for: message, at: indexPath)
//        let bottomText = dataSource.messageBottomLabelAttributedText(for: message, at: indexPath)

//        cellTopLabel.attributedText = topCellLabelText
//        messageTopLabel.attributedText = topMessageLabelText
//        messageBottomLabel.attributedText = bottomText 

        self.contentView.backgroundColor = .clear
//        drawDeliveryIndicator(at: indexPath, in: messagesCollectionView)
        drawSelectionMode()
    }

    override func configure(with message: MessageType, at indexPath: IndexPath, and messagesCollectionView: MessagesCollectionView) {
        applyBaseContent(with: message, at: indexPath, and: messagesCollectionView)
    }

    override func reconfigureContent(with message: MessageType, at indexPath: IndexPath, and messagesCollectionView: MessagesCollectionView) {
        applyBaseContent(with: message, at: indexPath, and: messagesCollectionView)
    }

    override func reconfigureContent(
        with message: MessageType,
        at indexPath: IndexPath,
        and messagesCollectionView: MessagesCollectionView,
        changeMask: ChatMessageChangeMask
    ) {
        _ = changeMask
        applyBaseContent(with: message, at: indexPath, and: messagesCollectionView)
    }

    open func hilghlightCell(color: UIColor, duration: TimeInterval) {
        let endColor = contentView.backgroundColor
        contentView.backgroundColor = color
        UIView.animate(withDuration: duration) {
            self.contentView.backgroundColor = endColor
        }
    }
    
    /// Handle tap gesture on contentView and its subviews.
    func handleTapGesture(_ gesture: UIGestureRecognizer) {
        let touchLocation = gesture.location(in: self)
        var isTapHandled: Bool = false
        switch true {
        case messageContainerView.frame.contains(touchLocation) && !cellContentView(canHandle: convert(touchLocation, to: messageContainerView)):
            delegate?.didTapMessage(in: self)
            isTapHandled = true
        default:
            break
        }
        if self.contentView.frame.contains(touchLocation) && !isTapHandled {
            delegate?.didTap(in: self)
        }
    }
    
    func handleLongTapGesture(_ gesture: UIGestureRecognizer) {
        let touchLocation = gesture.location(in: self)
        if self.contentView.frame.contains(touchLocation) {
            delegate?.onLongTap(cell: self)
        }
    }
    
    func panGestureObserver() {
        if (self.delegate?.isInSelection() ?? false) {
            return
        }
        if self.isSelected() {
            return
        }
        if panGesture.state == .changed {
            UIView.performWithoutAnimation {
                var deltaX: CGFloat = 0
                let max: CGFloat = -60
                let rawDelta = self.panGesture.translation(in: self.panGesture.view).x
                switch true {
                    case (rawDelta < max):
                        deltaX = max
                    case (rawDelta > 0):
                        deltaX = 0
                    default:
                        deltaX = rawDelta
                }
                
                let origin = CGPoint(x: self.initialFrame.minX +
                                        deltaX,
                                     y: self.initialFrame.minY)
                self.backgroundContentView.frame.origin = origin
                self.setNeedsLayout()
                self.layoutIfNeeded()
                let alpha = abs(deltaX) / abs(max)
                self.replyIcon.alpha = alpha
                self.replyIconBackground.alpha = alpha
            }
            if abs(self.backgroundContentView.frame.minX - self.initialFrame.minX) >= 45 {
                if self.reachedReplyState == false {
                    FeedbackManager.shared.generate(feedback: .success)
//                    UIView.animate(withDuration: 0.3) {
//                        self.replyIcon.alpha = 1
//                        self.replyIconBackground.alpha = 1
//                    }
                    self.reachedReplyState = true
                }
            }
        } else if panGesture.state == .ended {
            if self.reachedReplyState == true {
                self.reachedReplyState = false
                delegate?.onSwipe(cell: self)
            }
            UIView.animate(withDuration: 0.3) {
                self.backgroundContentView.frame.origin.x = self.initialFrame.minX
                self.replyIcon.alpha = 0
                self.replyIconBackground.alpha = 0
            }
        }
    }
    
    @objc
    func onPanGesture() {
        panGestureObserver()
    }

    func setSelected(state: Bool) {
//        messageContainerView.isSelected = !messageContainerView.isSelected
        self.isSelectedMessage = state
        drawSelectionMode()
    }
    
    var isSelectedMessage: Bool = false
    
    internal func drawSelectionMode() {
        if self.isSelectedMessage {
            self.contentView.backgroundColor = UIColor.blue.withAlphaComponent(0.2)
        } else {
            self.contentView.backgroundColor = .clear
        }
    }
    
    func isSelected() -> Bool {
        return self.isSelectedMessage
    }
    
    /// Handle long press gesture, return true when gestureRecognizer's touch point in `messageContainerView`'s frame
    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let touchPoint = gestureRecognizer.location(in: self)
        if gestureRecognizer.isKind(of: UILongPressGestureRecognizer.self) {
            return messageContainerView.frame.contains(touchPoint)
        }
        if gestureRecognizer.isKind(of: UIPanGestureRecognizer.self) {
            return abs(panGesture.velocity(in: panGesture.view).x) > abs(panGesture.velocity(in: panGesture.view).y)
        }
        return false
    }

    /// Handle `ContentView`'s tap gesture, return false when `ContentView` doesn't needs to handle gesture
    func cellContentView(canHandle touchPoint: CGPoint) -> Bool {
        return false
    }

    // MARK: - Origin Calculations

//    func drawDeliveryIndicator(at indexPath: IndexPath, in messageCollectionView: MessagesCollectionView) {
//        let state = messageCollectionView.messagesDisplayDelegate?.deliveryState(at: indexPath) ?? .none
//        switch state {
//            case .none:
//                self.messageDeliveryIndicator.isHidden = true
//            default:
//                self.messageDeliveryIndicator.isHidden = false
//                switch state {
//                    case .sending, .notSended, .uploading:
//                        self.messageDeliveryIndicator.image = imageLiteral("clock", dimension: 12)
//                        self.messageDeliveryIndicator.tintColor = .systemBlue
//                    case .sended:
//                        self.messageDeliveryIndicator.image = imageLiteral("xabber.checkmark", dimension: 12)
//                        self.messageDeliveryIndicator.tintColor = .systemGray
//                    case .deliver:
//                        self.messageDeliveryIndicator.image = imageLiteral("xabber.checkmark", dimension: 12)
//                        self.messageDeliveryIndicator.tintColor = .systemGreen
//                    case .read:
//                        self.messageDeliveryIndicator.image = imageLiteral("xabber.checkmark.double", dimension: 12)
//                        self.messageDeliveryIndicator.tintColor = .systemGreen
//                    case .error:
//                        error = true
//                        self.messageDeliveryIndicator.image = imageLiteral("info.circle", dimension: 12)
//                        self.messageDeliveryIndicator.tintColor = .systemRed
//                    case .none:
//                        break
//                }
//        }
//    }
    
    func layoutDeliveryIndicator(with attributes: MessagesCollectionViewLayoutAttributes) {
        self.messageDeliveryIndicator.frame = CGRect(origin: CGPoint(x: self.messageBottomLabel.frame.maxX + 4,
                                                                     y: self.messageBottomLabel.frame.minY),
                                                     size: deliveryIndicatorSize)
    }
    
    func layoutAvatarView(with attributes: MessagesCollectionViewLayoutAttributes) {
        avatarView.frame = ChatMessageBubbleGeometry.avatarFrame(
            cellSize: attributes.frame.size, size: attributes.avatarSize,
            position: attributes.avatarPosition, bubble: messageContainerView.frame,
            labelTop: messageTopLabel.frame.minY)
    }

    func layoutMessageContainerView(with attributes: MessagesCollectionViewLayoutAttributes) {
        messageContainerView.frame = ChatMessageBubbleGeometry.containerFrame(
            width: attributes.frame.width, size: attributes.messageContainerSize,
            margin: attributes.messageContainerMargin, side: attributes.side,
            avatarWidth: attributes.avatarSize.width)
        let radius = ChatMessageBubbleGeometry.radius(tail: attributes.tail,
            cornerRadius: attributes.cornerRadius, isImageMessage: attributes.isImageMessage)
        self.messageContainerView.configure(
            tail: attributes.tail,
            side: attributes.side,
            radiusLU: radius.leftUpper,
            radiusRU: radius.rightUpper,
            radiusRB: radius.rightBottom,
            radiusLB: radius.leftBottom,
            padding: ChatMessageBubbleGeometry.tailPadding,
            topCorner: attributes.avatarPosition.vertical == .messageTop
        )
    }
    
    func layoutContainerView(with attributes: MessagesCollectionViewLayoutAttributes) {
        self.containerView.frame = CGRect(
            origin: CGPoint(
                x: attributes.messageContainerPadding.left + (attributes.side == .left ? CommonMessageSizeCalculator.tailWidth : 0),
                y: attributes.messageContainerPadding.top
            ),
            size: CGSize(
                width: attributes.messageContainerSize.width - attributes.messageContainerPadding.horizontal - CommonMessageSizeCalculator.tailWidth,
                height: attributes.messageContainerSize.height - attributes.messageContainerPadding.vertical - attributes.messageContainerMargin.vertical
            )
        )
//        self.containerView.configure(side: attributes.side)
//        self.containerView.layer.
    }
    

    func layoutCellTopLabel(with attributes: MessagesCollectionViewLayoutAttributes) {
        
    }
    
    func layoutMessageTopLabel(with attributes: MessagesCollectionViewLayoutAttributes) {
        
    }

    func layoutErrorButton(with attributes: MessagesCollectionViewLayoutAttributes) {
    }
    
    func layoutBottomLabel(with attributes: MessagesCollectionViewLayoutAttributes) {

    }
    
    func layoutReplyIcon() {
        replyIcon.frame = CGRect(x: backgroundContentView.frame.width + 8,
                                 y: backgroundContentView.frame.midY - 10,
                                 width: 20,
                                 height: 20)
        replyIconBackground.frame = CGRect(x: backgroundContentView.frame.width,
                                           y: backgroundContentView.frame.midY - 18,
                                           width: 36,
                                           height: 36)
    }

    public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        return false
    }
    
}


extension MessageContentCell: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }
}

extension ChatMessageBubbleGeometry {
    static func containerFrame(width: CGFloat, size: CGSize, margin: UIEdgeInsets,
                               side: MessageSide, avatarWidth: CGFloat) -> CGRect {
        // The tail occupies the outer edge of the container on either side.
        let edgeInset = NativeGlassBarStyle.horizontalInset - tailPadding
        let leadingInset = avatarWidth > 0 ? margin.left : max(margin.left, edgeInset)
        let x = side == .left
            ? avatarWidth + leadingInset
            : width - avatarWidth - size.width - max(margin.right, edgeInset)
        return CGRect(origin: CGPoint(x: x, y: margin.top),
                      size: size.padding(width: 0, height: margin.vertical))
    }

    static func avatarFrame(cellSize: CGSize, size: CGSize, position: AvatarPosition,
                            bubble: CGRect, labelTop: CGFloat = 0) -> CGRect {
        var origin = CGPoint.zero
        switch position.horizontal {
        case .cellLeading: origin.x = ChatMessageBubbleGeometry.avatarInset
        case .cellTrailing: origin.x = cellSize.width - size.width
        case .natural: break
        }
        switch position.vertical {
        case .messageLabelTop: origin.y = labelTop
        case .messageTop: origin.y = bubble.minY - 2
        case .messageBottom: origin.y = bubble.maxY - size.height
        case .messageCenter: origin.y = bubble.midY - size.height / 2
        case .cellBottom: origin.y = cellSize.height - size.height - 2
        default: break
        }
        return CGRect(origin: origin, size: size)
    }

    static func radius(tail: String, cornerRadius: String, isImageMessage: Bool) -> MessageStyleConfig.MessageRadius.Radius {
        let styles = CommonConfigManager.shared.messageStyleConfig.messageBubbles
        let style: MessageStyleConfig.MessageBubble
        switch MessageStyleConfig.MessageBubbleContainer.CodingKeys(rawValue: tail) {
        case .smooth: style = styles.smooth
        case .bubble: style = styles.bubble
        case .bubbles: style = styles.bubbles
        case .curvy: style = styles.curvy
        case .stripes: style = styles.stripes
        case .transparent: style = styles.transparent
        case .wedge: style = styles.wedge
        case .noTail, nil: style = styles.noTail
        }
        let radius = (isImageMessage ? style.image.bubble : style.message.bubble).getRadiusFor(index: cornerRadius)
        return radius
    }
}
