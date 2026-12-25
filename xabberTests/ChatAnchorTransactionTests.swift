import XCTest
import UIKit
@testable import xabber

final class ChatAnchorTransactionTests: XCTestCase {
    func testSupersededTransactionRejectsEveryLateAsyncBoundary() {
        let gate = ChatAnchorTransactionGate()
        let transactionA = ChatAnchorTransactionToken(rawValue: "transaction-a")
        let transactionB = ChatAnchorTransactionToken(rawValue: "transaction-b")

        XCTAssertNil(gate.begin(token: transactionA, requestIdentity: "message-a"))
        XCTAssertTrue(gate.acquire(.query("query-a"), token: transactionA))
        XCTAssertEqual(gate.begin(token: transactionB, requestIdentity: "message-b"), transactionA)
        XCTAssertTrue(gate.acquire(.query("query-b"), token: transactionB))

        let lateBoundaries: [ChatAnchorTransactionBoundary] = [
            .remoteFinal(queryId: "query-a"),
            .remoteFailure(queryId: "query-a"),
            .persistence(queryId: "query-a"),
            .mapping,
            .apply,
            .scroll
        ]
        for boundary in lateBoundaries {
            XCTAssertEqual(gate.accept(boundary, token: transactionA), .stale, "late boundary: \(boundary)")
        }

        XCTAssertEqual(gate.accept(.persistence(queryId: "query-b"), token: transactionB), .accepted)
        XCTAssertEqual(gate.accept(.mapping, token: transactionB), .accepted)
        XCTAssertEqual(gate.snapshot.activeToken, transactionB)
        XCTAssertEqual(gate.snapshot.lastTerminalOutcome, .failed(.superseded))
    }

    func testDuplicateFinalAndPositionHooksAreAcceptedOnlyOnceAndInOrder() {
        let gate = ChatAnchorTransactionGate()
        let token = ChatAnchorTransactionToken(rawValue: "transaction")
        _ = gate.begin(token: token, requestIdentity: "message")
        XCTAssertTrue(gate.acquire(.query("query"), token: token))

        XCTAssertEqual(gate.accept(.remoteFinal(queryId: "query"), token: token), .accepted)
        XCTAssertEqual(gate.accept(.remoteFinal(queryId: "query"), token: token), .duplicate)
        XCTAssertTrue(gate.markPositioningStarted(token: token))
        XCTAssertFalse(gate.markPositioningStarted(token: token))
        XCTAssertTrue(gate.finish(token: token))
        XCTAssertFalse(gate.finish(token: token))
        XCTAssertFalse(gate.fail(token: token, failure: .targetMissing))
        XCTAssertEqual(gate.snapshot.lastTerminalOutcome, .positioned)
    }

    func testLifecycleAndTransportCancellationReleaseOnlyOwnedState() {
        let failures: [ChatAnchorTransactionFailure] = [.timeout, .iqError, .disconnected, .disappeared]

        for (index, failure) in failures.enumerated() {
            let gate = ChatAnchorTransactionGate()
            let token = ChatAnchorTransactionToken(rawValue: "transaction-\(index)")
            _ = gate.begin(token: token, requestIdentity: "message-\(index)")
            XCTAssertTrue(gate.acquire(.query("query-\(index)"), token: token))
            XCTAssertTrue(gate.acquire(.loader, token: token))
            XCTAssertTrue(gate.acquire(.scrollLock, token: token))

            XCTAssertTrue(gate.cancel(token: token, failure: failure))
            XCTAssertNil(gate.snapshot.activeToken)
            XCTAssertTrue(gate.snapshot.queryIds.isEmpty)
            XCTAssertFalse(gate.snapshot.ownsLoader)
            XCTAssertFalse(gate.snapshot.ownsScrollLock)
            XCTAssertEqual(gate.snapshot.lastTerminalOutcome, .failed(failure))
        }
    }

    func testStaleCancellationCannotReleaseNewTransactionOwnership() {
        let gate = ChatAnchorTransactionGate()
        let transactionA = ChatAnchorTransactionToken(rawValue: "transaction-a")
        let transactionB = ChatAnchorTransactionToken(rawValue: "transaction-b")
        _ = gate.begin(token: transactionA, requestIdentity: "message-a")
        _ = gate.begin(token: transactionB, requestIdentity: "message-b")
        XCTAssertTrue(gate.acquire(.query("query-b"), token: transactionB))
        XCTAssertTrue(gate.acquire(.loader, token: transactionB))
        XCTAssertTrue(gate.acquire(.scrollLock, token: transactionB))

        XCTAssertFalse(gate.cancel(token: transactionA, failure: .timeout))
        XCTAssertEqual(gate.snapshot.activeToken, transactionB)
        XCTAssertEqual(gate.snapshot.queryIds, ["query-b"])
        XCTAssertTrue(gate.snapshot.ownsLoader)
        XCTAssertTrue(gate.snapshot.ownsScrollLock)
    }

    func testTypedFailuresDistinguishMissingDeletedAmbiguousAndBoundedResolution() {
        let failures: [ChatAnchorTransactionFailure] = [
            .targetMissing,
            .targetDeleted,
            .ambiguous(candidateCount: 2),
            .candidateLimitExceeded(limit: 65)
        ]

        XCTAssertEqual(Set(failures).count, 4)
    }

    func testCenteringPolicyPlacesTargetMidpointAtViewportMidpoint() {
        XCTAssertEqual(
            ChatAnchorCenteringPolicy.viewportRelativeMinY(viewportHeight: 800, targetHeight: 120),
            340,
            accuracy: 0.001
        )
        XCTAssertEqual(
            ChatAnchorCenteringPolicy.viewportRelativeMinY(viewportHeight: 80, targetHeight: 120),
            0,
            accuracy: 0.001
        )
    }

    func testCenteredContentOffsetUsesOneInsetAwareClampedTarget() {
        let adjustedInsets = UIEdgeInsets(
            top: 90,
            left: 0,
            bottom: 58,
            right: 0
        )

        XCTAssertEqual(
            ChatAnchorContentOffsetPolicy.centeredOffsetY(
                targetMidY: 720,
                viewportHeight: 800,
                contentHeight: 1_600,
                adjustedContentInsets: adjustedInsets
            ),
            320,
            accuracy: 0.001,
            "asymmetric adjusted insets constrain the range but must not create a second centering formula"
        )
        XCTAssertEqual(
            ChatAnchorContentOffsetPolicy.centeredOffsetY(
                targetMidY: 20,
                viewportHeight: 800,
                contentHeight: 1_600,
                adjustedContentInsets: adjustedInsets
            ),
            -90,
            accuracy: 0.001
        )
        XCTAssertEqual(
            ChatAnchorContentOffsetPolicy.centeredOffsetY(
                targetMidY: 1_580,
                viewportHeight: 800,
                contentHeight: 1_600,
                adjustedContentInsets: adjustedInsets
            ),
            858,
            accuracy: 0.001
        )
    }

    func testPositionVerificationRequiresExactIdentityAndCenterTolerance() {
        XCTAssertTrue(
            ChatAnchorPositionVerificationPolicy.isPositioned(
                expectedPrimary: "message",
                expectedArchivedId: "archive",
                actualPrimary: "message",
                actualArchivedId: "archive",
                actualOffsetY: 319.4,
                targetOffsetY: 320
            )
        )
        XCTAssertFalse(
            ChatAnchorPositionVerificationPolicy.isPositioned(
                expectedPrimary: "message",
                expectedArchivedId: "archive",
                actualPrimary: "replacement",
                actualArchivedId: "archive",
                actualOffsetY: 320,
                targetOffsetY: 320
            )
        )
        XCTAssertFalse(
            ChatAnchorPositionVerificationPolicy.isPositioned(
                expectedPrimary: "message",
                expectedArchivedId: "archive",
                actualPrimary: "message",
                actualArchivedId: "archive",
                actualOffsetY: 322,
                targetOffsetY: 320
            )
        )
    }

    func testRetainedMediaAnchorUpdatesRevisionButRejectsIdentityReuseAndUserDrag() {
        let anchor = ChatRetainedMessageAnchor(
            primary: "message",
            archivedId: "archive",
            displayRevision: "revision-1",
            viewportRelativeMinY: 320
        )

        XCTAssertEqual(
            ChatRetainedMessageAnchorPolicy.resolve(
                anchor: anchor,
                nextPrimary: "message",
                nextArchivedId: "archive",
                nextDisplayRevision: "revision-2",
                isUserInteracting: false
            ),
            .retain(
                ChatRetainedMessageAnchor(
                    primary: "message",
                    archivedId: "archive",
                    displayRevision: "revision-2",
                    viewportRelativeMinY: 320
                )
            )
        )
        XCTAssertEqual(
            ChatRetainedMessageAnchorPolicy.resolve(
                anchor: anchor,
                nextPrimary: "message",
                nextArchivedId: "different-archive",
                nextDisplayRevision: "revision-2",
                isUserInteracting: false
            ),
            .drop
        )
        XCTAssertEqual(
            ChatRetainedMessageAnchorPolicy.resolve(
                anchor: anchor,
                nextPrimary: "message",
                nextArchivedId: "archive",
                nextDisplayRevision: "revision-2",
                isUserInteracting: true
            ),
            .drop
        )
    }

    func testMentionCenterUsesUnobstructedViewportAndOnlyTargetsAFragmentForTallRows() {
        XCTAssertTrue(ChatOpenMessageRequestSource.mentionNotification.usesTransientHighlight)
        func offset(y: CGFloat, height: CGFloat, fragment: CGFloat? = nil) -> CGFloat {
            let insets = UIEdgeInsets(top: 100, left: 0, bottom: 360, right: 0)
            return ChatAnchorContentOffsetPolicy.mentionCenteredOffsetY(
                targetFrame: CGRect(x: 0, y: y, width: 390, height: height),
                fragmentMidY: fragment, viewportHeight: 800, contentHeight: 2500,
                viewportInsets: insets, adjustedContentInsets: insets
            )
        }
        // Available Y 100...440 has center 270, while the full screen centers at 400.
        XCTAssertEqual(offset(y: 900, height: 100, fragment: 901), 680)
        XCTAssertEqual(offset(y: 900, height: 900, fragment: 1550), 1280)
        XCTAssertEqual(offset(y: 900, height: 900, fragment: 820), 1080)
        XCTAssertEqual(offset(y: 0, height: 30), -100)
        XCTAssertEqual(offset(y: 2450, height: 50), 2060)
    }

    @MainActor
    func testMentionFragmentUsesVisibleSelfReferenceRatherThanAnotherUserOrConcealedName() throws {
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 240, height: 1400))
        let group = "room@example.test"
        let text = NSMutableAttributedString(string: "@other\n@hidden\n" + String(repeating: "line\n", count: 32) + "@me",
            attributes: [.font: UIFont.systemFont(ofSize: 16)])
        for (name, id) in [("@other", "other"), ("@hidden", "self"), ("@me", "self")] {
            let range = (text.string as NSString).range(of: name)
            let link = try XCTUnwrap(URL(string: "xmpp:\(group)?members;id=\(id)"))
            text.addAttributes([.link: link, ChatInlineLinks.mention: UIColor.systemBlue], range: range)
            if name == "@hidden" { text.addAttribute(ChatSpoilers.key, value: true, range: range) }
        }
        label.bindMessage(text, primary: "long", reveals: nil)
        let rect = try XCTUnwrap(label.visibleMentionRect(group: group, memberID: "self"))
        XCTAssertGreaterThan(rect.midY, 500)
        XCTAssertNil(label.visibleMentionRect(group: group, memberID: "absent"))
        XCTAssertNil(label.visibleMentionRect(group: "elsewhere@example.test", memberID: "self"))
    }

    @MainActor
    func testMentionHighlightTracksAttachmentHeightChangesUntilCellReuse() {
        let cell = MessageContentCell(frame: CGRect(x: 0, y: 0, width: 390, height: 66))
        var updates = 0
        let overlay = ChatAnchorHighlightOverlay.install(on: cell, primary: "attachment") { updates += 1 }
        cell.contentView.bounds.size.height += 240
        overlay.setNeedsLayout()
        overlay.layoutIfNeeded()
        XCTAssertEqual(overlay.frame.height, cell.contentView.bounds.height)
        XCTAssertEqual(updates, 1)
        overlay.setNeedsLayout()
        overlay.layoutIfNeeded()
        XCTAssertEqual(updates, 1)
        cell.prepareForReuse()
        XCTAssertNil(overlay.superview)
    }

    @MainActor
    func testMessageCellReuseRemovesTransactionScopedHighlight() {
        let cell = MessageContentCell(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        ChatAnchorHighlightOverlay.install(
            on: cell,
            primary: "message-a",
            revision: "revision-a"
        )

        XCTAssertEqual(ChatAnchorHighlightOverlay.representedPrimary(in: cell), "message-a")
        XCTAssertEqual(ChatAnchorHighlightOverlay.representedRevision(in: cell), "revision-a")

        cell.prepareForReuse()

        XCTAssertNil(ChatAnchorHighlightOverlay.representedPrimary(in: cell))
        XCTAssertNil(ChatAnchorHighlightOverlay.representedRevision(in: cell))
    }

    @MainActor
    func testLateHighlightLeaseCannotRemoveFreshOverlayForSameRevision() {
        let cell = MessageContentCell(
            frame: CGRect(x: 0, y: 0, width: 320, height: 80)
        )
        let staleOverlay = ChatAnchorHighlightOverlay.install(
            on: cell,
            primary: "message-a",
            revision: "revision-a"
        )
        staleOverlay.alpha = 0
        let freshOverlay = ChatAnchorHighlightOverlay.install(
            on: cell,
            primary: "message-a",
            revision: "revision-a"
        )

        XCTAssertFalse(
            ChatAnchorHighlightOverlay.remove(
                from: cell,
                ifCurrent: staleOverlay
            )
        )
        XCTAssertTrue(
            cell.contentView.subviews.contains { $0 === freshOverlay }
        )
        XCTAssertEqual(
            ChatAnchorHighlightOverlay.representedPrimary(in: cell),
            "message-a"
        )
    }

    @MainActor
    func testExactZeroAlphaHighlightLeaseStillRemovesItsOwnOverlay() {
        let cell = MessageContentCell(
            frame: CGRect(x: 0, y: 0, width: 320, height: 80)
        )
        let overlay = ChatAnchorHighlightOverlay.install(
            on: cell,
            primary: "message-a",
            revision: "revision-a"
        )
        overlay.alpha = 0

        XCTAssertTrue(
            ChatAnchorHighlightOverlay.remove(
                from: cell,
                ifCurrent: overlay
            )
        )
        XCTAssertNil(
            ChatAnchorHighlightOverlay.representedPrimary(in: cell)
        )
    }

    func testPositioningSourceContainsNoDirectionalStagingOrFixedDelayCompletion() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/controllers/chats/chat/extension/ChatViewController+SearchBar.swift"
            ),
            encoding: .utf8
        )
        let positioningSource = try XCTUnwrap(
            source.components(separatedBy: "private func positionMessage(").dropFirst().first?
                .components(separatedBy: "private func centeredContentOffsetY").first
        )

        XCTAssertFalse(source.contains("enum ChatDirectionalScrollStagingPolicy"))
        XCTAssertFalse(positioningSource.contains("prepareDirectionalSearchScrollIfNeeded"))
        XCTAssertFalse(positioningSource.contains("asyncAfter"))
        XCTAssertFalse(positioningSource.contains("0.35"))
    }
}
