import UIKit
import RealmSwift

/// Only immutable lookup data travels with a row. The same source rules apply
/// to the batch list query and to a visible cell's observation.
struct MentionCardSource: Equatable {
    let key: NotificationSelectionKey
    let group: String
    let id: String
    let byStanza: Bool
    let author: String?
    let expires: Double?
    private let revision: Int
    private let receiptID: String?
    private let trustedScope: Bool
    let permitsLookup: Bool

    init?(_ item: NotificationStorageItem, in realm: Realm) {
        guard let metadata = item.metadata, let group = metadata["sourceChatJid"] as? String,
              !group.isEmpty else { return nil }
        let stanza = metadata["sourceArchivedId"] as? String ?? ""
        let id = stanza.isEmpty ? metadata["sourceMessageId"] as? String ?? "" : stanza
        guard !id.isEmpty else { return nil }
        self.id = id
        self.group = group
        byStanza = !stanza.isEmpty
        author = metadata["sourceSenderId"] as? String
        expires = metadata["mentionExpiresAt"] as? Double
        key = NotificationSelectionKey(item, in: realm)
        revision = item.metadata_.hashValue
        receiptID = metadata[NotificationRetraction.metadataKey] as? String
        let service = metadata["xenService"] as? String
        let status = (metadata["linkStatus_"] as? String).flatMap(NotificationStorageItem.MentionLinkStatus.init(rawValue:))
        let type = metadata["sourceConversationType_"] as? String
        trustedScope = (service == nil || service == key.service) &&
            (type == nil || type == ClientSynchronizationManager.ConversationType.group.rawValue) &&
            status != .missing && status != .invalidated
        permitsLookup = trustedScope && !stanza.isEmpty && service?.isEmpty == false &&
            status == .pending && metadata["mentionLocalSource"] == nil
    }

    /// Reconciling an original replaces preview metadata. Re-check the
    /// receipt and target independently of that expected revision change.
    func loadedOriginal(in realm: Realm) -> Bool {
        guard let row = key.visibleRow(in: realm),
              let updated = Self(row, in: realm),
              updated.receiptID == receiptID, updated.group == group, updated.author == author,
              updated.byStanza, updated.id.utf8.elementsEqual(id.utf8),
              let original = updated.current(in: realm) else { return false }
        return original.archivedId.utf8.elementsEqual(id.utf8)
    }

    func matches(in realm: Realm) -> Results<MessageStorageItem> {
        realm.objects(MessageStorageItem.self).filter(
            "owner == %@ AND opponent == %@ AND conversationType_ == %@ AND " +
                (byStanza ? "archivedId == %@" : "messageId == %@"),
            key.owner, group, ClientSynchronizationManager.ConversationType.group.rawValue, id)
    }

    func permits(_ message: MessageStorageItem) -> Bool {
        guard message.owner == key.owner, message.opponent == group, message.conversationType == .group,
              (byStanza ? message.archivedId : message.messageId) == id,
              (expires ?? .infinity) > Date().timeIntervalSince1970,
              !MentionNotificationPreview.unavailable(message) else { return false }
        if let author, let actual = message.groupchatAuthorId { return author == actual }
        return true
    }

    static func permitsGroup(_ snapshot: GroupSnapshotStorageItem?, primary: String, in realm: Realm) -> Bool {
        guard snapshot?.lifecycleStateRaw != GroupLifecycleState.inactive.rawValue,
              snapshot?.parentJID?.isEmpty != false else { return false }
        let membership = realm.object(ofType: GroupSelfMembershipStorageItem.self, forPrimaryKey: primary)
        return membership?.stateRaw != GroupSelfMembershipState.none.rawValue || membership?.memberID?.isEmpty == false
    }

    func visibleReceipt(in realm: Realm) -> NotificationStorageItem? {
        // The metadata was decoded when the source was built. Validate its
        // revision without deserializing a snapshot for each thumbnail.
        guard trustedScope, (expires ?? .infinity) > Date().timeIntervalSince1970,
              let row = key.visibleRow(in: realm), row.isMentionNotification,
              row.associatedJid == nil || row.associatedJid == group,
              row.metadata_.hashValue == revision,
              realm.object(ofType: AccountStorageItem.self, forPrimaryKey: key.owner)?.enabled != false else { return nil }
        let primary = GroupStorageKey.groupPrimary(owner: key.owner, groupJID: group)
        let snapshot = realm.object(ofType: GroupSnapshotStorageItem.self, forPrimaryKey: primary)
        guard Self.permitsGroup(snapshot, primary: primary, in: realm) else { return nil }
        return row
    }

    func current(in realm: Realm) -> MessageStorageItem? {
        guard visibleReceipt(in: realm) != nil else { return nil }
        let rows = matches(in: realm)
        guard rows.count == 1, let message = rows.first, permits(message) else { return nil }
        return message
    }
}

struct MentionCardMedia: Equatable {
    let owner: String
    let message: String
    let reference: String
    let url: URL
    let video: Bool

    static func items(in message: MessageStorageItem) -> [Self] {
        guard !MentionNotificationPreview.unavailable(message) else { return [] }
        return items(message.references.toArray(), owner: message.owner, message: message.primary)
    }

    static func items(_ refs: [MessageReferenceStorageItem], owner: String, message: String) -> [Self] {
        return refs.compactMap { ref in
            guard ref.kind == .media, !ref.isLocallyHiddenByReport, !ref.isSensitive,
                  ref.owner.isEmpty || ref.owner == owner else { return nil }
            let kind = LastChatAttachmentPreviewFormatter.kind(referenceKindRaw: ref.kind.rawValue,
                mimeType: ref.mimeType, mediaType: ref.metadata?["media-type"] as? String)
            guard kind == .photo || kind == .video else { return nil }
            let snapshot = ChatMessageReferenceSnapshot(ref)
            // Never fetch a full movie, ciphertext or a local path supplied by a peer.
            guard snapshot.downloadDescriptor.state == .plaintext else { return nil }
            var preview = snapshot.wireThumbnailUrl
            if preview == nil, kind == .video { preview = snapshot.videoPreviewUrl }
            if preview == nil, kind == .photo { preview = snapshot.downloadUrl }
            guard let url = preview else { return nil }
            if url.isFileURL {
                guard kind == .video, url.resolvingSymlinksInPath().path.hasPrefix(NSHomeDirectory() + "/"),
                      FileManager.default.fileExists(atPath: url.path) else { return nil }
            } else if url.scheme?.lowercased() == "data" {
                guard MessageMediaThumbnailDataURLPolicy.url(from: url.absoluteString) != nil else { return nil }
            } else {
                guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
                      url.user == nil, url.password == nil else { return nil }
            }
            return Self(owner: owner, message: message, reference: ref.primary,
                        url: url, video: kind == .video)
        }
    }
}

final class MentionMediaStrip: UIStackView {
    var pipeline: ChatThumbnailServing = ChatMediaThumbnailPipeline.shared
    private(set) var imageViews = [UIImageView]()
    private var subscriptions = [ChatThumbnailSubscription]()
    private var generation = UUID()
    private static let columns = 3

    func show(_ items: [MentionCardMedia], expanded: Bool, valid: @escaping () -> Bool = { true }) {
        generation = UUID()
        subscriptions.forEach { $0.cancel() }
        subscriptions.removeAll()
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        imageViews.removeAll()
        isHidden = items.isEmpty
        guard !items.isEmpty else { return }
        axis = .vertical
        spacing = 4
        isUserInteractionEnabled = false
        let token = generation
        let visible = items.prefix(expanded ? items.count : Self.columns)
        let automatic = DataStoragePreferences.shared.photos(DataStorageChatKind(conversationType: .group))
        for (index, item) in visible.enumerated() {
            if index % Self.columns == 0 {
                let row = UIStackView()
                row.spacing = 4
                row.distribution = .fillEqually
                let height = row.heightAnchor.constraint(equalToConstant: 80)
                height.priority = .defaultHigh
                height.isActive = true
                addArrangedSubview(row)
            }
            guard let row = arrangedSubviews.last as? UIStackView else { continue }
            let view = UIImageView()
            view.backgroundColor = .tertiarySystemFill
            view.contentMode = .scaleAspectFill
            view.layer.cornerRadius = 8
            view.clipsToBounds = true
            view.isAccessibilityElement = true
            view.accessibilityLabel = LastChatAttachmentPreviewFormatter.text(for: [item.video ? .video : .photo])
            view.accessibilityIdentifier = "notifications.mention.thumbnail.\(index)"
            row.addArrangedSubview(view)
            imageViews.append(view)
            if index == visible.count - 1, items.count > visible.count {
                let more = UILabel()
                more.text = "+\(items.count - visible.count)"
                more.font = .preferredFont(forTextStyle: .headline)
                more.textAlignment = .center
                more.textColor = .white
                more.backgroundColor = UIColor.black.withAlphaComponent(0.55)
                more.frame = view.bounds
                more.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                view.addSubview(more)
                view.accessibilityValue = more.text
            }
            let request = ChatThumbnailRequest(url: item.url, displaySize: .init(width: 240, height: 80),
                scale: Double(UIScreen.main.scale), traitStyle: ChatThumbnailTraitStyle(traitCollection.userInterfaceStyle),
                owner: item.owner, allowsImageConsent: false,
                cacheOnly: !automatic && !item.url.isFileURL && item.url.scheme != "data")
            let consumer = ChatThumbnailConsumer(identity: .init(kind: item.video ? .videoPreview : .image,
                messagePrimary: item.message, referencePrimary: item.reference), role: .visible(UUID()))
            subscriptions.append(pipeline.acquire(request, consumer: consumer) { [weak self, weak view] result in
                guard case .success(let delivery) = result else { return }
                DispatchQueue.main.async {
                    guard self?.generation == token, valid() else { return }
                    view?.image = delivery.image
                }
            })
        }
    }
}

/// Only a palette key goes to the view. Never infer identity from display text
/// or put a member's URI in a cached preview or attributed link.
struct MentionCardTint: Equatable {
    let key: String
    let personal: Bool
    let owner: String

    static func resolve(_ refs: [MessageReferenceStorageItem], owner: String, group: String?,
                        in realm: Realm?) -> [Int: Self] {
        guard let realm, let group, !group.isEmpty else { return [:] }
        let groupID = GroupStorageKey.bareJID(group)
        return resolve(memberTargets(refs, owner: owner, groupID: groupID),
                       owner: owner, groupID: groupID, in: realm)
    }

    static func memberTargets(_ refs: [MessageReferenceStorageItem], owner: String, groupID: String) -> [(Int, String)] {
        refs.compactMap { ref -> (Int, String)? in
            guard ref.kind == .mention, !ref.isLocallyHiddenByReport,
                  ref.owner.isEmpty || ref.owner == owner, ref.begin >= 0, ref.begin < ref.end,
                  let uri = ref.metadata?["uri"] as? String ?? ref.url,
                  case let .members(jid, id?) = ChatLinkTarget(uri),
                  GroupStorageKey.bareJID(jid) == groupID else { return nil }
            return (ref.begin, id)
        }
    }

    static func resolve(_ targets: [(Int, String)], owner: String, groupID: String,
                        in realm: Realm, fromCopy: Bool = false) -> [Int: Self] {
        guard !targets.isEmpty else { return [:] }
        let primary = GroupStorageKey.groupPrimary(owner: owner, groupJID: groupID)
        let snapshot = realm.object(ofType: GroupSnapshotStorageItem.self, forPrimaryKey: primary)
        let privacy = snapshot?.privacyRaw.flatMap(GroupPrivacy.init(rawValue:)) ?? .incognito
        let ownID = MentionNotificationSync.currentGroupMemberId(owner: owner, groupchatJid: groupID, in: realm)
        let members = Dictionary(grouping: realm.objects(GroupMemberStorageItem.self).filter(
            "owner == %@ AND groupJID == %@ AND memberID IN %@", owner, groupID, targets.map { $0.1 }
        ), by: \.memberID)
        var result: [Int: Self] = [:]
        for (start, matches) in Dictionary(grouping: targets, by: { $0.0 }) where matches.count == 1 {
            let id = matches[0].1
            guard id == ownID || members[id]?.count == 1 || (fromCopy && members[id] == nil) else { continue }
            let key = GroupMentionAppearance.key(groupJID: groupID, memberID: id,
                jid: members[id]?.first?.jid, privacy: privacy)
            result[start] = Self(key: key, personal: id == ownID, owner: owner)
        }
        return result
    }
}

/// Prepared only for a visible, expanded row. Mask the complete original
/// before cutting a page so a spoiler crossing either limit stays concealed.
struct MentionExpandedBody {
    static let pageSize = 8192
    let text: String
    let runs: [MentionNotificationPreview.Run]
    let hasMore: Bool

    init(_ message: MessageStorageItem, limit: Int) {
        let body = message.previewBody
        self.init(body, limit: limit) { MentionNotificationPreview.displayRuns(in: message, length: $0) }
    }

    init(_ body: String, limit: Int, runs makeRuns: (Int) -> [MentionNotificationPreview.Run]) {
        var end = body.endIndex
        if body.utf16.count > limit {
            end = body.startIndex
            var length = 0
            while end < body.endIndex {
                let next = body.index(after: end)
                length += body[end..<next].utf16.count
                if length > limit && end != body.startIndex { break }
                end = next
            }
        }
        hasMore = end < body.endIndex
        text = String(body[..<end])
        runs = makeRuns(text.utf16.count)
    }
}

/// Resolve large, short-lived details only for rows that are on screen.
/// Realm owns the observation and delivers detached values to the cell.
struct MentionCardDetails {
    let primary: String
    let editDate: Date?
    let expires: Double
    let markup: MentionMarkup
    let attachments: [MentionAttachment]
    var media: [MentionCardMedia] { attachments.compactMap(\.visual) }
    let forwards: [MentionForwardBlock]

    let tints: [Int: MentionCardTint]
    var expandedBody: MentionExpandedBody?
    private(set) var copyID: UUID?

    private init(copy: MentionNotificationCopy, id: UUID, source: MentionCardSource,
                 in realm: Realm, expandedLimit: Int?) {
        primary = source.key.primary
        editDate = nil
        expires = min(source.expires ?? .infinity, copy.expires)
        copyID = id
        markup = copy.markup
        attachments = copy.attachments
        forwards = copy.forwards.map { $0.resolved(in: realm) }
        tints = MentionCardTint.resolve(copy.targets, owner: source.key.owner, groupID: source.group,
                                        in: realm, fromCopy: true)
        expandedBody = expandedLimit.map { limit in
            MentionExpandedBody(copy.body, limit: limit) { length in
                copy.runs.filter { $0.begin < length }
            }
        }
    }

    static func resolve(_ source: MentionCardSource, in realm: Realm, expandedLimit: Int? = nil) -> Self? {
        if let original = source.current(in: realm) {
            MentionNotificationCopies.shared.remove(primary: source.key.primary)
            return Self(message: original, source: source, expandedLimit: expandedLimit)
        }
        // A conflict, expired row or hidden original always wins over a copy.
        guard source.matches(in: realm).isEmpty,
              let (id, copy) = MentionNotificationCopies.shared.value(for: source, in: realm) else { return nil }
        return Self(copy: copy, id: id, source: source, in: realm, expandedLimit: expandedLimit)
    }

    init(message: MessageStorageItem, source: MentionCardSource, expandedLimit: Int? = nil) {
        tints = MentionCardTint.resolve(message.references.toArray(), owner: message.owner,
                                        group: message.opponent, in: message.realm)
        expandedBody = expandedLimit.map { MentionExpandedBody(message, limit: $0) }
        primary = message.primary
        editDate = message.editDate
        let ttl = message.effectiveAutoDeleteExpiresAt
        expires = min(source.expires ?? .infinity, ttl > 0 ? ttl : .infinity)
        let refs = message.references.toArray()
        markup = MentionMarkup(body: message.previewBody, references: refs, owner: message.owner)
        attachments = MentionAttachment.items(refs, owner: message.owner, message: message.primary)
        forwards = MentionForwardBlock.blocks(in: message)
    }

    private static let queue = DispatchQueue(label: "xabber.mentions.visible", qos: .userInitiated)

    static func observe(_ source: MentionCardSource, expandedLimit: Int? = nil,
                        receive: @escaping (Self?, Bool) -> Void) -> NotificationToken? {
        guard let realm = try? WRealm.safe() else { return nil }
        return source.matches(in: realm).observe(on: queue) { change in
            let rows: Results<MessageStorageItem>
            let changed: Bool
            switch change {
            case .initial(let value): rows = value; changed = false
            case .update(let value, _, _, _): rows = value; changed = true
            case .error: return
            }
            let details = rows.realm.flatMap { resolve(source, in: $0, expandedLimit: expandedLimit) }
            DispatchQueue.main.async { receive(details, changed) }
        }
    }

    func valid(for source: MentionCardSource) -> Bool {
        guard expires > Date().timeIntervalSince1970, let realm = try? WRealm.safe() else { return false }
        if let copyID {
            return source.visibleReceipt(in: realm) != nil && source.matches(in: realm).isEmpty &&
                MentionNotificationCopies.shared.contains(copyID, primary: source.key.primary)
        }
        guard let row = source.current(in: realm) else { return false }
        return row.primary == primary && row.editDate == editDate
    }
}
