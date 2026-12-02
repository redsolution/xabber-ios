import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ChatFileUploadThumbnail {
    static func make(data: Data, mimeType: String) -> (url: String, width: Int, height: Int)? {
        guard mimeType.lowercased().hasPrefix("image/"),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 24
              ] as CFDictionary) else { return nil }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return ("data:image/jpeg;base64," + (jpeg as Data).base64EncodedString(), image.width, image.height)
    }
}

enum ScheduledAttachmentUploadError: Error, Equatable {
    case invalidSelection
    case cloudUnavailable
    case cloudPending
    case quotaExceeded
    case routeUnavailable
    case localFileUnavailable
    case invalidResponse
    case uploadFailed
}

protocol ScheduledAttachmentFileUploading {
    func upload(
        file: AttachmentPreparedFile,
        owner: String,
        operationID: UUID,
        encrypted: Bool,
        concealMetadata: Bool,
        completion: @escaping (Result<AttachmentUploadedRemoteFile, ScheduledAttachmentUploadError>) -> Void
    )
}

struct ScheduledAttachmentUploadPayload {
    let data: Data
    let filename: String
    let mimeType: String
    let privateMetadata: [String: String]?

    static func make(data: Data, filename: String, mimeType: String, encrypted: Bool, concealMetadata: Bool = true) throws -> Self {
        var metadata: [String: String] = [:]
        if let thumbnail = ChatFileUploadThumbnail.make(data: data, mimeType: mimeType) {
            metadata["thumbnail-uri"] = thumbnail.url
            metadata["thumbnail-width"] = String(thumbnail.width)
            metadata["thumbnail-height"] = String(thumbnail.height)
        }
        guard encrypted else {
            return Self(data: data, filename: filename, mimeType: mimeType, privateMetadata: metadata.isEmpty ? nil : metadata)
        }
        let key = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let iv = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        guard let ciphertext = try data.encrypt(key: Array(key), iv: Array(iv)) else {
            throw ScheduledAttachmentUploadError.uploadFailed
        }
        metadata["encryption-key"] = key.base64EncodedString()
        metadata["iv"] = iv.base64EncodedString()
        metadata["hash"] = ciphertext.sha256Data.hexEncodedString()
        metadata["size"] = String(data.count)
        let uploadFilename = concealMetadata ? UUID().uuidString + ".bin" : filename
        return Self(
            data: ciphertext,
            filename: uploadFilename,
            mimeType: concealMetadata ? "application/octet-stream" : mimeType,
            privateMetadata: metadata
        )
    }
}

/// Prepares the ordinary file-sharing references without admitting an outgoing message.
final class ScheduledAttachmentUpload {
    private struct SelectedFile {
        let operationID = UUID()
        let source: AttachmentPreparedFile
        let encrypted: Bool
    }

    private struct Scope: Equatable {
        let owner: String
        let jid: String
        let type: ClientSynchronizationManager.ConversationType
        let gallery: String?
    }

    private let fileUploader: ScheduledAttachmentFileUploading
    private let cloudAvailability: ChatAttachmentCloudStorageAvailabilityProviding
    private let quotaAccess: ChatAttachmentQuotaAccessProviding
    private let galleryScope: (String) -> String?
    private let encryptRegularFiles: (String) -> Bool
    private let referenceBuilder = ChatAttachmentReferenceBuilder()
    private var cachedScope: Scope?
    private var cachedFiles: [String: AttachmentDraft] = [:]
    private var selectedFiles: [String: SelectedFile] = [:]
    private var isPreparing = false

    init(
        fileUploader: ScheduledAttachmentFileUploading = AccountScheduledAttachmentFileUploader(),
        cloudAvailability: ChatAttachmentCloudStorageAvailabilityProviding = AccountChatAttachmentCloudStorageAvailabilityProvider(),
        quotaAccess: ChatAttachmentQuotaAccessProviding = MediaUploadQuotaAccessProvider(),
        galleryScope: @escaping (String) -> String? = { AccountGalleryConfiguration(owner: $0).currentGalleryIdentity },
        encryptRegularFiles: @escaping (String) -> Bool = { SettingManager.shared.encryptRegularChatAttachments(for: $0) }
    ) {
        self.fileUploader = fileUploader
        self.cloudAvailability = cloudAvailability
        self.quotaAccess = quotaAccess
        self.galleryScope = galleryScope
        self.encryptRegularFiles = encryptRegularFiles
    }

    static func supports(_ drafts: [AttachmentDraft], context: ChatAttachmentFlowContext) -> Bool {
        [.regular, .group, .saved, .omemo].contains(context.conversationType)
            && !drafts.isEmpty
            && drafts.allSatisfy { draft in
                guard draft.mediaKind != .location, draft.mediaKind != .contact,
                      case .prepared(let file) = draft.preparationState else { return false }
                guard file.byteSize >= 0, !file.filename.isEmpty, !file.mediaType.isEmpty else { return false }
                return file.uploadedRemoteFile.map { isRemoteURL($0.remoteURL) } ?? true
            }
    }

    func prepare(
        drafts: [AttachmentDraft],
        context: ChatAttachmentFlowContext,
        canContinue: @escaping () -> Bool = { true },
        progress: @escaping (_ completed: Int, _ total: Int) -> Void,
        completion: @escaping (Result<[MessageReferenceStorageItem], ScheduledAttachmentUploadError>) -> Void
    ) {
        guard !isPreparing, Self.supports(drafts, context: context) else {
            completion(.failure(.invalidSelection))
            return
        }
        guard canContinue() else {
            completion(.failure(.routeUnavailable))
            return
        }
        let scope = Scope(owner: context.owner, jid: context.jid, type: context.conversationType,
                          gallery: galleryScope(context.owner))
        if cachedScope != scope {
            cachedScope = scope
            cachedFiles.removeAll()
            selectedFiles.removeAll()
        }
        let keptIDs = Set(drafts.map(\.id))
        cachedFiles = cachedFiles.filter { keptIDs.contains($0.key) }
        selectedFiles = selectedFiles.filter { keptIDs.contains($0.key) }
        let encryptNewFiles = context.conversationType.isEncrypted ||
            (context.conversationType == .regular && encryptRegularFiles(context.owner))
        var candidates: [AttachmentDraft] = []
        do {
            for draft in drafts {
                guard case .prepared(let file) = draft.preparationState else { throw ScheduledAttachmentUploadError.invalidSelection }
                if selectedFiles[draft.id]?.source != file {
                    selectedFiles[draft.id] = SelectedFile(source: file, encrypted: encryptNewFiles)
                    cachedFiles.removeValue(forKey: draft.id)
                }
                if let uploaded = cachedFiles[draft.id] {
                    candidates.append(uploaded)
                    continue
                }
                let resolved = try ChatAttachmentCloudSelection.resolve(
                    [draft], context: context, encryptRegularFiles: selectedFiles[draft.id]?.encrypted == true
                )
                guard let resolvedDraft = resolved.first else { throw ScheduledAttachmentUploadError.invalidSelection }
                candidates.append(resolvedDraft)
            }
        } catch {
            completion(.failure(.invalidSelection))
            return
        }

        if candidates.contains(where: \.requiresUpload),
           let error = uploadBlock(for: context.owner) {
            completion(.failure(error))
            return
        }

        isPreparing = true
        progress(0, drafts.count)
        var prepared: [AttachmentDraft] = []

        func finish(_ result: Result<[MessageReferenceStorageItem], ScheduledAttachmentUploadError>) {
            isPreparing = false
            completion(result)
        }

        func prepareNext() {
            guard canContinue(), galleryScope(context.owner) == scope.gallery else {
                finish(.failure(.routeUnavailable))
                return
            }
            // Skip already-hosted selections without using stack space per file.
            while prepared.count < candidates.count {
                let index = prepared.count
                let draft = candidates[index]
                guard case .prepared(let file) = draft.preparationState,
                      let selection = selectedFiles[draft.id] else {
                    finish(.failure(.invalidSelection))
                    return
                }
                let encrypted = selection.encrypted || draft.requiresNewProtectedUpload
                if let remote = file.uploadedRemoteFile {
                    guard Self.matchesProtection(remote, owner: context.owner, encrypted: encrypted) else {
                        finish(.failure(.invalidResponse))
                        return
                    }
                    prepared.append(draft)
                    progress(prepared.count, drafts.count)
                    continue
                }
                guard file.localFileURL.isFileURL else {
                    finish(.failure(.localFileUnavailable))
                    return
                }
                fileUploader.upload(file: file, owner: context.owner, operationID: selection.operationID, encrypted: encrypted,
                                    concealMetadata: context.conversationType.isEncrypted) { result in
                    let receive = {
                        switch result {
                        case .failure(let error):
                            finish(.failure(error))
                        case .success(let remote):
                            guard self.galleryScope(context.owner) == scope.gallery else {
                                finish(.failure(.routeUnavailable))
                                return
                            }
                            guard Self.matchesProtection(remote, owner: context.owner, encrypted: encrypted) else {
                                finish(.failure(.invalidResponse))
                                return
                            }
                            var uploadedFile = file
                            uploadedFile.uploadedRemoteFile = remote
                            var uploaded = draft
                            uploaded.preparationState = .prepared(uploadedFile)
                            self.cachedFiles[draft.id] = uploaded
                            if let gallery = scope.gallery {
                                ChatAttachmentCloudSelection.remember(remote: remote, file: file, context: context, gallery: gallery)
                            }
                            prepared.append(uploaded)
                            progress(prepared.count, drafts.count)
                            prepareNext()
                        }
                    }
                    if Thread.isMainThread { receive() }
                    else { DispatchQueue.main.async(execute: receive) }
                }
                return
            }

            do {
                let references = try referenceBuilder.makeReferences(from: prepared, context: context)
                for reference in references {
                    reference.temporaryData = nil
                    for dimension in ["thumbnail-width", "thumbnail-height"] {
                        if let raw = reference.metadata?[dimension] as? String, let value = Int(raw) {
                            reference.metadata?[dimension] = value
                        }
                    }
                    if reference.metadata?["thumbnail-uri"] == nil,
                       let url = reference.videoPreviewUrl, Self.isRemoteURL(url) {
                        reference.metadata?["thumbnail-uri"] = url.absoluteString
                    }
                }
                finish(.success(references))
            } catch {
                finish(.failure(.invalidSelection))
            }
        }

        prepareNext()
    }

    private func uploadBlock(for owner: String) -> ScheduledAttachmentUploadError? {
        guard cloudAvailability.isCloudStorageAvailable(owner: owner) else {
            if let provider = cloudAvailability as? ChatAttachmentCloudStorageStateProviding,
               case .unsupported = provider.cloudStorageAvailabilityState(owner: owner) {
                return .cloudUnavailable
            }
            return .cloudPending
        }
        return quotaAccess.currentAccess(owner: owner) == .premiumRequired ? .quotaExceeded : nil
    }

    static func isRemoteURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    private static func matchesProtection(
        _ remote: AttachmentUploadedRemoteFile, owner: String, encrypted: Bool
    ) -> Bool {
        guard isRemoteURL(remote.remoteURL) else { return false }
        let descriptor = ChatEncryptedAttachmentDescriptor(
            metadata: remote.metadata, url: remote.remoteURL, owner: owner, referenceIdentity: String(remote.fileID)
        )
        return encrypted
            ? descriptor.state == .encrypted && remote.metadata?["hash"] != nil
            : descriptor.state == .plaintext
    }
}

private final class AccountScheduledAttachmentFileUploader: ScheduledAttachmentFileUploading {
    private static let readQueue = DispatchQueue(label: "com.xabber.scheduled-attachment-file", qos: .userInitiated)
    // Keep an interrupted upload's ciphertext immutable. Only the current picker owns its key.
    private final class StagedFile {
        let operationID: UUID
        let url: URL
        let filename: String
        let mimeType: String
        let metadata: [String: String]?

        init(_ payload: ScheduledAttachmentUploadPayload, operationID: UUID) throws {
            self.operationID = operationID
            url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            filename = payload.filename
            mimeType = payload.mimeType
            metadata = payload.privateMetadata
            try payload.data.write(to: url, options: [.atomic, .completeFileProtection])
        }

        func payload() throws -> ScheduledAttachmentUploadPayload {
            try .init(data: Data(contentsOf: url, options: .mappedIfSafe), filename: filename,
                      mimeType: mimeType, privateMetadata: metadata)
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }
    private var staged: StagedFile?

    func upload(
        file: AttachmentPreparedFile,
        owner: String,
        operationID: UUID,
        encrypted: Bool,
        concealMetadata: Bool,
        completion: @escaping (Result<AttachmentUploadedRemoteFile, ScheduledAttachmentUploadError>) -> Void
    ) {
        guard let account = AccountManager.shared.find(for: owner), account.jid == owner else {
            completion(.failure(.routeUnavailable))
            return
        }
        Self.readQueue.async {
            let upload: ScheduledAttachmentUploadPayload
            do {
                if self.staged?.operationID != operationID { self.staged = nil }
                if let staged = self.staged {
                    upload = try staged.payload()
                } else {
                    let data = try Data(contentsOf: file.localFileURL, options: .mappedIfSafe)
                    let prepared = try ScheduledAttachmentUploadPayload.make(data: data, filename: file.filename,
                        mimeType: file.mediaType, encrypted: encrypted, concealMetadata: concealMetadata)
                    if encrypted {
                        let staged = try StagedFile(prepared, operationID: operationID)
                        self.staged = staged
                        upload = try staged.payload()
                    } else { upload = prepared }
                }
            } catch let error as ScheduledAttachmentUploadError {
                completion(.failure(error))
                return
            } catch {
                completion(.failure(.localFileUnavailable))
                return
            }
            account.action { account, _ in
                guard AccountManager.shared.find(for: owner) === account else {
                    completion(.failure(.routeUnavailable))
                    return
                }

                var metadata: [String: String] = [:]
                if !concealMetadata {
                    if let preview = file.videoPreviewKey { metadata["video_preview_key"] = preview }
                    if let duration = file.duration { metadata["duration"] = String(duration) }
                }
                account.cloudStorage.uploadMedia(
                    data: upload.data,
                    filename: upload.filename,
                    mimeType: upload.mimeType,
                    metadata: metadata.isEmpty ? nil : metadata,
                    preparedHash: upload.privateMetadata?["hash"]
                ) { response in
                    guard AccountManager.shared.find(for: owner) === account else {
                        completion(.failure(.routeUnavailable))
                        return
                    }
                    let result = Self.parse(response, privateMetadata: upload.privateMetadata)
                    Self.readQueue.async {
                        if case .success = result, self.staged?.operationID == operationID { self.staged = nil }
                        completion(result)
                    }
                }
            }
        }
    }

    private static func parse(_ response: CloudStorageQuotaAPIResponse, privateMetadata: [String: String]?)
        -> Result<AttachmentUploadedRemoteFile, ScheduledAttachmentUploadError>
    {
        if case .failure(let status, _, _) = response {
            return .failure(status == 403 ? .quotaExceeded : .uploadFailed)
        }
        guard case .response(let status, let value, _) = response,
              let status else { return .failure(.uploadFailed) }
        if status == 403 { return .failure(.quotaExceeded) }
        guard (200..<300).contains(status) else { return .failure(.uploadFailed) }
        guard let json = value as? [String: Any],
              let rawURL = json["file"] as? String,
              let url = URL(string: rawURL), ScheduledAttachmentUpload.isRemoteURL(url),
              let fileID = (json["id"] as? NSNumber)?.intValue ?? (json["id"] as? String).flatMap(Int.init),
              fileID > 0 else { return .failure(.invalidResponse) }
        let thumbnail = (json["thumbnail"] as? [String: Any])?["url"] as? String
        let metadata: [String: String]? = privateMetadata ?? thumbnail.flatMap { raw in
            guard let thumbnailURL = URL(string: raw), ScheduledAttachmentUpload.isRemoteURL(thumbnailURL) else { return nil }
            return ["thumbnail": thumbnailURL.absoluteString, "thumbnail-uri": thumbnailURL.absoluteString]
        }
        return .success(AttachmentUploadedRemoteFile(remoteURL: url, fileID: fileID,
                                                       hash: privateMetadata?["hash"] ?? json["hash"] as? String,
                                                       createdAt: nil, metadata: metadata))
    }
}
