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
import CoreLocation
import MaterialComponents.MDCPalettes
import CryptoKit

struct BotKeyboardInlineHandle: Equatable {
    let sourcePrimary: String
    let revision: Int64
    let referenceIndex: Int
    let buttonIndex: Int
    var referencePrimary: String = ""
    var buttonFingerprint: Data = Data()

    static func make(sourcePrimary: String, revision: Int64, referenceIndex: Int,
                     referencePrimary: String, button: BotKeyboard.Button) -> BotKeyboardInlineHandle? {
        guard !referencePrimary.isEmpty, let fingerprint = fingerprint(button) else { return nil }
        return BotKeyboardInlineHandle(sourcePrimary: sourcePrimary, revision: revision,
            referenceIndex: referenceIndex, buttonIndex: button.documentIndex,
            referencePrimary: referencePrimary, buttonFingerprint: fingerprint)
    }

    func matches(referencePrimary: String, button: BotKeyboard.Button) -> Bool {
        guard !self.referencePrimary.isEmpty, self.referencePrimary == referencePrimary,
              button.documentIndex == buttonIndex,
              let fingerprint = Self.fingerprint(button) else { return false }
        return buttonFingerprint == fingerprint
    }

    private static func fingerprint(_ button: BotKeyboard.Button) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let encoded = try? encoder.encode(button) else { return nil }
        return Data(SHA256.hash(data: encoded))
    }
}

struct BotKeyboardInlinePreviewButton: Equatable {
    let label: String
    let handle: BotKeyboardInlineHandle
}

protocol MessageType {
    var primary: String { get }
    var jid: String { get }
    var owner: String { get }
    var sender: Sender { get }
    var messageId: String { get }
    var sentDate: Date { get }
    var editDate: Date? { get }
    var kind: MessageKind { get }
    var withAuthor: Bool { get }
    var withAvatar: Bool { get }
    var reservesAvatarSpace: Bool { get }
    var error: Bool { get }
    var errorType: String { get }
    var canPinMessage: Bool { get }
    var canEditMessage: Bool { get }
    var canDeleteMessage: Bool { get }
    var forwards: [MessageAttachment] { get }
    var isOutgoing: Bool { get }
    var isEdited: Bool { get }
    var groupchatAuthorNickname: String { get }
    var groupchatAuthorBadge: String { get }
    var groupchatAuthorId: String { get }
    var isHasAttachedMessages: Bool { get }
    var afterburnInterval: Double { get }
    var tailed: Bool { get }
    var images: [ImageAttachment] { get }
    var videos: [VideoAttachment] { get }
    var locations: [LocationAttachment] { get }
    var contacts: [ContactAttachment] { get }
    var files: [FileAttachment] { get }
    var audios: [AudioAttachment] { get }
    var messageWarningText: String? { get }
    var timeMarkerText: NSAttributedString { get }
    var indicator: IndicatorType { get }
    var avatarUrl: String? { get }
    var attributedAuthor: NSAttributedString? { get }
    var linkPreviews: [ChatLinkPreview] { get }
    var botKeyboardPreviewRows: [[String]] { get }
    var botKeyboardInlinePreviewRows: [[BotKeyboardInlinePreviewButton]] { get }
    
//    var queryIds: String? { get }
}

extension MessageType {
    var hasMediaCaption: Bool {
        guard !images.isEmpty || !videos.isEmpty, case .attributedText(let text) = kind else { return false }
        return text.length > 0
    }

    var linkPreviews: [ChatLinkPreview] { [] }
    var botKeyboardPreviewRows: [[String]] { [] }
    var botKeyboardInlinePreviewRows: [[BotKeyboardInlinePreviewButton]] { [] }
    var reservesAvatarSpace: Bool {
        withAvatar
    }
}

class CallAttachment {
    var primary: String
    var incoming: Bool
    var missed: Bool
    
    init(primary: String, incoming: Bool, missed: Bool) {
        self.primary = primary
        self.incoming = incoming
        self.missed = missed
    }
}

/// Only visual references participate. Equal indices keep the original array order
/// for local previews and legacy callers that supply a single kind of attachment.
enum ChatMediaGridItem {
    case image(ImageAttachment)
    case video(VideoAttachment)

    var primary: String {
        switch self {
        case .image(let image): return image.primary
        case .video(let video): return video.primary
        }
    }

    var size: CGSize {
        switch self {
        case .image(let image): return image.size
        case .video(let video): return video.size
        }
    }

    private var index: Int {
        switch self {
        case .image(let image): return image.mediaIndex
        case .video(let video): return video.mediaIndex
        }
    }

    static func ordered(images: [ImageAttachment], videos: [VideoAttachment]) -> [Self] {
        let items = images.map(Self.image) + videos.map(Self.video)
        return images.isEmpty || videos.isEmpty ? items : items.sorted { $0.index < $1.index }
    }
}

class ImageAttachment {
    let mediaIndex: Int
    var primary: String
    /// Full-resolution source used for identity, gallery opening and download.
    var url: URL?
    /// Bounded presentation resource used only for inline rendering/prefetch.
    var previewUrl: URL?
    var size: CGSize
    var isSensitive: Bool
    var isSensitiveRevealed: Bool
    var encryptedAttachment: ChatEncryptedAttachmentDescriptor?
    let inlineThumbnail: Data?
    
    init(
        primary: String,
        url: URL? = nil,
        previewUrl: URL? = nil,
        size: CGSize,
        isSensitive: Bool = false,
        isSensitiveRevealed: Bool = false,
        encryptedAttachment: ChatEncryptedAttachmentDescriptor? = nil,
        inlineThumbnail: Data? = nil,
        mediaIndex: Int = .max
    ) {
        self.mediaIndex = mediaIndex
        self.primary = primary
        self.url = url
        self.previewUrl = previewUrl
        self.size = size
        self.isSensitive = isSensitive
        self.isSensitiveRevealed = isSensitiveRevealed
        self.encryptedAttachment = encryptedAttachment
        self.inlineThumbnail = inlineThumbnail
    }
    
}

class VideoAttachment {
    let mediaIndex: Int
    var primary: String
    var url: URL?
    var size: CGSize
    var previewUrl: URL?
    var duration: Double
    var downloaded: Bool
    var isSensitive: Bool
    var isSensitiveRevealed: Bool
    var encryptedAttachment: ChatEncryptedAttachmentDescriptor?
    var downloadDescriptor: ChatEncryptedAttachmentDescriptor?
    
    init(primary: String, url: URL?, size: CGSize, previewUrl: URL? = nil, duration: Double, downloaded: Bool, isSensitive: Bool = false, isSensitiveRevealed: Bool = false, encryptedAttachment: ChatEncryptedAttachmentDescriptor? = nil, downloadDescriptor: ChatEncryptedAttachmentDescriptor? = nil, mediaIndex: Int = .max) {
        self.mediaIndex = mediaIndex
        self.primary = primary
        self.url = url
        self.size = size
        self.previewUrl = previewUrl
        self.duration = duration
        self.downloaded = downloaded
        self.isSensitive = isSensitive
        self.isSensitiveRevealed = isSensitiveRevealed
        self.encryptedAttachment = encryptedAttachment
        self.downloadDescriptor = downloadDescriptor ?? encryptedAttachment
    }
}

class LocationAttachment {
    var primary: String
    var coordinate: CLLocationCoordinate2D
    var address: String?
    var geoURI: String
    var snapshotURL: URL?

    init(
        primary: String,
        coordinate: CLLocationCoordinate2D,
        address: String?,
        geoURI: String,
        snapshotURL: URL?
    ) {
        self.primary = primary
        self.coordinate = coordinate
        self.address = address
        self.geoURI = geoURI
        self.snapshotURL = snapshotURL
    }
}

class ContactAttachment {
    var primary: String
    var owner: String
    var jid: String
    var entity: MessageContactEntityKind
    var title: String
    var nickname: String?
    var given: String?
    var family: String?
    var avatarURL: String?
    var avatarMetadata: [String: String]

    init(
        primary: String,
        owner: String = "",
        jid: String,
        entity: MessageContactEntityKind = .contact,
        title: String,
        nickname: String?,
        given: String?,
        family: String?,
        avatarURL: String?,
        avatarMetadata: [String: String]
    ) {
        self.primary = primary
        self.owner = owner
        self.jid = jid
        self.entity = entity
        self.title = title
        self.nickname = nickname
        self.given = given
        self.family = family
        self.avatarURL = avatarURL
        self.avatarMetadata = avatarMetadata
    }

    var subtitle: String {
        switch entity {
        case .contact:
            return L10n.text("chat__contact_attachment__type_contact", fallback: "Contact")
        case .groupchat:
            return L10n.text("chat__contact_attachment__type_group", fallback: "Group")
        case .incognito:
            return L10n.text("chat__contact_attachment__type_incognito_group", fallback: "Incognito group")
        }
    }
}

struct ChatFileAttachmentPresentation: Hashable {
    let displayName: String
    let formattedSize: String
    let mimeType: String
    let icon: MimeIconTypes

    init(name: String, size: Double, mimeType: String?) {
        let resolvedMimeType = mimeType ?? MimeType(path: name).value
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        self.displayName = name
        self.formattedSize = formatter.string(fromByteCount: Int64(max(0, size)))
        self.mimeType = resolvedMimeType
        self.icon = MimeIcon(resolvedMimeType).value
    }

    var revision: String {
        [displayName, formattedSize, mimeType, icon.rawValue].joined(separator: "|")
    }
}

final class FileAttachment {
    let primary: String
    let url: URL?
    let size: Double
    let name: String
    let downloaded: Bool
    let presentation: ChatFileAttachmentPresentation
    let encryptedAttachment: ChatEncryptedAttachmentDescriptor?
    let downloadDescriptor: ChatEncryptedAttachmentDescriptor?

    init(
        primary: String,
        url: URL?,
        size: Double,
        name: String,
        mimeType: String? = nil,
        downloaded: Bool,
        encryptedAttachment: ChatEncryptedAttachmentDescriptor? = nil,
        downloadDescriptor: ChatEncryptedAttachmentDescriptor? = nil
    ) {
        self.primary = primary
        self.url = url
        self.size = size
        self.name = name
        self.downloaded = downloaded
        self.encryptedAttachment = encryptedAttachment
        self.downloadDescriptor = downloadDescriptor ?? encryptedAttachment
        self.presentation = ChatFileAttachmentPresentation(
            name: name,
            size: size,
            mimeType: mimeType
        )
    }

    var prettySize: String {
        presentation.formattedSize
    }

    var transferState: ChatFileTransferState {
        downloaded ? .available : .idle
    }

    func representedRequest(containerPrimary: String) -> ChatFileAttachmentRequest {
        ChatFileAttachmentRequest(
            containerPrimary: containerPrimary,
            referencePrimary: primary,
            resourceIdentity: encryptedAttachment?.requiresAuthentication == true
                ? encryptedAttachment!.cacheIdentity : (url?.absoluteString ?? ""),
            presentationRevision: presentation.revision
        )
    }
}

class AudioAttachment {
    var primary: String
    var url: URL?
    var size: Double
    var name: String
    var duration: Double
    var downloaded: Bool
    var pcm: [Float]
    var encryptedAttachment: ChatEncryptedAttachmentDescriptor?
    var downloadDescriptor: ChatEncryptedAttachmentDescriptor?
    
    
    init(primary: String, url: URL?, size: Double, name: String, duration: Double, downloaded: Bool, pcm: [Float], encryptedAttachment: ChatEncryptedAttachmentDescriptor? = nil, downloadDescriptor: ChatEncryptedAttachmentDescriptor? = nil) {
        self.primary = primary
        self.url = url
        self.size = size
        self.name = name
        self.duration = duration
        self.downloaded = downloaded
        self.pcm = pcm
        self.encryptedAttachment = encryptedAttachment
        self.downloadDescriptor = downloadDescriptor ?? encryptedAttachment
    }
    
    var prettySize: String {
        get {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .binary
            return formatter.string(fromByteCount: Int64(size))
        }
    }
}

class MessageAttachment {
    let owner: String
    var forwardCard: ForwardCardSnapshot?
    var primary: String
    var author: String
    var jid: String
    var outgoing: Bool
    var textMessage: NSAttributedString?
    var images: [ImageAttachment]
    var videos: [VideoAttachment]
    var locations: [LocationAttachment]
    var contacts: [ContactAttachment]
    var files: [FileAttachment]
    var audios: [AudioAttachment]
    var timeMarker: NSAttributedString
    var subforwards: [MessageAttachment]
    
    init(primary: String, author: String, jid: String, outgoing: Bool, textMessage: NSAttributedString?, images: [ImageAttachment], videos: [VideoAttachment], locations: [LocationAttachment] = [], contacts: [ContactAttachment] = [], files: [FileAttachment], audios: [AudioAttachment], timeMarker: NSAttributedString, subforwards: [MessageAttachment], forwardCard: ForwardCardSnapshot? = nil, owner: String = "") {
        self.owner = owner
        self.forwardCard = forwardCard
        self.primary = primary
        self.author = author
        self.jid = jid
        self.outgoing = outgoing
        self.textMessage = textMessage
        self.images = images
        self.videos = videos
        self.locations = locations
        self.contacts = contacts
        self.files = files
        self.audios = audios
        self.timeMarker = timeMarker
        self.subforwards = subforwards
    }
    
    var attributedAuthor: NSAttributedString {
        get {
            return NSAttributedString(string: self.author, attributes: [
                NSAttributedString.Key.font: UIFont.systemFont(ofSize: 14, weight: .medium),
                NSAttributedString.Key.foregroundColor: ChatViewController.getUsernamePalette(for: self.jid).tint500
            ])
        }
    }
}

public enum IndicatorType {
    case none
    case sending
    case sended
    case received
    case read
    case error
}
