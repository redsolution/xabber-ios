import XCTest
import UIKit
import XMPPFramework
import RealmSwift
@testable import xabber

@MainActor
final class ScheduledComposerSubmissionTests: XCTestCase {
    func testOMEMO2ComposerOnlyUsesTheEncryptedScheduleRoute() {
        let (controller, service) = makeController()
        controller.conversationType = .omemo
        service.canScheduleOMEMO2 = true
        controller.sendScheduledMessage(
            payload: controller.xabberInputView.currentPayload(),
            deliverAt: Date().addingTimeInterval(3600)
        )

        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertEqual(service.encryptedRequests.first?.body, "Original draft")
        XCTAssertEqual(service.encryptedRequests.first?.conversationType, .omemo)
        XCTAssertNil(controller.draftMessageText.value)
    }

    func testScheduledStickerPreservesTheComposerAndUsesThePreparedPacket() throws {
        let (controller, service) = makeController()
        let sticker = ChatStickerDescriptor(
            name: "Owl", packURL: try XCTUnwrap(URL(string: "https://stickers.example.org/pack.xml")),
            imageURL: try XCTUnwrap(URL(string: "https://stickers.example.org/owl.png")), emoji: "🦉"
        )

        controller.sendScheduledSticker(sticker, deliverAt: Date().addingTimeInterval(3600))

        XCTAssertEqual(controller.draftMessageText.value, "Original draft")
        let payload = try XCTUnwrap(service.preparedRequest?.payload)
        XCTAssertEqual(payload.body, "🦉")
        XCTAssertTrue(ChatStickerWireCodec.containsSticker(in: payload))
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testUploadedFileWithoutCaptionMakesAScheduleWithTheExactChatRoute() throws {
        let service = ScheduleService()
        let context = ChatAttachmentFlowContext(
            owner: "second@example.com", jid: "peer@example.com", conversationType: .regular,
            forwardedMessageIds: []
        )
        let attachment = makeUploadedFile(owner: context.owner, jid: context.jid)
        let date = Date().addingTimeInterval(3600)
        var accepted = false

        ChatScheduledMessageSendCoordinator(service: service).scheduleAttachments(
            [attachment], caption: .init(), context: context, deliverAt: date
        ) { result in
            if case .success = result { accepted = true }
        }

        XCTAssertTrue(accepted)
        XCTAssertTrue(service.requests.isEmpty)
        let submitted = try XCTUnwrap(service.preparedRequest)
        XCTAssertEqual(submitted.owner, context.owner)
        XCTAssertEqual(submitted.conversation, context.jid)
        XCTAssertEqual(submitted.type, context.conversationType)
        XCTAssertEqual(submitted.deliverAt, date)
        XCTAssertEqual(submitted.payload.body, attachment.fileSharingURI)
        XCTAssertTrue(submitted.payload.xmlString.contains("file-sharing"))
    }

    func testUnuploadedOrExpiredAttachmentNeverReachesScheduleService() {
        let service = ScheduleService()
        let context = ChatAttachmentFlowContext(
            owner: "second@example.com", jid: "peer@example.com", conversationType: .regular,
            forwardedMessageIds: []
        )
        let attachment = makeUploadedFile(owner: context.owner, jid: context.jid)
        let coordinator = ChatScheduledMessageSendCoordinator(service: service)
        var failures: [XMPPMessageScheduleManager.ScheduleError] = []
        func record(_ result: Result<Void, XMPPMessageScheduleManager.ScheduleError>) {
            if case .failure(let error) = result { failures.append(error) }
        }

        coordinator.scheduleAttachments([attachment], caption: .init(), context: context,
                                         deliverAt: Date().addingTimeInterval(-60), completion: record)
        attachment.isUploaded = false
        coordinator.scheduleAttachments([attachment], caption: .init(), context: context,
                                         deliverAt: Date().addingTimeInterval(3600), completion: record)

        XCTAssertEqual(failures, [.notAcceptable, .malformedPayload])
        XCTAssertNil(service.preparedRequest)
    }

    func testLostScheduleAcknowledgementResolvesFromTheServerCopyWithoutAnotherSubmission() {
        let service = ScheduleService()
        service.losePreparedReply = true
        let context = ChatAttachmentFlowContext(owner: "second@example.com", jid: "peer@example.com",
            conversationType: .regular, forwardedMessageIds: [])
        var accepted = false
        ChatScheduledMessageSendCoordinator(service: service).scheduleAttachments(
            [makeUploadedFile(owner: context.owner, jid: context.jid)], caption: .init(), context: context,
            deliverAt: Date().addingTimeInterval(3600)
        ) { result in
            if case .success = result { accepted = true }
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(service.listRequests, 1)
        XCTAssertEqual(service.preparedSubmissions, 1)
    }

    func testScheduledGroupCaptionChecksUploadedFilesAndReconcilesAnUncertainReply() throws {
        let service = ScheduleService()
        service.losePreparedReply = true
        let context = ChatAttachmentFlowContext(owner: "second@example.com", jid: "room@example.com",
            conversationType: .group, forwardedMessageIds: [])
        let text = NSMutableAttributedString(string: "😀 & @Anna")
        text.addAttribute(.composerMention, value: ComposerMentionEntity(memberId: "anna", nickname: "@Anna",
            uri: "xmpp:\(context.jid)?members;id=anna", node: nil, jid: nil), range: NSRange(location: 5, length: 5))
        let caption = ChatAttachmentCaptionState(attributedText: text,
            groupPrimary: GroupStorageKey.groupPrimary(owner: context.owner, groupJID: context.jid), senderRole: .member)
        let file = makeUploadedFile(owner: context.owner, jid: context.jid)
        file.conversationType = .group
        var accepted = false
        ChatScheduledMessageSendCoordinator(service: service).scheduleAttachments(
            [file], caption: caption, context: context, deliverAt: Date().addingTimeInterval(3600)
        ) { result in if case .success = result { accepted = true } }
        XCTAssertTrue(accepted)
        XCTAssertEqual(service.listRequests, 1)
        XCTAssertEqual(service.preparedSubmissions, 1)
        let message = try XCTUnwrap(service.preparedRequest?.payload)
        XCTAssertEqual(GroupMessageMentionsCodec.decode(from: message), .members(["anna"]))
        let content = try XCTUnwrap(ScheduledMessageContent.read(messageXML: message.xmlString,
            owner: context.owner, conversation: context.jid))
        XCTAssertEqual(content.attachments.count, 1)
        XCTAssertEqual(content.body, text.string)
        XCTAssertEqual(content.references.first { $0.kind == .mention }?.range, NSRange(location: 5, length: 5))
    }

    func testGroupAttachmentRetryChecksPreviousOriginAfterLostReplyAndFailedList() {
        let context = ChatAttachmentFlowContext(owner: "second@example.com", jid: "room@example.com",
            conversationType: .group, forwardedMessageIds: [])
        for (failedList, changedCaption, changedFile) in [(true, false, false), (true, true, false), (false, false, true)] {
            let service = ScheduleService()
            service.losePreparedReply = true
            service.failNextList = failedList
            service.emptyNextList = !failedList
            let coordinator = ChatScheduledMessageSendCoordinator(service: service)
            let date = Date().addingTimeInterval(3600)
            let file = makeUploadedFile(owner: context.owner, jid: context.jid)
            file.conversationType = .group
            var outcomes: [Bool] = []
            for attempt in 0...1 {
                let body = attempt == 1 && changedCaption ? "edited" : "original"
                if attempt == 1 && changedFile { file.metadata?["uri"] = "https://files.example.com/replaced.pdf" }
                coordinator.scheduleAttachments([file], caption: .init(rawText: body), context: context, deliverAt: date) {
                    if case .success = $0 { outcomes.append(true) } else { outcomes.append(false) }
                }
            }
            XCTAssertEqual(service.listRequests, 2)
            XCTAssertEqual(service.preparedSubmissions, 1)
            XCTAssertEqual(outcomes, [false, !changedCaption && !changedFile])
        }
    }

    func testScheduledAttachmentReplyCountsEscapedPrefixOnceAndKeepsNestedRecipientsSeparate() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: name)
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let context = ChatAttachmentFlowContext(owner: "second@example.com", jid: "room@example.com",
            conversationType: .group, forwardedMessageIds: ["donor"], forwardIntent: .reply)
        let row = MessageStorageItem()
        row.primary = "donor"
        row.owner = context.owner
        row.opponent = context.jid
        row.messageId = "source"
        row.conversationType = .group
        let stanza = MessageStanzaStorageItem()
        stanza.set(row.messageId, for: context.owner, with: """
          <message xmlns='jabber:client' from='\(context.jid)' to='\(context.owner)' type='chat' id='source'>
            <body>Donor &amp; 😺</body>
            <mentions xmlns='https://xabber.com/protocol/groups'><user id='donor-recipient'/></mentions>
          </message>
          """, at: row.sentDate, primary: row.primary)
        try realm.write { realm.add(row); realm.add(stanza) }
        let text = NSMutableAttributedString(string: "😀 & @Anna")
        text.addAttribute(.composerMention, value: ComposerMentionEntity(memberId: "anna", nickname: "@Anna",
            uri: "xmpp:\(context.jid)?members;id=anna", node: nil, jid: nil), range: NSRange(location: 5, length: 5))
        let caption = ChatAttachmentCaptionState(attributedText: text,
            groupPrimary: GroupStorageKey.groupPrimary(owner: context.owner, groupJID: context.jid), senderRole: .member)
        let file = makeUploadedFile(owner: context.owner, jid: context.jid)
        file.conversationType = .group
        let service = ScheduleService()
        ChatScheduledMessageSendCoordinator(service: service).scheduleAttachments(
            [file], caption: caption, context: context, deliverAt: Date().addingTimeInterval(3600)
        ) { if case .failure(let error) = $0 { XCTFail("Unexpected scheduling error \(error)") } }
        let packet = try XCTUnwrap(service.preparedRequest?.payload)
        XCTAssertEqual(GroupMessageMentionsCodec.decode(from: packet), .members(["anna"]))
        XCTAssertEqual(admittedInlineForwardReferences(in: packet).count, 1, packet.xmlString)
        let wire = try XCTUnwrap(packet.elements(forName: "reference").first { getReferenceType($0) == "mention" })
        let prefix = try XCTUnwrap(packet.body?.components(separatedBy: "@Anna").first)
        XCTAssertEqual(wire.attributeIntegerValue(forName: "begin"), prefix.xmlEscaping(reverse: false).unicodeScalars.count)
        let edit = try XCTUnwrap(ScheduledMentionEdit(caption: .init(rawText: "New caption"), context: context))
        let edited = try XCTUnwrap(ScheduledMessageContent.edited(packet, body: "New caption",
            retainedAttachmentIDs: nil, addedAttachmentXML: [], conversationType: .group, mentions: edit))
        XCTAssertEqual(admittedInlineForwardReferences(in: edited).count, 1, edited.xmlString)
        XCTAssertEqual(GroupMessageMentionsCodec.decode(from: edited), .absent)
        XCTAssertTrue(edited.xmlString.contains("file-sharing"))
    }

    func testRevokedMentionAllDoesNotSubmitOrClearTheScheduledDraft() {
        let (controller, service) = makeController()
        controller.conversationType = .group
        controller.xabberInputView.setComposerText("Everyone")
        let payload = ComposerMessagePayload(body: "Everyone", references: [],
            groupMentionIntent: .all, groupMentionSenderRole: .admin)
        controller.sendScheduledMessage(payload: payload, deliverAt: Date().addingTimeInterval(3600))
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertEqual(controller.xabberInputView.currentPayload().body, "Everyone")
        XCTAssertFalse(controller.isComposerSendAdmissionInFlight)
    }

    func testNativeScheduledComposerPreservesMemberMentionIntent() {
        let (controller, service) = makeController()
        controller.conversationType = .group
        let payload = ComposerMessagePayload(
            body: "Hello @Lena", references: [], groupMentionIntent: .members(["member-lena"]),
            groupMentionSenderRole: .member
        )

        controller.sendScheduledMessage(payload: payload, deliverAt: Date().addingTimeInterval(3600))

        XCTAssertEqual(service.requests.first?.groupMentionIntent, .members(["member-lena"]))
    }

    private func makeUploadedFile(owner: String, jid: String) -> MessageReferenceStorageItem {
        let reference = MessageReferenceStorageItem()
        reference.kind = .media
        reference.owner = owner
        reference.jid = jid
        reference.isUploaded = true
        reference.metadata = [
            "uri": "https://files.example.com/report.pdf",
            "filename": "report.pdf", "name": "report.pdf",
            "media-type": "application/pdf", "size": 100
        ]
        return reference
    }

    func testLateConfirmationPreservesADifferentDraftAndPreventsDuplicateSubmission() {
        let (controller, service) = makeController()
        let payload = controller.xabberInputView.currentPayload()
        let date = Date().addingTimeInterval(3600)

        controller.sendScheduledMessage(payload: payload, deliverAt: date)
        controller.sendScheduledMessage(payload: payload, deliverAt: date)
        controller.xabberInputView.setComposerText("New draft")
        controller.draftMessageText.accept("New draft")
        service.confirm()

        XCTAssertEqual(service.requests.count, 1)
        XCTAssertFalse(controller.isComposerSendAdmissionInFlight)
        XCTAssertEqual(controller.xabberInputView.textField.text, "New draft")
        XCTAssertEqual(controller.draftMessageText.value, "New draft")
    }

    func testConfirmationClearsOnlyTheSubmittedComposer() {
        let (controller, service) = makeController()

        controller.sendScheduledMessage(
            payload: controller.xabberInputView.currentPayload(),
            deliverAt: Date().addingTimeInterval(3600)
        )
        service.confirm()

        XCTAssertFalse(controller.isComposerSendAdmissionInFlight)
        XCTAssertTrue((controller.xabberInputView.textField.text ?? "").isEmpty)
        XCTAssertNil(controller.draftMessageText.value)
    }

    func testLateConfirmationAfterSwitchingChatKeepsTheNewDraft() {
        let (controller, service) = makeController()

        controller.sendScheduledMessage(
            payload: controller.xabberInputView.currentPayload(),
            deliverAt: Date().addingTimeInterval(3600)
        )
        controller.jid = "another@example.com"
        service.confirm()

        XCTAssertEqual(controller.draftMessageText.value, "Original draft")
        XCTAssertFalse(controller.isComposerSendAdmissionInFlight)
    }

    func testUnknownOutcomePreservesTheDraftAndReleasesTheComposer() {
        let (controller, service) = makeController()

        controller.sendScheduledMessage(
            payload: controller.xabberInputView.currentPayload(),
            deliverAt: Date().addingTimeInterval(3600)
        )
        service.timeout()

        XCTAssertEqual(service.requests.count, 1)
        XCTAssertFalse(controller.isComposerSendAdmissionInFlight)
        XCTAssertEqual(controller.xabberInputView.textField.text, "Original draft")
        XCTAssertEqual(controller.draftMessageText.value, "Original draft")
    }

    func testRecoveryKeepsTheCalendarAvailableAfterTheLastScheduleWasCancelled() throws {
        let (controller, service) = makeController()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = ScheduledMessageActionJournal(directory: directory)
        let item = ScheduledMessageListItem(
            scheduledId: "cancelled-id",
            deliverAt: Date().addingTimeInterval(3600),
            status: .pending,
            bodyPreview: "Recover this",
            owner: controller.owner,
            conversation: controller.jid,
            conversationType: .regular,
            messageXML: "<message xmlns='jabber:client'><body>Recover this</body></message>"
        )
        XCTAssertTrue(journal.begin(item: item, action: .sendNow))
        controller.scheduledMessageActionCoordinator = ScheduledMessageActionCoordinator(service: service, journal: journal)
        controller.xabberInputView.clearComposer()

        controller.refreshScheduledMessagesComposerButtonState()

        XCTAssertTrue(controller.xabberInputView.hasScheduledMessagesForCurrentChat)
    }

    private func makeController() -> (ChatViewController, ScheduleService) {
        let service = ScheduleService()
        let controller = ChatViewController()
        controller.owner = "owner@example.com"
        controller.jid = "peer@example.com"
        controller.conversationType = .regular
        controller.xabberInputView = ModernXabberInputView(frame: CGRect(x: 0, y: 0, width: 390, height: 49))
        controller.xabberInputView.setComposerText("Original draft")
        controller.draftMessageText.accept("Original draft")
        controller.scheduledMessageService = service
        return (controller, service)
    }
}

private final class ScheduleService: ChatScheduledMessageServicing {
    var failNextList = false
    var emptyNextList = false
    var losePreparedReply = false
    private(set) var preparedSubmissions = 0
    private(set) var listRequests = 0
    private(set) var requests: [ChatScheduledMessageSendRequest] = []
    private(set) var encryptedRequests: [ChatScheduledMessageSendRequest] = []
    var canScheduleOMEMO2 = false
    private var callback: XMPPMessageScheduleManager.ScheduleCallback?
    private(set) var preparedRequest: (
        payload: XMPPMessage, owner: String, conversation: String,
        type: ClientSynchronizationManager.ConversationType, deliverAt: Date
    )?

    func isScheduleAvailable(owner: String) -> Bool { true }

    func validateOMEMO2ScheduleRoute(owner: String, conversation: String) -> XMPPMessageScheduleManager.ScheduleError? {
        canScheduleOMEMO2 ? nil : .forbidden
    }

    func scheduleOMEMO2Message(
        _ request: ChatScheduledMessageSendRequest,
        callback: @escaping XMPPMessageScheduleManager.ScheduleCallback
    ) {
        encryptedRequests.append(request)
        callback(.success(.init(
            scheduledId: "sealed-id", conversation: request.conversation, conversationType: .omemo,
            deliverAt: request.deliverAt, status: .pending, messageXML: "<message/>"
        )))
    }

    func schedulePlaintextMessage(
        _ request: ChatScheduledMessageSendRequest,
        callback: XMPPMessageScheduleManager.ScheduleCallback?
    ) -> String? {
        requests.append(request)
        self.callback = callback
        return "request"
    }

    func schedulePreparedMessage(
        _ payload: XMPPMessage,
        owner: String,
        conversation: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        deliverAt: Date,
        callback: XMPPMessageScheduleManager.ScheduleCallback?
    ) -> String? {
        preparedRequest = (payload, owner, conversation, conversationType, deliverAt)
        preparedSubmissions += 1
        if losePreparedReply {
            callback?(.failure(.timeout))
            return "prepared-query"
        }
        callback?(.success(.init(
            scheduledId: "prepared-id", conversation: conversation, conversationType: conversationType,
            deliverAt: deliverAt, status: .pending, messageXML: payload.xmlString
        )))
        return "prepared-query"
    }

    func confirm() {
        guard let request = requests.first else {
            XCTFail("Expected a submitted schedule")
            return
        }
        callback?(.success(.init(
            scheduledId: "server-id",
            conversation: request.conversation,
            conversationType: request.conversationType,
            deliverAt: request.deliverAt,
            status: .pending,
            messageXML: "<message><body>Original draft</body></message>"
        )))
        callback = nil
    }

    func timeout() {
        callback?(.failure(.timeout))
        callback = nil
    }

    func listScheduledMessages(
        owner: String,
        conversation: String,
        conversationType: ClientSynchronizationManager.ConversationType,
        callback: XMPPMessageScheduleManager.ListCallback?
    ) -> String? {
        listRequests += 1
        if failNextList {
            failNextList = false
            callback?(.failure(.disconnected))
            return "failed-list"
        }
        if emptyNextList {
            emptyNextList = false
            callback?(.success([]))
            return "empty-list"
        }
        guard let request = preparedRequest else { return nil }
        callback?(.success([.init(
            scheduledId: "prepared-id", conversation: request.conversation, conversationType: request.type,
            deliverAt: request.deliverAt, status: .pending, messageXML: request.payload.xmlString
        )]))
        return "list-query"
    }

    func cancelScheduledMessage(
        owner: String,
        scheduledId: String,
        callback: XMPPMessageScheduleManager.CancelCallback?
    ) -> String? { nil }
}
