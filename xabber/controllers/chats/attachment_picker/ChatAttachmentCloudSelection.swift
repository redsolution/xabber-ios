import Foundation
import RealmSwift

/// Written only by the two local upload completions. A listing cannot attest that an object is encrypted.
final class ChatAttachmentUploadReceipt: Object {
    @Persisted(primaryKey: true) var identity = ""
    @Persisted(indexed: true) var owner = ""
    @Persisted var conversationType = ""
    @Persisted var peer = ""
    @Persisted var encrypted = false
    @Persisted var originalURL: String?
    @Persisted var metadata = Data()

    static func identity(owner: String, gallery: String, remote: AttachmentUploadedRemoteFile) -> String {
        [owner, gallery, String(remote.fileID), remote.remoteURL.absoluteString]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }
}

enum ChatAttachmentCloudSelection {
    enum Failure: Error { case originalRequired }

    static func resolve(_ drafts: [AttachmentDraft], context: ChatAttachmentFlowContext,
                        encryptRegularFiles: Bool) throws -> [AttachmentDraft] {
        guard drafts.contains(where: { $0.uploadedRemoteFile != nil }) else { return drafts }
        let realm = try WRealm.safe()
        let gallery = AccountGalleryConfiguration(owner: context.owner).currentGalleryIdentity
        let requiresProtection = context.conversationType.isEncrypted ||
            (context.conversationType == .regular && encryptRegularFiles)
        return try drafts.map { draft in
            guard case .prepared(let file) = draft.preparationState,
                  let listed = file.uploadedRemoteFile else { return draft }
            guard ScheduledAttachmentUpload.isRemoteURL(listed.remoteURL), listed.remoteURL.fragment == nil,
                  listed.fileID > 0 else { throw Failure.originalRequired }
            let identity = ChatAttachmentUploadReceipt.identity(owner: context.owner, gallery: gallery, remote: listed)
            let receipt = realm.object(ofType: ChatAttachmentUploadReceipt.self, forPrimaryKey: identity)
            let localMetadata = receipt.flatMap { try? JSONDecoder().decode([String: String].self, from: $0.metadata) }
            let wasPrivateChat = receipt.flatMap { ClientSynchronizationManager.ConversationType(rawValue: $0.conversationType) }?.isEncrypted == true
            let canReuse: Bool
            if let receipt, receipt.encrypted {
                canReuse = wasPrivateChat
                    ? receipt.peer == context.jid && receipt.conversationType == context.conversationType.rawValue
                    : context.conversationType == .regular
            } else {
                canReuse = !requiresProtection && !listed.listedAsProtected &&
                    listed.metadata?["encryption-key"] == nil && listed.metadata?["iv"] == nil
            }
            if canReuse && receipt == nil { return draft }
            if canReuse, let localMetadata, let receipt {
                let remote = AttachmentUploadedRemoteFile(remoteURL: listed.remoteURL, fileID: listed.fileID,
                    hash: localMetadata["hash"] ?? listed.hash, createdAt: listed.createdAt, metadata: localMetadata)
                return try rebuilding(draft, file: file, metadata: localMetadata, source: remote.remoteURL,
                    remote: remote, protect: receipt.encrypted)
            }
            // A fresh object can only be made from an actual local original. Never upload the old ciphertext as input.
            guard context.conversationType == .regular || context.conversationType.isEncrypted,
                  let source = [file.localFileURL, receipt?.originalURL.flatMap(URL.init(string:))].compactMap({ $0 })
                    .first(where: { $0.isFileURL && FileManager.default.isReadableFile(atPath: $0.path) }) else {
                throw Failure.originalRequired
            }
            return try rebuilding(draft, file: file, metadata: localMetadata ?? [:], source: source,
                remote: nil, protect: requiresProtection || wasPrivateChat)
        }
    }

    private static func rebuilding(_ draft: AttachmentDraft, file: AttachmentPreparedFile,
                                   metadata: [String: String], source: URL, remote: AttachmentUploadedRemoteFile?,
                                   protect: Bool) throws -> AttachmentDraft {
        let name = metadata["filename"] ?? file.filename
        let type = metadata["media-type"] ?? file.mediaType
        let size: Int
        if remote == nil {
            guard let count = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.originalRequired }
            size = count
        } else {
            size = metadata["size"].flatMap(Int.init) ?? file.byteSize
        }
        let mediaKind = ChatAttachmentCloudStorageFile.mediaKind(for: type)
        let prepared = AttachmentPreparedFile(localFileURL: source, referenceURL: source, filename: name, byteSize: size,
            mediaType: type, dimensions: file.dimensions, duration: file.duration, videoPreviewKey: file.videoPreviewKey,
            videoOrientation: file.videoOrientation, videoDurationLabel: file.videoDurationLabel,
            videoPreviewLocalURL: file.videoPreviewLocalURL, temporaryData: file.temporaryData, uploadedRemoteFile: remote)
        return AttachmentDraft(id: draft.id, source: draft.source, mediaKind: mediaKind, thumbnailState: draft.thumbnailState,
            filename: name, byteSize: size, duration: draft.duration, dimensions: draft.dimensions,
            preparationState: .prepared(prepared), originalDraftID: draft.originalDraftID, requiresNewProtectedUpload: protect)
    }

    static func remember(reference: MessageReferenceStorageItem, gallery: String, in realm: Realm) {
        guard let source = reference.fileSharingURI, let url = URL(string: source),
              let fileID = reference.fileID, let metadata = reference.metadata else { return }
        let remote = AttachmentUploadedRemoteFile(remoteURL: url, fileID: fileID, hash: nil, createdAt: nil, metadata: nil)
        store(remote: remote, owner: reference.owner, peer: reference.jid, type: reference.conversationType,
              gallery: gallery, source: reference.localFileUrl, metadata: metadata, in: realm)
    }

    static func remember(remote: AttachmentUploadedRemoteFile, file: AttachmentPreparedFile,
                         context: ChatAttachmentFlowContext, gallery: String) {
        var metadata = remote.metadata ?? [:]
        metadata["filename"] = file.filename
        metadata["media-type"] = file.mediaType
        if metadata["size"] == nil { metadata["size"] = String(file.byteSize) }
        guard let realm = try? WRealm.safe() else { return }
        try? realm.write {
            store(remote: remote, owner: context.owner, peer: context.jid, type: context.conversationType,
                  gallery: gallery, source: file.localFileURL, metadata: metadata, in: realm)
        }
    }

    private static func store(remote: AttachmentUploadedRemoteFile, owner: String, peer: String,
                              type: ClientSynchronizationManager.ConversationType, gallery: String,
                              source: URL?, metadata: [String: Any], in realm: Realm) {
        guard remote.fileID > 0, !owner.isEmpty, !gallery.isEmpty, realm.isInWriteTransaction,
              ScheduledAttachmentUpload.isRemoteURL(remote.remoteURL), remote.remoteURL.fragment == nil else { return }
        let descriptor = ChatEncryptedAttachmentDescriptor(metadata: metadata, url: remote.remoteURL,
            owner: owner, referenceIdentity: String(remote.fileID))
        guard descriptor.state != .invalid, !type.isEncrypted || descriptor.state == .encrypted,
              descriptor.state != .encrypted || metadata["hash"] != nil else { return }
        var fields: [String: String] = [:]
        for key in ["name", "filename", "media-type", "size", "hash", "encryption-key", "iv", "thumbnail-uri",
                    "thumbnail-width", "thumbnail-height", "width", "height", "orientation", "duration", "meters"] {
            if let value = metadata[key] as? String { fields[key] = value }
            else if let value = metadata[key] as? NSNumber { fields[key] = value.stringValue }
        }
        guard let encoded = try? JSONEncoder().encode(fields) else { return }
        let receipt = ChatAttachmentUploadReceipt()
        receipt.identity = ChatAttachmentUploadReceipt.identity(owner: owner, gallery: gallery, remote: remote)
        receipt.owner = owner
        receipt.peer = peer
        receipt.conversationType = type.rawValue
        receipt.encrypted = descriptor.state == .encrypted
        receipt.originalURL = source?.isFileURL == true ? source?.absoluteString : nil
        receipt.metadata = encoded
        realm.add(receipt, update: .modified)
    }
}
