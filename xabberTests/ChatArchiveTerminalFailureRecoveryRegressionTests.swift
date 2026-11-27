import XCTest
import UIKit
@testable import xabber

final class ChatArchiveTerminalFailureRecoveryRegressionTests: XCTestCase {
    private let conversation = ArchiveConversationKey(owner: "owner@example.org",
        jid: "peer@example.org", conversationType: .regular)

    @MainActor
    func testTerminalAdmissionFailureKeepsEmptyViewportNeutralWithoutRecoveryOverlay() throws {
        let controller = makeController()
        controller.conversationType = .group
        let intent = ArchiveWindowIntent(conversation: controller.archiveEngineConversationKey, locator: .latest,
            contextBefore: 80, contextAfter: 0, priority: .target)
        controller.archiveWindowIntent = intent
        controller.archiveWindowStateTask = Task { }
        defer { controller.archiveWindowStateTask?.cancel() }

        let failure = ArchiveWindowState.retryableFailure(
            .init(message: "group admission failed", retryCount: 8, canRetry: false),
            target: .latest)
        controller.receiveArchiveWindowState(failure)

        XCTAssertFalse(controller.showSkeletonObserver.value)
        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertFalse(controller.archiveHistoryPendingLabel.isHidden)
        XCTAssertTrue(controller.datasource.isEmpty)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertEqual(controller.archiveWindowIntent?.id, intent.id)
        XCTAssertEqual(controller.archiveWindowState, failure)
    }

    @MainActor
    func testPendingSavedTargetKeepsItsRequestWhenOnlyPresentationDeadlineExpires() throws {
        let controller = makeController()
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "saved-cursor"))
        controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation,
            locator: .archiveID(cursor), contextBefore: 30, contextAfter: 30, priority: .target)
        controller.pendingOpenMessageRequest = ChatOpenMessageRequest(
            chatJid: conversation.jid, owner: conversation.owner,
            conversationType: .regular,
            anchor: .init(messagePrimary: "saved-primary", archivedId: "saved-id",
                messageId: "saved-message", authorId: nil, bodyFingerprint: nil,
                sourceDate: nil),
            highlight: false, markReadOnVisible: false, source: .savedVisiblePosition)
        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .archiveID(cursor))
        controller.showSkeletonObserver.accept(true)

        controller.refreshArchiveHistoryRecoveryPresentation()
        controller.expireArchiveOpeningWaitForTesting()
        controller.refreshArchiveHistoryRecoveryPresentation()

        XCTAssertTrue(controller.showSkeletonObserver.value)
        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertNotNil(controller.pendingOpenMessageRequest)
        controller.stopArchiveEnginePresentationSubscription()
    }

    @MainActor
    func testOlderTerminalFailureKeepsCommittedRowsViewportAndAuthorityWithoutOverlay() throws {
        let controller = makeController()
        let fixture = try prepareBoundary(on: controller)
        let primaries = controller.datasource.map(\.primary)
        let offset = controller.messagesCollectionView.contentOffset
        let committed = controller.archiveWindowState

        controller.receiveArchiveBoundaryTerminal(ArchiveBoundaryTerminalOutcome(
            requestID: fixture.intent.id, descriptor: fixture.intent.semanticDescriptor,
            result: .failed(.init(message: "persistence validation failed", retryCount: 1,
                canRetry: false, recoveryAction: .retry))))

        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertEqual(controller.archiveWindowState, committed)
        XCTAssertEqual(controller.archiveWindowCommittedCoverageGeneration, 1)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.messagesCollectionView.contentOffset, offset)
        XCTAssertNil(controller.timelineBoundaryRequest)
        assertNoChatArchiveFailureOverlay(controller)
    }

    @MainActor
    func testStaleBoundaryFailureLeavesCurrentRequestActiveWithoutOverlay() throws {
        let controller = makeController()
        let fixture = try prepareBoundary(on: controller)

        controller.receiveArchiveBoundaryTerminal(.init(requestID: UUID(),
            descriptor: fixture.intent.semanticDescriptor,
            result: .failed(.init(message: "stale failure", retryCount: 1, canRetry: false))))

        XCTAssertEqual(controller.timelineBoundaryRequest?.remoteIntentID, fixture.intent.id)
        assertNoChatArchiveFailureOverlay(controller)
    }

    @MainActor
    func testPassiveBoundaryPrefetchFailureDoesNotInterruptCommittedContent() throws {
        let controller = makeController()
        let fixture = try prepareBoundary(on: controller)
        let primaries = controller.datasource.map(\.primary)
        var request = try XCTUnwrap(controller.timelineBoundaryRequest)
        request.isVisible = false
        controller.timelineBoundaryRequest = request

        controller.receiveArchiveBoundaryTerminal(.init(requestID: fixture.intent.id,
            descriptor: fixture.intent.semanticDescriptor,
            result: .failed(.init(message: "prefetch failed", retryCount: 1, canRetry: false))))

        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertNil(controller.timelineBoundaryRequest)
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertEqual(controller.archiveWindowCommittedCoverageGeneration, 1)
    }

    @MainActor
    func testTerminalReferenceResolutionKeepsExactPendingRequestWithoutOverlay() throws {
        let controller = makeController()
        let request = ChatOpenMessageRequest(chatJid: conversation.jid,
            owner: conversation.owner, conversationType: .regular,
            anchor: .init(messagePrimary: "saved-primary", archivedId: "saved-id",
                messageId: "saved-message", authorId: nil, bodyFingerprint: nil, sourceDate: nil),
            highlight: false, markReadOnVisible: false, source: .savedVisiblePosition)
        let intent = ArchiveWindowIntent(conversation: conversation, locator: .latest,
            contextBefore: 80, contextAfter: 0, priority: .target)
        let resolutionID = UUID()
        controller.pendingOpenMessageRequest = request
        controller.archiveWindowIntent = intent
        controller.archiveReferenceResolutionID = resolutionID
        controller.archiveReferenceResolutionTask = Task { }

        let accepted = controller.failArchiveReferenceResolution(.timeout, request: request,
            resolutionID: resolutionID, expectedIntentID: intent.id)

        XCTAssertTrue(accepted)
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertEqual(controller.archiveWindowIntent?.id, intent.id)
        guard case .retryableFailure(let failure, .latest)? = controller.archiveWindowState else {
            return XCTFail("The owned reference failure must stay recorded internally")
        }
        XCTAssertTrue(failure.canRetry)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        assertNoChatArchiveFailureOverlay(controller)
        controller.stopArchiveEnginePresentationSubscription()
    }

    @MainActor
    func testStaleReferenceFailureCannotReplaceCurrentArchiveState() throws {
        let controller = makeController()
        let request = ChatOpenMessageRequest(chatJid: conversation.jid,
            owner: conversation.owner, conversationType: .regular,
            anchor: .init(messagePrimary: nil, archivedId: "saved-id", messageId: nil,
                authorId: nil, bodyFingerprint: nil, sourceDate: nil),
            highlight: false, markReadOnVisible: false, source: .savedVisiblePosition)
        controller.pendingOpenMessageRequest = request
        let intent = ArchiveWindowIntent(conversation: conversation,
            locator: .latest, contextBefore: 80, contextAfter: 0, priority: .target)
        controller.archiveWindowIntent = intent
        let currentResolution = UUID()
        let staleResolution = UUID()
        controller.archiveReferenceResolutionID = currentResolution
        let opening = ArchiveWindowState.skeleton(reason: .loadingTarget, target: .latest)
        controller.archiveWindowState = opening

        XCTAssertFalse(controller.failArchiveReferenceResolution(.timeout,
            request: request, resolutionID: staleResolution, expectedIntentID: intent.id))
        XCTAssertEqual(controller.archiveWindowState, opening)
        XCTAssertEqual(controller.archiveReferenceResolutionID, currentResolution)

        controller.archiveReferenceResolutionID = nil
        let windowFailure = ArchiveWindowState.retryableFailure(.init(message: "window failed",
            retryCount: 1, canRetry: false), target: .latest)
        controller.archiveWindowState = windowFailure
        XCTAssertFalse(controller.failArchiveReferenceResolution(.timeout,
            request: request, resolutionID: currentResolution, expectedIntentID: intent.id))
        XCTAssertEqual(controller.archiveWindowState, windowFailure)
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        assertNoChatArchiveFailureOverlay(controller)
    }

    @MainActor
    private func makeController() -> ChatViewController {
        let controller = ChatViewController()
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = .regular
        controller.messagesCollectionView.messagesDataSource = controller
        controller.messagesCollectionView.frame = CGRect(x: 0, y: 100, width: 390, height: 650)
        controller.xabberInputView = ModernXabberInputView(frame: CGRect(x: 0, y: 800, width: 390, height: 44))
        return controller
    }

    @MainActor
    private func prepareBoundary(on controller: ChatViewController) throws -> (intent: ArchiveWindowIntent, scope: ChatTimelineVerifiedScope) {
        let oldest = try XCTUnwrap(ArchiveCursor(rawValue: "20"))
        let newest = try XCTUnwrap(ArchiveCursor(rawValue: "30"))
        let segment = try XCTUnwrap(ArchiveCoverageSegment(oldest: oldest, newest: newest,
            reachesArchiveStart: false, reachesLiveEdge: true, fingerprint: "session:1",
            isVerified: true, orderedArchiveIDs: [oldest, newest]))
        let freshness = ArchiveFreshnessToken.sessionMAM(connectionGeneration: 1, queryID: "committed")
        let scope = try XCTUnwrap(ChatTimelineVerifiedScope(conversationKey: controller.chatTimelineConversationKey,
            segment: segment, coverageGeneration: 1, freshnessToken: freshness))
        let item = MessageStorageItem()
        item.primary = "retained-primary"
        item.messageId = "retained-message"
        item.owner = conversation.owner
        item.opponent = conversation.jid
        item.conversationType = .regular
        item.archivedId = "20"
        item.mamArchiveId = "20"
        item.body = "Previously committed text"
        item.legacyBody = item.body
        item.date = Date(timeIntervalSince1970: 20)
        controller.datasource = controller.mapDataset(dataset: [item])
        controller.showSkeletonObserver.accept(false)
        controller.archiveWindowState = .verified(.init(messagePrimaryIDs: [item.primary],
            target: .latest, verifiedSegment: segment, coverageGeneration: 1, freshnessToken: freshness))
        controller.archiveWindowCommittedCoverageGeneration = 1
        let intent = ArchiveWindowIntent(conversation: conversation, locator: .older(before: oldest),
            contextBefore: 100, contextAfter: 80, priority: .visibleIntegrity)
        controller.archiveWindowIntent = intent
        controller.timelineBoundaryRequest = ChatTimelineBoundaryRequestContext(id: intent.id,
            direction: .older, scope: scope, locator: intent.locator, baseGeneration: 1,
            applyGeneration: 1, anchor: nil, owningPresentationIntentID: intent.id,
            isVisible: true, phase: .waitingRemote, remoteIntentID: intent.id)
        return (intent, scope)
    }
}

@MainActor
func assertNoChatArchiveFailureOverlay(
    _ controller: ChatViewController,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let root = controller.viewIfLoaded else {
        XCTFail("Inspect the chat view after it has loaded", file: file, line: line)
        return
    }
    let title = L10n.text("chat__history__load_failed", fallback: "Messages couldn’t be loaded.")
    func hasFailureOverlay(_ view: UIView) -> Bool {
        view.accessibilityIdentifier == "chat.archiveHistory.recoveryStatus"
            || view.accessibilityIdentifier == "chat.archiveHistory.retry"
            || (view as? UILabel)?.text == title
            || view.subviews.contains(where: hasFailureOverlay)
    }
    XCTAssertFalse(hasFailureOverlay(root),
        "Archive failures must leave the chat free of the generic error and Retry overlay",
        file: file, line: line)
}
