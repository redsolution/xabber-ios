import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

@MainActor
final class ChatAttachmentSendIntegrationTests: XCTestCase {
    private var previousRealmConfiguration: Realm.Configuration!

    override func setUp() {
        super.setUp()

        previousRealmConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "ChatAttachmentSendIntegrationTests-\(name)"
        )
        let realm = try! WRealm.safe()
        try! realm.write {
            realm.deleteAll()
        }
    }

    override func tearDown() {
        Realm.Configuration.defaultConfiguration = previousRealmConfiguration
        previousRealmConfiguration = nil
        super.tearDown()
    }

    func testCaptionRecipientsAreSeparateFromFileCountForReadyAndUploadingDrafts() throws {
        let context = ChatAttachmentFlowContext(owner: Self.context.owner, jid: "room@example.com",
            conversationType: .group, forwardedMessageIds: [])
        let attributed = NSMutableAttributedString(string: "😀 & @Anna")
        let entity = ComposerMentionEntity(memberId: "anna", nickname: "@Anna",
            uri: "xmpp:\(context.jid)?members;id=anna", node: nil, jid: nil)
        attributed.addAttribute(.composerMention, value: entity, range: NSRange(location: 5, length: 5))
        let caption = ChatAttachmentCaptionState(attributedText: attributed,
            groupPrimary: GroupStorageKey.groupPrimary(owner: context.owner, groupJID: context.jid), senderRole: .member)
        for draft in [cloudFileDraft(id: 7, filename: "cloud.pdf"), preparedDraft(id: "asset:local", filename: "local.jpg")] {
            let sender = FakeTask18MediaMessageSender()
            makePipeline(sender: sender).send(drafts: [draft], captionState: caption, context: context) { result in
                XCTAssertEqual(result, .sent(referenceCount: 1))
            }
            let request = try XCTUnwrap(sender.requests.first)
            XCTAssertEqual(request.requiresUpload, draft.requiresUpload)
            XCTAssertEqual(request.body, attributed.string)
            XCTAssertEqual(request.groupMentionIntent, .members(["anna"]))
            XCTAssertEqual(request.groupMentionSenderRole, .member)
            let mention = try XCTUnwrap(request.references.first { $0.kind == .mention })
            XCTAssertEqual(mention.range, NSRange(location: 8, length: 5))
            XCTAssertEqual(request.references.filter { $0.kind == .media }.count, 1)
        }
    }

    func testSendButtonDisabledUntilEverySelectedDraftIsPrepared() {
        let pending = draft(id: "asset:pending", state: .pending)
        let prepared = preparedDraft(id: "asset:prepared", filename: "prepared.jpg")

        XCTAssertFalse(ChatAttachmentSendabilityPolicy.canRequestSend(drafts: []))
        XCTAssertFalse(ChatAttachmentSendabilityPolicy.canRequestSend(drafts: [pending, prepared]))
        XCTAssertTrue(ChatAttachmentSendabilityPolicy.canRequestSend(drafts: [prepared]))
        XCTAssertTrue(ChatAttachmentSendabilityPolicy.canRequestSend(drafts: [locationDraft(snapshotURL: nil)]))
        XCTAssertTrue(ChatAttachmentSendabilityPolicy.canRequestSend(drafts: [locationDraft()]))

        let preview = ChatAttachmentPreviewViewController(drafts: [prepared])
        preview.loadViewIfNeeded()

        XCTAssertTrue(preview.sendButton.isEnabled)
    }

    func testWebDecryptLinkMatchesOnlyItsSourceAndKeysAndKeepsTheSecretInTheFragment() throws {
        let source = "https://gallery.example/files/a%20b?part=1&rev=2"
        let key = Data(repeating: 0xff, count: 16).base64EncodedString()
        let iv = Data(repeating: 0xfb, count: 16).base64EncodedString()
        let metadata = ["encryption-key": key, "iv": iv, "name": "отчёт & 🔐.pdf", "media-type": "application/pdf"]
        let page = URL(string: "https://chat.example/ng/decrypt/")!
        let link = try XCTUnwrap(ChatAttachmentWebLink.make(metadata: metadata, source: source, pageURL: page))
        let components = try XCTUnwrap(URLComponents(string: link))
        XCTAssertNil(components.query)
        XCTAssertTrue(link.hasPrefix(page.absoluteString + "#v=1&k="))
        XCTAssertTrue(link.contains("&u=https%3A%2F%2Fgallery.example%2Ffiles%2Fa%2520b%3Fpart%3D1%26rev%3D2&"))
        XCTAssertTrue(link.contains("%26+"))
        XCTAssertTrue(ChatAttachmentWebLink.matches(link, metadata: metadata, source: source))
        XCTAssertFalse(ChatAttachmentWebLink.matches(link, metadata: metadata, source: "https://gallery.example/different"))
        var other = metadata
        other["iv"] = key
        XCTAssertFalse(ChatAttachmentWebLink.matches(link, metadata: other, source: source))
        XCTAssertNil(ChatAttachmentWebLink.make(metadata: metadata, source: source, pageURL: URL(string: "http://chat.example/decrypt/")))
        XCTAssertNil(ChatAttachmentWebLink.make(metadata: metadata, source: source, pageURL: nil))
    }

    func testProtectionRequiresLocalUploadEvidenceForEveryCloudSelection() throws {
        let realm = try WRealm.safe()
        defer { withExtendedLifetime(realm) {} }
        let draft = cloudFileDraft(id: 7, filename: "report.pdf")
        let metadata = [
            "encryption-key": Data(repeating: 7, count: 16).base64EncodedString(),
            "iv": Data(repeating: 8, count: 16).base64EncodedString(),
            "hash": String(repeating: "ab", count: 32), "size": "32"
        ]
        let listed = ChatAttachmentCloudStorageFile(
            id: 8, remoteURL: URL(string: "https://gallery.example/files/private")!,
            filename: "private.pdf", byteSize: 48, mediaType: "application/pdf",
            hash: metadata["hash"], createdAt: nil, metadata: metadata
        ).makeAttachmentDraft()
        XCTAssertThrowsError(try ChatAttachmentCloudSelection.resolve(
            [draft, listed], context: Self.context, encryptRegularFiles: true))
        XCTAssertThrowsError(try ChatAttachmentCloudSelection.resolve(
            [listed], context: Self.context, encryptRegularFiles: true))

        guard case .prepared(let original) = preparedDraft(id: "original", filename: "original.pdf",
                                                          mediaKind: .file, mediaType: "application/pdf").preparationState else {
            return XCTFail("Missing local source")
        }
        let hosted = AttachmentUploadedRemoteFile(remoteURL: listed.uploadedRemoteFile!.remoteURL, fileID: 8,
            hash: metadata["hash"], createdAt: nil, metadata: metadata)
        ChatAttachmentCloudSelection.remember(remote: hosted, file: original, context: Self.context,
            gallery: AccountGalleryConfiguration(owner: Self.context.owner).currentGalleryIdentity)
        let admitted = try XCTUnwrap(ChatAttachmentCloudSelection.resolve(
            [listed], context: Self.context, encryptRegularFiles: true).first)
        XCTAssertEqual(admitted.uploadedRemoteFile?.metadata?["size"], "32")
        XCTAssertEqual(admitted.filename, original.filename)
        let foreign = ChatAttachmentFlowContext(owner: "other@example.com", jid: Self.context.jid,
                                               conversationType: .regular, forwardedMessageIds: [])
        XCTAssertThrowsError(try ChatAttachmentCloudSelection.resolve([listed], context: foreign, encryptRegularFiles: true))
    }

    func testOMEMOGalleryOriginalRequiresReencryptionBeforeSharingIntoPlainChat() throws {
        let realm = try WRealm.safe()
        defer { withExtendedLifetime(realm) {} }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = AttachmentPreparedFile(localFileURL: url, referenceURL: url, filename: "original.pdf", byteSize: 3,
            mediaType: "application/pdf", dimensions: nil, duration: nil, videoPreviewKey: nil, videoOrientation: nil,
            videoDurationLabel: nil, videoPreviewLocalURL: nil, temporaryData: nil)
        let listed = cloudFileDraft(id: 9, filename: "private.bin")
        let hosted = AttachmentUploadedRemoteFile(remoteURL: listed.uploadedRemoteFile!.remoteURL, fileID: 9, hash: nil,
            createdAt: nil, metadata: ["encryption-key": Data(repeating: 1, count: 32).base64EncodedString(),
                "iv": Data(repeating: 2, count: 16).base64EncodedString(), "hash": String(repeating: "ab", count: 32)])
        let privateChat = ChatAttachmentFlowContext(owner: Self.context.owner, jid: Self.context.jid,
                                                   conversationType: .omemo, forwardedMessageIds: [])
        ChatAttachmentCloudSelection.remember(remote: hosted, file: file, context: privateChat,
            gallery: AccountGalleryConfiguration(owner: Self.context.owner).currentGalleryIdentity)
        let selected = try XCTUnwrap(ChatAttachmentCloudSelection.resolve([listed], context: Self.context,
                                                                         encryptRegularFiles: false).first)
        XCTAssertTrue(selected.requiresNewProtectedUpload)
        XCTAssertTrue(selected.requiresUpload)
        XCTAssertEqual(selected.filename, file.filename)
        let ref = try XCTUnwrap(ChatAttachmentReferenceBuilder().makeReferences(from: [selected], context: Self.context).first)
        XCTAssertEqual(ref.localFileUrl, url)
        XCTAssertNil(ref.metadata?["encryption-key"])
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try ChatAttachmentCloudSelection.resolve([listed], context: Self.context, encryptRegularFiles: true))
    }

    func testRegularBodyUsesWebLinksAndMediaReferencesKeepDirectSourcesAndStableRanges() throws {
        let previous = CommonConfigManager.shared.config.file_decrypt_url
        CommonConfigManager.shared.config.file_decrypt_url = "https://brand.example/ng/decrypt/"
        defer { CommonConfigManager.shared.config.file_decrypt_url = previous }
        let message = MessageStorageItem()
        message.conversationType = .regular
        message.legacyBody = "🔐 & caption"
        let source = "https://gallery.example/item?q=cat&rev=1"
        let key = Data(repeating: 3, count: 16).base64EncodedString()
        for kind in [MessageReferenceStorageItem.Kind.media, .voice] {
            let ref = MessageReferenceStorageItem()
            ref.kind = kind
            ref.conversationType = .regular
            ref.metadata = ["uri": source, "name": "a & b", "encryption-key": key, "iv": key]
            message.references.append(ref)
        }
        message.createLegacyBody()
        let body = message.legacyBody
        XCTAssertEqual(body.components(separatedBy: "https://brand.example/ng/decrypt/#v=1&k=").count, 3)
        XCTAssertEqual(message.references.map(\.fileSharingURI), [source, source])
        XCTAssertEqual(message.references.first?.begin, "🔐 & caption\n".xmlEscaping(reverse: false).unicodeScalars.count)
        XCTAssertEqual(message.references.last?.end, body.xmlEscaping(reverse: false).unicodeScalars.count)
        message.createLegacyBody()
        XCTAssertEqual(message.legacyBody, body)
        message.conversationType = .omemo
        message.legacyBody = ""
        message.createLegacyBody()
        XCTAssertFalse(message.legacyBody.contains("#v=1"))
        XCTAssertTrue(message.legacyBody.contains(source))
    }

    func testInlineSheetSendButtonRequiresPreparedDrafts() {
        let pending = draft(id: "asset:pending", state: .pending)
        let prepared = preparedDraft(id: "asset:prepared", filename: "prepared.jpg")
        let preparing = draft(id: "asset:preparing", state: .preparing)
        let unavailable = draft(id: "asset:gone", state: .unavailable(.assetUnavailable))

        XCTAssertFalse(ChatAttachmentInlineSendabilityPolicy.canRequestSend(drafts: []))
        XCTAssertFalse(ChatAttachmentInlineSendabilityPolicy.canRequestSend(drafts: [pending, prepared]))
        XCTAssertTrue(ChatAttachmentInlineSendabilityPolicy.canRequestSend(drafts: [prepared]))
        XCTAssertFalse(ChatAttachmentInlineSendabilityPolicy.canRequestSend(drafts: [pending, preparing]))
        XCTAssertFalse(ChatAttachmentInlineSendabilityPolicy.canRequestSend(drafts: [pending, unavailable]))
    }

    func testSendScopeUsesWholeSelectedBatchInOrder() {
        let first = preparedDraft(id: "asset:first", filename: "first.jpg")
        let second = preparedDraft(id: "file:second", filename: "second.pdf", mediaKind: .file, mediaType: "application/pdf")

        let scope = ChatAttachmentPreviewSendScopePolicy.draftsForSend(
            from: [first, second],
            activeDraftID: second.id
        )

        XCTAssertEqual(scope.map(\.id), [first.id, second.id])
    }

    func testCaptionMapsToOutgoingBodyForSendContract() {
        let body = ChatAttachmentCaptionOutgoingBodyPolicy.makeOutgoingBody(
            caption: "Batch caption",
            conversationType: .regular
        )

        XCTAssertEqual(body.body, "Batch caption")
        XCTAssertEqual(body.legacyBody, "Batch caption")
    }

    func testCloudStorageUnavailableBlocksBeforeQuotaAndSend() {
        let refresher = FakeTask18QuotaRefresher()
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            quotaRefresher: refresher,
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [preparedDraft(id: "asset:image", filename: "image.jpg")]
        )

        XCTAssertEqual(result, .blocked(.cloudStorageUnavailable))
        XCTAssertEqual(refresher.refreshCallCount, 0)
        XCTAssertTrue(sender.requests.isEmpty)
    }

    func testAllCloudStorageFileDraftsSkipAvailabilityQuotaAndPostSendRefresh() throws {
        let refresher = FakeTask18QuotaRefresher()
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            quotaRefresher: refresher,
            quotaAccessProvider: FakeTask18QuotaAccessProvider(accesses: [.premiumRequired]),
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [cloudFileDraft(id: 7, filename: "report.pdf")]
        )

        XCTAssertEqual(result, .sent(referenceCount: 1))
        XCTAssertEqual(refresher.refreshCallCount, 0)
        let request = try XCTUnwrap(sender.requests.first)
        XCTAssertEqual(sender.requests.count, 1)
        XCTAssertTrue(try XCTUnwrap(request.references.first).isUploaded)
        XCTAssertEqual(request.references.first?.downloadUrl?.absoluteString, "https://gallery.example/files/report.pdf")
    }

    func testLocationDraftsSkipAvailabilityQuotaAndPostSendRefresh() throws {
        let refresher = FakeTask18QuotaRefresher()
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            quotaRefresher: refresher,
            quotaAccessProvider: FakeTask18QuotaAccessProvider(accesses: [.premiumRequired]),
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [locationDraft()]
        )

        XCTAssertEqual(result, .sent(referenceCount: 1))
        XCTAssertEqual(refresher.refreshCallCount, 0)
        let request = try XCTUnwrap(sender.requests.first)
        let reference = try XCTUnwrap(request.references.first)
        XCTAssertEqual(sender.requests.count, 1)
        XCTAssertEqual(reference.kind, .geoloc)
        XCTAssertTrue(reference.isUploaded)
        XCTAssertNil(reference.localFileUrl)
        XCTAssertNil(reference.downloadUrl)
        XCTAssertEqual(request.body, "geo:51.5007,-0.1246")
        XCTAssertEqual(request.legacyBody, "geo:51.5007,-0.1246")
    }

    func testLocationDraftIgnoresStaleCaptionAndSendsOnlyGeoFallback() throws {
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            quotaAccessProvider: FakeTask18QuotaAccessProvider(accesses: [.premiumRequired]),
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [locationDraft()],
            captionState: ChatAttachmentCaptionState(rawText: "Westminster")
        )

        XCTAssertEqual(result, .sent(referenceCount: 1))
        let request = try XCTUnwrap(sender.requests.first)
        XCTAssertEqual(request.body, "geo:51.5007,-0.1246")
        XCTAssertEqual(request.legacyBody, "geo:51.5007,-0.1246")
        XCTAssertEqual(request.references.first?.begin, 0)
        XCTAssertEqual(request.references.first?.end, request.body.xmlEscaping(reverse: false).count)
    }

    func testContactDraftsSkipAvailabilityQuotaAndPostSendRefresh() throws {
        let refresher = FakeTask18QuotaRefresher()
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            quotaRefresher: refresher,
            quotaAccessProvider: FakeTask18QuotaAccessProvider(accesses: [.premiumRequired]),
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [contactDraft()]
        )

        XCTAssertEqual(result, .sent(referenceCount: 1))
        XCTAssertEqual(refresher.refreshCallCount, 0)
        let request = try XCTUnwrap(sender.requests.first)
        let reference = try XCTUnwrap(request.references.first)
        XCTAssertEqual(sender.requests.count, 1)
        XCTAssertFalse(request.requiresUpload)
        XCTAssertEqual(reference.kind, .contact)
        XCTAssertTrue(reference.isUploaded)
        XCTAssertNil(reference.localFileUrl)
        XCTAssertNil(reference.downloadUrl)
        XCTAssertEqual(request.body, "Alice Capulet (alice@example.com)")
        XCTAssertEqual(request.legacyBody, "Alice Capulet (alice@example.com)")
        XCTAssertEqual(reference.begin, 0)
        XCTAssertEqual(reference.end, request.body.xmlEscaping(reverse: false).count)
    }

    func testContactDraftWithCaptionSendsCaptionAndFallbackWithoutUpload() throws {
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            quotaAccessProvider: FakeTask18QuotaAccessProvider(accesses: [.premiumRequired]),
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [contactDraft()],
            captionState: ChatAttachmentCaptionState(rawText: "Meet this contact")
        )

        XCTAssertEqual(result, .sent(referenceCount: 1))
        let request = try XCTUnwrap(sender.requests.first)
        let reference = try XCTUnwrap(request.references.first)
        XCTAssertFalse(request.requiresUpload)
        XCTAssertEqual(request.body, "Meet this contact\nAlice Capulet (alice@example.com)")
        XCTAssertEqual(request.legacyBody, request.body)
        XCTAssertEqual(reference.begin, "Meet this contact".xmlEscaping(reverse: false).count)
        XCTAssertEqual(reference.end, request.body.xmlEscaping(reverse: false).count)
    }

    func testMixedLocalAndCloudDraftsKeepCloudStorageAvailabilityGate() {
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [
                cloudFileDraft(id: 7, filename: "report.pdf"),
                preparedDraft(id: "file:local", filename: "local.pdf", mediaKind: .file, mediaType: "application/pdf")
            ]
        )

        XCTAssertEqual(result, .blocked(.cloudStorageUnavailable))
        XCTAssertTrue(sender.requests.isEmpty)
    }

    func testMixedLocalAndLocationDraftsKeepCloudStorageAvailabilityGate() {
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            isCloudStorageAvailable: false,
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [
                locationDraft(),
                preparedDraft(id: "file:local", filename: "local.pdf", mediaKind: .file, mediaType: "application/pdf")
            ]
        )

        XCTAssertEqual(result, .blocked(.cloudStorageUnavailable))
        XCTAssertTrue(sender.requests.isEmpty)
    }

    func testQuotaAvailableStatesAllowSend() {
        let states: [MediaUploadQuotaPolicy.Access] = [
            MediaUploadQuotaPolicy.access(
                subscriptionsEnabled: true,
                hasActiveSubscription: false,
                hasQuotaItem: false,
                quotaBytes: 0,
                totalBytes: 0
            ),
            MediaUploadQuotaPolicy.access(
                subscriptionsEnabled: true,
                hasActiveSubscription: false,
                hasQuotaItem: true,
                quotaBytes: -1,
                totalBytes: 50_000
            ),
            MediaUploadQuotaPolicy.access(
                subscriptionsEnabled: true,
                hasActiveSubscription: false,
                hasQuotaItem: true,
                quotaBytes: 10_000,
                totalBytes: 1_000
            ),
            MediaUploadQuotaPolicy.access(
                subscriptionsEnabled: true,
                hasActiveSubscription: true,
                hasQuotaItem: true,
                quotaBytes: 0,
                totalBytes: 0
            )
        ]

        XCTAssertEqual(states, [.available, .available, .available, .available])
    }

    func testExhaustedNonPremiumQuotaRequestsCloudStorageManagementAndDoesNotSend() {
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(
            quotaAccessProvider: FakeTask18QuotaAccessProvider(accesses: [.premiumRequired]),
            sender: sender
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [preparedDraft(id: "asset:image", filename: "image.jpg")]
        )

        XCTAssertEqual(result, .cloudStorageQuotaExceeded(owner: Self.context.owner))
        XCTAssertTrue(sender.requests.isEmpty)
    }

    func testPreparedDraftsBuildReferencesAndSendOnceWithCaption() throws {
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(sender: sender)
        let first = preparedDraft(id: "asset:first", filename: "first.jpg")
        let second = preparedDraft(
            id: "file:second",
            filename: "second.pdf",
            mediaKind: .file,
            mediaType: "application/pdf"
        )

        let result = sendSynchronously(
            pipeline: pipeline,
            drafts: [first, second],
            captionState: ChatAttachmentCaptionState(rawText: "Caption")
        )

        XCTAssertEqual(result, .sent(referenceCount: 2))
        let request = try XCTUnwrap(sender.requests.first)
        XCTAssertEqual(sender.requests.count, 1)
        XCTAssertTrue(request.requiresUpload)
        XCTAssertEqual(request.references.compactMap(\.filename), ["first.jpg", "second.pdf"])
        XCTAssertEqual(request.body, "Caption")
        XCTAssertEqual(request.legacyBody, "Caption")
        XCTAssertEqual(request.context.forwardedMessageIds, Self.context.forwardedMessageIds)
    }

    func testPreparedDraftSendCompletesBeforeQuotaRefreshFinishes() throws {
        let refresher = FakeTask18QuotaRefresher(automaticallyCompletes: false)
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(quotaRefresher: refresher, sender: sender)
        let sendExpectation = expectation(description: "send completes before quota refresh")
        var capturedResult: ChatAttachmentSendResult?

        pipeline.send(
            drafts: [preparedDraft(id: "asset:image", filename: "image.jpg")],
            captionState: ChatAttachmentCaptionState(rawText: "Caption"),
            context: Self.context
        ) { result in
            capturedResult = result
            sendExpectation.fulfill()
        }

        wait(for: [sendExpectation], timeout: 0.1)

        XCTAssertEqual(capturedResult, .sent(referenceCount: 1))
        XCTAssertEqual(sender.requests.count, 1)
        XCTAssertEqual(refresher.refreshCallCount, 1)
        XCTAssertEqual(refresher.pendingCompletionCount, 1)

        refresher.completePending()
    }

    func testUnpreparedOrUnavailableDraftsBlockBeforeQuotaRefresh() {
        let refresher = FakeTask18QuotaRefresher()
        let pipeline = makePipeline(quotaRefresher: refresher)
        let unavailable = draft(id: "asset:gone", state: .unavailable(.assetUnavailable))

        let result = sendSynchronously(pipeline: pipeline, drafts: [unavailable])

        XCTAssertEqual(result, .blocked(.unpreparedDrafts))
        XCTAssertEqual(refresher.refreshCallCount, 0)
    }

    func testRetryAttemptsRecheckQuotaEachTime() {
        let refresher = FakeTask18QuotaRefresher()
        let sender = FakeTask18MediaMessageSender()
        let pipeline = makePipeline(quotaRefresher: refresher, sender: sender)
        let draft = preparedDraft(id: "asset:image", filename: "image.jpg")

        _ = sendSynchronously(pipeline: pipeline, drafts: [draft])
        _ = sendSynchronously(pipeline: pipeline, drafts: [draft])

        XCTAssertEqual(refresher.refreshCallCount, 2)
        XCTAssertEqual(sender.requests.count, 2)
    }

    func testUploadFailuresUseExistingPersistentFailedMessageRetryPath() {
        let failures: [ChatAttachmentUploadFailure] = [
            .httpStatus(403),
            .httpStatus(413),
            .httpStatus(500),
            .network
        ]

        XCTAssertEqual(
            failures.map(ChatAttachmentUploadFailurePolicy.resolution(for:)),
            Array(
                repeating: .persistentFailedMessageRetry,
                count: failures.count
            )
        )
    }

    func testSingleGalleryPhotoWithoutCaptionCreatesUploadingRowOnWorkerQueue() throws {
        let realm = try WRealm.safe()
        let context = ChatAttachmentFlowContext(owner: Self.context.owner, jid: Self.context.jid,
                                                conversationType: .regular, forwardedMessageIds: [])
        let sender = FakeTask18MediaMessageSender()
        let photo = preparedDraft(id: "asset:photo", filename: "photo.jpg")
        makePipeline(sender: sender).send(drafts: [photo], captionState: .init(), context: context) { _ in }
        let request = try XCTUnwrap(sender.requests.first)
        XCTAssertTrue(request.requiresUpload)
        XCTAssertEqual(request.groupMentionIntent, .absent)
        let saved = expectation(description: "Local photo admission")

        DispatchQueue.global(qos: .userInitiated).async {
            let manager = MessageManager(withOwner: request.context.owner, activeStream: false)
            let primary = manager.willSendMediaMessage(
                request.references, to: request.context.jid, forwarded: request.context.forwardedMessageIds,
                conversationType: request.context.conversationType, body: request.body, legacyBody: request.legacyBody,
                forwardIntent: request.context.forwardIntent, groupMentionIntent: request.groupMentionIntent,
                groupMentionSenderRole: request.groupMentionSenderRole
            )
            XCTAssertNotNil(primary)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)

        realm.refresh()
        let message = try XCTUnwrap(realm.objects(MessageStorageItem.self).first)
        XCTAssertEqual(message.state, .uploading)
        XCTAssertEqual(message.body, "")
        XCTAssertEqual(message.references.count, 1)
        XCTAssertEqual(message.references.first?.localFileUrl, URL(fileURLWithPath: "/tmp/photo.jpg"))
    }

    func testRegularPhotoAndTextWorkWithMissingPreparedProfileWithoutUnlockingEncryptedChat() throws {
        let owner = "missing-profile-\(UUID().uuidString.lowercased())@example.test"
        let peer = Self.context.jid
        let realm = try WRealm.safe()
        let marker = SignalIdentityStorageItem()
        marker.owner = owner
        marker.jid = owner
        marker.deviceId = 42
        marker.primary = SignalIdentityStorageItem.genRpimary(owner: owner, jid: owner, deviceId: marker.deviceId)
        marker.cryptoBackend = XabberOMEMO2Storage.backend
        let manager = MessageManager(withOwner: owner, activeStream: false)
        XCTAssertTrue(OMEMO2OptOutPolicy.allowsMessage(owner: owner, jid: peer))
        try realm.write { realm.add(marker) }

        XCTAssertThrowsError(try OMEMO2OptOutPolicy.requireAllowedMessage(owner: owner, jid: peer)) { error in
            guard case OMEMO2StorageError.stateUnavailable = error else { return XCTFail("Expected missing profile") }
        }
        let photoID = manager.willSendMediaMessage(
            [mediaReference(filename: "photo.jpg")], to: peer, forwarded: [], conversationType: .regular,
            body: "", legacyBody: ""
        )
        let textID = manager.sendSimpleMessage("Text", to: peer, forwarded: [], conversationType: .regular)

        let row = try XCTUnwrap(realm.object(ofType: MessageStorageItem.self, forPrimaryKey: XCTUnwrap(photoID)))
        XCTAssertEqual(row.conversationType, .regular)
        XCTAssertEqual(row.state, .uploading)
        XCTAssertEqual(row.body, "")
        XCTAssertEqual(row.references.count, 1)
        XCTAssertFalse(textID.isEmpty)
        XCTAssertNil(manager.willSendMediaMessage([mediaReference(filename: "private.jpg")], to: peer,
                                                  forwarded: [], conversationType: .omemo))
        XCTAssertTrue(manager.sendSimpleMessage("Private", to: peer, forwarded: [], conversationType: .omemo).isEmpty)
        XCTAssertEqual(realm.objects(MessageStorageItem.self).count, 2)
        XCTAssertFalse(OMEMO2OptOutPolicy.allowsMessage(owner: owner, jid: peer))
    }

    func testWillSendMediaMessageWithCaptionCreatesUploadingRowBeforeUploadContinuation() throws {
        let manager = MessageManager(withOwner: Self.context.owner, activeStream: false)
        let reference = mediaReference(filename: "image.jpg")

        let primary = manager.willSendMediaMessage(
            [reference],
            to: Self.context.jid,
            forwarded: [],
            conversationType: Self.context.conversationType,
            body: "Caption",
            legacyBody: "Caption"
        )

        let realm = try WRealm.safe()
        let messagePrimary = try XCTUnwrap(primary)
        let stored = try XCTUnwrap(
            realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: messagePrimary
            )
        )
        XCTAssertEqual(stored.owner, Self.context.owner)
        XCTAssertEqual(stored.opponent, Self.context.jid)
        XCTAssertEqual(stored.conversationType, Self.context.conversationType)
        XCTAssertEqual(stored.state, .uploading)
        XCTAssertEqual(stored.body, "Caption")
        XCTAssertEqual(stored.legacyBody, "Caption")
        XCTAssertEqual(stored.references.count, 1)
        XCTAssertEqual(stored.references.first?.messageId, stored.primary)
        XCTAssertEqual(stored.references.first?.owner, Self.context.owner)
        XCTAssertEqual(stored.references.first?.jid, Self.context.jid)
        XCTAssertEqual(stored.references.first?.filename, "image.jpg")
    }

    func testSendSimpleMessageWithUploadedCloudFileBuildsDeliveryFallbackBody() throws {
        let manager = MessageManager(withOwner: Self.context.owner, activeStream: false)
        let remoteURL = "https://gallery.example/files/0KDMUitNQAVC/xabber-logs-20260610-104152-anomaly-warn.zip"
        let reference = MessageReferenceStorageItem()
        reference.kind = .media
        reference.mimeType = "file"
        reference.isUploaded = true
        reference.url = remoteURL
        reference.metadata = [
            "filename": "xabber-logs-20260610-104152-anomaly-warn.zip",
            "size": 152922,
            "media-type": "application/zip",
            "uri": remoteURL,
            "name": "xabber-logs-20260610-104152-anomaly-warn.zip",
            "hash": "ef0e8bbe0777e7d431c72baddc5d0e6046401b95"
        ]

        let originId = manager.sendSimpleMessage(
            "",
            to: Self.context.jid,
            forwarded: [],
            conversationType: Self.context.conversationType,
            references: [reference]
        )

        let realm = try WRealm.safe()
        let stored = try XCTUnwrap(
            realm.object(
                ofType: MessageStorageItem.self,
                forPrimaryKey: MessageStorageItem.genPrimary(messageId: originId, owner: Self.context.owner)
            )
        )
        let stanzaRow = try XCTUnwrap(
            realm.object(
                ofType: MessageStanzaStorageItem.self,
                forPrimaryKey: "\(stored.primary)_stanza"
            )
        )
        let document = try DDXMLDocument(xmlString: stanzaRow.stanza, options: 0)
        let stanzaElement = try XCTUnwrap(document.rootElement())
        let stanza = XMPPMessage(from: stanzaElement)

        XCTAssertEqual(stored.body, "")
        XCTAssertEqual(stored.legacyBody, remoteURL)
        XCTAssertEqual(stored.references.first?.begin, 0)
        XCTAssertEqual(stored.references.first?.end, remoteURL.xmlEscaping(reverse: false).unicodeScalars.count)
        XCTAssertEqual(stanza.body, remoteURL)
    }

    func testWillSendMediaMessageWithCaptionReturnsNilForEmptyAttachmentsAndCreatesNoRow() throws {
        let manager = MessageManager(withOwner: Self.context.owner, activeStream: false)

        let primary = manager.willSendMediaMessage(
            [],
            to: Self.context.jid,
            forwarded: [],
            conversationType: Self.context.conversationType,
            body: "Caption",
            legacyBody: "Caption"
        )

        let realm = try WRealm.safe()
        XCTAssertNil(primary)
        XCTAssertTrue(realm.objects(MessageStorageItem.self).isEmpty)
    }

    func testFormForwardedMessagesAssignsRangesAfterDateSorting() throws {
        let manager = MessageManager(withOwner: Self.context.owner, activeStream: false)
        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_000_100)
        let olderPrimary = try persistForwardSource(
            messageID: "forward-range-older",
            body: "Short & bright 😀",
            date: olderDate
        )
        let newerPrimary = try persistForwardSource(
            messageID: "forward-range-newer",
            body: "A much longer <forwarded> body 👍🏽",
            date: newerDate
        )

        let items = manager.formForwardedMessages([olderPrimary, newerPrimary])

        XCTAssertEqual(items.map(\.date), [olderDate, newerDate])
        var expectedBegin = 0
        for item in items {
            XCTAssertEqual(
                item.referenceElement.attributeIntegerValue(forName: "begin"),
                expectedBegin
            )
            expectedBegin += item.body
                .xmlEscaping(reverse: false)
                .unicodeScalars
                .count + 1
            XCTAssertEqual(
                item.referenceElement.attributeIntegerValue(forName: "end"),
                expectedBegin
            )
        }
    }

    func testFormForwardedMessagesSetsClientNamespaceOnInnerMessage() throws {
        let manager = MessageManager(withOwner: Self.context.owner, activeStream: false)
        let primary = try persistForwardSource(
            messageID: "forward-inner-namespace",
            body: "Namespace contract",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let item = try XCTUnwrap(manager.formForwardedMessages([primary]).first)
        let forwarded = try XCTUnwrap(
            item.referenceElement.element(forName: "forwarded", xmlns: "urn:xmpp:forward:0")
        )
        let innerMessage = try XCTUnwrap(
            forwarded.element(forName: "message", xmlns: "jabber:client")
        )

        XCTAssertEqual(innerMessage.xmlns(), "jabber:client")
        XCTAssertEqual(innerMessage.element(forName: "body")?.stringValue, "Namespace contract")
    }

    func testSendSimpleMessageShiftsDecorationRangesByForwardFallbackPrefix() throws {
        let manager = MessageManager(withOwner: Self.context.owner, activeStream: false)
        let forwardedPrimary = try persistForwardSource(
            messageID: "forward-decoration-prefix",
            body: "Forwarded body",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let markup = MessageReferenceStorageItem()
        markup.kind = .markup
        markup.begin = 0
        markup.end = 5
        markup.metadata = ["styles": ["bold"]]
        let mention = MessageReferenceStorageItem()
        mention.kind = .mention
        mention.begin = 6
        mention.end = 13
        mention.metadata = ["uri": "xmpp:juliet@example.com"]

        let originID = manager.sendSimpleMessage(
            "Hello @Juliet",
            to: Self.context.jid,
            forwarded: [forwardedPrimary],
            conversationType: Self.context.conversationType,
            references: [markup, mention]
        )

        let realm = try WRealm.safe()
        let outgoingPrimary = MessageStorageItem.genPrimary(
            messageId: originID,
            owner: Self.context.owner
        )
        let storedMessage = try XCTUnwrap(
            realm.object(ofType: MessageStorageItem.self, forPrimaryKey: outgoingPrimary)
        )
        XCTAssertEqual(storedMessage.body, "Hello @Juliet")
        XCTAssertEqual(storedMessage.inlineForwards.map(\.messageId), ["forward-decoration-prefix"])
        XCTAssertEqual(storedMessage.references.first(where: { $0.kind == .markup })?.begin, 0)
        XCTAssertEqual(storedMessage.references.first(where: { $0.kind == .markup })?.end, 5)
        XCTAssertEqual(storedMessage.references.first(where: { $0.kind == .mention })?.begin, 6)
        XCTAssertEqual(storedMessage.references.first(where: { $0.kind == .mention })?.end, 13)
        let stanzaRow = try XCTUnwrap(
            realm.object(
                ofType: MessageStanzaStorageItem.self,
                forPrimaryKey: "\(outgoingPrimary)_stanza"
            )
        )
        let document = try DDXMLDocument(xmlString: stanzaRow.stanza, options: 0)
        let message = try XCTUnwrap(document.rootElement())
        let referenceElements = message
            .elements(forName: "reference")
            .filter { $0.xmlns() == "https://xabber.com/protocol/references" }
        let forwardReference = try XCTUnwrap(
            referenceElements.first {
                $0.element(forName: "forwarded", xmlns: "urn:xmpp:forward:0") != nil
            }
        )
        let fallbackPrefixLength = forwardReference.attributeIntegerValue(forName: "end")
        let decorationReferences = referenceElements.filter {
            $0.attributeStringValue(forName: "type") == "decoration"
        }
        let markupReference = try XCTUnwrap(
            decorationReferences.first {
                $0.element(forName: "mention", xmlns: "https://xabber.com/protocol/markup") == nil
            }
        )
        let mentionReference = try XCTUnwrap(
            decorationReferences.first {
                $0.element(forName: "mention", xmlns: "https://xabber.com/protocol/markup") != nil
            }
        )

        XCTAssertNotNil(markupReference.element(forName: "bold", xmlns: "https://xabber.com/protocol/markup"))
        XCTAssertEqual(forwardReference.attributeIntegerValue(forName: "begin"), 0)
        XCTAssertEqual(markupReference.attributeIntegerValue(forName: "begin"), fallbackPrefixLength)
        XCTAssertEqual(markupReference.attributeIntegerValue(forName: "end"), fallbackPrefixLength + 5)
        XCTAssertEqual(mentionReference.attributeIntegerValue(forName: "begin"), fallbackPrefixLength + 6)
        XCTAssertEqual(mentionReference.attributeIntegerValue(forName: "end"), fallbackPrefixLength + 13)
    }

    private func makePipeline(
        isCloudStorageAvailable: Bool = true,
        quotaRefresher: FakeTask18QuotaRefresher = FakeTask18QuotaRefresher(),
        quotaAccessProvider: FakeTask18QuotaAccessProvider = FakeTask18QuotaAccessProvider(accesses: [.available]),
        sender: FakeTask18MediaMessageSender = FakeTask18MediaMessageSender()
    ) -> ChatAttachmentSendPipeline {
        ChatAttachmentSendPipeline(
            cloudStorageAvailabilityProvider: FakeTask18CloudStorageAvailabilityProvider(isAvailable: isCloudStorageAvailable),
            quotaRefresher: quotaRefresher,
            quotaAccessProvider: quotaAccessProvider,
            mediaMessageSender: sender,
            referenceBuilder: ChatAttachmentReferenceBuilder()
        )
    }

    private func sendSynchronously(
        pipeline: ChatAttachmentSendPipeline,
        drafts: [AttachmentDraft],
        captionState: ChatAttachmentCaptionState = ChatAttachmentCaptionState()
    ) -> ChatAttachmentSendResult {
        let expectation = expectation(description: "send")
        var capturedResult: ChatAttachmentSendResult?

        pipeline.send(
            drafts: drafts,
            captionState: captionState,
            context: Self.context
        ) { result in
            capturedResult = result
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 2)
        return capturedResult ?? .blocked(.sendFailed)
    }

    private func persistForwardSource(
        messageID: String,
        body: String,
        date: Date
    ) throws -> String {
        let source = MessageStorageItem()
        source.messageId = messageID
        source.owner = Self.context.owner
        source.opponent = "carol@example.com"
        source.body = body
        source.legacyBody = body
        source.date = date
        source.sentDate = date
        source.outgoing = false
        source.conversationType = .regular
        source.updatePrimary()

        let stanzaXML = """
        <message from='carol@example.com' to='\(Self.context.owner)' type='chat' id='\(messageID)'>
          <body>\(body.xmlEscaping(reverse: false))</body>
        </message>
        """
        let stanza = MessageStanzaStorageItem()
        stanza.set(
            messageID,
            for: Self.context.owner,
            with: stanzaXML,
            at: date,
            primary: source.primary
        )

        let realm = try WRealm.safe()
        try realm.write {
            realm.add(source, update: .modified)
            realm.add(stanza, update: .modified)
        }
        return source.primary
    }

    private static let context = ChatAttachmentFlowContext(
        owner: "alice@example.com",
        jid: "bob@example.com",
        conversationType: .regular,
        forwardedMessageIds: ["forwarded-1"]
    )

    private func preparedDraft(
        id: String,
        filename: String,
        mediaKind: AttachmentMediaKind = .image,
        mediaType: String = "image/jpeg"
    ) -> AttachmentDraft {
        let localURL = URL(fileURLWithPath: "/tmp/\(filename)")
        let preparedFile = AttachmentPreparedFile(
            localFileURL: localURL,
            referenceURL: localURL,
            filename: filename,
            byteSize: 32,
            mediaType: mediaType,
            dimensions: mediaKind == .image ? CGSize(width: 10, height: 10) : nil,
            duration: nil,
            videoPreviewKey: nil,
            videoOrientation: nil,
            videoDurationLabel: nil,
            videoPreviewLocalURL: nil,
            temporaryData: nil
        )

        return draft(
            id: id,
            filename: filename,
            mediaKind: mediaKind,
            byteSize: 32,
            state: .prepared(preparedFile)
        )
    }

    private func cloudFileDraft(id: Int, filename: String) -> AttachmentDraft {
        ChatAttachmentCloudStorageFile(
            id: id,
            remoteURL: URL(string: "https://gallery.example/files/\(filename)")!,
            filename: filename,
            byteSize: 32,
            mediaType: "application/pdf",
            hash: "hash-\(id)",
            createdAt: nil,
            metadata: nil
        ).makeAttachmentDraft()
    }

    private func locationDraft(
        snapshotURL: URL? = URL(fileURLWithPath: "/tmp/location-snapshot.png")
    ) -> AttachmentDraft {
        let location = AttachmentPreparedLocation(
            coordinate: AttachmentLocationCoordinate(latitude: 51.5007, longitude: -0.1246),
            displayAddress: "Westminster",
            accuracy: 12.5,
            geoURI: "geo:51.5007,-0.1246",
            createdAt: Date(timeIntervalSince1970: 1_782_799_200),
            localSnapshotURL: snapshotURL
        )
        return AttachmentDraft(
            id: "location:\(location.geoURI)",
            source: .geolocation,
            mediaKind: .location,
            thumbnailState: .none,
            filename: "Location",
            byteSize: 0,
            duration: nil,
            dimensions: nil,
            preparationState: .preparedLocation(location)
        )
    }

    private func contactDraft() -> AttachmentDraft {
        let contact = AttachmentPreparedContact(
            jid: "alice@example.com",
            nickname: "Alice",
            given: "Alice",
            family: "Capulet",
            displayTitle: "Alice Capulet",
            avatarURL: "https://example.com/avatars/alice.png",
            avatarMetadata: [
                "avatar_id": "avatar-hash",
                "avatar_type": "image/png"
            ]
        )
        return AttachmentDraft(
            id: "contact:\(contact.jid)",
            source: .contact,
            mediaKind: .contact,
            thumbnailState: .none,
            filename: contact.displayTitle,
            byteSize: 0,
            duration: nil,
            dimensions: nil,
            preparationState: .preparedContact(contact)
        )
    }

    private func draft(
        id: String,
        filename: String = "draft.jpg",
        mediaKind: AttachmentMediaKind = .image,
        byteSize: Int = 0,
        state: AttachmentPreparationState
    ) -> AttachmentDraft {
        AttachmentDraft(
            id: id,
            source: id.hasPrefix("file:") ? .file : .gallery,
            mediaKind: mediaKind,
            thumbnailState: .none,
            filename: filename,
            byteSize: byteSize,
            duration: nil,
            dimensions: nil,
            preparationState: state
        )
    }

    private func mediaReference(filename: String) -> MessageReferenceStorageItem {
        let reference = MessageReferenceStorageItem()
        reference.kind = .media
        reference.mimeType = "image/jpeg"
        reference.metadata = [
            "filename": filename,
            "size": 32,
            "media-type": "image/jpeg",
            "uri": "file:///tmp/\(filename)",
            "name": filename
        ]
        reference.localFileUrl = URL(fileURLWithPath: "/tmp/\(filename)")
        reference.conversationType = Self.context.conversationType
        return reference
    }
}

private final class FakeTask18CloudStorageAvailabilityProvider: ChatAttachmentCloudStorageAvailabilityProviding {
    private let isAvailable: Bool

    init(isAvailable: Bool) {
        self.isAvailable = isAvailable
    }

    func isCloudStorageAvailable(owner: String) -> Bool {
        isAvailable
    }
}

private final class FakeTask18QuotaRefresher: ChatAttachmentQuotaRefreshing {
    private let automaticallyCompletes: Bool
    private(set) var refreshCallCount = 0
    private var pendingCompletions: [(CloudStorageQuotaRefreshResult) -> Void] = []

    var pendingCompletionCount: Int {
        pendingCompletions.count
    }

    init(automaticallyCompletes: Bool = true) {
        self.automaticallyCompletes = automaticallyCompletes
    }

    func refreshQuota(
        owner: String,
        reason: CloudStorageQuotaRefreshReason,
        force: Bool,
        completion: @escaping (CloudStorageQuotaRefreshResult) -> Void
    ) {
        refreshCallCount += 1
        if automaticallyCompletes {
            completion(.success)
        } else {
            pendingCompletions.append(completion)
        }
    }

    func completePending(result: CloudStorageQuotaRefreshResult = .success) {
        let completions = pendingCompletions
        pendingCompletions.removeAll()
        completions.forEach { $0(result) }
    }
}

private final class FakeTask18QuotaAccessProvider: ChatAttachmentQuotaAccessProviding {
    private var accesses: [MediaUploadQuotaPolicy.Access]

    init(accesses: [MediaUploadQuotaPolicy.Access]) {
        self.accesses = accesses
    }

    func currentAccess(owner: String) -> MediaUploadQuotaPolicy.Access {
        accesses.isEmpty ? .available : accesses.removeFirst()
    }
}

private final class FakeTask18MediaMessageSender: ChatAttachmentMediaMessageSending {
    struct Request {
        let groupMentionIntent: GroupMessageMentionIntent
        let groupMentionSenderRole: GroupMemberRole?
        let references: [MessageReferenceStorageItem]
        let body: String
        let legacyBody: String
        let requiresUpload: Bool
        let context: ChatAttachmentFlowContext
    }

    private(set) var requests: [Request] = []

    func sendMediaMessage(
        payload: ComposerMessagePayload,
        legacyBody: String,
        requiresUpload: Bool,
        context: ChatAttachmentFlowContext,
        completion: @escaping (Bool) -> Void
    ) {
        requests.append(
            Request(
                groupMentionIntent: payload.groupMentionIntent,
                groupMentionSenderRole: payload.groupMentionSenderRole,
                references: payload.references,
                body: payload.body,
                legacyBody: legacyBody,
                requiresUpload: requiresUpload,
                context: context
            )
        )
        completion(true)
    }
}
