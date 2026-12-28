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

    init?(_ item: NotificationStorageItem, in realm: Realm) {
        guard let group = item.sourceChatJid, !group.isEmpty else { return nil }
        let stanza = item.sourceArchivedId ?? ""
        let id = stanza.isEmpty ? item.sourceMessageId ?? "" : stanza
        guard !id.isEmpty else { return nil }
        self.id = id
        self.group = group
        byStanza = !stanza.isEmpty
        author = item.sourceSenderId
        expires = item.metadata?["mentionExpiresAt"] as? Double
        key = NotificationSelectionKey(item, in: realm)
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

    func current(in realm: Realm) -> MessageStorageItem? {
        guard let row = key.visibleRow(in: realm), row.isMentionNotification,
              row.mentionLinkStatus != .invalidated, row.mentionLinkStatus != .missing,
              (row.sourceConversationType ?? .group) == .group,
              row.associatedJid == nil || row.associatedJid == group,
              MentionCardSource(row, in: realm) == self else { return nil }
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
        let targets = refs.compactMap { ref -> (Int, String)? in
            guard ref.kind == .mention, !ref.isLocallyHiddenByReport,
                  ref.owner.isEmpty || ref.owner == owner, ref.begin >= 0, ref.begin < ref.end,
                  let uri = ref.metadata?["uri"] as? String ?? ref.url,
                  case let .members(jid, id?) = ChatLinkTarget(uri),
                  GroupStorageKey.bareJID(jid) == groupID else { return nil }
            return (ref.begin, id)
        }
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
            guard id == ownID || members[id]?.count == 1 else { continue }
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
        runs = MentionNotificationPreview.displayRuns(in: message, length: text.utf16.count)
    }
}

/// Resolve large, short-lived details only for rows that are on screen.
/// Realm owns the observation and delivers detached values to the cell.
struct MentionCardDetails {
    let primary: String
    let editDate: Date?
    let expires: Double
    let media: [MentionCardMedia]
    let forwards: [MentionForwardBlock]

    let tints: [Int: MentionCardTint]
    var expandedBody: MentionExpandedBody?

    init(message: MessageStorageItem, source: MentionCardSource, expandedLimit: Int? = nil) {
        tints = MentionCardTint.resolve(message.references.toArray(), owner: message.owner,
                                        group: message.opponent, in: message.realm)
        expandedBody = expandedLimit.map { MentionExpandedBody(message, limit: $0) }
        primary = message.primary
        editDate = message.editDate
        let ttl = message.effectiveAutoDeleteExpiresAt
        expires = min(source.expires ?? .infinity, ttl > 0 ? ttl : .infinity)
        media = MentionCardMedia.items(in: message)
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
            let details = rows.realm.flatMap { source.current(in: $0) }
                .map { Self(message: $0, source: source, expandedLimit: expandedLimit) }
            DispatchQueue.main.async { receive(details, changed) }
        }
    }

    func valid(for source: MentionCardSource) -> Bool {
        guard expires > Date().timeIntervalSince1970, let realm = try? WRealm.safe(),
              let row = source.current(in: realm) else { return false }
        return row.primary == primary && row.editDate == editDate
    }
}
