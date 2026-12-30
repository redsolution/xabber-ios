import RealmSwift
import UIKit

/// Local change detector only. Reports and markup updates need not bump editDate.
/// Don't retain the source body or reference metadata in a copy request.
struct MentionOriginalRevision: Equatable {
    let primary: String
    let editDate: Date?
    let expires: Double
    private let content: Int

    init(_ message: MessageStorageItem) {
        primary = message.primary
        editDate = message.editDate
        expires = message.effectiveAutoDeleteExpiresAt
        var revision = Hasher()
        revision.combine(message.body)
        revision.combine(message.systemMetadata_)
        revision.combine(message.inlineForwards.isEmpty)
        for ref in message.references {
            revision.combine(ref.kind_)
            revision.combine(ref.isLocallyHiddenByReport)
            revision.combine(ref.begin)
            revision.combine(ref.end)
            revision.combine(ref.metadata_)
            revision.combine(ref.mimeType)
        }
        content = revision.finalize()
    }
}

/// A menu is bound to the displayed revision, never to a reusable cell or a
/// mutable index path. No Realm objects, link targets or full originals escape.
struct NotificationContextTarget: Equatable {
    let key: NotificationSelectionKey
    private let compact: String?
    let expires: Double
    private let date: Date
    private let category: XMPPNotificationsManager.Category
    private let source: MentionCardSource?
    private let original: MentionOriginalRevision?
    private let storedRevision: Int
    private let masksAddresses: Bool

    init?(_ row: NotificationStorageItem, key: NotificationSelectionKey,
          card: MentionNotificationCard?, body: String?) {
        let metadata = row.metadata
        if let service = metadata?["xenService"] as? String, service != key.service { return nil }
        guard row.shouldShow, row.category != .contact, !row.isMentionNotification || card != nil else { return nil }
        self.key = key
        date = row.date
        category = row.category
        source = card?.source
        original = card?.original
        storedRevision = Self.storedRevision(row)
        let ttl = original?.expires ?? 0
        expires = min(metadata?["mentionExpiresAt"] as? Double ?? .infinity, ttl > 0 ? ttl : .infinity)
        masksAddresses = card?.maskSearchAddresses == true
        if (!row.isMentionNotification || card?.hasCopyableBody == true),
           let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            compact = masksAddresses ? NotificationsSupport.maskAddresses(body) : body
        } else {
            compact = nil
        }
    }

    var copyTarget: NotificationCopyTarget? {
        compact.map { NotificationCopyTarget(context: self, compact: $0) }
    }

    private static func storedRevision(_ row: NotificationStorageItem) -> Int {
        var revision = Hasher()
        revision.combine(row.stanzaId)
        revision.combine(row.jid)
        revision.combine(row.associatedJid)
        revision.combine(row.displayedNick)
        revision.combine(row.originalSenderJid)
        revision.combine(row.notificationType)
        revision.combine(row.metadata_)
        revision.combine(row.text)
        revision.combine(row.fallbackText)
        return revision.finalize()
    }

    /// Revalidate the displayed revision both at dispatch and before publishing text.
    func isCurrent(in realm: Realm) -> Bool {
        guard expires > Date().timeIntervalSince1970,
              realm.object(ofType: AccountStorageItem.self, forPrimaryKey: key.owner)?.enabled == true,
              let row = key.visibleRow(in: realm), row.date == date, row.category == category,
              Self.storedRevision(row) == storedRevision else { return false }
        guard row.isMentionNotification else {
            guard let compact else { return true }
            return NotificationsSupport.messageText(for: row)?.utf16.elementsEqual(compact.utf16) == true
        }
        let metadata = row.metadata
        guard (metadata?["mentionExpiresAt"] as? Double ?? .infinity) > Date().timeIntervalSince1970,
              row.mentionLinkStatus != .invalidated, row.mentionLinkStatus != .missing,
              MentionCardSource(row, in: realm) == source else { return false }
        let group = row.sourceChatJid ?? ""
        let primary = GroupStorageKey.groupPrimary(owner: key.owner, groupJID: group)
        let snapshot = realm.object(ofType: GroupSnapshotStorageItem.self, forPrimaryKey: primary)
        guard MentionCardSource.permitsGroup(snapshot, primary: primary, in: realm),
              masksAddresses == (snapshot?.privacyRaw != GroupPrivacy.publicGroup.rawValue) else { return false }
        guard let original else {
            return (compact == nil || metadata?["mentionLocalSource"] == nil) &&
                (source?.matches(in: realm).isEmpty ?? true)
        }
        guard let message = source?.current(in: realm) else { return false }
        return MentionOriginalRevision(message) == original
    }
}

/// Only rows with sanitized, copyable content get text actions.
struct NotificationCopyTarget: Equatable {
    let context: NotificationContextTarget
    let compact: String
    var key: NotificationSelectionKey { context.key }

    func isCurrent(in realm: Realm) -> Bool { context.isCurrent(in: realm) }
}

struct NotificationCopySnapshot {
    let target: NotificationCopyTarget
    let expanded: Bool
    let text: String

    /// Share M24's ordered, batched resolution. Only explicit expansion may
    /// replace the compact preview with the complete spoiler-filtered body.
    static func resolve(_ keys: [NotificationSelectionKey], in realm: Realm,
                        expandedPrimaries: Set<String> = []) -> [Self] {
        let items = keys.compactMap { key -> NotificationStorageItem? in
            guard realm.object(ofType: AccountStorageItem.self, forPrimaryKey: key.owner)?.enabled == true else { return nil }
            return key.visibleRow(in: realm)
        }
        let roster = NotificationsSupport.rosterMap(in: realm, for: items)
        let cards = MentionNotificationCard.resolve(items, in: realm, rosterMap: roster)
        return items.compactMap { item in
            let card = cards[item.primary]
            let body = card?.formattedBody().string ?? NotificationsSupport.messageText(for: item)
            let key = NotificationSelectionKey(item, in: realm)
            guard let target = NotificationContextTarget(item, key: key, card: card, body: body)?.copyTarget else {
                return nil
            }
            // Transient XEN details are display-only. Never substitute a
            // different, clipped string when selection starts on a full page.
            if expandedPrimaries.contains(item.primary), let card, !card.hasLocalOriginal,
               card.isTruncated, let source = card.source,
               MentionNotificationCopies.shared.value(for: source, in: realm) != nil { return nil }
            guard expandedPrimaries.contains(item.primary), let card, card.hasLocalOriginal else {
                return Self(target: target, expanded: false, text: target.compact)
            }
            guard let original = card.source?.current(in: realm) else { return nil }
            let full = card.formattedBody(expanded: MentionExpandedBody(original, limit: .max)).string
            return Self(target: target, expanded: true,
                        text: card.maskSearchAddresses ? NotificationsSupport.maskAddresses(full) : full)
        }
    }

    private func fragment(_ ranges: [NSRange]) -> String? {
        let string = text as NSString
        var end = 0
        var result = ""
        for range in ranges {
            guard range.location >= end, range.location <= string.length,
                  range.length > 0, range.length <= string.length - range.location,
                  Range(range, in: text) != nil,
                  string.rangeOfComposedCharacterSequences(for: range) == range else { return nil }
            result += string.substring(with: range)
            end = NSMaxRange(range)
        }
        return result.isEmpty ? nil : result
    }

    func selectedText(matching displayed: Self, ranges: [NSRange]) -> String? {
        // String equality alone permits different UTF-16 offsets after normalization.
        guard target == displayed.target, expanded == displayed.expanded,
              text.utf16.elementsEqual(displayed.text.utf16) else { return nil }
        return fragment(ranges)
    }
}

struct NotificationCopyPayload {
    private let targets: [NotificationCopyTarget]
    let text: String

    static func prepare(_ targets: [NotificationCopyTarget], in realm: Realm,
                        expandedPrimaries: Set<String> = [],
                        selection: (NotificationCopySnapshot, [NSRange])? = nil) -> Self? {
        guard !targets.isEmpty else { return nil }
        let items = NotificationCopySnapshot.resolve(targets.map(\.key), in: realm, expandedPrimaries: expandedPrimaries)
        guard items.map(\.target) == targets else { return nil }
        if let (displayed, ranges) = selection {
            guard items.count == 1, let text = items[0].selectedText(matching: displayed, ranges: ranges) else { return nil }
            return Self(targets: targets, text: text)
        }
        return Self(targets: targets, text: items.map(\.text).joined(separator: "\n"))
    }

    @MainActor
    func write(to pasteboard: UIPasteboard, in realm: Realm) -> Bool {
        realm.refresh()
        guard !text.isEmpty, targets.allSatisfy({ $0.isCurrent(in: realm) }) else { return false }
        pasteboard.string = text
        return true
    }
}

enum NotificationCopyAction: CaseIterable {
    case copy, selectText

    var title: String {
        switch self {
        case .copy: return L10n.text("common__action__copy", fallback: "Copy")
        case .selectText: return L10n.text("notifications__copy__select_text", fallback: "Select text")
        }
    }

    var symbol: String { self == .copy ? "doc.on.doc" : "text.cursor" }

    /// Avoid UIKit's default snapshot of the entire card (including forwards).
    @MainActor
    static func preview(_ target: NotificationCopyTarget) -> UIViewController {
        let controller = UIViewController()
        let text = UITextView()
        text.isEditable = false
        text.isSelectable = false
        text.font = .preferredFont(forTextStyle: .body)
        text.adjustsFontForContentSizeCategory = true
        text.textContainerInset = .init(top: 16, left: 12, bottom: 16, right: 12)
        text.text = target.compact
        controller.view = text
        controller.preferredContentSize = CGSize(width: 320, height: min(250, text.sizeThatFits(
            CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)).height))
        return controller
    }
}

/// Keep watching while UIKit owns the menu or covers the feed with a sheet.
/// Expiry is time-based and does not necessarily produce a Realm notification.
@MainActor
final class NotificationContextWatch {
    let target: NotificationContextTarget
    private var token: NotificationToken?
    private var timeout: DispatchWorkItem?

    init(_ target: NotificationContextTarget, invalidate: @escaping () -> Void) {
        self.target = target
        token = try? WRealm.safe().observe { _, realm in
            if !target.isCurrent(in: realm) { invalidate() }
        }
        if target.expires.isFinite {
            let item = DispatchWorkItem(block: invalidate)
            timeout = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, target.expires - Date().timeIntervalSince1970),
                                          execute: item)
        }
    }

    deinit {
        timeout?.cancel()
        token?.invalidate()
    }
}

/// The system's Copy command (including Command-C) must never reach
/// UITextView's default attributed-string export.
final class NotificationSelectionTextView: UITextView {
    var requestCopy: (([NSRange]) -> Void)?

    override func copy(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        if #available(iOS 26, *) { requestCopy?(selectedRanges) }
        else { requestCopy?([selectedRange]) }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(copy(_:)) { return requestCopy != nil && selectedRange.length > 0 }
        guard action == #selector(select(_:)) || action == #selector(selectAll(_:)) else { return false }
        return super.canPerformAction(action, withSender: sender)
    }
}

final class NotificationTextSelectionViewController: UIViewController, UITextViewDelegate {
    let textView = NotificationSelectionTextView()
    private(set) var snapshot: NotificationCopySnapshot?
    var onCopy: (([NSRange]) -> Void)?
    var onInvalidated: (() -> Void)?
    private var watch: NotificationContextWatch?

    init(snapshot: NotificationCopySnapshot) {
        self.snapshot = snapshot
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NotificationCopyAction.selectText.title
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self,
                                                           action: #selector(close))
        let copy = UIBarButtonItem(image: UIImage(systemName: NotificationCopyAction.copy.symbol),
                                   style: .plain, target: self, action: #selector(copySelection))
        copy.accessibilityLabel = NotificationCopyAction.copy.title
        copy.accessibilityIdentifier = "notifications.selection.copy"
        copy.isEnabled = false
        navigationItem.rightBarButtonItem = copy
        textView.accessibilityIdentifier = "notifications.selection.text"
        textView.isEditable = false
        textView.isSelectable = true
        textView.dataDetectorTypes = []
        textView.textDragInteraction?.isEnabled = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = .init(top: 16, left: 12, bottom: 16, right: 12)
        textView.text = snapshot?.text
        textView.delegate = self
        textView.requestCopy = { [weak self] ranges in self?.onCopy?(ranges) }
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let target = snapshot?.target, let realm = try? WRealm.safe(), target.isCurrent(in: realm) else {
            onInvalidated?()
            return
        }
        watch = NotificationContextWatch(target.context) { [weak self] in self?.onInvalidated?() }
        textView.becomeFirstResponder()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true { invalidate() }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        navigationItem.rightBarButtonItem?.isEnabled = textView.selectedRange.length > 0
    }

    @available(iOS 16.0, *)
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                  suggestedActions: [UIMenuElement]) -> UIMenu? {
        // Only standard selection operations and our checked plain-text copy.
        UIMenu(children: suggestedActions.compactMap { element in
            guard let command = element as? UICommand,
                  command.action == #selector(UIResponderStandardEditActions.selectAll(_:)) else { return nil }
            return command
        } + [UIAction(title: NotificationCopyAction.copy.title,
                      image: UIImage(systemName: NotificationCopyAction.copy.symbol)) { [weak self] _ in
            self?.copySelection()
        }])
    }

    @objc private func copySelection() { textView.copy(nil) }

    @objc private func close() {
        invalidate()
        dismiss(animated: true)
    }

    func invalidate() {
        watch = nil
        snapshot = nil
        onCopy = nil
        onInvalidated = nil
        textView.requestCopy = nil
        textView.resignFirstResponder()
        textView.text = ""
        navigationItem.rightBarButtonItem?.isEnabled = false
    }
}
