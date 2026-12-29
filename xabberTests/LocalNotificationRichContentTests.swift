import XCTest
import UserNotifications
@testable import xabber

final class LocalNotificationRichContentTests: XCTestCase {
    private let owner = "romeo@example.com"
    private let sentAt = Date(timeIntervalSince1970: 1_723_337_600)

    override func tearDown() {
        RichNotificationLoaderURLProtocol.reset()
        super.tearDown()
    }

    func testNonRuntimeUnreadMessageIsRejectedForLocalNotificationSideEffect() {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_723_337_600)
        let freshSentAt = now.addingTimeInterval(-1)

        // Act
        let isAdmitted = LocalNotificationAdmissionPolicy.allowsMessage(
            countsAsRuntimeUnread: false,
            sentAt: freshSentAt,
            now: now
        )

        // Assert
        XCTAssertFalse(isAdmitted)
    }

    func testFreshRuntimeUnreadMessageIsAllowedForLocalNotificationSideEffect() {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_723_337_600)
        let freshSentAt = now.addingTimeInterval(-1)

        // Act
        let isAdmitted = LocalNotificationAdmissionPolicy.allowsMessage(
            countsAsRuntimeUnread: true,
            sentAt: freshSentAt,
            now: now
        )

        // Assert
        XCTAssertTrue(isAdmitted)
    }

    func testDelayedSubscribePresenceOlderThanFreshnessWindowIsRejected() {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_723_337_600)
        let delayedDeliveryDate = now.addingTimeInterval(-11)

        // Act
        let isAdmitted = LocalNotificationAdmissionPolicy.allowsSubscribePresence(
            receivedAt: delayedDeliveryDate,
            now: now
        )

        // Assert
        XCTAssertFalse(isAdmitted)
    }

    func testFreshSubscribePresenceIsAllowed() {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_723_337_600)
        let receivedAt = now.addingTimeInterval(-1)

        // Act
        let isAdmitted = LocalNotificationAdmissionPolicy.allowsSubscribePresence(
            receivedAt: receivedAt,
            now: now
        )

        // Assert
        XCTAssertTrue(isAdmitted)
    }

    func testLocalGroupPreviewKeepsExactAnchorAndRealParticipantIdentity() throws {
        let stanza = """
        <message from='garden@conference.example.com' to='romeo@example.com' type='chat' id='message-1'>
          <body>Hello</body>
          <x xmlns='https://xabber.com/protocol/groups'>
            <user id='member-7'><jid>juliet@example.com</jid><nickname>Juliet</nickname></user>
          </x>
        </message>
        """

        let preview = LocalMessageNotificationPreviewFactory.make(
            originalStanzaXML: stanza,
            owner: owner,
            routeJid: "garden@conference.example.com",
            conversationType: "https://xabber.com/protocol/groups",
            archivedId: "archive-1",
            messageId: "message-1",
            sentAt: sentAt,
            fallbackBody: "Hello",
            senderJid: "juliet@example.com",
            senderNickname: "Juliet from app",
            senderUserId: "member-7"
        )

        XCTAssertEqual(preview.route.conversationType, "group")
        XCTAssertEqual(preview.route.groupchat, "garden@conference.example.com")
        XCTAssertEqual(preview.route.stanzaId, "archive-1")
        XCTAssertEqual(preview.route.messageId, "message-1")
        XCTAssertEqual(preview.route.timestamp, sentAt.timeIntervalSinceReferenceDate)
        XCTAssertEqual(preview.route.senderJid, "juliet@example.com")
        XCTAssertEqual(preview.route.senderNickname, "Juliet from app")
        XCTAssertEqual(preview.route.senderUserId, "member-7")
        XCTAssertEqual(preview.route.stanza, stanza)

        let request = try XCTUnwrap(
            PushNotificationMessageOpenRequestFactory.make(
                route: preview.route,
                fallbackConversationType: .regular
            )
        )
        XCTAssertEqual(request.conversationType, .group)
        XCTAssertEqual(request.anchor.archivedId, "archive-1")
        XCTAssertEqual(request.anchor.messageId, "message-1")
        XCTAssertEqual(request.anchor.authorId, "member-7")
        XCTAssertEqual(request.anchor.sourceDate, sentAt)
        XCTAssertTrue(request.highlight)
        XCTAssertTrue(request.markReadOnVisible)
    }

    func testLegacyLocalRouteFactoryNormalizesRawGroupConversationURI() {
        let route = LocalMessageNotificationRouteFactory.make(
            owner: owner,
            routeJid: "garden@conference.example.com",
            conversationType: "https://xabber.com/protocol/groups",
            stanzaId: "archive-legacy-group",
            senderJid: "juliet@example.com",
            senderNickname: "Juliet"
        )

        XCTAssertEqual(route.conversationType, "group")
        XCTAssertEqual(route.groupchat, "garden@conference.example.com")
    }

    func testPresentationUsesAuthoritativeAppNamesForDirectAndGroupMessages() {
        let direct = preview(
            route: .message(
                owner: owner,
                routeJid: "juliet@example.com",
                conversationType: "regular",
                stanzaId: "direct-archive",
                messageId: "direct-message",
                stanza: nil,
                senderJid: "juliet@example.com",
                senderNickname: nil,
                groupchat: nil
            ),
            body: "Balcony"
        )
        let directPlan = RichNotificationPresentationPolicy.plan(
            for: direct,
            overrides: RichNotificationNameOverrides(
                conversationName: "Juliet Capulet",
                senderName: nil,
                editMark: ""
            ),
            metadataName: { _, _ in "Stale mirror" }
        )

        XCTAssertEqual(directPlan.title, "Juliet Capulet")
        XCTAssertEqual(directPlan.subtitle, "")
        XCTAssertEqual(directPlan.body, "Balcony")
        XCTAssertEqual(directPlan.threadIdentifier, "xabber:romeo@example.com:juliet@example.com")
        XCTAssertEqual(directPlan.senderDisplayName, "Juliet Capulet")
        XCTAssertEqual(directPlan.senderHandle, "juliet@example.com")
        XCTAssertEqual(directPlan.categoryIdentifier, PushNotificationCategory.pushMessage)

        let groupRoute = PushNotificationRoutePayload.message(
            owner: owner,
            routeJid: "garden@conference.example.com",
            conversationType: "group",
            stanzaId: "group-archive",
            messageId: "group-message",
            stanza: nil,
            senderJid: "juliet@example.com",
            senderNickname: "Wire nickname",
            senderUserId: "member-7",
            groupchat: "garden@conference.example.com"
        )
        let groupPlan = RichNotificationPresentationPolicy.plan(
            for: preview(route: groupRoute, body: "Hello"),
            overrides: RichNotificationNameOverrides(
                conversationName: "Secret Garden",
                senderName: "Juliet from app",
                editMark: ""
            ),
            metadataName: { _, _ in nil }
        )

        XCTAssertEqual(groupPlan.title, "Secret Garden")
        XCTAssertEqual(groupPlan.subtitle, "Juliet from app")
        XCTAssertEqual(groupPlan.senderDisplayName, "Juliet from app")
        XCTAssertEqual(groupPlan.speakableGroupName, "Secret Garden")
        XCTAssertEqual(groupPlan.senderAvatarIdentity, groupRoute.senderAvatarIdentity)
        XCTAssertTrue(groupPlan.senderHandle.hasPrefix("xabber-group-participant:"))
    }

    func testRequestPresentationPlansOpenTheCorrectInbox() {
        let subscriptionRoute = PushNotificationRoutePayload.subscriptionRequest(
            owner: owner,
            contactJid: "mercutio@example.com",
            nickname: "Wire Mercutio"
        )
        let subscription = RichNotificationPresentationPolicy.plan(
            for: preview(route: subscriptionRoute, body: "ignored"),
            overrides: RichNotificationNameOverrides(
                conversationName: nil,
                senderName: "Mercutio from app",
                editMark: ""
            ),
            metadataName: { _, _ in nil }
        )
        XCTAssertEqual(subscription.title, "Mercutio from app")
        XCTAssertEqual(subscription.threadIdentifier, "xabber:romeo@example.com:contact-requests")
        XCTAssertEqual(subscription.categoryIdentifier, PushNotificationCategory.subscription)

        let inviteRoute = PushNotificationRoutePayload.groupInvite(
            owner: owner,
            groupchat: "garden@conference.example.com",
            inviteKind: "group",
            inviterJid: "juliet@example.com",
            inviterNickname: "Wire Juliet"
        )
        let invite = RichNotificationPresentationPolicy.plan(
            for: preview(route: inviteRoute, body: "ignored", groupName: "Wire Garden"),
            overrides: RichNotificationNameOverrides(
                conversationName: "Garden from app",
                senderName: "Juliet from app",
                editMark: ""
            ),
            metadataName: { _, _ in nil }
        )
        XCTAssertEqual(invite.title, "Garden from app")
        XCTAssertEqual(invite.subtitle, "Juliet from app")
        XCTAssertEqual(invite.threadIdentifier, "xabber:romeo@example.com:group-invitations")
        XCTAssertEqual(invite.categoryIdentifier, PushNotificationCategory.invite)
    }

    func testDisabledTypePreferencesKeepLocalNotificationsButRemoveSound() async throws {
        let center = LocalNotificationCenterSpy()
        let preferences = NotificationSoundPreferences { _ in false }
        let scheduler = LocalRichNotificationScheduler(
            center: center,
            renderer: LocalRichNotificationContentRenderer(
                avatarData: { _ in nil },
                donateInteractions: false
            ),
            isSoundEnabled: { preferences.isEnabled(for: $0) }
        )
        let cases: [(identifier: String, route: PushNotificationRoutePayload, category: String)] = [
            (
                "muted-message",
                .message(
                    owner: owner,
                    routeJid: "juliet@example.com",
                    conversationType: "regular",
                    stanzaId: "muted-message-archive",
                    messageId: "muted-message",
                    stanza: nil,
                    senderJid: "juliet@example.com",
                    senderNickname: "Juliet",
                    groupchat: nil
                ),
                PushNotificationCategory.message
            ),
            (
                "muted-invite",
                .groupInvite(
                    owner: owner,
                    groupchat: "garden@conference.example.com",
                    inviteKind: "group",
                    inviterJid: "juliet@example.com",
                    inviterNickname: "Juliet"
                ),
                PushNotificationCategory.invite
            ),
            (
                "muted-subscription",
                .subscriptionRequest(
                    owner: owner,
                    contactJid: "mercutio@example.com",
                    nickname: "Mercutio"
                ),
                PushNotificationCategory.subscription
            )
        ]

        let deliveries = try cases.map { testCase in
            try XCTUnwrap(scheduler.schedule(
                LocalRichNotificationRequest(
                    identifier: testCase.identifier,
                    preview: preview(
                        route: testCase.route,
                        body: "Visible without sound"
                    ),
                    categoryIdentifier: testCase.category,
                    sound: .default
                )
            ))
        }

        for delivery in deliveries { await delivery.value }
        XCTAssertEqual(center.addedRequests.map(\.identifier).sorted(), cases.map(\.identifier).sorted())
        XCTAssertTrue(center.addedRequests.allSatisfy { $0.content.sound == nil })
    }

    func testAttachmentPolicySupportsImagesStickersPlayableVideoAndVoice() {
        let items: [PushNotificationMediaItem] = [
            media(.image, name: "photo.jpg", type: "image/jpeg", url: "https://cdn.example.com/photo.jpg"),
            media(.sticker, name: "Memoji", type: "image/png", url: "https://cdn.example.com/sticker.png"),
            media(
                .video,
                name: "clip.mp4",
                type: "video/mp4",
                url: "https://cdn.example.com/clip.mp4",
                thumbnail: "https://cdn.example.com/clip.jpg"
            ),
            media(.voice, name: "voice.m4a", type: "audio/mp4", url: "https://cdn.example.com/voice.m4a"),
            media(.file, name: "document.pdf", type: "application/pdf", url: "https://cdn.example.com/document.pdf"),
            media(.forward, name: nil, type: nil, url: nil)
        ]

        let candidates = RichNotificationAttachmentPolicy.candidates(
            for: items,
            includePlayableMedia: true
        )

        XCTAssertEqual(candidates.map(\.kind), [.image, .image, .video, .audio])
        XCTAssertEqual(candidates[0].sourceURL, "https://cdn.example.com/photo.jpg")
        XCTAssertEqual(candidates[1].sourceURL, "https://cdn.example.com/sticker.png")
        XCTAssertEqual(candidates[2].sourceURL, "https://cdn.example.com/clip.mp4")
        XCTAssertEqual(candidates[2].fallbackImageURL, "https://cdn.example.com/clip.jpg")
        XCTAssertEqual(candidates[3].sourceURL, "https://cdn.example.com/voice.m4a")
    }

    func testForwardOnlyMessageGetsLocalizedFallbackAndExactMessageRoute() throws {
        let xml = """
        <message from='juliet@example.com' to='romeo@example.com' id='forward-message'>
          <body>forwarded</body>
          <reference xmlns='https://xabber.com/protocol/references' type='mutable' begin='0' end='9'>
            <forwarded xmlns='urn:xmpp:forward:0'>
              <message from='mercutio@example.com'><body>A plague</body></message>
            </forwarded>
          </reference>
          <stanza-id xmlns='urn:xmpp:sid:0' by='juliet@example.com' id='forward-archive'/>
        </message>
        """

        let parsed = try XCTUnwrap(
            PushNotificationArchiveParser.parseArchivedMessage(xmlString: xml, owner: owner)
        )

        XCTAssertEqual(parsed.mediaItems.map(\.kind), [.forward])
        XCTAssertEqual(
            parsed.body,
            PushNotificationLocalization.string(
                "chat_message_forwarded_message",
                fallback: "Forwarded message"
            )
        )
        let request = try XCTUnwrap(
            PushNotificationMessageOpenRequestFactory.make(
                route: parsed.route,
                fallbackConversationType: .regular
            )
        )
        XCTAssertEqual(request.anchor.archivedId, "forward-archive")
        XCTAssertEqual(request.anchor.messageId, "forward-message")
    }

    func testEveryMessageContentTypeKeepsTheSameExactTapRoute() throws {
        for kind in [
            PushNotificationMediaItem.Kind.image,
            .video,
            .sticker,
            .file,
            .voice,
            .forward
        ] {
            let route = PushNotificationRoutePayload.message(
                owner: owner,
                routeJid: "juliet@example.com",
                conversationType: "regular",
                stanzaId: "archive-\(String(describing: kind))",
                messageId: "message-\(String(describing: kind))",
                stanza: nil,
                senderJid: "juliet@example.com",
                senderNickname: "Juliet",
                groupchat: nil,
                timestamp: sentAt.timeIntervalSinceReferenceDate
            )
            let request = try XCTUnwrap(
                PushNotificationMessageOpenRequestFactory.make(
                    route: route,
                    fallbackConversationType: .regular
                )
            )
            XCTAssertEqual(request.anchor.archivedId, route.stanzaId)
            XCTAssertEqual(request.anchor.messageId, route.messageId)
            XCTAssertEqual(request.anchor.sourceDate, sentAt)
            XCTAssertTrue(request.highlight)
            XCTAssertTrue(request.markReadOnVisible)
        }
    }

    func testLocalRendererPreservesPresentationAttachmentsAndExactRoute() async throws {
        let route = PushNotificationRoutePayload.message(
            owner: owner,
            routeJid: "juliet@example.com",
            conversationType: "regular",
            stanzaId: "archive-rendered",
            messageId: "message-rendered",
            stanza: nil,
            senderJid: "juliet@example.com",
            senderNickname: "Juliet",
            groupchat: nil,
            timestamp: sentAt.timeIntervalSinceReferenceDate
        )
        let plan = RichNotificationPresentationPolicy.plan(
            for: preview(route: route, body: "Rendered body"),
            overrides: RichNotificationNameOverrides(
                conversationName: "Juliet from app",
                senderName: nil,
                editMark: ""
            ),
            metadataName: { _, _ in nil }
        )
        let renderer = LocalRichNotificationContentRenderer(
            avatarData: { _ in nil },
            donateInteractions: false
        )

        let content = await renderer.render(
            plan: plan,
            categoryIdentifier: PushNotificationCategory.message,
            sound: nil,
            attachments: []
        )

        XCTAssertEqual(content.title, "Juliet from app")
        XCTAssertEqual(content.body, "Rendered body")
        XCTAssertEqual(content.categoryIdentifier, PushNotificationCategory.message)
        XCTAssertEqual(content.threadIdentifier, plan.threadIdentifier)
        let decoded = try XCTUnwrap(PushNotificationRoutePayload(userInfo: content.userInfo))
        XCTAssertEqual(decoded, route)
        let request = try XCTUnwrap(
            PushNotificationMessageOpenRequestFactory.make(
                route: decoded,
                fallbackConversationType: .regular
            )
        )
        XCTAssertEqual(request.anchor.archivedId, "archive-rendered")
        XCTAssertEqual(request.anchor.messageId, "message-rendered")
        XCTAssertEqual(request.anchor.sourceDate, sentAt)
    }

    func testAttachmentLoaderCopiesLocalMediaWithoutMutatingItsSourceCache() async throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory.appendingPathComponent(
            "LocalNotificationRichContentTests-\(UUID().uuidString)",
            isDirectory: true
        )
        let sourceDirectory = sandbox.appendingPathComponent("source", isDirectory: true)
        let stagingDirectory = sandbox.appendingPathComponent("staging", isDirectory: true)
        try fileManager.createDirectory(
            at: sourceDirectory,
            withIntermediateDirectories: true
        )
        defer { try? fileManager.removeItem(at: sandbox) }
        let sourceURL = sourceDirectory.appendingPathComponent("avatar.png")
        let imageData = PushNotificationInitialsRenderer.imageData(
            displayName: "Juliet",
            jid: "juliet@example.com"
        )
        try imageData.write(to: sourceURL, options: .atomic)
        let sourceKey = "local-cache://juliet-avatar"
        let loader = RichNotificationAttachmentLoader(
            rootDirectory: stagingDirectory,
            localFileURLsBySource: [sourceKey: sourceURL]
        )

        let attachments = await loader.attachments(
            for: [
                RichNotificationAttachmentCandidate(
                    kind: .image,
                    sourceURL: sourceKey,
                    filename: "avatar.png",
                    mediaType: "image/png"
                )
            ]
        )

        XCTAssertEqual(attachments.count, 1)
        XCTAssertNotEqual(attachments.first?.url, sourceURL)
        XCTAssertTrue(fileManager.fileExists(atPath: sourceURL.path))
        XCTAssertEqual(try Data(contentsOf: sourceURL), imageData)
    }

    func testConcurrentAttachmentSweepDoesNotDeleteAnotherActiveRequestDirectory() async throws {
        try await checkOverlappingAttachmentRequests()
    }

    func testTwentyOverlappingAttachmentSweepsAcrossSymlinkPreserveBothRequests() async throws {
        for _ in 0..<20 {
            try await checkOverlappingAttachmentRequests(useAlias: true)
        }
    }

    private func checkOverlappingAttachmentRequests(useAlias: Bool = false) async throws {
        let fileManager = FileManager.default
        let sandbox = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: sandbox) }
        let rootDirectory = sandbox.appendingPathComponent("requests", isDirectory: true)
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let firstRoot = useAlias ? sandbox.appendingPathComponent("alias", isDirectory: true) : rootDirectory
        if useAlias {
            try fileManager.createSymbolicLink(at: firstRoot, withDestinationURL: rootDirectory)
        }

        let firstRequestStarted = expectation(description: "first attachment request started")
        let firstURL = try XCTUnwrap(URL(string: "https://cdn.example.com/first.png"))
        let firstImage = PushNotificationInitialsRenderer.imageData(
            displayName: "Juliet",
            jid: "juliet@example.com"
        )
        let heldProtocol = LockedLoaderProtocolReference()
        RichNotificationLoaderURLProtocol.install { request, protocolInstance in
            guard request.url == firstURL else {
                protocolInstance.fail(URLError(.unsupportedURL))
                return
            }
            heldProtocol.store(protocolInstance)
            firstRequestStarted.fulfill()
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let limits = RichNotificationAttachmentLoader.Limits(staleDirectoryAge: 0)
        let wroteFile = expectation(description: "HTTP transfer wrote its complete staged file")
        let loader = RichNotificationAttachmentLoader(
            configuration: configuration,
            rootDirectory: firstRoot,
            limits: limits,
            diagnostics: { event in
                guard event.hasPrefix("http_transfer_complete "), event.hasSuffix("accepted=true") else { return }
                wroteFile.fulfill()
            }
        )
        let firstTask = Task {
            await loader.attachments(
                for: [
                    RichNotificationAttachmentCandidate(
                        kind: .image,
                        sourceURL: firstURL.absoluteString,
                        filename: "first.png",
                        mediaType: "image/png"
                    )
                ]
            )
        }
        defer { firstTask.cancel() }
        await fulfillment(of: [firstRequestStarted], timeout: 1)
        let requests = try fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(requests.count, 1)
        let activeDirectory = try XCTUnwrap(requests.first)
        try fileManager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: activeDirectory.path)

        let inlineSource = "data:image/png;base64,\(firstImage.base64EncodedString())"
        let concurrentLoader = RichNotificationAttachmentLoader(rootDirectory: rootDirectory, limits: limits)
        let secondAttachments = await concurrentLoader.attachments(
            for: [
                RichNotificationAttachmentCandidate(
                    kind: .image,
                    sourceURL: inlineSource,
                    filename: "second.png",
                    mediaType: "image/png"
                )
            ]
        )

        XCTAssertTrue(fileManager.fileExists(atPath: activeDirectory.path), "Sweep deleted the active request before the response")
        let firstProtocol = try XCTUnwrap(heldProtocol.load())
        firstProtocol.succeed(
            data: firstImage,
            mimeType: "image/png",
            contentLength: firstImage.count
        )
        let firstAttachments = await firstTask.value

        await fulfillment(of: [wroteFile], timeout: 1)
        XCTAssertEqual(secondAttachments.count, 1)
        XCTAssertEqual(firstAttachments.count, 1)
        let firstURLOnDisk = try XCTUnwrap(firstAttachments.first?.url)
        let secondURLOnDisk = try XCTUnwrap(secondAttachments.first?.url)
        XCTAssertEqual(firstURLOnDisk.deletingLastPathComponent().lastPathComponent, activeDirectory.lastPathComponent)
        XCTAssertNotEqual(firstURLOnDisk.deletingLastPathComponent().lastPathComponent,
                          secondURLOnDisk.deletingLastPathComponent().lastPathComponent)
        XCTAssertTrue(fileManager.fileExists(atPath: firstURLOnDisk.path))
        XCTAssertTrue(fileManager.fileExists(atPath: secondURLOnDisk.path))
    }

    private func inlineAttachmentCandidate() -> RichNotificationAttachmentCandidate {
        let image = PushNotificationInitialsRenderer.imageData(displayName: "Juliet", jid: "juliet@example.com")
        return RichNotificationAttachmentCandidate(
            kind: .image, sourceURL: "data:image/png;base64,\(image.base64EncodedString())",
            filename: "inline.png", mediaType: "image/png"
        )
    }

    func testAgeSweepRespectsCompatibilityRetentionAfterReturn() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let candidate = inlineAttachmentCandidate()
        let retained = RichNotificationAttachmentLoader(rootDirectory: root)
        let released = RichNotificationAttachmentLoader(rootDirectory: root, limits: .init(compatibilityRetentionAfterReturn: 0))
        let protectedFiles = await retained.attachments(for: [candidate])
        let expiredFiles = await released.attachments(for: [candidate])
        let protectedURL = try XCTUnwrap(protectedFiles.first?.url)
        let expiredURL = try XCTUnwrap(expiredFiles.first?.url)
        for file in [protectedURL, expiredURL] {
            try fileManager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                          ofItemAtPath: file.deletingLastPathComponent().path)
        }

        let next = await retained.attachmentLease(for: [candidate])
        defer { next.release() }
        XCTAssertEqual(next.attachments.count, 1)
        XCTAssertTrue(fileManager.fileExists(atPath: protectedURL.path))
        XCTAssertFalse(fileManager.fileExists(atPath: expiredURL.deletingLastPathComponent().path))
    }

    func testSizeSweepRetainsLeasedFilesAndReclaimsThemAfterRepeatedRelease() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let candidate = inlineAttachmentCandidate()
        let loader = RichNotificationAttachmentLoader(rootDirectory: root, limits: .init(maximumAllocatedBytes: 0))
        let first = await loader.attachmentLease(for: [candidate])
        let firstURL = try XCTUnwrap(first.attachments.first?.url)
        let second = await loader.attachmentLease(for: [candidate])
        defer { second.release() }
        let secondURL = try XCTUnwrap(second.attachments.first?.url)
        XCTAssertTrue(fileManager.fileExists(atPath: firstURL.path))

        first.release()
        first.release()
        let third = await loader.attachmentLease(for: [candidate])
        defer { third.release() }
        XCTAssertEqual(third.attachments.count, 1)
        XCTAssertFalse(fileManager.fileExists(atPath: firstURL.deletingLastPathComponent().path))
        XCTAssertTrue(fileManager.fileExists(atPath: secondURL.path))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: root.path).count, 2)
    }

    func testCancellationAndTransferFailureLeaveNoRequestDirectory() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(configuration: configuration, rootDirectory: root)
        let candidate = RichNotificationAttachmentCandidate(
            kind: .image, sourceURL: "https://cdn.example.com/photo.png", filename: "photo.png", mediaType: "image/png"
        )
        for cancel in [true, false] {
            let started = expectation(description: "Remote request started")
            let held = LockedLoaderProtocolReference()
            RichNotificationLoaderURLProtocol.install { _, transport in
                held.store(transport)
                started.fulfill()
            }
            let task = Task { await loader.attachmentLease(for: [candidate]) }
            defer { task.cancel() }
            await fulfillment(of: [started], timeout: 1)
            let transport = try XCTUnwrap(held.load())
            XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: root.path).count, 1)
            if cancel {
                task.cancel()
            } else {
                transport.fail(URLError(.networkConnectionLost))
            }
            let lease = await task.value
            XCTAssertTrue(lease.attachments.isEmpty)
            XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    func testOversizedContentLengthIsRejectedBeforeResponseBodyDownload() async throws {
        let fileManager = FileManager.default
        let rootDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "LocalNotificationOversizedLoaderTests-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: rootDirectory) }

        let oversizedURL = try XCTUnwrap(URL(string: "https://cdn.example.com/oversized.mp4"))
        RichNotificationLoaderURLProtocol.install { request, protocolInstance in
            guard request.url == oversizedURL else {
                protocolInstance.fail(URLError(.unsupportedURL))
                return
            }
            protocolInstance.respond(
                mimeType: "video/mp4",
                contentLength: 256
            )
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                protocolInstance.send(Data(repeating: 0x2A, count: 256))
                protocolInstance.finish()
            }
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(
            configuration: configuration,
            rootDirectory: rootDirectory,
            limits: RichNotificationAttachmentLoader.Limits(
                maximumVideoBytes: 64,
                maximumTotalBytes: 64,
                requestTimeout: 1,
                totalDeadline: 1
            )
        )

        let attachments = await loader.attachments(
            for: [
                RichNotificationAttachmentCandidate(
                    kind: .video,
                    sourceURL: oversizedURL.absoluteString,
                    filename: "oversized.mp4",
                    mediaType: "video/mp4"
                )
            ]
        )

        XCTAssertTrue(attachments.isEmpty)
        XCTAssertEqual(
            RichNotificationLoaderURLProtocol.deliveredBodyByteCount,
            0,
            "An oversized Content-Length must cancel the task before body bytes are downloaded"
        )
    }

    func testTotalDeadlineCancelsAnUnfinishedDownload() async throws {
        let fileManager = FileManager.default
        let rootDirectory = fileManager.temporaryDirectory.appendingPathComponent(
            "LocalNotificationDeadlineLoaderTests-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fileManager.removeItem(at: rootDirectory) }

        let slowURL = try XCTUnwrap(URL(string: "https://cdn.example.com/slow.m4a"))
        RichNotificationLoaderURLProtocol.install { request, protocolInstance in
            guard request.url == slowURL else {
                protocolInstance.fail(URLError(.unsupportedURL))
                return
            }
            protocolInstance.respond(
                mimeType: "audio/mp4",
                contentLength: 32
            )
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) {
                protocolInstance.finish()
            }
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(
            configuration: configuration,
            rootDirectory: rootDirectory,
            limits: RichNotificationAttachmentLoader.Limits(
                requestTimeout: 1,
                totalDeadline: 0.1
            )
        )
        let startedAt = Date()

        let attachments = await loader.attachments(
            for: [
                RichNotificationAttachmentCandidate(
                    kind: .audio,
                    sourceURL: slowURL.absoluteString,
                    filename: "slow.m4a",
                    mediaType: "audio/mp4"
                )
            ]
        )
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertTrue(attachments.isEmpty)
        XCTAssertLessThan(
            elapsed,
            0.4,
            "The total attachment deadline must cancel an in-progress transfer"
        )
    }

    func testRemoteAvatarReturnsBoundedImageBytesWithoutNotificationAttachment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 384)).pngData { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 384))
        }
        RichNotificationLoaderURLProtocol.install { _, transport in
            transport.succeed(data: image, mimeType: "image/png", contentLength: image.count)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(
            configuration: configuration,
            rootDirectory: root,
            limits: .init(maximumImageDimension: 256)
        )

        let data = await loader.avatarImageData(from: "https://cdn.example.com/avatar.png")

        let result = try XCTUnwrap(data.flatMap(UIImage.init(data:)))
        XCTAssertEqual(result.size.width, 256)
        XCTAssertEqual(result.size.height, 192)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty,
                      "Request-local avatar bytes must not leave staged notification files")
    }

    func testRemoteAttachmentUsesRoutedURLAndSkipsUnavailableRoute() async throws {
        let original = try XCTUnwrap(URL(string: "https://external.example.com/photo.png"))
        let proxied = try XCTUnwrap(URL(string: "https://proxy.example.com/proxy/files/123/"))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).pngData { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let transfer = expectation(description: "Only the proxy receives the media request")
        transfer.assertForOverFulfill = true
        RichNotificationLoaderURLProtocol.install { request, transport in
            XCTAssertEqual(request.url, proxied)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            transfer.fulfill()
            transport.succeed(data: image, mimeType: "image/png", contentLength: image.count)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(configuration: configuration)
        let candidate = RichNotificationAttachmentCandidate(
            kind: .image, sourceURL: original.absoluteString, filename: "photo.png", mediaType: "image/png"
        )

        let unavailable = await loader.attachmentLease(for: [candidate], route: { _ in nil })
        XCTAssertTrue(unavailable.attachments.isEmpty)
        unavailable.release()
        let available = await loader.attachmentLease(for: [candidate], route: { url in
            XCTAssertEqual(url, original)
            return proxied
        })
        defer { available.release() }
        await fulfillment(of: [transfer], timeout: 1)
        XCTAssertEqual(available.attachments.count, 1)
    }

    func testRemoteAvatarRejectsInvalidImageBody() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        RichNotificationLoaderURLProtocol.install { _, transport in
            transport.succeed(data: Data("invalid".utf8), mimeType: "image/png", contentLength: 7)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(configuration: configuration, rootDirectory: root)

        let data = await loader.avatarImageData(from: "https://cdn.example.com/avatar.png")

        XCTAssertNil(data)
    }

    func testImageRoutingUsesDirectURLWhenProxyIsDisabledAndFreshMappingWhenEnabled() throws {
        let suite = "\(name)-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let routing = PrivacyProxyPushRouting(defaults: defaults)
        let owner = "romeo@example.com"
        let external = try XCTUnwrap(URL(string: "https://external.example.org/photo.png"))
        let trusted = try XCTUnwrap(URL(string: "https://upload.example.com/photo.png"))
        let gallery = try XCTUnwrap(URL(string: "https://cdn.example.net/photo.png"))
        let endpoint = try XCTUnwrap(URL(string: "https://proxy.example.com/proxy/"))
        let proxyURL = endpoint.appendingPathComponent("files/123")
        let now = Date(timeIntervalSince1970: 1_723_337_600)

        routing.publish(endpoint: endpoint, trustedHosts: ["cdn.example.net"], owner: owner)
        XCTAssertNil(routing.routeImage(external, owner: owner, policy: .always, now: now))
        routing.remember(source: external, resolved: proxyURL, endpoint: endpoint, owner: owner, now: now)

        XCTAssertEqual(routing.routeImage(external, owner: owner, policy: .never, now: now), external)
        XCTAssertEqual(routing.routeImage(external, owner: owner, policy: .manual, now: now), external)
        XCTAssertEqual(routing.routeImage(trusted, owner: owner, policy: .never, now: now), trusted)
        XCTAssertEqual(routing.routeImage(gallery, owner: owner, policy: .always, now: now), gallery)
        XCTAssertEqual(routing.routeImage(external, owner: owner, policy: .always, now: now), proxyURL)

        defaults.set(true, forKey: PrivacyProxyPushRouting.preferenceKey(owner))
        XCTAssertEqual(routing.routeImage(external, owner: owner, policy: .manual, now: now), proxyURL)
        XCTAssertNil(routing.routeImage(external, owner: owner, policy: .payed, now: now))
        routing.publishPremiumExpiration(now, owner: owner)
        XCTAssertNil(routing.routeImage(external, owner: owner, policy: .payed, now: now))
        routing.publishPremiumExpiration(now.addingTimeInterval(800), owner: owner)
        XCTAssertEqual(routing.routeImage(external, owner: owner, policy: .payed, now: now), proxyURL)
        XCTAssertNil(routing.routeImage(external, owner: owner, policy: .payed, now: now.addingTimeInterval(601)))
    }

    func testImageRouteBlocksPrimaryAndVideoFallbackImagesWithoutBlockingVideoRequest() async throws {
        let image = try XCTUnwrap(URL(string: "https://outside.example.org/photo.png"))
        let video = try XCTUnwrap(URL(string: "https://outside.example.org/video.mp4"))
        let videoRequest = expectation(description: "Video request")
        let imageRoutes = expectation(description: "Primary and fallback images use image routing")
        imageRoutes.expectedFulfillmentCount = 2
        RichNotificationLoaderURLProtocol.install { request, transport in
            if request.url == video {
                videoRequest.fulfill()
            } else {
                XCTFail("Unexpected HTTP request: \(String(describing: request.url))")
            }
            transport.fail(URLError(.resourceUnavailable))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RichNotificationLoaderURLProtocol.self]
        let loader = RichNotificationAttachmentLoader(configuration: configuration)
        let candidates = [
            RichNotificationAttachmentCandidate(kind: .image, sourceURL: image.absoluteString),
            RichNotificationAttachmentCandidate(
                kind: .video, sourceURL: video.absoluteString, fallbackImageURL: image.absoluteString
            )
        ]

        let lease = await loader.attachmentLease(for: candidates, imageRoute: { url in
            XCTAssertEqual(url, image)
            imageRoutes.fulfill()
            return nil
        })
        defer { lease.release() }

        await fulfillment(of: [videoRequest, imageRoutes], timeout: 1)
        XCTAssertTrue(lease.attachments.isEmpty)
    }

    private func preview(
        route: PushNotificationRoutePayload,
        body: String,
        groupName: String? = nil,
        mediaItems: [PushNotificationMediaItem] = []
    ) -> PushNotificationPreview {
        PushNotificationPreview(
            route: route,
            body: body,
            groupName: groupName,
            mediaItems: mediaItems
        )
    }

    private func media(
        _ kind: PushNotificationMediaItem.Kind,
        name: String?,
        type: String?,
        url: String?,
        thumbnail: String? = nil
    ) -> PushNotificationMediaItem {
        PushNotificationMediaItem(
            kind: kind,
            filename: name,
            mediaType: type,
            size: nil,
            duration: nil,
            url: url,
            thumbnailURL: thumbnail
        )
    }
}

private final class LocalNotificationCenterSpy: LocalNotificationCenterScheduling {
    private let lock = NSLock()
    private var requests: [UNNotificationRequest] = []

    var addedRequests: [UNNotificationRequest] {
        lock.withLock { requests }
    }

    func deliveredNotifications() async -> [UNNotification] {
        []
    }

    func pendingNotificationRequests() async -> [UNNotificationRequest] {
        []
    }

    func add(_ request: UNNotificationRequest) async throws {
        lock.withLock {
            requests.append(request)
        }
    }
}

private final class LockedLoaderProtocolReference: @unchecked Sendable {
    private let lock = NSLock()
    private var value: RichNotificationLoaderURLProtocol?

    func store(_ value: RichNotificationLoaderURLProtocol) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func load() -> RichNotificationLoaderURLProtocol? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class RichNotificationLoaderURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = (URLRequest, RichNotificationLoaderURLProtocol) -> Void

    private static let stateLock = NSLock()
    private static var handler: Handler?
    private static var bodyByteCount = 0

    private let lifecycleLock = NSLock()
    private var stopped = false
    private var responded = false

    static var deliveredBodyByteCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return bodyByteCount
    }

    static func install(_ handler: @escaping Handler) {
        stateLock.lock()
        self.handler = handler
        bodyByteCount = 0
        stateLock.unlock()
    }

    static func reset() {
        stateLock.lock()
        handler = nil
        bodyByteCount = 0
        stateLock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "https"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.stateLock.lock()
        let handler = Self.handler
        Self.stateLock.unlock()
        guard let handler else {
            fail(URLError(.resourceUnavailable))
            return
        }
        handler(request, self)
    }

    override func stopLoading() {
        lifecycleLock.lock()
        stopped = true
        lifecycleLock.unlock()
    }

    func respond(mimeType: String, contentLength: Int) {
        guard beginResponseIfActive(),
              let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": mimeType,
                    "Content-Length": String(contentLength)
                ]
              ) else {
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func send(_ data: Data) {
        guard isActive else { return }
        Self.stateLock.lock()
        Self.bodyByteCount += data.count
        Self.stateLock.unlock()
        client?.urlProtocol(self, didLoad: data)
    }

    func finish() {
        guard isActive else { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    func fail(_ error: Error) {
        guard isActive else { return }
        client?.urlProtocol(self, didFailWithError: error)
    }

    func succeed(data: Data, mimeType: String, contentLength: Int) {
        respond(mimeType: mimeType, contentLength: contentLength)
        send(data)
        finish()
    }

    private var isActive: Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return !stopped
    }

    private func beginResponseIfActive() -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        guard !stopped, !responded else { return false }
        responded = true
        return true
    }
}
