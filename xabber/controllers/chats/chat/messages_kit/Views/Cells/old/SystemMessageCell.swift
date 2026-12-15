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

class SystemMessageCell: MessageContentCell {
    #if DEBUG
    private var recordingPlayer: CallRecordingPlayerView?
    #endif
    let warningLabel = MessageContentCell.makeMessageWarningLabel()
    /// The `MessageCellDelegate` for the cell.
    override weak var delegate: MessageCellDelegate? {
        didSet {
            messageLabel.delegate = delegate
        }
    }
    
    /// The label used to display the message's text.
    var messageLabel = MessageLabel()
    
    // MARK: - Methods
    
    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        updateBubbleVisibility()
        if let attributes = layoutAttributes as? MessagesCollectionViewLayoutAttributes {
            
            messageLabel.textInsets = attributes.messageLabelInsets
            messageLabel.frame = CGRect(origin: .zero, size: attributes.textInlineViewSize)
            if attributes.warningInlineViewSize == .zero {
                messageLabel.center = messageContainerView.center
            } else {
                messageLabel.center = CGPoint(x: messageContainerView.bounds.midX,
                    y: attributes.textInlineViewSize.height / 2)
            }
            #if DEBUG
            if attributes.messageContainerSize.height > attributes.textInlineViewSize.height,
               attributes.warningInlineViewSize == .zero {
                messageLabel.center.y = attributes.textInlineViewSize.height / 2
            }
            layoutRecordingPlayer()
            #endif
            warningLabel.frame = CGRect(
                origin: CGPoint(x: (messageContainerView.bounds.width - attributes.warningInlineViewSize.width) / 2,
                    y: attributes.textInlineViewSize.height),
                size: attributes.warningInlineViewSize)
            messageLabel.layer.cornerRadius = attributes.textInlineViewSize.height / 2//18
            messageLabel.layer.masksToBounds = true
        }
    }
    
    override func prepareForReuse() {
        super.prepareForReuse()
        #if DEBUG
        recordingPlayer?.bind(nil)
        #endif
        messageLabel.attributedText = nil
        messageLabel.backgroundColor = .clear
        warningLabel.text = nil
        warningLabel.isHidden = true
        backgroundColor = .clear
        updateBubbleVisibility()
    }
    
    override func setupSubviews() {
        super.setupSubviews()
        messageContainerView.addSubview(messageLabel)
        messageContainerView.addSubview(warningLabel)
    }
    
    override func configure(with message: MessageType, at indexPath: IndexPath, and messagesCollectionView: MessagesCollectionView) {
        super.configure(with: message, at: indexPath, and: messagesCollectionView)
        updateBubbleVisibility()
        updateWarning(with: message)
        
//        guard let displayDelegate = messagesCollectionView.messagesDisplayDelegate else {
//            fatalError(MessageKitError.nilMessagesDisplayDelegate)
//        }
        
//        messageLabel.backgroundColor = .red
//        messageContainerView.bubbleImage.isHidden = true
//        messageContainerView.shadowImage.isHidden = true
        
        
//        messageLabel.backgroundColor = displayDelegate.accountPalette().tint100.withAlphaComponent(0.45)// MDCPalette.grey.tint800.withAlphaComponent(0.45)
        messageLabel.textColor = .white
        messageLabel.isHidden = false
        self.backgroundColor = .clear
        messageLabel.configure {
            switch message.kind {
                case .call(let call):
                    if call.incoming {
                        if call.missed {
                            messageLabel.attributedText = NSAttributedString(string: L10n.text("chat_message_missed_call", fallback: "Missed call"), attributes: [
                                .font: UIFont.preferredFont(forTextStyle: .caption1),
                                .foregroundColor: UIColor.white,
                            ])
                        } else {
                            messageLabel.attributedText = NSAttributedString(string: L10n.text("chat_message_incoming", fallback: "Incoming call"), attributes: [
                                .font: UIFont.preferredFont(forTextStyle: .caption1),
                                .foregroundColor: UIColor.white,
                            ])
                        }
                    } else {
                        if call.missed {
                            messageLabel.attributedText = NSAttributedString(string: L10n.text("chat_message_outgoing", fallback: "Outgoing call"), attributes: [
                                                                .font: UIFont.preferredFont(forTextStyle: .caption1),
                                                                .foregroundColor: UIColor.white,
                                                            ])
                        } else {
                            messageLabel.attributedText = NSAttributedString(string: L10n.text("chat_message_outgoing", fallback: "Outgoing call"), attributes: [
                                .font: UIFont.preferredFont(forTextStyle: .caption1),
                                .foregroundColor: UIColor.white,
                            ])
                        }
                    }
                    messageLabel.backgroundColor = .clear
                case .system(let text):
                    messageLabel.attributedText = text
                    messageLabel.backgroundColor = .clear
                case .date(let text):
                    messageLabel.attributedText = text
                    messageLabel.isHidden = false
                    self.backgroundColor = .clear
                    messageLabel.backgroundColor = UIColor.black.withAlphaComponent(0.2)
                case .unread(let text):
                    messageLabel.attributedText = text
                    messageLabel.backgroundColor = .clear
                    self.backgroundColor = UIColor.black.withAlphaComponent(0.2)
            default:
                break
            }
            messageLabel.textAlignment = .center
        }
    }

    override func reconfigureContent(with message: MessageType, at indexPath: IndexPath,
        and messagesCollectionView: MessagesCollectionView) {
        super.reconfigureContent(with: message, at: indexPath, and: messagesCollectionView)
        updateWarning(with: message)
    }

    override func reconfigureContent(with message: MessageType, at indexPath: IndexPath,
        and messagesCollectionView: MessagesCollectionView, changeMask: ChatMessageChangeMask) {
        super.reconfigureContent(with: message, at: indexPath, and: messagesCollectionView, changeMask: changeMask)
        updateWarning(with: message)
    }

    #if DEBUG
    private func layoutRecordingPlayer() {
        let width = min(300, max(0, messageContainerView.bounds.width - 32))
        recordingPlayer?.frame = CGRect(x: (messageContainerView.bounds.width - width) / 2,
            y: messageLabel.frame.maxY + 2, width: width, height: 44)
    }
    #endif

    private func updateWarning(with message: MessageType) {
        #if DEBUG
        let link = message.callRecording
        if link != nil && recordingPlayer == nil {
            let player = CallRecordingPlayerView()
            messageContainerView.addSubview(player)
            recordingPlayer = player
        }
        recordingPlayer?.bind(link)
        layoutRecordingPlayer()
        #endif
        if case .system = message.kind { warningLabel.text = message.messageWarningText }
        else { warningLabel.text = nil }
        warningLabel.isHidden = warningLabel.text == nil
    }
    
    override func layoutAvatarView(with attributes: MessagesCollectionViewLayoutAttributes) {
        self.avatarView.frame = .zero
    }
    
    override func layoutMessageContainerView(with attributes: MessagesCollectionViewLayoutAttributes) {
        let origin: CGPoint = .zero
//        origin.y = attributes.messageContainerPadding.top
//        origin.x = (attributes.frame.width - attributes.messageContainerSize.width) / 2
//        origin.x = attributes.frame.midX - attributes.textInlineViewSize.width / 2
        messageContainerView.frame = CGRect(origin: origin, size: attributes.messageContainerSize)
        updateBubbleVisibility()
    }
    override func layoutBottomLabel(with attributes: MessagesCollectionViewLayoutAttributes) {
        messageBottomLabel.frame = .zero
    }
    
    override func layoutMessageTopLabel(with attributes: MessagesCollectionViewLayoutAttributes) {
        messageTopLabel.frame = .zero
    }
    
    /// Used to handle the cell's contentView's tap gesture.
    /// Return false when the contentView does not need to handle the gesture.
    override func cellContentView(canHandle touchPoint: CGPoint) -> Bool {
        let labelPoint = messageContainerView.convert(touchPoint, to: messageLabel)
        return messageLabel.handleGesture(labelPoint)
    }
    
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        var out: [Selector] = []
        if !canPerformAction { return false }
        out = [
            NSSelectorFromString("copy:"),
        ]
        return out.contains(action)
    }
    
    override func panGestureObserver() {
        return
    }

    private func updateBubbleVisibility() {
        messageContainerView.bubble.isHidden = true
        messageContainerView.bubble.layer.mask = nil
        messageContainerView.bubble.layer.backgroundColor = UIColor.clear.cgColor
        messageContainerView.bubble.backgroundColor = .clear
        messageContainerView.backgroundColor = .clear
        containerView.isHidden = true
        containerView.backgroundColor = .clear
    }
}

#if DEBUG
final class CallRecordingPlayerView: UIView {
    private let button = UIButton(type: .system)
    private lazy var waveform = AudioVisualizationView(frame: .zero)
    private lazy var slider = UISlider()
    let time = UILabel()
    private var descriptor: VoiceMessageDescriptor?
    private var observer: UUID?
    private let coordinator: VoiceMessagePlaybackCoordinator

    private let compact: Bool

    init(compact: Bool = false, coordinator: VoiceMessagePlaybackCoordinator = .shared) {
        self.coordinator = coordinator
        self.compact = compact
        super.init(frame: .zero)
        backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        layer.cornerRadius = 22
        button.accessibilityIdentifier = "callRecording.play"
        button.addTarget(self, action: #selector(toggle), for: .touchUpInside)
        if compact {
            addSubview(button)
            return
        }
        slider.accessibilityIdentifier = "callRecording.seek"
        slider.accessibilityLabel = L10n.text("calls__recording__position", fallback: "Recording position")
        slider.addTarget(self, action: #selector(seek), for: .valueChanged)
        slider.isContinuous = false
        waveform.isUserInteractionEnabled = false
        waveform.meteringLevelBarWidth = 2
        waveform.meteringLevelBarInterItem = 1
        waveform.barBackgroundFillColor = .tertiaryLabel
        waveform.gradientStartColor = .systemBlue
        waveform.gradientEndColor = .systemBlue
        slider.addTarget(self, action: #selector(scrub), for: [.touchDragInside, .touchDragOutside])
        let tap = UITapGestureRecognizer(target: self, action: #selector(jump(_:)))
        slider.addGestureRecognizer(tap)
        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        time.textColor = .secondaryLabel
        time.textAlignment = .center
        time.adjustsFontSizeToFitWidth = true
        [button, waveform, slider, time].forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }
    deinit { coordinator.removeObserver(observer) }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = CGRect(x: 0, y: 0, width: 44, height: bounds.height)
        guard !compact else { return }
        slider.frame = CGRect(x: 46, y: 0, width: max(0, bounds.width - 116), height: bounds.height)
        waveform.frame = slider.frame.insetBy(dx: 2, dy: 8)
        time.frame = CGRect(x: bounds.width - 66, y: 0, width: 60, height: bounds.height)
    }

    func bind(_ link: CallRecordingLink?) {
        coordinator.removeObserver(observer)
        observer = nil
        descriptor = link?.descriptor
        isHidden = descriptor == nil
        time.text = nil
        guard let descriptor else {
            if !compact { waveform.reset() }
            return
        }
        if !compact { configureWaveform(descriptor) }
        observer = coordinator.addObserver { [weak self] change in
            guard change.referencePrimary == descriptor.referencePrimary else { return }
            self?.render(change.state)
        }
        render(coordinator.state(for: descriptor))
    }

    private func configureWaveform(_ descriptor: VoiceMessageDescriptor) {
        waveform.reset()
        let hasWaveform = !descriptor.pcm.isEmpty
        waveform.isHidden = !hasWaveform
        slider.minimumTrackTintColor = hasWaveform ? .clear : .systemBlue
        slider.maximumTrackTintColor = hasWaveform ? .clear : .tertiaryLabel
        slider.setThumbImage(hasWaveform ? UIImage() : nil, for: .normal)
        waveform.configureStaticWaveform(levels: descriptor.pcm, revision: descriptor.referencePrimary)
    }

    private func render(_ state: VoiceMessagePlaybackState) {
        guard let descriptor else { return }
        let icon: String
        let label: String
        var seconds = descriptor.duration
        switch state {
        case .playing(let current, _):
            icon = "pause.fill"
            label = "Pause recording"
            seconds = current
        case .paused(let current, _):
            icon = "play.fill"
            label = "Resume recording"
            seconds = current
        case .downloading, .queued:
            icon = "xmark"
            label = "Cancel loading"
        case .failed:
            icon = "arrow.clockwise"
            label = "Retry recording playback"
        default:
            icon = "play.fill"
            label = "Play call recording"
        }
        button.setImage(UIImage(systemName: icon), for: .normal)
        button.accessibilityLabel = label
        if !compact {
            slider.isEnabled = state.isActivePlayback
            if !slider.isTracking { slider.value = Float(state.playbackProgress) }
            waveform.setProgress(slider.value)
        }
        time.text = String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    @objc private func toggle() {
        guard let descriptor, VoIPManager.shared.currentCall == nil else { return }
        if case .queued = coordinator.state(for: descriptor) {
            coordinator.cancelDownload(referencePrimary: descriptor.referencePrimary)
        } else {
            coordinator.handleTap(descriptor)
        }
    }

    @objc private func scrub() {
        waveform.setProgress(slider.value)
    }

    @objc private func jump(_ gesture: UITapGestureRecognizer) {
        guard slider.isEnabled, slider.bounds.width > 0 else { return }
        slider.value = Float(gesture.location(in: slider).x / slider.bounds.width)
        seek()
    }

    @objc private func seek() {
        guard let descriptor else { return }
        _ = coordinator.seek(referencePrimary: descriptor.referencePrimary, percentage: slider.value)
    }
}
#endif
