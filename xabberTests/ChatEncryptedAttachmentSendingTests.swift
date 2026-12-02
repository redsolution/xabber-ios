import CryptoKit
import Foundation
import RealmSwift
import UIKit
import XCTest
@testable import xabber

final class ChatEncryptedAttachmentSendingTests: XCTestCase {
    private let plaintext = Data("public synthetic attachment fixture".utf8)
    private let key = Data(repeating: 3, count: 16)
    private let iv = Data(repeating: 4, count: 16)
    private var owner: String!
    private var file: URL!
    private var client: AttachmentUploadCapture!
    private var manager: XabberUploadManager!
    private var previousRealm: Realm.Configuration!
    private var previousDefault: Bool!
    private var previousClient: CloudStorageQuotaAPIClient!
    private var previousMonitor: (() -> AccountNetworkPathMonitoring?)!

    override func setUpWithError() throws {
        previousRealm = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "AttachmentSending-\(UUID())")
        previousDefault = CommonConfigManager.shared.config.use_file_enryption_by_default
        CommonConfigManager.shared.config.use_file_enryption_by_default = false
        previousClient = XabberUploadManager.quotaAPIClient
        previousMonitor = XabberUploadManager.networkPathMonitorFactory
        client = AttachmentUploadCapture(); XabberUploadManager.quotaAPIClient = client
        XabberUploadManager.networkPathMonitorFactory = { nil }
        owner = "attachment-\(UUID().uuidString)@example.test"
        let configuration = AccountGalleryConfiguration(owner: owner)
        let base = URL(string: "https://gallery.example.test/api/")!
        configuration.storeBasicGalleryURL(base.absoluteString)
        configuration.storeToken("public-unit-test-token", galleryType: .basic, baseURL: base)
        manager = XabberUploadManager(withOwner: owner)
        file = FileManager.default.temporaryDirectory.appendingPathComponent("AttachmentSending-\(UUID()).bin")
        try plaintext.write(to: file)
    }

    override func tearDown() {
        manager = nil
        if let owner { AccountGalleryConfiguration(owner: owner).clearPersistedState() }
        XabberUploadManager.quotaAPIClient = previousClient
        XabberUploadManager.networkPathMonitorFactory = previousMonitor
        CommonConfigManager.shared.config.use_file_enryption_by_default = previousDefault
        Realm.Configuration.defaultConfiguration = previousRealm
        if let file { try? FileManager.default.removeItem(at: file) }
        super.tearDown()
    }

    private func reference(type: ClientSynchronizationManager.ConversationType = .omemo,
                           kind: MessageReferenceStorageItem.Kind = .media,
                           protection: [String: Any] = [:]) -> MessageReferenceStorageItem {
        let reference = MessageReferenceStorageItem()
        reference.primary = UUID().uuidString; reference.owner = owner; reference.jid = "peer@example.test"
        reference.conversationType = type; reference.kind = kind; reference.mimeType = "file"
        reference.metadata = ["name": "fixture.bin", "filename": "fixture.bin", "media-type": "application/octet-stream", "size": plaintext.count]
            .merging(protection) { _, new in new }
        reference.localFileUrl = file
        return reference
    }
    private func persist(_ reference: MessageReferenceStorageItem) throws -> MessageStorageItem {
        let message = MessageStorageItem()
        message.owner = owner; message.opponent = reference.jid; message.messageId = UUID().uuidString
        message.conversationType = reference.conversationType; message.updatePrimary()
        reference.messageId = message.primary; message.references.append(reference)
        let realm = try WRealm.safe(); try realm.write { realm.add(message) }
        return message
    }
    private func upload(_ message: MessageStorageItem) {
        let finished = expectation(description: "Normal upload path returns")
        manager.getFileData(message: message.primary, successCallback: { finished.fulfill() }, failCallback: { finished.fulfill() })
        wait(for: [finished], timeout: 3)
    }
    private func configure(_ reference: MessageReferenceStorageItem) {
        let message = MessageStorageItem(); message.conversationType = reference.conversationType
        message.configureOutgoingMessage("", legacy: "", messageId: UUID().uuidString,
            owner: owner, opponent: reference.jid, references: [reference], inlineForwards: [])
    }
    func testOMEMONewMediaAndVoiceAlwaysGetEncryptionMaterialWhenDefaultIsDisabled() throws {
        for kind: MessageReferenceStorageItem.Kind in [.media, .voice] {
            let value = reference(kind: kind); configure(value)
            let encodedKey = try XCTUnwrap(value.metadata?["encryption-key"] as? String)
            let encodedIV = try XCTUnwrap(value.metadata?["iv"] as? String)
            XCTAssertEqual(Data(base64Encoded: encodedKey)?.count, 16)
            XCTAssertEqual(Data(base64Encoded: encodedIV)?.count, 16)
        }
    }
    func testOMEMOActualUploadAndSlotContainCiphertextWhenDefaultIsDisabled() throws {
        let value = reference(protection: ["encryption-key": key.base64EncodedString(), "iv": iv.base64EncodedString()])
        upload(try persist(value))
        let bytes = try XCTUnwrap(client.uploads.first)
        XCTAssertNotEqual(bytes, plaintext)
        XCTAssertEqual(bytes.count, plaintext.count + 16)
        XCTAssertEqual(try? Data.decrypt(bytes, key: Array(key), iv: Array(iv)), plaintext)
        XCTAssertEqual(client.slots.first?.size, bytes.count)
        XCTAssertEqual(client.slots.first?.hash, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }
    func testOMEMOMissingKeysNeverReachUploadWhenDefaultIsDisabled() throws {
        upload(try persist(reference()))
        XCTAssertTrue(client.uploads.isEmpty)
        XCTAssertTrue(client.slots.isEmpty)
    }
    func testOMEMOMalformedKeysNeverReachUploadWhenDefaultIsDisabled() throws {
        upload(try persist(reference(protection: ["encryption-key": "invalid", "iv": iv.base64EncodedString()])))
        XCTAssertTrue(client.uploads.isEmpty)
    }
    func testOMEMOInvalidIVLengthNeverReachesUploadWhenDefaultIsDisabled() throws {
        upload(try persist(reference(protection: ["encryption-key": key.base64EncodedString(), "iv": Data(repeating: 4, count: 15).base64EncodedString()])))
        XCTAssertTrue(client.uploads.isEmpty)
    }
    func testRegularAttachmentPreservesOriginalUploadBytesWhenDefaultIsDisabled() throws {
        let value = reference(type: .regular); configure(value)
        XCTAssertNil(value.metadata?["encryption-key"])
        upload(try persist(value))
        XCTAssertEqual(client.uploads, [plaintext])
    }

    func testPreviouslyPlainGalleryObjectUploadsFreshProtectedCopyFromItsLocalOriginal() throws {
        let source = URL(string: "https://gallery.example.test/plain/71")!
        client.uploadResponse = .response(statusCode: 200, value: [
            "file": source.absoluteString, "name": "fixture.bin", "hash": "gallery-hash",
            "quota": 1000, "used": 100, "id": 71
        ])
        let plainReference = reference(type: .regular)
        configure(plainReference)
        let original = try persist(plainReference)
        upload(original)
        XCTAssertEqual(client.uploads, [plaintext])
        let realm = try WRealm.safe()
        realm.refresh()
        let selection = ChatAttachmentCloudStorageFile(id: 71, remoteURL: source, filename: "fixture.bin",
            byteSize: plaintext.count, mediaType: "application/octet-stream", hash: "gallery-hash",
            createdAt: nil, metadata: nil).makeAttachmentDraft()
        let context = ChatAttachmentFlowContext(owner: owner, jid: "peer@example.test", conversationType: .regular,
                                                forwardedMessageIds: [])
        let selected = try ChatAttachmentCloudSelection.resolve([selection], context: context, encryptRegularFiles: true)
        let local = try XCTUnwrap(ChatAttachmentReferenceBuilder().makeReferences(from: selected, context: context).first)
        XCTAssertFalse(local.isUploaded)
        XCTAssertEqual(local.localFileUrl, file)
        local.metadata?["file-encryption-required"] = true
        configure(local)
        let keyText = try XCTUnwrap(local.metadata?["encryption-key"] as? String)
        let ivText = try XCTUnwrap(local.metadata?["iv"] as? String)
        client.uploadResponse = .response(statusCode: 200, value: [
            "file": "https://gallery.example.test/protected/72", "name": "fixture.bin", "hash": "gallery-hash-2",
            "quota": 1000, "used": 200, "id": 72
        ])
        let protected = try persist(local)
        upload(protected)
        XCTAssertEqual(client.uploads.count, 2)
        let encrypted = try XCTUnwrap(client.uploads.last)
        XCTAssertNotEqual(encrypted, plaintext)
        XCTAssertEqual(try Data.decrypt(encrypted, key: Array(try XCTUnwrap(Data(base64Encoded: keyText))),
                                         iv: Array(try XCTUnwrap(Data(base64Encoded: ivText)))), plaintext)
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try ChatAttachmentCloudSelection.resolve([selection], context: context, encryptRegularFiles: true))
    }
    func testRegularAttachmentKeepsEncryptionDecisionAfterSettingChanges() throws {
        CommonConfigManager.shared.config.use_file_enryption_by_default = true
        let value = reference(type: .regular)
        configure(value)
        let encodedKey = try XCTUnwrap(value.metadata?["encryption-key"] as? String)
        let encodedIV = try XCTUnwrap(value.metadata?["iv"] as? String)
        CommonConfigManager.shared.config.use_file_enryption_by_default = false
        upload(try persist(value))
        let encrypted = try XCTUnwrap(client.uploads.first)
        XCTAssertNotEqual(encrypted, plaintext)
        XCTAssertEqual(try Data.decrypt(encrypted, key: Array(try XCTUnwrap(Data(base64Encoded: encodedKey))),
                                        iv: Array(try XCTUnwrap(Data(base64Encoded: encodedIV)))), plaintext)
    }

    func testRegularRequiredEncryptionWithoutKeysDoesNotUpload() throws {
        let value = reference(type: .regular, protection: ["file-encryption-required": true])
        upload(try persist(value))
        XCTAssertTrue(client.uploads.isEmpty)
        XCTAssertTrue(client.slots.isEmpty)
    }

    func testRegularAttachmentKeepsExplicitPlaintextDecision() throws {
        CommonConfigManager.shared.config.use_file_enryption_by_default = true
        let value = reference(type: .regular, protection: ["file-encryption-required": false])
        configure(value)
        XCTAssertNil(value.metadata?["encryption-key"])
        upload(try persist(value))
        XCTAssertEqual(client.uploads, [plaintext])
    }

    func testRetryRejectsChangedSourceWithExistingKeyAndIV() throws {
        let value = reference(type: .regular, protection: [
            "file-encryption-required": true,
            "encryption-key": key.base64EncodedString(),
            "iv": iv.base64EncodedString()
        ])
        let message = try persist(value)
        upload(message)
        XCTAssertEqual(client.uploads.count, 1)
        try Data("changed fixture".utf8).write(to: file)
        upload(message)
        XCTAssertEqual(client.uploads.count, 1)
        XCTAssertEqual(client.slots.count, 1)
    }

    func testProtectedImageUploadKeepsInlineThumbnailFromOriginal() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        }
        let imageData = try XCTUnwrap(image.pngData())
        try imageData.write(to: file)
        client.uploadResponse = .response(statusCode: 200, value: [
            "file": "https://gallery.example.test/1", "name": "fixture.png", "hash": "hash",
            "quota": 1000, "used": 100, "id": 1
        ])
        let value = reference(type: .regular, protection: [
            "file-encryption-required": true,
            "encryption-key": key.base64EncodedString(),
            "iv": iv.base64EncodedString(),
            "media-type": "image/png"
        ])
        value.mimeType = "image"
        let message = try persist(value)
        upload(message)
        let ciphertext = try XCTUnwrap(client.uploads.first)
        XCTAssertEqual(try Data.decrypt(ciphertext, key: Array(key), iv: Array(iv)), imageData)
        let url = try XCTUnwrap(value.metadata?["thumbnail-uri"] as? String)
        XCTAssertTrue(url.hasPrefix("data:image/jpeg;base64,"))
        let encoded = try XCTUnwrap(url.split(separator: ",").last)
        let thumbnail = try XCTUnwrap(UIImage(data: try XCTUnwrap(Data(base64Encoded: String(encoded)))))
        XCTAssertLessThanOrEqual(thumbnail.size.width, 24)
        XCTAssertLessThanOrEqual(thumbnail.size.height, 24)
    }
    func testAlreadyUploadedProtectedReferenceKeepsItsOriginalKeyAndIV() {
        let value = reference(protection: ["encryption-key": key.base64EncodedString(), "iv": iv.base64EncodedString()])
        value.isUploaded = true; configure(value)
        XCTAssertEqual(value.metadata?["encryption-key"] as? String, key.base64EncodedString())
        XCTAssertEqual(value.metadata?["iv"] as? String, iv.base64EncodedString())
    }
}

private final class AttachmentUploadCapture: CloudStorageQuotaAPIClient {
    var uploads: [Data] = []
    var slots: [CloudStorageUploadSlotRequest] = []
    var uploadResponse: CloudStorageQuotaAPIResponse = .failure(statusCode: 418, error: nil)
    func getStats(baseURL: URL, token: String, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func requestSlot(baseURL: URL, token: String, request: CloudStorageUploadSlotRequest, traceID: String, timeoutInterval: TimeInterval, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { slots.append(request); completion(.response(statusCode: 200, value: [:])) }
    func uploadFile(baseURL: URL, token: String, data: Data, filename: String, fileMimeType: String, galleryMediaType: String, metadata: [String: String]?, context: String, traceID: String, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { uploads.append(data); completion(uploadResponse) }
    func deleteMedia(baseURL: URL, token: String, fileID: Int, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func deleteAvatar(baseURL: URL, token: String, fileID: Int, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func deleteGallery(baseURL: URL, token: String, jid: String, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func getFiles(baseURL: URL, token: String, type: MimeIconTypes, page: Int, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func getAvatars(baseURL: URL, token: String, page: Int, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func getFilesToDelete(baseURL: URL, token: String, percent: Int, page: Int, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func deleteMediaFor(baseURL: URL, token: String, percent: Int, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
    func deleteMediaForAll(baseURL: URL, token: String, completion: @escaping (CloudStorageQuotaAPIResponse) -> Void) { completion(.failure(statusCode: 418, error: nil)) }
}
