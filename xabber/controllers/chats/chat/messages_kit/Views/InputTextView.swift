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

import UIKit

protocol InputTextViewKeyHandler: AnyObject {
    func canHandle(_ input: String, in field: InputTextView) -> Bool
    func handle(_ input: String, shift: Bool, in field: InputTextView)
}

/**
 A UITextView that has a UILabel embedded for placeholder text
 
 ## Important Notes ##
 1. Changing the font, textAlignment or textContainerInset automatically performs the same modifications to the placeholderLabel
 2. Intended to be used in an `MessageInputBar`
 3. Default placeholder text is "New Message"
 4. Will pass a pasted image it's `MessageInputBar`'s `InputManager`s
 */
final class InputTextView: UITextView {
    
    // MARK: - Properties
    
//    final override var text: String! {
//        didSet {
//            postTextViewDidChangeNotification()
//            placeholderLabel.isHidden = !text.isEmpty
//        }
//    }
    
    final override var attributedText: NSAttributedString! {
        didSet {
            postTextViewDidChangeNotification()
            placeholderLabel.isHidden = !text.isEmpty
        }
    }
    
    /// The images that are currently stored as NSTextAttachment's
    final var images: [UIImage] {
        return parseForAttachedImages()
    }
    
    final var components: [Any] {
        return parseForComponents()
    }
    
    final var isImagePasteEnabled: Bool = true
    final var isFirstFocusDiagnosticsEnabled: Bool = false
    weak var keyHandler: InputTextViewKeyHandler?
    
    /// A UILabel that holds the InputTextView's placeholder text
    public let placeholderLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textColor = .lightGray
        label.text = "Message".localizeString(id: "message", arguments: [])
        label.backgroundColor = .clear
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    let timerButton: UIButton = {
        let button = UIButton(frame: CGRect(square: 40))
        
        button.setImage(UIImage(systemName: "stopwatch"), for: .normal)
        button.tintColor = .secondaryLabel
        button.isEnabled = true
        button.translatesAutoresizingMaskIntoConstraints = false
        
        return button
    }()
    
    /// The placeholder text that appears when there is no text. The default value is "New Message"
    final var placeholder: String? = "Message".localizeString(id: "message", arguments: []) {
        didSet {
            placeholderLabel.text = placeholder
        }
    }
    
    /// The placeholderLabel's textColor
    final var placeholderTextColor: UIColor? = .lightGray {
        didSet {
            placeholderLabel.textColor = placeholderTextColor
        }
    }
    
    /// The UIEdgeInsets the placeholderLabel has within the InputTextView
    final var placeholderLabelInsets: UIEdgeInsets = UIEdgeInsets(top: 7, left: 8, bottom: 9, right: 13) {
        didSet {
            updateConstraintsForPlaceholderLabel()
        }
    }
    
    /// The font of the InputTextView. When set the placeholderLabel's font is also updated
    final override var font: UIFont! {
        didSet {
            placeholderLabel.font = font
        }
    }
    
    /// The textAlignment of the InputTextView. When set the placeholderLabel's textAlignment is also updated
    final override var textAlignment: NSTextAlignment {
        didSet {
            placeholderLabel.textAlignment = textAlignment
        }
    }
    
    final override var scrollIndicatorInsets: UIEdgeInsets {
        didSet {
            // When .zero a rendering issue can occur
            if scrollIndicatorInsets == .zero {
                scrollIndicatorInsets = UIEdgeInsets(top: .leastNonzeroMagnitude,
                                                     left: .leastNonzeroMagnitude,
                                                     bottom: .leastNonzeroMagnitude,
                                                     right: .leastNonzeroMagnitude)
            }
        }
    }
    
    /// The constraints of the placeholderLabel
    private var placeholderLabelConstraintSet: NSLayoutConstraintSet?
    private var timerButtonConstraintSet: NSLayoutConstraintSet?
    
    // MARK: - Initializers
    
    public convenience init() {
        self.init(frame: .zero)
    }
    
    public override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setup()
    }
    
    required public init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        setup()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    // MARK: - Setup
    
    /// Sets up the default properties
    final func setup() {
        
        font = AppearanceTypography.currentFont(textStyle: .body)
//        textContainerInset = UIEdgeInsets(top: 7, left: 8, bottom: 9, right: 13)
        textContainerInset = UIEdgeInsets(top: 7, left: 4, bottom: 9, right: 8)
        scrollIndicatorInsets = UIEdgeInsets(top: .leastNonzeroMagnitude,
                                             left: .leastNonzeroMagnitude,
                                             bottom: .leastNonzeroMagnitude,
                                             right: .leastNonzeroMagnitude)
        isScrollEnabled = false
//        layer.cornerRadius = 5.0
//        layer.borderWidth = 1.25
//        layer.borderColor = UIColor.lightGray.cgColor
        allowsEditingTextAttributes = false
//        setupTimerButton()
        setupPlaceholderLabel()
        setupObservers()
    }
    
    // swiftlint:disable colon
    /// Adds the placeholderLabel to the view and sets up its initial constraints
    private func setupPlaceholderLabel() {
        
        addSubview(placeholderLabel)
        placeholderLabelConstraintSet = NSLayoutConstraintSet(
            top:     placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: placeholderLabelInsets.top),
            bottom:  placeholderLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -placeholderLabelInsets.bottom),
            left:    placeholderLabel.leftAnchor.constraint(equalTo: leftAnchor, constant: placeholderLabelInsets.left),
            right:   placeholderLabel.rightAnchor.constraint(equalTo: rightAnchor, constant: -placeholderLabelInsets.right),
            centerX: placeholderLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerY: placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            )
        placeholderLabelConstraintSet?.centerX?.priority = .defaultLow
        placeholderLabelConstraintSet?.centerY?.priority = .defaultLow
        placeholderLabelConstraintSet?.activate()
    }
    
    private func setupTimerButton() {
        addSubview(timerButton)
        
//        timerButton.frame = CGRect(origin: CGPoint(x: self.bounds.width - 44, y: 0), size: CGSize(square: 36))
        
        NSLayoutConstraint.activate([
            timerButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 0),
            timerButton.rightAnchor.constraint(equalTo: rightAnchor, constant: -8),
            timerButton.widthAnchor.constraint(equalToConstant: 36),
            timerButton.heightAnchor.constraint(equalToConstant: 36)
        ])
        
//        timerButtonConstraintSet = NSLayoutConstraintSet(
//            bottom: timerButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 0),
//            right: timerButton.rightAnchor.constraint(equalTo: rightAnchor, constant: -8),
//            width: timerButton.widthAnchor.constraint(equalToConstant: 36),
//            height: timerButton.heightAnchor.constraint(equalToConstant: 36)
//        )
//        timerButtonConstraintSet?.activate()
    }
    // swiftlint:enable colon
    
    /// Adds the required notification observers
    private func setupObservers() {
        
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(InputTextView.redrawTextAttachments),
                                               name: UIDevice.orientationDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appearanceDidChange),
            name: .appearanceDidChange,
            object: nil
        )
    }

    @objc private func appearanceDidChange() {
        font = AppearanceTypography.currentFont(textStyle: .body)
        setNeedsLayout()
        invalidateIntrinsicContentSize()
    }
    
    /// Updates the placeholderLabels constraint constants to match the placeholderLabelInsets
    private func updateConstraintsForPlaceholderLabel() {
        
        placeholderLabelConstraintSet?.top?.constant = placeholderLabelInsets.top
        placeholderLabelConstraintSet?.bottom?.constant = -placeholderLabelInsets.bottom
        placeholderLabelConstraintSet?.left?.constant = placeholderLabelInsets.left
        placeholderLabelConstraintSet?.right?.constant = -placeholderLabelInsets.right
    }
    
    // MARK: - Notification
    
    final func postTextViewDidChangeNotification() {
        NotificationCenter.default.post(name: UITextView.textDidChangeNotification, object: self)
    }
    
    // MARK: - First Focus Diagnostics

    final override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let shouldStartDiagnostics = ChatComposerTouchHitTestPolicy.shouldStart(
            isDiagnosticsEnabled: isFirstFocusDiagnosticsEnabled,
            isTouchEvent: event?.type == .touches,
            containsPoint: self.point(inside: point, with: event)
        )
        if shouldStartDiagnostics {
            ChatComposerFirstFocusDiagnostics.shared.beginIfNeeded(
                stage: .touchHitTest,
                windowAttached: window != nil,
                inputView: self
            )
        }
        return super.hitTest(point, with: event)
    }

    final override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isFirstFocusDiagnosticsEnabled else {
            return super.touchesBegan(touches, with: event)
        }

        let diagnostics = ChatComposerFirstFocusDiagnostics.shared
        let span = diagnostics.beginIfNeeded(
            stage: .touchBegan,
            windowAttached: window != nil,
            inputView: self
        )
        super.touchesBegan(touches, with: event)
        diagnostics.endSpan(
            span,
            stage: .touchReturned,
            value: isFirstResponder ? 1 : 0
        )
    }

    final override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isFirstFocusDiagnosticsEnabled else {
            return super.touchesEnded(touches, with: event)
        }

        let diagnostics = ChatComposerFirstFocusDiagnostics.shared
        let span = diagnostics.beginSpan(stage: .touchEndedBegin)
        super.touchesEnded(touches, with: event)
        diagnostics.endSpan(
            span,
            stage: .touchEndedReturn,
            value: isFirstResponder ? 1 : 0
        )
    }

    final override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard isFirstFocusDiagnosticsEnabled else {
            return
        }
        ChatComposerFirstFocusDiagnostics.shared.record(
            stage: .touchCancelled,
            value: isFirstResponder ? 1 : 0
        )
    }

    final override func becomeFirstResponder() -> Bool {
        guard isFirstFocusDiagnosticsEnabled else {
            return super.becomeFirstResponder()
        }

        let diagnostics = ChatComposerFirstFocusDiagnostics.shared
        let span = diagnostics.beginIfNeeded(
            stage: .becomeFirstResponderBegin,
            windowAttached: window != nil,
            inputView: self
        )
        let didBecomeFirstResponder = super.becomeFirstResponder()
        diagnostics.endSpan(
            span,
            stage: .becomeFirstResponderEnd,
            value: didBecomeFirstResponder ? 1 : 0
        )
        return didBecomeFirstResponder
    }

    // MARK: - Image Paste Support
    
    final override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {

        if action == NSSelectorFromString("paste:") {
            let diagnostics = ChatComposerFirstFocusDiagnostics.shared
            let span = isFirstFocusDiagnosticsEnabled
                ? diagnostics.beginSpan(stage: .actionQueryBegin)
                : nil
            let hasImage = UIPasteboard.general.image != nil
            let canPerform = hasImage
                ? isImagePasteEnabled
                : super.canPerformAction(action, withSender: sender)
            diagnostics.endSpan(
                span,
                stage: .actionQueryEnd,
                value: canPerform ? 1 : 0,
                value2: hasImage ? 1 : 0
            )
            return canPerform
        }
        return super.canPerformAction(action, withSender: sender)
    }
    
    final override func paste(_ sender: Any?) {

        guard UIPasteboard.general.image == nil else {
            return
        }
        if SettingManager.shared.isLinkTrackingRemovalEnabled,
           let pastedText = UIPasteboard.general.string {
            let cleaned = LinkTrackingSanitizer.stripTracking(inText: pastedText)
            if cleaned != pastedText {
                insertText(cleaned)
                return
            }
        }
        return super.paste(sender)
    }
    
    /// Addes a new UIImage to the NSTextContainer as an NSTextAttachment
    ///
    /// - Parameter image: The image to add
    private func pasteImageInTextContainer(with image: UIImage) {

        // Add the new image as an NSTextAttachment
        let attributedImageString = NSAttributedString(attachment: textAttachment(using: image))
        
        let isEmpty = attributedText.length == 0
        
        // Add a new line character before the image, this is what iMessage does
        let newAttributedStingComponent = isEmpty ? NSMutableAttributedString(string: "") : NSMutableAttributedString(string: "\n")
        newAttributedStingComponent.append(attributedImageString)
        
        // Add a new line character after the image, this is what iMessage does
        newAttributedStingComponent.append(NSAttributedString(string: "\n"))
        
        // The attributes that should be applied to the new NSAttributedString to match the current attributes
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key.font: font ?? UIFont.preferredFont(forTextStyle: .body),
            NSAttributedString.Key.foregroundColor: textColor ?? .black
            ]
        newAttributedStingComponent.addAttributes(attributes, range: NSRange(location: 0, length: newAttributedStingComponent.length))
        
        textStorage.beginEditing()
        // Paste over selected text
        textStorage.replaceCharacters(in: selectedRange, with: newAttributedStingComponent)
        textStorage.endEditing()
        
        // Advance the range to the selected range plus the number of characters added
        let location = selectedRange.location + (isEmpty ? 2 : 3)
        selectedRange = NSRange(location: location, length: 0)
    
        // Broadcast a notification to recievers such as the MessageInputBar which will handle resizing
        NotificationCenter.default.post(name: UITextView.textDidChangeNotification, object: self)
    }
    
    /// Returns an NSTextAttachment the provided image that will fit inside the NSTextContainer
    ///
    /// - Parameter image: The image to create an attachment with
    /// - Returns: The formatted NSTextAttachment
    private func textAttachment(using image: UIImage) -> NSTextAttachment {
        
        guard let cgImage = image.cgImage else { return NSTextAttachment() }
        let scale = image.size.width / (frame.width - 2 * (textContainerInset.left + textContainerInset.right))
        let textAttachment = NSTextAttachment()
        textAttachment.image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
        return textAttachment
    }
    
    /// Returns all images that exist as NSTextAttachment's
    ///
    /// - Returns: An array of type UIImage
    private func parseForAttachedImages() -> [UIImage] {
        
        var images = [UIImage]()
        let range = NSRange(location: 0, length: attributedText.length)
        attributedText.enumerateAttribute(.attachment, in: range, options: [], using: { value, range, _ -> Void in
            
            if let attachment = value as? NSTextAttachment {
                if let image = attachment.image {
                    images.append(image)
                } else if let image = attachment.image(forBounds: attachment.bounds,
                                                       textContainer: nil,
                                                       characterIndex: range.location) {
                    images.append(image)
                }
            }
        })
        return images
    }
    
    /// Returns an array of components (either a String or UIImage) that makes up the textContainer in
    /// the order that they were typed
    ///
    /// - Returns: An array of objects guaranteed to be of UIImage or String
    private func parseForComponents() -> [Any] {
        
        var components = [Any]()
        var attachments = [(NSRange, UIImage)]()
        let length = attributedText.length
        let range = NSRange(location: 0, length: length)
        attributedText.enumerateAttribute(.attachment, in: range) { (object, range, _) in
            if let attachment = object as? NSTextAttachment {
                if let image = attachment.image {
                    attachments.append((range, image))
                } else if let image = attachment.image(forBounds: attachment.bounds,
                                                       textContainer: nil,
                                                       characterIndex: range.location) {
                    attachments.append((range,image))
                }
            }
        }
        
        var curLocation = 0
        if attachments.count == 0 {
            let text = attributedText.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                components.append(text)
            }
        }
        else {
            attachments.forEach { (attachment) in
                let (range, image) = attachment
                if curLocation < range.location {
                    let textRange = NSMakeRange(curLocation, range.location)
                    let text = attributedText.attributedSubstring(from: textRange).string.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        components.append(text)
                    }
                }
                
                curLocation = range.location + range.length
                components.append(image)
            }
            if curLocation < length - 1  {
                let text = attributedText.attributedSubstring(from: NSMakeRange(curLocation, length - curLocation)).string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    components.append(text)
                }
            }
        }

        return components
    }
    
    /// Redraws the NSTextAttachments in the NSTextContainer to fit the current bounds
    @objc
    private func redrawTextAttachments() {
        guard images.count > 0 else { return }
        let range = NSRange(location: 0, length: attributedText.length)
        attributedText.enumerateAttribute(.attachment, in: range, options: [], using: { value, _, _ -> Void in
            if let attachment = value as? NSTextAttachment, let image = attachment.image {
                
                // Calculates a new width/height ratio to fit the image in the current frame
                let newWidth = frame.width - 2 * (textContainerInset.left + textContainerInset.right)
                let ratio = image.size.height / image.size.width
                attachment.bounds.size = CGSize(width: newWidth, height: ratio * newWidth)
            }
        })
        layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
    }

    // Only the active editor advertises these commands. Priority is needed for
    // Tab (focus navigation) and the system arrow keys on a hardware keyboard.
    override var keyCommands: [UIKeyCommand]? {
        let inherited = super.keyCommands ?? []
        guard let keyHandler, isFirstResponder, markedTextRange == nil else { return inherited }
        let inputs: [(String, UIKeyModifierFlags)] = [
            ("\t", []), ("\t", .shift), (UIKeyCommand.inputUpArrow, []),
            (UIKeyCommand.inputDownArrow, []), ("\r", []), (UIKeyCommand.inputEscape, [])
        ]
        let active = inputs.compactMap { input, flags -> UIKeyCommand? in
            guard keyHandler.canHandle(input, in: self) else { return nil }
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(handleSuggestionCommand))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        return active + inherited
    }

    @objc private func handleSuggestionCommand(_ command: UIKeyCommand) {
        guard let input = command.input, let keyHandler, keyHandler.canHandle(input, in: self) else { return }
        keyHandler.handle(input, shift: command.modifierFlags.contains(.shift), in: self)
    }

    private(set) var isModifiedReturn = false

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Key commands may not have been refreshed since the panel appeared.
        if let key = presses.first?.key {
            let flags = key.modifierFlags.intersection([.command, .alternate, .control, .shift])
            let input: String?
            switch key.keyCode {
            case .keyboardTab: input = "\t"
            case .keyboardUpArrow: input = UIKeyCommand.inputUpArrow
            case .keyboardDownArrow: input = UIKeyCommand.inputDownArrow
            case .keyboardEscape: input = UIKeyCommand.inputEscape
            case .keyboardReturnOrEnter, .keypadEnter:
                isModifiedReturn = !flags.isEmpty
                input = "\r"
            default: input = nil
            }
            if let input, flags.isEmpty || (input == "\t" && flags == .shift),
               let keyHandler, keyHandler.canHandle(input, in: self) {
                keyHandler.handle(input, shift: flags == .shift, in: self)
                return
            }
        }
        defer { isModifiedReturn = false }
        super.pressesBegan(presses, with: event)
    }
}
