import XCTest
import RealmSwift
import XMPPFramework
@testable import xabber

private final class DeferredKickCapturingStream: XMPPStream {
    var onSend: ((XMPPMessage) -> Void)?
    override var isAuthenticated: Bool { true }
    override var isConnected: Bool { true }
    override func send(_ element: DDXMLElement) {
        guard let message = element as? XMPPMessage else { return }
        onSend?(message)
    }
}

final class AccountArchiveEngineTests: XCTestCase {
    private let conversation = ArchiveConversationKey(
        owner: "romeo@example.org",
        jid: "juliet@example.org",
        conversationType: .regular
    )

    @MainActor
    func testDeferredKickSendsOwnerQualifiedMarkerAndClearsOnlyAfterTrackedAck() async throws {
        let oldConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "DeferredKick-\(UUID().uuidString)")
        defer { Realm.Configuration.defaultConfiguration = oldConfiguration }
        let realm = try WRealm.safe()
        let account = Account(jid: conversation.owner, queue: DispatchQueue(label: "deferred-kick-test"))
        let stream = DeferredKickCapturingStream()
        account.xmppStream = stream
        account.syncManager.isAvailable = false
        AccountManager.shared.users.append(account)
        defer { AccountManager.shared.users.removeAll { $0 === account } }
        account.noteAuthenticatedArchiveIngressStream(stream)
        let generation = try XCTUnwrap(account.archiveEngineConnectionGeneration(for: stream))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        account.archiveEngine = engine
        await engine.connectionDidBecomeReady(generation: generation)
        account.sendReadiness.markStreamManagementEnabled()

        let row = MessageStorageItem()
        row.owner = conversation.owner
        row.opponent = conversation.jid
        row.conversationType = .regular
        row.messageId = "wire-target"
        row.mamArchiveId = "archive-target"
        row.updatePrimary()
        let stanza = MessageStanzaStorageItem()
        stanza.set(row.messageId, for: row.owner,
            with: "<message from='juliet@example.org/phone' to='romeo@example.org' id='wire-target' type='chat'><body>x</body><stanza-id xmlns='urn:xmpp:sid:0' by='romeo@example.org' id='archive-target'/></message>",
            at: Date(), primary: row.primary)
        try realm.write {
            realm.add(row)
            realm.add(stanza)
            row.isRead = true
            XCTAssertTrue(DeferredDisplayedMarkerStore.enqueueVisibleRead(row, in: realm))
        }
        await transport.setImmediateReceipt(ArchiveTransportReceipt(queryID: "placeholder", connectionGeneration: generation,
            resultArchiveIDs: ["archive-target"], messagePrimaryIDs: [row.primary], first: "archive-target",
            last: "archive-target", complete: true, cheapPageCount: 1, deliveredResultCount: 1,
            persistedResultCount: 1, intentionallyConsumedResultCount: 0, failedPersistenceCount: 0, finalReceived: true))
        let sent = expectation(description: "verified marker reaches primary stream")
        var sentID: String?
        stream.onSend = { message in
            account.action { account, actualStream in
                guard let accepted = account.xmppStream(actualStream, willSend: message) else { return }
                sentID = accepted.elementID
                let displayed = accepted.element(forName: "displayed", xmlns: "urn:xmpp:chat-markers:0")
                XCTAssertEqual(displayed?.attributeStringValue(forName: "id"), "wire-target")
                let ownerID = displayed?.elements(forName: "stanza-id").first
                XCTAssertEqual(ownerID?.attributeStringValue(forName: "by"), "romeo@example.org")
                XCTAssertEqual(ownerID?.attributeStringValue(forName: "id"), "archive-target")
                account.xmppStream(actualStream, didSend: accepted)
                sent.fulfill()
            }
        }
        DeferredDisplayedMarkerCoordinator.shared.kick(owner: conversation.owner, jid: conversation.jid,
            conversationType: .regular)
        await fulfillment(of: [sent], timeout: 4)
        realm.refresh()
        XCTAssertTrue(row.pendingDeferredDisplayed, "Local send is not an SM acknowledgement")
        let id = try XCTUnwrap(sentID)
        account.xmppStreamManagement(account.sm, didReceiveAckForStanzaIds: [id])
        realm.refresh()
        XCTAssertFalse(row.pendingDeferredDisplayed)
        XCTAssertTrue(row.displayedMarkerAcked)
    }

    func testBackgroundLatestReconcilesWithoutReplacingVisibleWindowOrDemand() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 920))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 920)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        let before = await engine.currentState(for: conversation)
        XCTAssertNotNil(before)
        _ = try await engine.reconcileLatestInBackground(for: conversation, expectedGeneration: 920)
        let after = await engine.currentState(for: conversation)
        let count = await transport.requestCount
        let commits = await repository.committedFreshnessTokens
        XCTAssertEqual(after, before)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(commits.count, 0)
    }

    func testVerifiedUnreadTargetRepairsChangedLatestHeadWithoutReplacingItsPresentation() async throws {
        let generation: UInt64 = 921
        let repository = ArchiveEngineRepositorySpy()
        let revision = UUID()
        await repository.setFirstPageSyncClaim(.init(revision: revision, awaitsFirstPage: true))
        let target: ArchiveWindowLocator = .firstUnread(after: ArchiveCursor(rawValue: "10"))
        let initial = makeSnapshot(sessionGeneration: generation)
        let targetSnapshot = ArchiveWindowSnapshot(messagePrimaryIDs: initial.messagePrimaryIDs,
            target: target, verifiedSegment: initial.verifiedSegment,
            coverageGeneration: initial.coverageGeneration, freshnessToken: initial.freshnessToken)
        await repository.setSnapshot(targetSnapshot)
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: generation)

        await submit(engine, ArchiveWindowIntent(conversation: conversation, locator: target,
            contextBefore: 30, contextAfter: 30, priority: .target))
        await engine.waitUntilIdleForTesting()

        let commits = await repository.committedRequests
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits.first?.locator, .latest)
        XCTAssertEqual(commits.first?.firstPageSyncClaim?.revision, revision)
        let state = await engine.currentState(for: conversation)
        guard case .verified(let presentation) = state else { return XCTFail("Expected the unread target to remain visible") }
        XCTAssertEqual(presentation.target, target)
        XCTAssertEqual(presentation.messagePrimaryIDs, targetSnapshot.messagePrimaryIDs)
    }

    func testSyncUpdateQueuesLatestAfterSupersededWireRequestFinishes() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let oldRevision = UUID()
        let newRevision = UUID()
        await repository.setFirstPageSyncClaim(.init(revision: oldRevision, awaitsFirstPage: true))
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 922)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let firstStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(firstStarted)

        await repository.setFirstPageSyncClaim(.init(revision: newRevision, awaitsFirstPage: true))
        await engine.syncHeadDidChange(for: conversation)
        let beforeTerminalCount = await transport.requestCount
        XCTAssertEqual(beforeTerminalCount, 1)
        await transport.resume(locator: .latest, archiveIDs: ["100"], primaryIDs: ["old"], complete: true)
        let replacementStarted = await transport.waitForRequestCount(2)
        guard replacementStarted else {
            let state = await engine.currentState(for: conversation)
            return XCTFail("No replacement latest transport after the old terminal. State: \(String(describing: state))")
        }
        let waiting = await engine.currentState(for: conversation)
        XCTAssertEqual(waiting, .skeleton(reason: .boundaryGap, target: .latest))

        await transport.resume(locator: .latest, archiveIDs: ["200"], primaryIDs: ["current"], complete: true)
        await engine.waitUntilIdleForTesting()
        let commits = await repository.committedRequests
        XCTAssertEqual(commits.compactMap { $0.firstPageSyncClaim?.revision }, [newRevision])
        guard case .verified(let snapshot) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected current latest proof only")
        }
        XCTAssertEqual(snapshot.messagePrimaryIDs, ["current"])
    }

    func testBackgroundLatestRejectsStaleSessionBeforeTransport() async throws {
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: ArchiveEngineRepositorySpy(),
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 920)
        do {
            _ = try await engine.reconcileLatestInBackground(for: conversation, expectedGeneration: 919)
            XCTFail("A stale session must not issue MAM requests")
        } catch { }
        let count = await transport.requestCount
        XCTAssertEqual(count, 0)
    }

    func testBackgroundLatestRetriesTransientFailureOnlyOnce() async throws {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: ArchiveEngineRepositorySpy(),
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 920)
        do {
            _ = try await engine.reconcileLatestInBackground(for: conversation, expectedGeneration: 920)
            XCTFail("The timed-out page must not become proof")
        } catch { }
        let attempts = await transport.requestCount
        XCTAssertEqual(attempts, 2)
    }

    func testBackgroundPageDoesNotPublishAndRejectsReconnectDuringTransport() async throws {
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let repository = ArchiveEngineRepositorySpy()
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 920)
        let request = Task { try await engine.reconcileLatestInBackground(for: conversation, expectedGeneration: 920) }
        let didStart = await waitForRequests(1, transport: transport)
        XCTAssertTrue(didStart)
        let current = await engine.currentState(for: conversation)
        XCTAssertNil(current, "A background page must never establish a UI presentation state")
        await engine.connectionDidBecomeReady(generation: 921)
        await transport.resumeRequests(with: .emptyLatest(generation: 920))
        do {
            _ = try await request.value
            XCTFail("A page from the old connection cannot become proof")
        } catch { }
        let commits = await repository.committedFreshnessTokens
        XCTAssertTrue(commits.isEmpty)
    }

    func testBackgroundPageCanRunWhileVisibleWindowIsMaterialized() async throws {
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 920))
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 920)
        let background = Task { try await engine.reconcileLatestInBackground(for: conversation, expectedGeneration: 920) }
        let didStart = await waitForRequests(1, transport: transport)
        XCTAssertTrue(didStart)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        let visible = await engine.currentState(for: conversation)
        if case .verified = visible {} else {
            await transport.resumeRequests(with: .emptyLatest(generation: 920))
            _ = try? await background.value
            return XCTFail("Visible admission must not wait for background MAM")
        }
        await transport.resumeRequests(with: .emptyLatest(generation: 920))
        _ = try await background.value
        let after = await engine.currentState(for: conversation)
        XCTAssertEqual(after, visible)
        let commits = await repository.committedFreshnessTokens
        XCTAssertTrue(commits.isEmpty)
    }

    func testActorDiagnosticsIdentifyLocalAdmissionWithoutEnqueuingTransport() async throws {
        let recorder = ArchiveActorDiagnosticRecorder()
        let finished = expectation(description: "local admission emits its actual terminal diagnostic")
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 920))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: repository, transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate,
            diagnosticSink: { event in
                recorder.record(event)
                if event.branch == .finished { finished.fulfill() }
            })
        await engine.connectionDidBecomeReady(generation: 920)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await fulfillment(of: [finished], timeout: 2)

        let events = recorder.snapshot()
        XCTAssertEqual(events.map(\.branch), [.submitted, .executionStarted,
            .admissionProviderStarted, .admissionProviderSucceeded, .localVerified, .finished])
        XCTAssertEqual(Set(events.map(\.executionCode)).count, 1)
        XCTAssertNotEqual(events.first?.executionCode, 0)
        XCTAssertTrue(events.allSatisfy { $0.locator == .latest })
        XCTAssertEqual(events.last?.resultCode, 1)
        let wireCount = await transport.requestCount
        XCTAssertEqual(wireCount, 0)
    }

    func testActorDiagnosticsIdentifyTransportAndCommittedEmptyResult() async throws {
        let recorder = ArchiveActorDiagnosticRecorder()
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate,
            diagnosticSink: recorder.record)
        await engine.connectionDidBecomeReady(generation: 921)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let events = recorder.snapshot()
        XCTAssertEqual(events.map(\.branch), [.submitted, .executionStarted,
            .admissionProviderStarted, .admissionProviderSucceeded, .localAdmissionMiss,
            .transportEnqueued, .transportReceipt, .repositoryCommitted, .finished])
        XCTAssertEqual(Set(events.map(\.executionCode)).count, 1)
        XCTAssertNotEqual(events.first?.executionCode, 0)
        XCTAssertEqual(events.first(where: { $0.branch == .repositoryCommitted })?.resultCode, 2)
        XCTAssertEqual(events.last?.resultCode, 1)
        let wireCount = await transport.requestCount
        XCTAssertEqual(wireCount, 1)
    }

    func testActorDiagnosticsIdentifyRetainedTerminalBudgetWithoutAnotherWireRequest() async throws {
        let recorder = ArchiveActorDiagnosticRecorder()
        let firstFinished = expectation(description: "first failed attempt is actually finished")
        let secondFinished = expectation(description: "retained terminal attempt is actually finished")
        let transport = FailingArchiveEngineTransport(error: .protocolViolation)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate,
            diagnosticSink: { event in
                recorder.record(event)
                if event.branch == .finished {
                    if recorder.snapshot().filter({ $0.branch == .finished }).count == 1 {
                        firstFinished.fulfill()
                    } else {
                        secondFinished.fulfill()
                    }
                }
            })
        await engine.connectionDidBecomeReady(generation: 922)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await fulfillment(of: [firstFinished], timeout: 2)
        let previousCode = try XCTUnwrap(recorder.snapshot().last?.executionCode)

        await engine.submit(latestIntent(priority: .visibleIntegrity))
        await fulfillment(of: [secondFinished], timeout: 2)

        let events = recorder.snapshot().filter { $0.executionCode != previousCode }
        XCTAssertEqual(events.map(\.branch), [.submitted, .executionStarted,
            .retainedTerminalBudget, .localAdmissionMiss, .finished])
        XCTAssertEqual(Set(events.map(\.executionCode)).count, 1)
        XCTAssertNotEqual(events.first?.executionCode, previousCode)
        XCTAssertEqual(events.last?.resultCode, 3)
        XCTAssertEqual(events.last?.failureDomainCode, 3)
        XCTAssertEqual(events.last?.failureReasonCode, 6)
        let wireCount = await transport.requestCount
        XCTAssertEqual(wireCount, 1)
    }

    func testCommitDiagnosticCarriesActualTransportProofCountAndVerifiedEdges() async throws {
        let recorder = ArchiveActorDiagnosticRecorder()
        let transport = ArchiveEngineTransportSpy()
        await transport.setImmediateReceipt(ArchiveTransportReceipt(
            queryID: "replaced-by-transport", connectionGeneration: 936,
            resultArchiveIDs: ["first-proof", "second-proof"],
            messagePrimaryIDs: ["first-primary", "second-primary"],
            first: "first-proof", last: "second-proof", complete: true,
            cheapPageCount: 2, deliveredResultCount: 2, persistedResultCount: 2,
            intentionallyConsumedResultCount: 0, failedPersistenceCount: 0, finalReceived: true))
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate,
            diagnosticSink: recorder.record)
        await engine.connectionDidBecomeReady(generation: 936)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let events = recorder.snapshot()
        let commit = try XCTUnwrap(events.first { $0.branch == .repositoryCommitted })
        XCTAssertEqual(commit.resultCode, 1)
        XCTAssertEqual(commit.proofMessageCount, 2,
            "The actual committed page supplies its transported primary count, not a guessed page size")
        XCTAssertEqual(commit.archiveStart, 1)
        XCTAssertEqual(commit.liveEdge, 1)
        XCTAssertTrue(events.filter { $0.branch != .repositoryCommitted }.allSatisfy {
            $0.proofMessageCount == nil && $0.archiveStart == nil && $0.liveEdge == nil
        })
        XCTAssertEqual(Set(events.map(\.executionCode)).count, 1)
    }

    func testActorDiagnosticsIdentifyOfflineSubmitWithoutCreatingExecution() async {
        let recorder = ArchiveActorDiagnosticRecorder()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: ArchiveEngineTransportSpy(),
            admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate,
            diagnosticSink: recorder.record)

        await submit(engine, latestIntent(priority: .visibleIntegrity))

        let events = recorder.snapshot()
        XCTAssertEqual(events.map(\.branch), [.submitted, .offline])
        XCTAssertEqual(Set(events.map(\.executionCode)).count, 1)
        XCTAssertNotEqual(events.first?.executionCode, 0)
    }

    func testAutomaticRecoveryRejectsPermanentFailureOnSameConnection() async {
        let transport = FailingArchiveEngineTransport(error: .protocolViolation)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        let generation: UInt64 = 931
        let demandID = UUID()
        let intent = latestIntent(priority: .visibleIntegrity)
        await engine.connectionDidBecomeReady(generation: generation)
        await engine.attachPresentationDemand(for: conversation, demandID: demandID)
        await engine.submit(intent)
        await engine.waitUntilIdleForTesting()
        let initialCount = await transport.requestCount
        XCTAssertEqual(initialCount, 1)

        let accepted = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: generation, demandID: demandID)

        XCTAssertFalse(accepted)
        await engine.submit(intent)
        await engine.waitUntilIdleForTesting()
        let afterOrdinarySubmit = await transport.requestCount
        XCTAssertEqual(afterOrdinarySubmit, initialCount)
    }

    func testAutomaticRecoveryRearmsExhaustedTimeoutOnlyForCurrentGenerationAndDemand() async {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        let generation: UInt64 = 932
        let demandID = UUID()
        let intent = latestIntent(priority: .visibleIntegrity)
        await engine.connectionDidBecomeReady(generation: generation)
        await engine.attachPresentationDemand(for: intent.conversation, demandID: demandID)
        await engine.submit(intent)
        await engine.waitUntilIdleForTesting()

        guard case .retryableFailure(let failure, .latest) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected the short retry budget to exhaust with a timeout")
        }
        XCTAssertTrue(failure.canRetry)
        let firstCount = await transport.requestCount
        let stale = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: generation - 1, demandID: demandID)
        let unrelated = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: generation, demandID: UUID())
        let accepted = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: generation, demandID: demandID)
        await engine.waitUntilIdleForTesting()

        XCTAssertFalse(stale)
        XCTAssertFalse(unrelated)
        XCTAssertTrue(accepted)
        let secondCount = await transport.requestCount
        XCTAssertEqual(secondCount, firstCount + 1)
    }

    func testAutomaticRecoveryRejectsSupersededIntentAndPreservesOtherTerminalBudgets() async throws {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        let generation: UInt64 = 932
        let demandID = UUID()
        let latest = latestIntent(priority: .visibleIntegrity)
        await engine.connectionDidBecomeReady(generation: generation)
        await engine.attachPresentationDemand(for: conversation, demandID: demandID)
        await engine.submit(latest)
        await engine.waitUntilIdleForTesting()
        let requestBudget = await transport.requestCount
        let older = ArchiveWindowIntent(conversation: conversation,
            locator: .older(before: try XCTUnwrap(ArchiveCursor(rawValue: "boundary"))),
            contextBefore: 100, contextAfter: 80, priority: .visibleIntegrity)
        await engine.submit(older)
        await engine.waitUntilIdleForTesting()

        let staleAccepted = await engine.retryAfterTerminalFailure(latest,
            expectedGeneration: generation, demandID: demandID)
        XCTAssertFalse(staleAccepted)
        let currentAccepted = await engine.retryAfterTerminalFailure(older,
            expectedGeneration: generation, demandID: demandID)
        await engine.waitUntilIdleForTesting()
        XCTAssertTrue(currentAccepted)
        let afterRetry = await transport.requestCount
        XCTAssertEqual(afterRetry, requestBudget * 2 + 1)

        await engine.submit(latest)
        await engine.waitUntilIdleForTesting()
        let afterUnrelatedReopen = await transport.requestCount
        XCTAssertEqual(afterUnrelatedReopen, afterRetry,
            "Retrying one current boundary must not replenish another descriptor's retained terminal budget")
    }

    func testAutomaticRecoveryCannotInterruptPendingTransport() async {
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        let generation: UInt64 = 933
        let demandID = UUID()
        let intent = latestIntent(priority: .visibleIntegrity)
        await engine.connectionDidBecomeReady(generation: generation)
        await engine.attachPresentationDemand(for: conversation, demandID: demandID)
        await engine.submit(intent)
        let started = await waitForRequests(1, transport: transport)
        XCTAssertTrue(started)

        let accepted = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: generation, demandID: demandID)

        XCTAssertFalse(accepted)
        let count = await transport.requestCount
        XCTAssertEqual(count, 1)
        await transport.resumeRequests(with: .emptyLatest(generation: generation))
        await engine.waitUntilIdleForTesting()
    }

    func testReconnectRestartsCurrentIntentAndRejectsRecoveryFromPreviousConnection() async {
        let transport = FailingArchiveEngineTransport(error: .protocolViolation)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 934)
        let intent = latestIntent(priority: .visibleIntegrity)
        let demandID = UUID()
        await engine.attachPresentationDemand(for: conversation, demandID: demandID)
        await engine.submit(intent)
        await engine.waitUntilIdleForTesting()
        await engine.connectionDidDisconnect()
        await engine.connectionDidBecomeReady(generation: 935)

        let accepted = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: 934, demandID: demandID)
        await engine.waitUntilIdleForTesting()

        XCTAssertFalse(accepted)
        let count = await transport.requestCount
        XCTAssertEqual(count, 2, "Only the genuine reconnect should restart the archive request")
    }

    func testExhaustedRetryBudgetSurvivesPresentationReopen() async throws {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 901)
        let demand = UUID()
        await engine.attachPresentationDemand(for: conversation, demandID: demand)
        await engine.submit(latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        let initialCount = await transport.requestCount
        XCTAssertEqual(initialCount, 8)

        await engine.detachPresentationDemand(for: conversation, demandID: demand)
        await engine.attachPresentationDemand(for: conversation, demandID: UUID())
        for _ in 0..<3 {
            await engine.submit(latestIntent(priority: .visibleIntegrity))
            await engine.retry(conversation: conversation)
            await engine.waitUntilIdleForTesting()
        }

        let reopenedCount = await transport.requestCount
        XCTAssertEqual(reopenedCount, initialCount,
            "Opening the same conversation must not replenish its exhausted actor retry budget")
    }

    func testPermanentProtocolFailureDoesNotRestartThroughSubmitOrRetry() async throws {
        let transport = FailingArchiveEngineTransport(error: .protocolViolation)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 902)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        for _ in 0..<3 {
            await engine.submit(latestIntent(priority: .visibleIntegrity))
            await engine.retry(conversation: conversation)
            await engine.waitUntilIdleForTesting()
        }

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1,
            "An unchanged invalid response must not enter a new presentation-owned retry cycle")
    }

    func testContextOnlyChangesDoNotReplenishWireRetryBudget() async throws {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 906)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        await engine.submit(.init(conversation: conversation, locator: .latest,
            contextBefore: 20, contextAfter: 5, priority: .target))
        await engine.waitUntilIdleForTesting()
        let count = await transport.requestCount
        XCTAssertEqual(count, 8, "A presentation context change must not restart the same latest wire query")
    }

    func testReconnectStartsFreshBoundedRetryBudget() async throws {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 903)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        await engine.connectionDidDisconnect()
        await engine.connectionDidBecomeReady(generation: 904)
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 16, "A genuinely new connection may retry using one fresh bounded budget")
    }

    func testExhaustedWireBudgetStillAdmitsNewCurrentLocalProof() async throws {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let repository = ArchiveEngineRepositorySpy()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: repository, transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 905)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        let before = await transport.requestCount
        let snapshot = makeSnapshot(sessionGeneration: 905)
        await repository.setSnapshot(snapshot)

        await engine.submit(latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let after = await transport.requestCount
        XCTAssertEqual(after, before, "New local proof must not replenish the exhausted wire budget")
        guard case .verified(let current) = await engine.currentState(for: conversation) else {
            return XCTFail("Independent current-session proof must remain locally admissible after a wire failure")
        }
        XCTAssertEqual(current.messagePrimaryIDs, snapshot.messagePrimaryIDs)
    }

    func testDelayedAutomaticRecoveryDoesNotRearmAfterLocalProofWins() async {
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let repository = ArchiveEngineRepositorySpy()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: repository, transport: transport, retryClock: .immediate)
        let generation: UInt64 = 905
        let demandID = UUID()
        let intent = latestIntent(priority: .visibleIntegrity)
        await engine.connectionDidBecomeReady(generation: generation)
        await engine.attachPresentationDemand(for: conversation, demandID: demandID)
        await engine.submit(intent)
        await engine.waitUntilIdleForTesting()
        let initialCount = await transport.requestCount
        guard case .retryableFailure(let failure, .latest) = await engine.currentState(for: conversation) else {
            return XCTFail("The stale recovery must belong to an actual exhausted timeout")
        }
        XCTAssertTrue(failure.canRetry)

        let snapshot = makeSnapshot(sessionGeneration: generation)
        await repository.setSnapshot(snapshot)
        await engine.submit(intent)
        await engine.waitUntilIdleForTesting()
        guard case .verified(let admitted) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected independent local proof to win before delayed recovery")
        }

        let accepted = await engine.retryAfterTerminalFailure(intent,
            expectedGeneration: generation, demandID: demandID)
        await engine.waitUntilIdleForTesting()

        XCTAssertFalse(accepted)
        let current = await engine.currentState(for: conversation)
        let finalCount = await transport.requestCount
        XCTAssertEqual(current, .verified(admitted))
        XCTAssertEqual(finalCount, initialCount)
    }

    func testSynchronizedUnreadOpeningAdmitsStoredCoverageWithoutArchiveRequest() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let old = makeSnapshot(sessionGeneration: 1)
        let boundary = try XCTUnwrap(ArchiveCursor(rawValue: "10"))
        let target = ArchiveWindowLocator.firstUnread(after: boundary)
        let snapshot = ArchiveWindowSnapshot(messagePrimaryIDs: old.messagePrimaryIDs,
            target: target, verifiedSegment: old.verifiedSegment,
            coverageGeneration: old.coverageGeneration, freshnessToken: old.freshnessToken)
        let revision = UUID()
        await repository.setSnapshot(snapshot)
        await repository.setFirstPageSyncClaim(.init(revision: revision, awaitsFirstPage: false))
        await repository.setSynchronizedHead(revision: revision, fingerprint: old.freshnessToken.fingerprint)
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: repository, transport: transport, retryClock: .immediate)
        let intent = ArchiveWindowIntent(conversation: conversation, locator: target,
            contextBefore: 30, contextAfter: 30, priority: .target)
        await engine.connectionDidBecomeReady(generation: 2)
        await submit(engine, intent)
        await engine.waitUntilIdleForTesting()

        guard case .verified(let result) = await engine.currentState(for: conversation) else {
            return XCTFail("Synchronized local coverage should be ready immediately")
        }
        XCTAssertEqual(result.target, target)
        guard case .synchronizedHead(let generation, let actualRevision, _) = result.freshnessToken else {
            return XCTFail("Local sync proof must retain its distinct authority")
        }
        XCTAssertEqual(generation, 2)
        XCTAssertEqual(actualRevision, revision)
        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 0)
    }

    func testChangedSyncHeadRevalidatesPreviouslyAdmittedUnreadWindow() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let old = makeSnapshot(sessionGeneration: 1)
        let target = ArchiveWindowLocator.firstUnread(after: try XCTUnwrap(ArchiveCursor(rawValue: "10")))
        let snapshot = ArchiveWindowSnapshot(messagePrimaryIDs: old.messagePrimaryIDs,
            target: target, verifiedSegment: old.verifiedSegment,
            coverageGeneration: old.coverageGeneration, freshnessToken: old.freshnessToken)
        let revision = UUID()
        await repository.setSnapshot(snapshot)
        await repository.setFirstPageSyncClaim(.init(revision: revision, awaitsFirstPage: false))
        await repository.setSynchronizedHead(revision: revision, fingerprint: old.freshnessToken.fingerprint)
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, retryClock: .immediate)
        let intent = ArchiveWindowIntent(conversation: conversation, locator: target,
            contextBefore: 30, contextAfter: 30, priority: .target)
        await engine.connectionDidBecomeReady(generation: 2)
        await submit(engine, intent)
        await engine.waitUntilIdleForTesting()
        guard case .verified(let initial) = await engine.currentState(for: conversation),
              case .synchronizedHead = initial.freshnessToken else {
            return XCTFail("Expected locally verified unread window")
        }

        await repository.setFirstPageSyncClaim(.init(revision: UUID(), awaitsFirstPage: true))
        await engine.syncHeadDidChange(for: conversation)
        await engine.waitUntilIdleForTesting()

        let count = await transport.requestCount
        XCTAssertGreaterThan(count, 0, "A changed head must not keep an old sync proof as current")
        if case .verified(let current) = await engine.currentState(for: conversation) {
            XCTAssertNotEqual(current.freshnessToken, initial.freshnessToken)
        }
    }

    @MainActor
    func testUnreadTargetReusesCompleteBoundaryWindowForFirstIncoming() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: "101", archiveUpperBound: 102)
        guard case .verified(let snapshot) = result.state else {
            return XCTFail("Expected a verified window around the first incoming message")
        }

        XCTAssertEqual(snapshot.target, .firstUnread(after: ArchiveCursor(rawValue: "100")))
        XCTAssertEqual(snapshot.messagePrimaryIDs, [
            "unread-primary-100", "unread-primary-101", "unread-primary-102"
        ])
        XCTAssertTrue(snapshot.verifiedSegment.contains(ArchiveCursor(rawValue: "100")!))
        XCTAssertTrue(snapshot.verifiedSegment.contains(ArchiveCursor(rawValue: "101")!))
        XCTAssertEqual(result.requests.count, 3,
            "The validated boundary window already covers the centered context")
    }

    @MainActor
    func testUnreadTargetFetchesMissingContextAfterFirstIncoming() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: "101")
        guard case .verified(let snapshot) = result.state else {
            return XCTFail("Expected a verified window around the first incoming message")
        }

        XCTAssertEqual(snapshot.messagePrimaryIDs, [
            "unread-primary-100", "unread-primary-101", "unread-primary-102", "unread-primary-103"
        ])
        XCTAssertGreaterThan(result.requests.count, 3,
            "An incomplete boundary window must fetch the missing centered context")
    }

    @MainActor
    func testUnreadTargetContinuesFullOutgoingPagesAndCentersFirstProvenIncoming() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: "105")
        guard case .verified(let snapshot) = result.state else {
            return XCTFail("Unread context must finish around the first incoming row")
        }
        XCTAssertTrue(snapshot.messagePrimaryIDs.contains("unread-primary-105"))
        XCTAssertLessThanOrEqual(snapshot.messagePrimaryIDs.count, 5,
                                 "Scanning a long outgoing prefix must not expand the resident window")
        XCTAssertEqual(snapshot.target, .firstUnread(after: ArchiveCursor(rawValue: "100")))
        XCTAssertTrue(snapshot.verifiedSegment.contains(ArchiveCursor(rawValue: "100")!),
                      "Re-centering must retain the privately validated boundary-to-incoming chain")
        XCTAssertTrue(result.requests.contains { $0.locator == .newer(after: ArchiveCursor(rawValue: "102")!) })
        XCTAssertTrue(result.requests.contains { $0.locator == .newer(after: ArchiveCursor(rawValue: "104")!) })
        XCTAssertTrue(result.published.allSatisfy {
            $0.messagePrimaryIDs.contains("unread-primary-105")
        }, "Do not publish a verified window while its incoming target is unresolved")
        XCTAssertEqual(result.published.count, 1)
    }

    @MainActor
    func testUnreadTargetEndingWithOnlyOutgoingRowsTerminatesWithShowLatest() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: nil)
        guard case .retryableFailure(let failure, _) = result.state else {
            return XCTFail("An exhausted unread target needs a terminal latest recovery")
        }
        XCTAssertFalse(failure.canRetry)
        XCTAssertEqual(failure.recoveryAction, .showLatest)
        XCTAssertTrue(result.published.isEmpty,
                      "An outgoing-only window cannot satisfy first incoming after unread boundary")
        XCTAssertLessThanOrEqual(result.requests.count, 6, "Exhaustion must terminate bounded pages")
    }

    @MainActor
    func testIncompleteEmptyUnreadContextDoesNotProveTargetAbsenceOrArchiveEnd() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: nil,
            archiveUpperBound: 100, incompleteEmptyNewerPage: true)
        guard case .retryableFailure(let failure, _) = result.state else {
            return XCTFail("An incomplete empty context must terminate to neutral unknown state")
        }
        XCTAssertFalse(failure.canRetry)
        XCTAssertEqual(failure.recoveryAction, .retry,
            "Only proven exhaustion may switch an unread target to latest")
        XCTAssertEqual(result.requests.count, 3, "Unknown empty context must not retry or request replacement latest")
        XCTAssertTrue(result.published.isEmpty)
    }

    @MainActor
    func testUnreadTargetDoesNotReuseVerifiedOutgoingOnlyPrefixAsIncomingTarget() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: "105", seedVerifiedOutgoingPrefix: true)
        guard case .verified(let snapshot) = result.state else {
            return XCTFail("A cached outgoing prefix must repair towards its incoming target")
        }
        XCTAssertTrue(snapshot.messagePrimaryIDs.contains("unread-primary-105"))
        XCTAssertFalse(result.requests.isEmpty, "Coverage of the boundary alone cannot admit an unresolved unread target")
        XCTAssertTrue(result.published.allSatisfy { $0.messagePrimaryIDs.contains("unread-primary-105") })
    }

    @MainActor
    func testUnreadTargetSkipsTombstonedAndExpiredIncomingRows() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: "105", hiddenIncomingPrefix: true)
        guard case .verified(let snapshot) = result.state else {
            return XCTFail("Hidden rows must not prevent finding the next visible incoming target")
        }
        XCTAssertTrue(snapshot.messagePrimaryIDs.contains("unread-primary-105"))
        XCTAssertTrue(result.published.allSatisfy { $0.messagePrimaryIDs.contains("unread-primary-105") })
    }

    @MainActor
    func testUnreadTargetBudgetsForwardPagesAndResumesWithoutRepeatingOutgoingPrefix() async throws {
        let result = try await unreadContinuationFixture(firstIncomingID: "170", archiveUpperBound: 172)
        guard case .verified(let snapshot) = result.state else {
            return XCTFail("A bounded retry must resume towards the incoming target")
        }
        XCTAssertTrue(snapshot.messagePrimaryIDs.contains("unread-primary-170"))
        XCTAssertEqual(result.backoffs.count, 1, "Each attempt has a budget of 32 bounded newer pages")
        if let count = result.backoffs.first { XCTAssertLessThanOrEqual(count, 34) }
        XCTAssertEqual(result.requests.filter {
            $0.locator == .newer(after: ArchiveCursor(rawValue: "100")!)
        }.count, 1, "Retry must resume from proven progress instead of replaying the same prefix")
        XCTAssertTrue(result.published.allSatisfy { $0.messagePrimaryIDs.contains("unread-primary-170") })
    }

    @MainActor
    private func unreadContinuationFixture(
        firstIncomingID: String?, seedVerifiedOutgoingPrefix: Bool = false,
        hiddenIncomingPrefix: Bool = false, archiveUpperBound: Int = 106,
        incompleteEmptyNewerPage: Bool = false
    ) async throws -> (
        state: ArchiveWindowState?, requests: [ArchiveTransportRequest],
        published: [ArchiveWindowSnapshot], backoffs: [Int]
    ) {
        let configuration = makeRealmMigrationConfiguration(
            scheme: XabberRealmSchema.current,
            inMemoryIdentifier: "unread-continuation-\(UUID().uuidString)"
        )
        let retainedRealm = try await Realm(configuration: configuration)
        let ids = (100...archiveUpperBound).map(String.init)
        try retainedRealm.write {
            for (index, id) in ids.enumerated() {
                let message = MessageStorageItem()
                message.primary = "unread-primary-\(id)"
                message.owner = conversation.owner
                message.opponent = conversation.jid
                message.conversationType = conversation.conversationType
                message.mamArchiveId = id
                message.archivedId = String(7_000 + index)
                message.messageId = "unread-message-\(index)"
                message.date = Date(timeIntervalSince1970: 1_792_405_900 + Double(index))
                message.outgoing = id != firstIncomingID
                if hiddenIncomingPrefix, id == "101" {
                    message.outgoing = false
                    message.deleteState = .autoDeleted
                }
                if hiddenIncomingPrefix, id == "102" {
                    message.outgoing = false
                    message.autoDeleteExpiresAt = Date().addingTimeInterval(-60).timeIntervalSince1970
                }
                retainedRealm.add(message)
            }
            if seedVerifiedOutgoingPrefix {
                let storage = ConversationArchiveCoverageStorageItem.ensure(key: conversation, in: retainedRealm)
                let fingerprint = ArchiveFreshnessToken.sessionMAM(
                    connectionGeneration: 820, queryID: "cached-unread-prefix"
                ).fingerprint
                storage.segments = [ArchiveCoverageSegment(
                    oldest: ArchiveCursor(rawValue: "100")!, newest: ArchiveCursor(rawValue: "102")!,
                    reachesArchiveStart: true, reachesLiveEdge: false,
                    fingerprint: fingerprint, isVerified: true,
                    orderedArchiveIDs: ["100", "101", "102"].compactMap(ArchiveCursor.init(rawValue:))
                )!]
                storage.archiveFreshnessFingerprint = fingerprint
                storage.coverageGeneration = 1
            }
        }
        let transport = UnreadContinuationFixtureTransport(archiveIDs: ids,
            incompleteEmptyNewerPage: incompleteEmptyNewerPage)
        let backoffs = UnreadContinuationFixtureBackoffs()
        let repository = RealmArchiveCoverageRepository { try Realm(configuration: configuration) }
        let engine = AccountArchiveEngine(
            owner: conversation.owner, repository: repository,
            transport: transport,
            retryClock: ArchiveRetryClock(
                sleep: { _ in await backoffs.record(await transport.requests.count) },
                jitter: { _ in 0 }
            )
        )
        let stream = await engine.states(for: conversation)
        let recorder = UnreadContinuationFixtureRecorder()
        let recording = Task {
            for await state in stream { await recorder.record(state) }
        }
        defer { recording.cancel() }
        await engine.connectionDidBecomeReady(generation: 820)
        await engine.attachPresentationDemand(for: conversation, demandID: UUID())
        await engine.submit(ArchiveWindowIntent(
            conversation: conversation,
            locator: .firstUnread(after: ArchiveCursor(rawValue: "100")),
            contextBefore: 2, contextAfter: 2, priority: .target
        ))
        for _ in 0..<1_000 {
            let state = await engine.currentState(for: conversation)
            if case .verified = state { break }
            if case .retryableFailure = state { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        await engine.waitUntilIdleForTesting()
        for _ in 0..<20 { await Task.yield() }
        let state = await engine.currentState(for: conversation)
        let requests = await transport.requests
        let published = await recorder.published
        withExtendedLifetime(retainedRealm) {}
        return (state, requests, published, await backoffs.counts)
    }

    func testStanzaReferenceResolutionUsesCurrentGenerationWithoutPublishingCoverage() async throws {
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner, repository: ArchiveEngineRepositorySpy(),
            transport: transport, retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 810)

        let cursor = try await engine.resolveStanzaReference("7002", conversation: conversation)

        XCTAssertEqual(cursor?.rawValue, "2002")
        let requests = await transport.referenceRequests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.reference, "7002")
        XCTAssertEqual(requests.first?.conversation, conversation)
        XCTAssertEqual(requests.first?.connectionGeneration, 810)
        let state = await engine.currentState(for: conversation)
        XCTAssertNil(state, "A resolved reference is an identity, not archive-window coverage")
    }

    func testStanzaReferenceResolutionRejectsDisconnectedAndForeignOwner() async {
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner, repository: ArchiveEngineRepositorySpy(),
            transport: transport, retryClock: .immediate
        )
        do {
            _ = try await engine.resolveStanzaReference("7002", conversation: conversation)
            XCTFail("Disconnected reference resolution must fail")
        } catch {
            XCTAssertEqual(error as? ArchiveTransportError, .disconnected)
        }
        await engine.connectionDidBecomeReady(generation: 811)
        do {
            _ = try await engine.resolveStanzaReference(
                "7002", conversation: ArchiveConversationKey(
                    owner: "foreign@example.org", jid: conversation.jid, conversationType: .regular
                )
            )
            XCTFail("The account must not resolve another owner's reference")
        } catch {
            XCTAssertEqual(error as? ArchiveTransportError, .authentication)
        }
        let requests = await transport.referenceRequests
        XCTAssertTrue(requests.isEmpty)
    }

    func testReferenceResolutionDeduplicatesExactBytesWithoutMergingUnicodeAliases() async throws {
        let composed = "reference-\u{00e9}"
        let decomposed = "reference-e\u{0301}"
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: transport, retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 811)

        _ = try await engine.resolveStanzaReference(composed, conversation: conversation)
        _ = try await engine.resolveStanzaReference(decomposed, conversation: conversation)
        _ = try await engine.resolveStanzaReference(composed, conversation: conversation)

        let requests = await transport.referenceRequests
        XCTAssertEqual(requests.map { Array($0.reference.utf8) },
                       [Array(composed.utf8), Array(decomposed.utf8)])
        let state = await engine.currentState(for: conversation)
        XCTAssertNil(state)
    }

    func testFailedUnreadReferenceCanBeRetriedOnSameConnection() async throws {
        let group = ArchiveConversationKey(
            owner: conversation.owner,
            jid: conversation.jid,
            conversationType: .group
        )
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: group.owner, repository: ArchiveEngineRepositorySpy(),
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(),
            retryClock: .immediate
        )
        let generation: UInt64 = 812
        await engine.connectionDidBecomeReady(generation: generation)
        await transport.setReferenceError(.timeout)

        do {
            _ = try await engine.resolveStanzaReference("7002", conversation: group)
            XCTFail("The first reference resolution should exhaust its retry budget")
        } catch {
            XCTAssertEqual(error as? ArchiveTransportError, .timeout)
        }
        let failedRequests = await transport.referenceRequests
        XCTAssertFalse(failedRequests.isEmpty)

        await transport.setReferenceError(nil)
        let resolved = try await engine.resolveStanzaReference("7002", conversation: group)

        XCTAssertEqual(resolved?.rawValue, "2002")
        let requests = await transport.referenceRequests
        XCTAssertEqual(requests.count, failedRequests.count + 1)
        XCTAssertEqual(requests.last?.connectionGeneration, generation)
    }

    func testLiveIncomingAdmissionsReplayWhenCommittedBeforeSubscription() async {
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: ArchiveEngineTransportSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 93)
        let input = ChatTimelineLiveIncomingAdmission(conversation: conversation, primaryIDs: ["live-one", "live-two"], connectionGeneration: 93)
        let expected = ChatTimelineLiveIncomingAdmission(conversation: conversation, primaryIDs: ["live-one", "live-two"], connectionGeneration: 93)
        await engine.liveIncomingDidPersist(input)
        let replayed = expectation(description: "live admission replays after subscription")
        let consumer = Task { () -> ChatTimelineLiveIncomingAdmission? in
            let stream = await engine.liveIncomingAdmissions(for: conversation)
            for await admission in stream { replayed.fulfill(); return admission }
            return nil
        }
        await fulfillment(of: [replayed], timeout: 1)
        consumer.cancel()
        let actual = await consumer.value
        XCTAssertEqual(actual, expected)
    }

    func testLiveIngressGenerationPersistsFromAuthenticationUntilDisconnect() {
        var generations = ArchiveLiveIngressGenerationState()
        XCTAssertNil(generations.current)
        let authenticated = generations.authenticated { 101 }
        XCTAssertEqual(authenticated, 101)
        XCTAssertEqual(generations.ready { 102 }, 101)
        XCTAssertEqual(generations.current, 101)
        generations.disconnected()
        XCTAssertNil(generations.current)
        XCTAssertEqual(generations.authenticated { 103 }, 103)
        XCTAssertEqual(generations.ready { 104 }, 103)
    }

    func testFutureLiveIncomingSurvivesEarlierHeldReadiness() async {
        let provider = ArchiveEngineAdmissionSpy()
        await provider.suspendReadiness()
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: ArchiveEngineTransportSpy(),
            admissionProvider: provider, retryClock: .immediate)
        let firstReady = Task.detached { await engine.connectionDidBecomeReady(generation: 95) }
        var didStart = false
        for _ in 0..<200 {
            if await provider.readinessCount >= 1 { didStart = true; break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(didStart)
        await engine.liveIncomingDidPersist(.init(conversation: conversation, primaryIDs: ["future"], connectionGeneration: 96))
        await provider.resumeReadiness()
        await firstReady.value
        await engine.connectionDidBecomeReady(generation: 96)
        let got = expectation(description: "future generation survives older ready")
        let consumer = Task { () -> ChatTimelineLiveIncomingAdmission? in
            let stream = await engine.liveIncomingAdmissions(for: conversation)
            for await admission in stream { got.fulfill(); return admission }
            return nil
        }
        await fulfillment(of: [got], timeout: 1)
        consumer.cancel()
        let actual = await consumer.value
        XCTAssertEqual(actual?.primaryIDs, ["future"])
        XCTAssertEqual(actual?.connectionGeneration, 96)
    }

    func testLiveIncomingWaitsForMatchingReadyWhenPersistenceWinsStartupRace() async {
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: ArchiveEngineTransportSpy(), retryClock: .immediate)
        await engine.liveIncomingDidPersist(.init(conversation: conversation, primaryIDs: ["startup"], connectionGeneration: 95))
        await engine.connectionDidBecomeReady(generation: 95)
        let got = expectation(description: "startup row released only after matching ready")
        let consumer = Task { () -> ChatTimelineLiveIncomingAdmission? in
            let stream = await engine.liveIncomingAdmissions(for: conversation)
            for await admission in stream { got.fulfill(); return admission }
            return nil
        }
        await fulfillment(of: [got], timeout: 1)
        consumer.cancel()
        let actual = await consumer.value
        XCTAssertEqual(actual?.primaryIDs, ["startup"])
        XCTAssertEqual(actual?.connectionGeneration, 95)
    }

    func testLiveIncomingWaitsForMatchingReadyDuringReconnectRace() async {
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: ArchiveEngineTransportSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 95)
        await engine.liveIncomingDidPersist(.init(conversation: conversation, primaryIDs: ["next"], connectionGeneration: 96))
        await engine.connectionDidBecomeReady(generation: 96)
        let got = expectation(description: "next-generation row released after matching ready")
        let consumer = Task { () -> ChatTimelineLiveIncomingAdmission? in
            let stream = await engine.liveIncomingAdmissions(for: conversation)
            for await admission in stream { got.fulfill(); return admission }
            return nil
        }
        await fulfillment(of: [got], timeout: 1)
        consumer.cancel()
        let actual = await consumer.value
        XCTAssertEqual(actual?.primaryIDs, ["next"])
        XCTAssertEqual(actual?.connectionGeneration, 96)
    }

    func testLiveIncomingReplayDoesNotCrossConnectionGeneration() async {
        let engine = AccountArchiveEngine(owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(), transport: ArchiveEngineTransportSpy(), retryClock: .immediate)
        await engine.connectionDidBecomeReady(generation: 93)
        await engine.liveIncomingDidPersist(.init(conversation: conversation, primaryIDs: ["old"], connectionGeneration: 93))
        await engine.connectionDidDisconnect()
        await engine.connectionDidBecomeReady(generation: 94)
        await engine.liveIncomingDidPersist(.init(conversation: conversation, primaryIDs: ["late-old"], connectionGeneration: 93))
        await engine.liveIncomingDidPersist(.init(conversation: conversation, primaryIDs: ["current"], connectionGeneration: 94))
        let stream = await engine.liveIncomingAdmissions(for: conversation)
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first?.primaryIDs, ["current"])
        XCTAssertEqual(first?.connectionGeneration, 94)
    }

    func testLocalOutgoingAdmissionsReplayRowsPublishedBeforeSubscription()
        async {
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: ArchiveEngineTransportSpy(),
            retryClock: .immediate
        )
        let expected = (1...3).map { index in
            ChatTimelineLocalOutgoingAdmission(
                conversation: conversation,
                primaryID: "local-\(index)"
            )
        }
        for admission in expected {
            await engine.localOutgoingDidPersist(admission)
        }

        let replayed = expectation(description: "pending local rows replayed")
        let consumer = Task { () -> [ChatTimelineLocalOutgoingAdmission] in
            let stream = await engine.localOutgoingAdmissions(
                for: conversation
            )
            var values: [ChatTimelineLocalOutgoingAdmission] = []
            for await admission in stream {
                values.append(admission)
                if values.count == expected.count {
                    replayed.fulfill()
                    return values
                }
            }
            return values
        }

        await fulfillment(of: [replayed], timeout: 1)
        consumer.cancel()
        let values = await consumer.value
        XCTAssertEqual(values, expected)
    }

    func testGroupAdmissionRetryPolicyRetriesOnlyTransientTransportFailures() {
        XCTAssertTrue(
            ArchiveAdmissionRetryPolicy.isRetryable(GroupRequestError.timeout)
        )
        XCTAssertTrue(
            ArchiveAdmissionRetryPolicy.isRetryable(GroupRequestError.disconnected)
        )
        XCTAssertTrue(
            ArchiveAdmissionRetryPolicy.isRetryable(GroupchatServiceError.notPrepared)
        )
        XCTAssertTrue(
            ArchiveAdmissionRetryPolicy.isRetryable(
                GroupchatServiceError.iq(
                    GroupIQStanzaError(
                        type: "wait",
                        condition: "service-unavailable",
                        text: nil,
                        payload: nil
                    )
                )
            )
        )
    }

    func testGroupAdmissionRetryPolicyRejectsAuthProtocolAndStorageValidationFailures() {
        [
            "forbidden",
            "not-authorized",
            "bad-request",
            "item-not-found"
        ].forEach { condition in
            XCTAssertFalse(
                ArchiveAdmissionRetryPolicy.isRetryable(
                    GroupchatServiceError.iq(
                        GroupIQStanzaError(
                            type: "cancel",
                            condition: condition,
                            text: nil,
                            payload: nil
                        )
                    )
                ),
                "\(condition) must not run seven automatic admission retries"
            )
        }
        XCTAssertFalse(
            ArchiveAdmissionRetryPolicy.isRetryable(
                GroupchatServiceError.invalidJID("not a jid")
            )
        )
        XCTAssertFalse(
            ArchiveAdmissionRetryPolicy.isRetryable(
                GroupRepositoryError.groupJIDMismatch(
                    expected: "group@example.org",
                    received: "other@example.org"
                )
            )
        )
        XCTAssertFalse(
            ArchiveAdmissionRetryPolicy.isRetryable(
                GroupRequestError.duplicateRequestID("duplicate")
            )
        )
    }

    func testOfflineOpenAlwaysPublishesFullSkeletonEvenWithCachedSnapshot() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 1))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )

        let intent = latestIntent(priority: .visibleIntegrity)
        await submit(engine, intent)

        let state = await engine.currentState(for: conversation)
        let requestCount = await transport.requestCount
        XCTAssertEqual(state, .skeleton(reason: .offline, target: .latest))
        XCTAssertEqual(requestCount, 0)
    }

    func testWindowSubmitWithoutPresentationDemandDoesNotCreateReconnectWork() async {
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 2)

        await engine.submit(latestIntent(priority: .visibleIntegrity))
        for _ in 0..<100 { await Task.yield() }

        let requestCount = await transport.requestCount
        let state = await engine.currentState(for: conversation)
        XCTAssertEqual(requestCount, 0)
        XCTAssertNil(state)
    }

    func testPreviousSessionCoverageDoesNotAdmitWithoutCurrentSessionMAMProof() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 2))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )

        await engine.connectionDidBecomeReady(generation: 3)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        guard case .authoritativeEmpty(
            target: .latest,
            freshnessToken: .sessionMAM(let generation, _)
        ) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected a current-session MAM terminal")
        }
        XCTAssertEqual(generation, 3)
        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1)
    }

    func testRepeatedReadinessForVerifiedGenerationDoesNotReprobeWindow() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )

        await engine.connectionDidBecomeReady(generation: 4)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1)
        guard case .authoritativeEmpty(
            target: .latest,
            freshnessToken: .sessionMAM(let generation, _)
        ) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected current-session MAM proof")
        }
        XCTAssertEqual(generation, 4)

        await engine.connectionDidBecomeReady(generation: 4)
        await engine.waitUntilIdleForTesting()
        let readyRequestCount = await transport.requestCount
        XCTAssertEqual(readyRequestCount, 1)
    }

    func testSubmitDuringAdmissionReadinessWaitStartsExactlyOneCurrentRequest() async {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        let admission = ArchiveEngineAdmissionSpy()
        await admission.suspendReadiness()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            admissionProvider: admission,
            retryClock: .immediate
        )
        let readiness = Task {
            await engine.connectionDidBecomeReady(generation: 43)
        }
        let readinessStarted = await waitForReadiness(
            1,
            admission: admission
        )
        XCTAssertTrue(readinessStarted)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let requestsWhileRebinding = await transport.requestCount
        XCTAssertEqual(requestsWhileRebinding, 0)

        await admission.resumeReadiness()
        await readiness.value
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        XCTAssertEqual(
            requestCount,
            1,
            "A submit racing transport rebind must queue, not start and then restart"
        )
    }

    func testStaleDisconnectCannotClearNewerReadyWhileAdmissionRebindSuspends() async {
        let transport = ArchiveEngineTransportSpy()
        let admission = ArchiveEngineAdmissionSpy()
        await admission.suspendReadiness()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            admissionProvider: admission,
            retryClock: .immediate
        )
        let readiness = Task {
            await engine.connectionDidBecomeReady(
                generation: 45,
                transitionSequence: 2
            )
        }
        let readinessStarted = await waitForReadiness(
            1,
            admission: admission
        )
        XCTAssertTrue(readinessStarted)

        await engine.connectionDidDisconnect(transitionSequence: 1)
        let disconnectCount = await admission.disconnectCount
        XCTAssertEqual(
            disconnectCount,
            0,
            "An older bridge task must be rejected before it reaches admission"
        )

        await admission.resumeReadiness()
        await readiness.value
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1)
        guard case .authoritativeEmpty(
            target: .latest,
            freshnessToken: .sessionMAM(let generation, _)
        ) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected the newer ready transition to remain active")
        }
        XCTAssertEqual(generation, 45)
    }

    func testRepeatedReadinessForSameGenerationKeepsActiveLatestAndAcceptsItsReceipt() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )

        await engine.connectionDidBecomeReady(generation: 44)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let didStartRequest = await waitForRequests(1, transport: transport)
        XCTAssertTrue(
            didStartRequest,
            "The session-only latest request must become active"
        )

        await engine.connectionDidBecomeReady(generation: 44)
        for _ in 0..<100 { await Task.yield() }
        let requestCountAfterRepeatedReadiness = await transport.requestCount
        XCTAssertEqual(requestCountAfterRepeatedReadiness, 1)
        let stateAfterRepeatedReadiness = await engine.currentState(for: conversation)
        XCTAssertEqual(
            stateAfterRepeatedReadiness,
            .skeleton(reason: .boundaryGap, target: .latest),
            "Repeated readiness must not invalidate the active semantic-identical window"
        )

        await transport.resumeRequests(
            with: ArchiveTransportReceipt(
                queryID: "placeholder",
                connectionGeneration: 44,
                resultArchiveIDs: ["100"],
                messagePrimaryIDs: ["p100"],
                first: "100",
                last: "100",
                complete: true,
                cheapPageCount: 1,
                deliveredResultCount: 1,
                persistedResultCount: 1,
                intentionallyConsumedResultCount: 0,
                failedPersistenceCount: 0,
                finalReceived: true
            )
        )
        await engine.waitUntilIdleForTesting()

        guard case .verified(let snapshot) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Expected the original session request to reach verified terminal")
        }
        guard case .sessionMAM(let generation, _) = snapshot.freshnessToken else {
            return XCTFail("The active request must retain its session proof")
        }
        XCTAssertEqual(generation, 44)
        let terminalRequestCount = await transport.requestCount
        XCTAssertEqual(terminalRequestCount, 1)
        let committedTokens = await repository.committedFreshnessTokens
        XCTAssertEqual(committedTokens.count, 1)
        guard case .sessionMAM(let committedGeneration, _) = committedTokens[0] else {
            return XCTFail("Persistence commit must retain the original session proof")
        }
        XCTAssertEqual(committedGeneration, 44)
    }

    func testDuplicateSemanticIntentsJoinOneTransportAndPromotePriority() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 5)

        await submit(engine, latestIntent(priority: .nearEdgePrefetch))
        let didStartPrefetch = await waitForRequests(1, transport: transport)
        XCTAssertTrue(
            didStartPrefetch,
            "The prefetch must already own the transport before the visible intent joins it"
        )
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let didPromoteActiveRequest = await waitForPromotions(
            1,
            transport: transport
        )
        XCTAssertTrue(
            didPromoteActiveRequest,
            "The semantic-identical visible intent must promote the active request"
        )
        await transport.resumeRequests(with: .emptyLatest(generation: 5))
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        let promotedPriorities = await transport.promotedPriorities
        let promotedGenerations = await transport.promotedConnectionGenerations
        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(promotedPriorities, [.visibleIntegrity])
        XCTAssertEqual(promotedGenerations, [5])
        guard case .authoritativeEmpty = await engine.currentState(for: conversation) else {
            return XCTFail("Expected authoritative empty terminal")
        }
    }

    func testDelayedAutomaticRetryDoesNotReplaceNewerSemanticExecution() async throws {
        let transport = RetryOwnershipArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 51)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let failurePublished = await waitForRetryableLatest(engine)
        XCTAssertTrue(failurePublished)
        let failedState = await engine.currentState(for: conversation)
        guard case .retryableFailure(_, target: .latest) =
                failedState else {
            let firstRequestCount = await transport.requestCount
            return XCTFail(
                "Expected the first execution to terminate without retrying its invalid response; state=\(String(describing: failedState)) requests=\(firstRequestCount)"
            )
        }

        let replacement = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: try XCTUnwrap(ArchiveCursor(rawValue: "replacement-boundary"))),
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: .visibleIntegrity
        )
        await engine.submit(replacement)
        let replacementStarted = await transport.waitForRequestCount(2)
        XCTAssertTrue(replacementStarted)

        await engine.retry(conversation: conversation)
        for _ in 0..<100 { await Task.yield() }

        let requestCountAfterDelayedRetry = await transport.requestCount
        XCTAssertEqual(
            requestCountAfterDelayedRetry,
            2,
            "A delayed callback owned by the failed execution must not cancel and duplicate its newer replacement"
        )

        await transport.resumeAll(generation: 51)
        await engine.waitUntilIdleForTesting()
        guard case .verified(let snapshot) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected the newer execution to keep ownership through its terminal receipt")
        }
        XCTAssertEqual(snapshot.target, replacement.locator)
        XCTAssertEqual(snapshot.messagePrimaryIDs, ["retry-ownership-replacement"])
    }

    func testLowerPrioritySemanticRequestAfterCompletionStartsNewOwnedExecution() async {
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 52)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        let completedRequestCount = await transport.requestCount
        XCTAssertEqual(completedRequestCount, 1)

        await engine.submit(latestIntent(priority: .nearEdgePrefetch))
        await engine.waitUntilIdleForTesting()

        let repeatedRequestCount = await transport.requestCount
        XCTAssertEqual(
            repeatedRequestCount,
            2,
            "Once the previous execution is terminal, a lower-priority semantic request must be accepted instead of being silently dropped"
        )
    }

    func testDelayedAutomaticRetryFromPreviousConnectionGenerationIsIgnored() async {
        let transport = RetryOwnershipArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 61)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let failurePublished = await waitForRetryableLatest(engine)
        XCTAssertTrue(failurePublished)

        await engine.connectionDidDisconnect()
        await engine.connectionDidBecomeReady(generation: 62)
        let reconnectRequestStarted = await transport.waitForRequestCount(2)
        XCTAssertTrue(reconnectRequestStarted)

        await engine.retry(conversation: conversation)
        for _ in 0..<100 { await Task.yield() }

        let requestCountAfterStaleRetry = await transport.requestCount
        XCTAssertEqual(
            requestCountAfterStaleRetry,
            2,
            "A retry ticket from an older stream generation must not replace reconnect work"
        )

        await transport.resumeAll(generation: 62)
        await engine.waitUntilIdleForTesting()
    }

    func testReplacementTargetSuppressesLatePreviousPresentationButKeepsItsCoverageCommit() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 72)
        let boundary = try XCTUnwrap(ArchiveCursor(rawValue: "100"))
        let oldIntent = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: boundary),
            contextBefore: 100,
            contextAfter: 0,
            priority: .target
        )
        await submit(engine, oldIntent)
        let oldRequestStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(oldRequestStarted)

        let replacement = latestIntent(priority: .target)
        await submit(engine, replacement)
        let replacementRequestStarted = await transport.waitForRequestCount(2)
        XCTAssertTrue(replacementRequestStarted)

        await transport.resume(
            locator: .latest,
            archiveIDs: [],
            primaryIDs: [],
            complete: true
        )
        let replacementFinished = await waitForAuthoritativeLatest(engine)
        XCTAssertTrue(replacementFinished)
        guard case .authoritativeEmpty(target: .latest, _) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Expected replacement latest target to win presentation")
        }

        await transport.resume(
            locator: .older(before: boundary),
            archiveIDs: ["50"],
            primaryIDs: ["p50"],
            complete: true
        )
        await engine.waitUntilIdleForTesting()

        guard case .authoritativeEmpty(target: .latest, _) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Late previous descriptor must not overwrite current target")
        }
        let committedTokens = await repository.committedFreshnessTokens
        XCTAssertEqual(
            committedTokens.count,
            2,
            "Already-sent superseded work must still persist and commit coverage"
        )
    }

    func testReplacementDuringAnchorContextCommitsReturnedPageWithoutStartingNextOldLeg() async throws {
        let repository = SupersededAnchorArchiveRepositorySpy()
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 73)
        let targetCursor = try XCTUnwrap(ArchiveCursor(rawValue: "500"))
        let target = ArchiveWindowIntent(
            conversation: conversation,
            locator: .archiveID(targetCursor),
            contextBefore: 30,
            contextAfter: 30,
            priority: .target
        )
        await submit(engine, target)
        let exactStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(exactStarted)
        await transport.resume(
            locator: target.locator,
            archiveIDs: ["500"],
            primaryIDs: ["p500"],
            complete: true
        )
        let olderStarted = await transport.waitForRequestCount(2)
        XCTAssertTrue(olderStarted)

        await submit(engine, latestIntent(priority: .target))
        let replacementStarted = await transport.waitForRequestCount(3)
        XCTAssertTrue(replacementStarted)
        let older = ArchiveWindowLocator.older(before: targetCursor)
        await transport.resume(
            locator: older,
            archiveIDs: ["470", "499"],
            primaryIDs: ["p470", "p499"],
            complete: true
        )
        await transport.resume(
            locator: .latest,
            archiveIDs: [],
            primaryIDs: [],
            complete: true
        )
        await engine.waitUntilIdleForTesting()

        let committedLocators = await repository.committedLocators
        XCTAssertTrue(committedLocators.contains(target.locator))
        XCTAssertTrue(
            committedLocators.contains(older),
            "The already-returned context page must retain its local coverage value"
        )
        let requestedLocators = await transport.requestedLocators
        XCTAssertFalse(
            requestedLocators.contains(.newer(after: targetCursor)),
            "A superseded target must not start another context MAM"
        )
        let replacementWon = await waitForAuthoritativeLatest(engine)
        XCTAssertTrue(replacementWon)
    }

    func testTargetReplacementSuppressesSuspendedLiveEdgePublication() async throws {
        let initial = makeSnapshot(sessionGeneration: 74)
        let liveSegment = try XCTUnwrap(ArchiveCoverageSegment(
            oldest: initial.verifiedSegment.oldest,
            newest: XCTUnwrap(ArchiveCursor(rawValue: "21")),
            reachesArchiveStart: initial.verifiedSegment.reachesArchiveStart,
            reachesLiveEdge: true,
            fingerprint: initial.verifiedSegment.fingerprint,
            isVerified: true,
            orderedArchiveIDs: initial.verifiedSegment.orderedArchiveIDs + [XCTUnwrap(ArchiveCursor(rawValue: "21"))]
        ))
        let live = ArchiveWindowSnapshot(
            messagePrimaryIDs: initial.messagePrimaryIDs + ["p21"],
            target: .latest,
            verifiedSegment: liveSegment,
            coverageGeneration: initial.coverageGeneration + 1,
            freshnessToken: initial.freshnessToken
        )
        let repository = SuspendingLiveEdgeArchiveRepositorySpy(
            admission: initial,
            liveSnapshot: live
        )
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 74)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        await repository.suspendLiveEdge()

        let liveTask = Task {
            await engine.liveMessageDidPersist(
                conversation: conversation,
                primaryID: "p21"
            )
        }
        let liveEdgeStarted = await repository.waitForLiveEdgeRequest()
        XCTAssertTrue(liveEdgeStarted)
        let replacementCursor = try XCTUnwrap(ArchiveCursor(rawValue: "900"))
        let replacement = ArchiveWindowIntent(
            conversation: conversation,
            locator: .archiveID(replacementCursor),
            contextBefore: 30,
            contextAfter: 30,
            priority: .target
        )
        await submit(engine, replacement)
        let replacementStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(replacementStarted)

        await repository.resumeLiveEdge()
        await liveTask.value
        let staleAdmission = await engine.currentLiveEdgeAdmission(
            for: conversation
        )
        XCTAssertNil(
            staleAdmission,
            "A suspended projection must lose ownership when its target is replaced"
        )
        let state = await engine.currentState(for: conversation)
        guard case .skeleton(_, let presentedTarget) = state else {
            return XCTFail("Expected the replacement target to retain presentation ownership")
        }
        XCTAssertEqual(presentedTarget, replacement.locator)

        await engine.connectionDidDisconnect()
        await transport.resume(
            locator: replacement.locator,
            archiveIDs: [],
            primaryIDs: [],
            complete: true
        )
    }

    func testLivePersistAfterOlderPagingExtendsStableLatestWindow() async throws {
        let initial = makeSnapshot(sessionGeneration: 75)
        let liveSegment = try XCTUnwrap(ArchiveCoverageSegment(
            oldest: initial.verifiedSegment.oldest,
            newest: XCTUnwrap(ArchiveCursor(rawValue: "21")),
            reachesArchiveStart: initial.verifiedSegment.reachesArchiveStart,
            reachesLiveEdge: true,
            fingerprint: initial.verifiedSegment.fingerprint,
            isVerified: true,
            orderedArchiveIDs: initial.verifiedSegment.orderedArchiveIDs + [XCTUnwrap(ArchiveCursor(rawValue: "21"))]
        ))
        let live = ArchiveWindowSnapshot(
            messagePrimaryIDs: initial.messagePrimaryIDs + ["p21"],
            target: .latest,
            verifiedSegment: liveSegment,
            coverageGeneration: initial.coverageGeneration + 1,
            freshnessToken: initial.freshnessToken
        )
        let repository = SuspendingLiveEdgeArchiveRepositorySpy(
            admission: initial,
            liveSnapshot: live
        )
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 75)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let older = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: initial.verifiedSegment.oldest),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )
        await submit(engine, older)
        let olderStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(olderStarted)

        await engine.liveMessageDidPersist(
            conversation: conversation,
            primaryID: "p21"
        )

        let liveEdgeLocators = await repository.liveEdgeIntentLocators
        XCTAssertEqual(
            liveEdgeLocators,
            [.latest],
            "Directional paging must not narrow live-edge materialization"
        )
        let liveEdgeContextBefore = await repository.liveEdgeContextBefore
        XCTAssertEqual(
            liveEdgeContextBefore,
            [1],
            "A receipt proves one live primary; it must not rematerialize an 80-row latest window"
        )
        let currentAdmission = await engine.currentLiveEdgeAdmission(
            for: conversation
        )
        let admission = try XCTUnwrap(currentAdmission)
        XCTAssertEqual(admission.primaryID, "p21")
        XCTAssertEqual(admission.latestWindow.target, .latest)
        XCTAssertEqual(admission.presentationIntent, older.semanticDescriptor)
        XCTAssertTrue(admission.latestWindow.messagePrimaryIDs.contains("p21"))
        guard case .verified(let ordinaryState) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Live-edge admission must preserve ordinary target state")
        }
        XCTAssertEqual(ordinaryState.target, initial.target)
        XCTAssertEqual(ordinaryState.messagePrimaryIDs, initial.messagePrimaryIDs)
        XCTAssertEqual(
            ordinaryState.coverageGeneration,
            initial.coverageGeneration
        )

        await engine.connectionDidDisconnect()
        await transport.resume(
            locator: older.locator,
            archiveIDs: ["1", "9"],
            primaryIDs: ["p1", "p9"],
            complete: true
        )
    }

    func testDisconnectKeepsOfflineSkeletonWhenLateSessionReceiptArrives() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 8)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let didStartRequest = await waitForRequests(1, transport: transport)
        XCTAssertTrue(didStartRequest)

        await engine.connectionDidDisconnect()
        let disconnectedState = await engine.currentState(for: conversation)
        XCTAssertEqual(
            disconnectedState,
            .skeleton(reason: .offline, target: .latest)
        )

        await transport.resumeRequests(with: .emptyLatest(generation: 8))
        for _ in 0..<100 { await Task.yield() }
        let lateState = await engine.currentState(for: conversation)
        XCTAssertEqual(
            lateState,
            .skeleton(reason: .offline, target: .latest)
        )
    }

    func testDisconnectImmediatelyReplacesVerifiedContentWithSkeletonAndReconnectResumesIntent() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 10))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 10)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        guard case .verified = await engine.currentState(for: conversation) else {
            return XCTFail("Expected verified before disconnect")
        }

        await engine.connectionDidDisconnect()
        let offlineState = await engine.currentState(for: conversation)
        XCTAssertEqual(offlineState, .skeleton(reason: .offline, target: .latest))

        await repository.setSnapshot(nil)
        await transport.setImmediateReceipt(.emptyLatest(generation: 11))
        await engine.connectionDidBecomeReady(generation: 11)
        await engine.waitUntilIdleForTesting()
        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1)
    }

    func testReconnectReplaysStableLatestInsteadOfLastDirectionalIntent() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 76)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        let initialStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(initialStarted)
        await transport.resume(
            locator: .latest,
            archiveIDs: ["10", "20"],
            primaryIDs: ["p10", "p20"],
            complete: true
        )
        await engine.waitUntilIdleForTesting()

        let boundary = try XCTUnwrap(ArchiveCursor(rawValue: "10"))
        let older = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: boundary),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )
        await submit(engine, older)
        let olderStarted = await transport.waitForRequestCount(2)
        XCTAssertTrue(olderStarted)

        await engine.connectionDidDisconnect()
        await engine.connectionDidBecomeReady(generation: 77)
        let replacementStarted = await transport.waitForRequestCount(3)
        XCTAssertTrue(replacementStarted)
        let requestedLocators = await transport.requestedLocators
        XCTAssertEqual(
            requestedLocators,
            [.latest, older.locator, .latest],
            "A fresh session must replace, not replay, a directional boundary"
        )

        await transport.resume(
            locator: older.locator,
            archiveIDs: ["1", "9"],
            primaryIDs: ["p1", "p9"],
            complete: true
        )
        await transport.resume(
            locator: .latest,
            archiveIDs: [],
            primaryIDs: [],
            complete: true
        )
        await engine.waitUntilIdleForTesting()
        guard case .authoritativeEmpty(
            target: .latest,
            freshnessToken: .sessionMAM(let generation, _)
        ) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected a fresh latest replacement after reconnect")
        }
        XCTAssertEqual(generation, 77)
    }

    func testReconnectWithoutStableTargetFailsClosedToLatest() async throws {
        let transport = ReplacementArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 78)
        let boundary = try XCTUnwrap(ArchiveCursor(rawValue: "50"))
        let older = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: boundary),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )
        await submit(engine, older)
        let olderStarted = await transport.waitForRequestCount(1)
        XCTAssertTrue(olderStarted)

        await engine.connectionDidDisconnect()
        let offlineState = await engine.currentState(for: conversation)
        XCTAssertEqual(
            offlineState,
            .skeleton(reason: .offline, target: .latest)
        )
        await engine.connectionDidBecomeReady(generation: 79)
        let replacementStarted = await transport.waitForRequestCount(2)
        XCTAssertTrue(replacementStarted)
        let requestedLocators = await transport.requestedLocators
        XCTAssertEqual(requestedLocators, [older.locator, .latest])

        await transport.resume(
            locator: older.locator,
            archiveIDs: ["1", "49"],
            primaryIDs: ["p1", "p49"],
            complete: true
        )
        await transport.resume(
            locator: .latest,
            archiveIDs: [],
            primaryIDs: [],
            complete: true
        )
        await engine.waitUntilIdleForTesting()
    }

    func testDetachedPresentationFinishesInFlightCommitButDoesNotRestartOnReconnect() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        let demandID = UUID()
        await engine.attachPresentationDemand(
            for: conversation,
            demandID: demandID
        )
        await engine.connectionDidBecomeReady(generation: 90)
        await engine.submit(latestIntent(priority: .visibleIntegrity))
        let requestStarted = await waitForRequests(1, transport: transport)
        XCTAssertTrue(requestStarted)

        await engine.detachPresentationDemand(
            for: conversation,
            demandID: demandID
        )
        await transport.resumeRequests(with: .emptyLatest(generation: 90))
        await engine.waitUntilIdleForTesting()

        let detachedState = await engine.currentState(for: conversation)
        XCTAssertNil(detachedState)
        let committedTokens = await repository.committedFreshnessTokens
        XCTAssertEqual(committedTokens.count, 1)

        await engine.connectionDidDisconnect()
        await engine.connectionDidBecomeReady(generation: 91)
        for _ in 0..<100 { await Task.yield() }
        let requestCount = await transport.requestCount
        XCTAssertEqual(
            requestCount,
            1,
            "A closed controller must not leave reconnect archive demand behind"
        )
    }

    func testTransientFailureUsesSevenActorBackoffRetriesBeforePresentationAutomaticRecovery() async throws {
        var traceLines: [String] = []
        ChatArchiveDebugTrace.configureForTesting(
            enabled: true,
            sampleEvery: 100,
            sink: { traceLines.append($0) }
        )
        defer { ChatArchiveDebugTrace.resetTestingConfiguration() }
        let transport = FailingArchiveEngineTransport(error: .timeout)
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 11)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 8)
        guard case .retryableFailure(let failure, target: .latest) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Expected retryable failure after bounded retries")
        }
        XCTAssertEqual(failure.retryCount, 8)
        XCTAssertTrue(failure.canRetry)
        XCTAssertEqual(
            failure.recoveryAction,
            .retry,
            "The exhausted transient budget is eligible for delayed recovery"
        )
        let retryDiagnostics = traceLines.filter {
            $0.contains("event=archiveEngineRequestRejected")
        }
        XCTAssertEqual(retryDiagnostics.count, 8)
        XCTAssertTrue(retryDiagnostics[0].contains("errorDomainCode=3"))
        XCTAssertTrue(retryDiagnostics[0].contains("errorReasonCode=2"))
        XCTAssertTrue(retryDiagnostics[0].contains("failureCount=1"))
        XCTAssertTrue(retryDiagnostics[0].contains("willRetry=true"))
        XCTAssertTrue(retryDiagnostics[7].contains("failureCount=8"))
        XCTAssertTrue(retryDiagnostics[7].contains("willRetry=false"))
        XCTAssertTrue(retryDiagnostics[7].contains("jid=juliet@example.org"))
    }

    func testProtocolFailurePublishesAutomaticRecoveryStateWithoutActorRetryLoop() async throws {
        let transport = FailingArchiveEngineTransport(error: .protocolViolation)
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 12)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let requestCount = await transport.requestCount
        XCTAssertEqual(requestCount, 1)
        guard case .retryableFailure(let failure, target: .latest) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Expected terminal protocol failure")
        }
        XCTAssertEqual(failure.retryCount, 1)
        XCTAssertFalse(failure.canRetry)
        XCTAssertEqual(
            failure.recoveryAction,
            .retry,
            "Protocol failures remain terminal for unchanged semantic work"
        )
    }

    func testAuthenticationFailureOffersAccountRecoveryWithoutAutomaticRetry() async throws {
        let transport = FailingArchiveEngineTransport(error: .authentication)
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 13)

        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        let promotedRequestCount = await transport.requestCount
        XCTAssertEqual(promotedRequestCount, 1)
        guard case .retryableFailure(let failure, target: .latest) =
                await engine.currentState(for: conversation) else {
            return XCTFail("Expected terminal authentication failure")
        }
        XCTAssertFalse(failure.canRetry)
        XCTAssertEqual(failure.recoveryAction, .recoverAccount)
    }

    func testNearEdgePrefetchKeepsCurrentlyVerifiedWindowVisibleWhileRequestRuns() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 12))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 12)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        guard case .verified(let current) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected verified initial window")
        }
        await repository.setSnapshot(nil)
        await transport.suspendRequests()

        let prefetch = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: current.verifiedSegment.oldest),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .nearEdgePrefetch
        )
        await submit(engine, prefetch)

        let stateWhilePrefetchRuns = await engine.currentState(for: conversation)
        XCTAssertEqual(stateWhilePrefetchRuns, .verified(current))
    }

    func testInteractiveBoundaryLoadKeepsVerifiedWindowAndPublishesActivityUntilDisconnect() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 14))
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 14)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        guard case .verified(let current) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected verified initial window")
        }
        await repository.setSnapshot(nil)
        await transport.suspendRequests()

        let boundaryIntent = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: current.verifiedSegment.oldest),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )
        var terminals = await engine.boundaryTerminals(
            for: conversation
        ).makeAsyncIterator()
        await submit(engine, boundaryIntent)

        let stateWhileBoundaryLoads = await engine.currentState(for: conversation)
        let activityWhileBoundaryLoads = await engine.currentActivity(for: conversation)
        XCTAssertEqual(stateWhileBoundaryLoads, .verified(current))
        XCTAssertEqual(
            activityWhileBoundaryLoads,
            ArchiveWindowActivity(activeBoundaryRequestCount: 1)
        )

        await engine.connectionDidDisconnect()

        let disconnectedActivity = await engine.currentActivity(for: conversation)
        let disconnectedState = await engine.currentState(for: conversation)
        XCTAssertEqual(disconnectedActivity, .idle)
        XCTAssertEqual(
            disconnectedState,
            .skeleton(reason: .offline, target: .latest)
        )
        let receivedTerminal = await terminals.next()
        let terminal = try XCTUnwrap(receivedTerminal)
        XCTAssertEqual(terminal.requestID, boundaryIntent.id)
        XCTAssertEqual(terminal.descriptor, boundaryIntent.semanticDescriptor)
        XCTAssertEqual(terminal.result, .cancelled)
    }

    func testBoundarySubmitDoesNotEmitTransientIdleBeforeLoadingActivity() async throws {
        let transport = ArchiveEngineTransportSpy()
        await transport.suspendRequests()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            retryClock: .immediate
        )
        var activities = await engine.activities(for: conversation).makeAsyncIterator()
        let initialActivity = await activities.next()
        XCTAssertEqual(initialActivity, .idle)
        await engine.connectionDidBecomeReady(generation: 18)
        let boundary = try XCTUnwrap(ArchiveCursor(rawValue: "100"))

        await submit(engine,
            ArchiveWindowIntent(
                conversation: conversation,
                locator: .older(before: boundary),
                contextBefore: ArchivePageSizing.history,
                contextAfter: ArchivePageSizing.initial,
                priority: .visibleIntegrity
            )
        )

        let loadingActivity = await activities.next()
        XCTAssertEqual(
            loadingActivity,
            ArchiveWindowActivity(activeBoundaryRequestCount: 1),
            "The UI must not observe a false terminal idle between paging intent and transport ownership"
        )
        await engine.connectionDidDisconnect()
    }

    func testBoundaryIntentPublishesOnlyItsMaterializedWindow() async throws {
        let previous = try makeBoundarySnapshot(
            ids: ["p200", "p250", "p300"],
            target: .latest,
            oldest: "200",
            newest: "300",
            generation: 1,
            freshnessGeneration: 1
        )
        let incoming = try makeBoundarySnapshot(
            ids: ["p100", "p150", "p200", "p250"],
            target: .older(before: XCTUnwrap(ArchiveCursor(rawValue: "200"))),
            oldest: "100",
            newest: "300",
            generation: 2,
            freshnessGeneration: 1
        )

        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(previous)
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: ArchiveEngineTransportSpy(),
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 1)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()

        await repository.setSnapshot(incoming)
        let boundaryIntent = ArchiveWindowIntent(
            conversation: conversation,
            locator: incoming.target,
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )
        var terminals = await engine.boundaryTerminals(
            for: conversation
        ).makeAsyncIterator()
        await submit(engine, boundaryIntent)
        await engine.waitUntilIdleForTesting()

        let receivedTerminal = await terminals.next()
        let terminal = try XCTUnwrap(receivedTerminal)
        let currentState = await engine.currentState(for: conversation)
        XCTAssertEqual(terminal.requestID, boundaryIntent.id)
        XCTAssertEqual(terminal.descriptor, boundaryIntent.semanticDescriptor)
        XCTAssertEqual(terminal.result, .succeeded)
        XCTAssertEqual(
            currentState,
            .verified(incoming),
            "The success terminal is published only after the verified proof state is authoritative"
        )
    }

    func testTerminalBoundaryFailureClearsActivityWithoutDiscardingVerifiedWindow() async throws {
        let repository = ArchiveEngineRepositorySpy()
        await repository.setSnapshot(makeSnapshot(sessionGeneration: 15))
        let initialTransport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: initialTransport,
            retryClock: .immediate
        )
        await engine.connectionDidBecomeReady(generation: 15)
        await submit(engine, latestIntent(priority: .visibleIntegrity))
        await engine.waitUntilIdleForTesting()
        guard case .verified(let current) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected verified initial window")
        }

        // A separate engine keeps the failure transport immutable while
        // reusing the repository's already verified admission proof.
        let failureRepository = ArchiveEngineRepositorySpy()
        await failureRepository.setSnapshot(current)
        let failingTransport = FailingArchiveEngineTransport(error: .timeout)
        let failureEngine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: failureRepository,
            transport: failingTransport,
            retryClock: .immediate
        )
        await failureEngine.connectionDidBecomeReady(generation: 15)
        await submit(failureEngine, latestIntent(priority: .visibleIntegrity))
        await failureEngine.waitUntilIdleForTesting()
        guard case .verified(let admitted) = await failureEngine.currentState(for: conversation) else {
            return XCTFail("Expected verified admission")
        }
        await failureRepository.setSnapshot(nil)

        let boundaryIntent = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: admitted.verifiedSegment.oldest),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )
        var terminals = await failureEngine.boundaryTerminals(
            for: conversation
        ).makeAsyncIterator()
        await failureEngine.submit(boundaryIntent)
        await failureEngine.waitUntilIdleForTesting()

        let receivedTerminal = await terminals.next()
        let terminal = try XCTUnwrap(receivedTerminal)
        let terminalState = await failureEngine.currentState(for: conversation)
        let terminalActivity = await failureEngine.currentActivity(for: conversation)
        let terminalRequestCount = await failingTransport.requestCount
        XCTAssertEqual(terminal.requestID, boundaryIntent.id)
        XCTAssertEqual(terminal.descriptor, boundaryIntent.semanticDescriptor)
        guard case .failed(let failure) = terminal.result else {
            return XCTFail("Expected a typed boundary failure terminal")
        }
        XCTAssertEqual(failure.retryCount, 8)
        XCTAssertTrue(failure.canRetry)
        XCTAssertEqual(terminalState, .verified(admitted))
        XCTAssertEqual(terminalActivity, .idle)
        XCTAssertEqual(terminalRequestCount, 8)
    }

    func testOpeningExpansionReusesLocalContextAndRejectsLateRequests() async throws {
        let repository = ArchiveEngineRepositorySpy()
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, admissionProvider: ArchiveEngineAdmissionSpy(), retryClock: .immediate)
        let intent = latestIntent(priority: .visibleIntegrity)
        let token = ArchiveFreshnessToken.sessionMAM(connectionGeneration: 73, queryID: "test")
        let segment = try XCTUnwrap(ArchiveCoverageSegment(orderedArchiveIDs: ["z", "a"].compactMap(ArchiveCursor.init(rawValue:)),
            reachesArchiveStart: false, reachesLiveEdge: true, fingerprint: token.fingerprint, isVerified: true))
        let initial = ArchiveWindowSnapshot(messagePrimaryIDs: ["last"], target: .latest,
            verifiedSegment: segment, coverageGeneration: 1, freshnessToken: token)
        await repository.setSnapshot(initial)
        await engine.connectionDidBecomeReady(generation: 73)
        await submit(engine, intent)
        await engine.waitUntilIdleForTesting()
        guard case .verified(let snapshot) = await engine.currentState(for: conversation) else {
            return XCTFail("Missing initial view")
        }
        let request = ArchiveOpeningExpansion(snapshot: snapshot, window: intent, older: true)
        await repository.setSnapshot(.init(messagePrimaryIDs: ["older", "last"], target: .latest,
            verifiedSegment: segment, coverageGeneration: 1, freshnessToken: token))
        await engine.expandOpening(request)
        await engine.waitUntilIdleForTesting()
        await engine.expandOpening(request)
        guard case .verified(let expanded) = await engine.currentState(for: conversation) else {
            return XCTFail("Expansion lost the original opening")
        }
        XCTAssertEqual(expanded.messagePrimaryIDs, ["older", "last"])
        let count = await transport.requestCount
        XCTAssertEqual(count, 0)
    }

    func testGapLargerThanOnePageAdvancesCursorUntilContinuousProofCompletes() async throws {
        let finished = expectation(description: "gap execution reaches its terminal before state assertions")
        let repository = PagingGapArchiveRepositorySpy()
        let transport = PagingGapArchiveTransportSpy()
        let engine = AccountArchiveEngine(
            owner: conversation.owner,
            repository: repository,
            transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(),
            retryClock: .immediate,
            diagnosticSink: { event in
                if event.branch == .finished { finished.fulfill() }
            }
        )
        let older = ArchiveCursor(rawValue: "100")!
        let newer = ArchiveCursor(rawValue: "300")!
        let intent = ArchiveWindowIntent(
            conversation: conversation,
            locator: .gap(olderBoundary: older, newerBoundary: newer),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.history,
            priority: .visibleIntegrity
        )

        await engine.connectionDidBecomeReady(generation: 13)
        await submit(engine, intent)
        await fulfillment(of: [finished], timeout: 2)

        let locators = await transport.requestLocators
        XCTAssertEqual(
            locators,
            [
                .gap(olderBoundary: older, newerBoundary: newer),
                .gap(
                    olderBoundary: older,
                    newerBoundary: ArchiveCursor(rawValue: "201")!
                ),
            ]
        )
        guard case .verified(let snapshot) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected a verified continuous window")
        }
        XCTAssertEqual(snapshot.target, intent.locator)
        XCTAssertEqual(snapshot.verifiedSegment.oldest, older)
        XCTAssertEqual(snapshot.verifiedSegment.newest, newer)
    }

    func testGapContinuationMustBelongToExactPageUIDLedger() async throws {
        let composed = "uid-\u{00e9}"
        let decomposed = try XCTUnwrap(ArchiveCursor(rawValue: "uid-e\u{0301}"))
        let repository = PagingGapArchiveRepositorySpy(continuationOverride: decomposed)
        let transport = PagingGapArchiveTransportSpy(firstPageArchiveIDs: [composed, "tail"])
        let engine = AccountArchiveEngine(owner: conversation.owner, repository: repository,
            transport: transport, retryClock: .immediate)
        let intent = ArchiveWindowIntent(conversation: conversation,
            locator: .gap(olderBoundary: try XCTUnwrap(ArchiveCursor(rawValue: "100")),
                          newerBoundary: try XCTUnwrap(ArchiveCursor(rawValue: "300"))),
            contextBefore: ArchivePageSizing.history, contextAfter: ArchivePageSizing.history,
            priority: .visibleIntegrity)
        await engine.connectionDidBecomeReady(generation: 14)
        await submit(engine, intent)
        await engine.waitUntilIdleForTesting()

        let locators = await transport.requestLocators
        XCTAssertEqual(locators.count, 1,
            "A canonically equivalent UID absent from the delivered ledger cannot become a request boundary")
        guard case .retryableFailure(let failure, _) = await engine.currentState(for: conversation) else {
            return XCTFail("Expected invalid continuation to terminate without publishing coverage")
        }
        XCTAssertFalse(failure.canRetry)
    }

    func testHardCutBootstrapUsesEngineForEveryTimelineConversationType() async throws {
        let supportedTypes: [ClientSynchronizationManager.ConversationType] = [
            .regular,
            .group,
            .channel,
            .omemo,
            .omemo1,
            .axolotl,
            .saved,
        ]

        for (offset, conversationType) in supportedTypes.enumerated() {
            let key = ArchiveConversationKey(
                owner: conversation.owner,
                jid: "timeline-\(offset)@example.org",
                conversationType: conversationType
            )
            let transport = ArchiveEngineTransportSpy()
            let engine = AccountArchiveEngine(
                owner: key.owner,
                repository: ArchiveEngineRepositorySpy(),
                transport: transport,
                retryClock: .immediate
            )
            await engine.connectionDidBecomeReady(generation: UInt64(20 + offset))
        await submit(engine,
                ArchiveWindowIntent(
                    conversation: key,
                    locator: .latest,
                    contextBefore: ArchivePageSizing.initial,
                    contextAfter: 0,
                    priority: .visibleIntegrity
                )
            )
            await engine.waitUntilIdleForTesting()

            let requestedTypes = await transport.requestedConversationTypes
            XCTAssertEqual(requestedTypes, [conversationType])
            guard case .authoritativeEmpty = await engine.currentState(for: key) else {
                return XCTFail("Expected engine-owned terminal for \(conversationType.rawValue)")
            }
        }
    }

    func testGroupAdmissionCompletesBeforeArchiveTransportStarts() async throws {
        let groupConversation = ArchiveConversationKey(
            owner: conversation.owner,
            jid: "stage@groups.example.org",
            conversationType: .group
        )
        let admission = ArchiveEngineAdmissionSpy()
        await admission.suspendAdmission()
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: groupConversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            admissionProvider: admission,
            retryClock: .immediate
        )

        await engine.connectionDidBecomeReady(generation: 71)
        await submit(engine,
            ArchiveWindowIntent(
                conversation: groupConversation,
                locator: .latest,
                contextBefore: ArchivePageSizing.initial,
                contextAfter: 0,
                priority: .visibleIntegrity
            )
        )

        let admissionStarted = await waitForAdmissions(1, admission: admission)
        XCTAssertTrue(admissionStarted)
        let requestCountBeforeAdmission = await transport.requestCount
        XCTAssertEqual(
            requestCountBeforeAdmission,
            0,
            "Group/member admission must complete before the first MAM stanza is sent"
        )

        await admission.resumeAdmission()
        await engine.waitUntilIdleForTesting()

        let admissionCount = await admission.admitCount
        let requestCount = await transport.requestCount
        XCTAssertEqual(admissionCount, 1)
        XCTAssertEqual(requestCount, 1)
    }

    func testPermanentGroupAdmissionFailureSendsNoArchiveRequest() async throws {
        let groupConversation = ArchiveConversationKey(
            owner: conversation.owner,
            jid: "removed@groups.example.org",
            conversationType: .group
        )
        let admission = ArchiveEngineAdmissionSpy(
            terminalError: ArchiveConversationAdmissionError.tombstoned
        )
        let transport = ArchiveEngineTransportSpy()
        let engine = AccountArchiveEngine(
            owner: groupConversation.owner,
            repository: ArchiveEngineRepositorySpy(),
            transport: transport,
            admissionProvider: admission,
            retryClock: .immediate
        )

        await engine.connectionDidBecomeReady(generation: 73)
        await submit(engine,
            ArchiveWindowIntent(
                conversation: groupConversation,
                locator: .latest,
                contextBefore: ArchivePageSizing.initial,
                contextAfter: 0,
                priority: .visibleIntegrity
            )
        )
        await engine.waitUntilIdleForTesting()

        let admissionCount = await admission.admitCount
        let requestCount = await transport.requestCount
        XCTAssertEqual(admissionCount, 1)
        XCTAssertEqual(requestCount, 0)
        guard case .retryableFailure(let failure, target: .latest) =
                await engine.currentState(for: groupConversation) else {
            return XCTFail("A rejected group admission must remain a terminal skeleton state")
        }
        XCTAssertFalse(failure.canRetry)
    }

    func testCurrentSearchArchivePriorityIsInteractive() {
        XCTAssertEqual(
            MessageArchiveTransportAdapter.schedulerPriority(.searchCurrentPage),
            .interactive
        )
    }

    func testArchiveIntentPriorityContainsNoSyncRepairOrBackfillWork() throws {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repositoryRoot.appendingPathComponent(
                "xabber/xmpp/messages/message_archive/engine/ArchiveDomain.swift"
            ),
            encoding: .utf8
        )

        XCTAssertFalse(source.contains("case snapshotRepair"))
        XCTAssertFalse(source.contains("case idleBackfill"))
    }

    private func latestIntent(priority: ArchiveIntentPriority) -> ArchiveWindowIntent {
        ArchiveWindowIntent(
            conversation: conversation,
            locator: .latest,
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: priority
        )
    }

    private func submit(
        _ engine: AccountArchiveEngine,
        _ intent: ArchiveWindowIntent
    ) async {
        await engine.attachPresentationDemand(
            for: intent.conversation,
            demandID: UUID()
        )
        await engine.submit(intent)
    }

    private func waitForAuthoritativeLatest(
        _ engine: AccountArchiveEngine
    ) async -> Bool {
        for _ in 0..<2_000 {
            if case .authoritativeEmpty(target: .latest, _) =
                await engine.currentState(for: conversation) {
                return true
            }
            await Task.yield()
        }
        return false
    }

    private func waitForRetryableLatest(
        _ engine: AccountArchiveEngine
    ) async -> Bool {
        for _ in 0..<2_000 {
            if case .retryableFailure(_, target: .latest) =
                    await engine.currentState(for: conversation) {
                return true
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    private func waitForRequests(
        _ count: Int,
        transport: ArchiveEngineTransportSpy
    ) async -> Bool {
        for _ in 0..<2_000 {
            if await transport.requestCount >= count {
                return true
            }
            await Task.yield()
        }
        return await transport.requestCount >= count
    }

    private func waitForPromotions(
        _ count: Int,
        transport: ArchiveEngineTransportSpy
    ) async -> Bool {
        for _ in 0..<2_000 {
            if await transport.promotedPriorities.count >= count {
                return true
            }
            await Task.yield()
        }
        return await transport.promotedPriorities.count >= count
    }

    private func waitForAdmissions(
        _ count: Int,
        admission: ArchiveEngineAdmissionSpy
    ) async -> Bool {
        for _ in 0..<2_000 {
            if await admission.admitCount >= count {
                return true
            }
            await Task.yield()
        }
        return await admission.admitCount >= count
    }

    private func waitForReadiness(
        _ count: Int,
        admission: ArchiveEngineAdmissionSpy
    ) async -> Bool {
        for _ in 0..<2_000 {
            if await admission.readinessCount >= count {
                return true
            }
            await Task.yield()
        }
        return await admission.readinessCount >= count
    }

    private func makeSnapshot(sessionGeneration: UInt64) -> ArchiveWindowSnapshot {
        let freshnessToken = ArchiveFreshnessToken.sessionMAM(
            connectionGeneration: sessionGeneration,
            queryID: "archive.engine.fixture.\(sessionGeneration)"
        )
        let oldest = ArchiveCursor(rawValue: "10")!
        let newest = ArchiveCursor(rawValue: "20")!
        let segment = ArchiveCoverageSegment(
            oldest: oldest,
            newest: newest,
            reachesArchiveStart: true,
            reachesLiveEdge: true,
            fingerprint: freshnessToken.fingerprint,
            isVerified: true,
            orderedArchiveIDs: [oldest, newest]
        )!
        return ArchiveWindowSnapshot(
            messagePrimaryIDs: ["p10", "p20"],
            target: .latest,
            verifiedSegment: segment,
            coverageGeneration: 1,
            freshnessToken: freshnessToken
        )
    }

    private func makeBoundarySnapshot(
        ids: [String],
        target: ArchiveWindowLocator,
        oldest: String,
        newest: String,
        generation: UInt64,
        freshnessGeneration: UInt64
    ) throws -> ArchiveWindowSnapshot {
        let freshnessToken = ArchiveFreshnessToken.sessionMAM(
            connectionGeneration: freshnessGeneration,
            queryID: "archive.engine.admission.\(freshnessGeneration)"
        )
        var ledger = ids.map { String($0.dropFirst()) }.compactMap(ArchiveCursor.init(rawValue:))
        let oldestCursor = try XCTUnwrap(ArchiveCursor(rawValue: oldest))
        let newestCursor = try XCTUnwrap(ArchiveCursor(rawValue: newest))
        if !ledger.contains(oldestCursor) { ledger.insert(oldestCursor, at: 0) }
        if !ledger.contains(newestCursor) { ledger.append(newestCursor) }
        let segment = try XCTUnwrap(
            ArchiveCoverageSegment(
                oldest: XCTUnwrap(ArchiveCursor(rawValue: oldest)),
                newest: XCTUnwrap(ArchiveCursor(rawValue: newest)),
                reachesArchiveStart: false,
                reachesLiveEdge: true,
                fingerprint: freshnessToken.fingerprint,
                isVerified: true,
                orderedArchiveIDs: ledger
            )
        )
        return ArchiveWindowSnapshot(
            messagePrimaryIDs: ids,
            target: target,
            verifiedSegment: segment,
            coverageGeneration: generation,
            freshnessToken: freshnessToken
        )
    }
}

private actor ArchiveEngineAdmissionSpy: ArchiveConversationAdmissionProviding {
    private(set) var admitCount = 0
    private(set) var readinessCount = 0
    private(set) var disconnectCount = 0
    private var currentGeneration: UInt64?
    private var shouldSuspend = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var shouldSuspendReadiness = false
    private var readinessContinuation: CheckedContinuation<Void, Never>?
    private let terminalError: ArchiveConversationAdmissionError?

    init(terminalError: ArchiveConversationAdmissionError? = nil) {
        self.terminalError = terminalError
    }

    func suspendAdmission() {
        shouldSuspend = true
    }

    func resumeAdmission() {
        shouldSuspend = false
        continuation?.resume()
        continuation = nil
    }

    func suspendReadiness() {
        shouldSuspendReadiness = true
    }

    func resumeReadiness() {
        shouldSuspendReadiness = false
        readinessContinuation?.resume()
        readinessContinuation = nil
    }

    func connectionDidBecomeReady(generation: UInt64) async {
        readinessCount += 1
        if shouldSuspendReadiness {
            await withCheckedContinuation { continuation in
                readinessContinuation = continuation
            }
        }
        currentGeneration = generation
    }

    func connectionDidDisconnect() {
        disconnectCount += 1
        currentGeneration = nil
        continuation?.resume()
        continuation = nil
        readinessContinuation?.resume()
        readinessContinuation = nil
    }

    func admit(
        _ conversation: ArchiveConversationKey,
        connectionGeneration: UInt64
    ) async throws -> ArchiveConversationAdmissionResult {
        admitCount += 1
        guard currentGeneration == connectionGeneration else {
            throw ArchiveConversationAdmissionError.staleConnection
        }
        if shouldSuspend {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }
        if let terminalError {
            throw terminalError
        }
        return conversation.conversationType == .group ? .admitted : .notRequired
    }
}

/// Test-target-only convenience. Production has no admission bypass: the app
/// initializer must inject its account-scoped group admission coordinator.
extension AccountArchiveEngine {
    init(
        owner: String,
        repository: ArchiveCoverageRepository,
        transport: ArchiveTransport,
        retryClock: ArchiveRetryClock
    ) {
        self.init(
            owner: owner,
            repository: repository,
            transport: transport,
            admissionProvider: ArchiveEngineAdmissionSpy(),
            retryClock: retryClock
        )
    }
}

private actor PagingGapArchiveRepositorySpy: ArchiveCoverageRepository {
    private let continuationOverride: ArchiveCursor?

    init(continuationOverride: ArchiveCursor? = nil) {
        self.continuationOverride = continuationOverride
    }

    func verifiedAdmission(
        for intent: ArchiveWindowIntent,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryAdmission? {
        nil
    }

    func commit(
        _ page: ValidatedArchiveTransportPage,
        request: ArchiveTransportRequest,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryCommit {
        guard case .gap(let older, let newer) = request.locator,
              let pageSegment = page.segment else {
            throw ArchiveTransportError.protocolViolation
        }
        if !page.requestComplete {
            return .coverageAdvanced(nextGapBoundary: continuationOverride ?? pageSegment.oldest)
        }
        let originalNewer = ArchiveCursor(rawValue: "300")!
        guard newer == ArchiveCursor(rawValue: "201")!,
              let segment = ArchiveCoverageSegment(
                  oldest: older,
                  newest: originalNewer,
                  reachesArchiveStart: false,
                  reachesLiveEdge: false,
                  fingerprint: freshnessToken.fingerprint,
                  isVerified: true,
                  orderedArchiveIDs: [older] + ["101", "200", "201", "299"].compactMap(ArchiveCursor.init(rawValue:)) + [originalNewer]
              ) else {
            throw ArchiveTransportError.protocolViolation
        }
        return .verified(
            ArchiveWindowSnapshot(
                messagePrimaryIDs: ["p101", "p200", "p201", "p299"],
                target: request.locator,
                verifiedSegment: segment,
                coverageGeneration: 2,
                freshnessToken: freshnessToken
            )
        )
    }

    func materializedAnchor(
        conversation: ArchiveConversationKey,
        locator: ArchiveWindowLocator,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor? { nil }

    func commitAnchorWindow(
        intent: ArchiveWindowIntent,
        anchor: ArchiveMaterializedAnchor,
        exactPage: ValidatedArchiveTransportPage,
        olderPage: ValidatedArchiveTransportPage,
        newerPage: ValidatedArchiveTransportPage,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot {
        throw ArchiveTransportError.protocolViolation
    }

    func extendLiveEdge(
        for intent: ArchiveWindowIntent,
        primaryID: String,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot? { nil }
}

private actor PagingGapArchiveTransportSpy: ArchiveTransport {
    private(set) var requestLocators: [ArchiveWindowLocator] = []
    private let firstPageArchiveIDs: [String]

    init(firstPageArchiveIDs: [String] = ["201", "299"]) {
        self.firstPageArchiveIDs = firstPageArchiveIDs
    }

    func request(
        _ request: ArchiveTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveTransportReceipt {
        requestLocators.append(request.locator)
        let archiveIDs: [String]
        let complete: Bool
        switch request.locator {
        case .gap(_, let newer) where newer == ArchiveCursor(rawValue: "300")!:
            archiveIDs = firstPageArchiveIDs
            complete = false
        case .gap(_, let newer) where newer == ArchiveCursor(rawValue: "201")!:
            archiveIDs = ["101", "200"]
            complete = true
        default:
            throw ArchiveTransportError.protocolViolation
        }
        return ArchiveTransportReceipt(
            queryID: request.queryID,
            connectionGeneration: request.connectionGeneration,
            resultArchiveIDs: archiveIDs,
            messagePrimaryIDs: archiveIDs.map { "p\($0)" },
            first: archiveIDs.first!,
            last: archiveIDs.last!,
            complete: complete,
            cheapPageCount: archiveIDs.count,
            deliveredResultCount: archiveIDs.count,
            persistedResultCount: archiveIDs.count,
            intentionallyConsumedResultCount: 0,
            failedPersistenceCount: 0,
            finalReceived: true
        )
    }

    func searchPage(
        _ request: ArchiveSearchTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveSearchTransportReceipt {
        throw ArchiveTransportError.protocolViolation
    }

    func promote(
        descriptor: ArchiveIntentDescriptor,
        connectionGeneration: UInt64,
        to priority: ArchiveIntentPriority
    ) async {}
}

private actor FailingArchiveEngineTransport: ArchiveTransport {
    private(set) var requestCount = 0
    private let error: ArchiveTransportError

    init(error: ArchiveTransportError) {
        self.error = error
    }

    func request(
        _ request: ArchiveTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveTransportReceipt {
        requestCount += 1
        throw error
    }

    func searchPage(
        _ request: ArchiveSearchTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveSearchTransportReceipt {
        throw error
    }

    func promote(
        descriptor: ArchiveIntentDescriptor,
        connectionGeneration: UInt64,
        to priority: ArchiveIntentPriority
    ) async {}
}

private actor RetryOwnershipArchiveTransportSpy: ArchiveTransport {
    private struct PendingRequest {
        let request: ArchiveTransportRequest
        let continuation: CheckedContinuation<ArchiveTransportReceipt, Error>
    }

    private(set) var requestCount = 0
    private var pendingRequests: [PendingRequest] = []

    func request(
        _ request: ArchiveTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveTransportReceipt {
        _ = priority
        requestCount += 1
        if requestCount == 1 {
            throw ArchiveTransportError.protocolViolation
        }
        return try await withCheckedThrowingContinuation { continuation in
            pendingRequests.append(
                PendingRequest(
                    request: request,
                    continuation: continuation
                )
            )
        }
    }

    func searchPage(
        _ request: ArchiveSearchTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveSearchTransportReceipt {
        _ = request
        _ = priority
        throw ArchiveTransportError.protocolViolation
    }

    func promote(
        descriptor: ArchiveIntentDescriptor,
        connectionGeneration: UInt64,
        to priority: ArchiveIntentPriority
    ) async {
        _ = descriptor
        _ = connectionGeneration
        _ = priority
    }

    func waitForRequestCount(_ expected: Int) async -> Bool {
        for _ in 0..<2_000 {
            if requestCount >= expected { return true }
            await Task.yield()
        }
        return requestCount >= expected
    }

    func resumeAll(generation: UInt64) {
        let requests = pendingRequests
        pendingRequests.removeAll(keepingCapacity: true)
        for pending in requests {
            let receipt: ArchiveTransportReceipt
            if case .latest = pending.request.locator {
                receipt = .emptyLatest(generation: generation)
            } else {
                receipt = ArchiveTransportReceipt(
                    queryID: pending.request.queryID,
                    connectionGeneration: generation,
                    resultArchiveIDs: ["replacement-id"],
                    messagePrimaryIDs: ["retry-ownership-replacement"],
                    first: "replacement-id", last: "replacement-id",
                    complete: true, cheapPageCount: 1,
                    deliveredResultCount: 1, persistedResultCount: 1,
                    intentionallyConsumedResultCount: 0, failedPersistenceCount: 0,
                    finalReceived: true
                )
            }
            pending.continuation.resume(
                returning: receipt.replacingIdentity(from: pending.request)
            )
        }
    }
}

private final class ArchiveActorDiagnosticRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ArchiveEngineDiagnosticEvent] = []

    @Sendable func record(_ event: ArchiveEngineDiagnosticEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func snapshot() -> [ArchiveEngineDiagnosticEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    func clear() {
        lock.lock()
        events.removeAll()
        lock.unlock()
    }
}

private actor ArchiveEngineRepositorySpy: ArchiveCoverageRepository {
    private var snapshot: ArchiveWindowSnapshot?
    private var syncClaim = ArchiveFirstPageSyncClaim(revision: nil)
    private var synchronizedHead: (revision: UUID, fingerprint: String)?
    private(set) var committedFreshnessTokens: [ArchiveFreshnessToken] = []
    private(set) var committedRequests: [ArchiveTransportRequest] = []

    func setFirstPageSyncClaim(_ claim: ArchiveFirstPageSyncClaim) {
        syncClaim = claim
    }

    func setSynchronizedHead(revision: UUID, fingerprint: String) {
        synchronizedHead = (revision, fingerprint)
    }

    func synchronizedHeadFreshness(for intent: ArchiveWindowIntent,
        connectionGeneration: UInt64) async throws -> ArchiveFreshnessToken? {
        guard let synchronizedHead else { return nil }
        return .synchronizedHead(connectionGeneration: connectionGeneration,
            revision: synchronizedHead.revision, fingerprint: synchronizedHead.fingerprint)
    }

    func firstPageSyncClaim(for conversation: ArchiveConversationKey) async throws -> ArchiveFirstPageSyncClaim {
        syncClaim
    }

    func setSnapshot(_ snapshot: ArchiveWindowSnapshot?) {
        self.snapshot = snapshot
    }

    func verifiedAdmission(
        for intent: ArchiveWindowIntent,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryAdmission? {
        guard var snapshot,
              snapshot.target == intent.locator,
              snapshot.freshnessToken.fingerprint == freshnessToken.fingerprint else {
            return nil
        }
        snapshot = ArchiveWindowSnapshot(
            messagePrimaryIDs: snapshot.messagePrimaryIDs,
            target: snapshot.target,
            verifiedSegment: snapshot.verifiedSegment,
            coverageGeneration: snapshot.coverageGeneration,
            freshnessToken: freshnessToken
        )
        return .verified(snapshot)
    }

    func commit(
        _ page: ValidatedArchiveTransportPage,
        request: ArchiveTransportRequest,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryCommit {
        if let claim = request.firstPageSyncClaim, claim.revision != syncClaim.revision {
            throw ArchiveCoverageRepositoryError.staleSyncHead
        }
        committedFreshnessTokens.append(freshnessToken)
        committedRequests.append(request)
        if page.isAuthoritativeEmpty {
            return .authoritativeEmpty
        }
        guard let segment = page.segment else {
            return .materializedWithoutCoverage
        }
        let value = ArchiveWindowSnapshot(
            messagePrimaryIDs: page.messagePrimaryIDs,
            target: request.locator,
            verifiedSegment: segment,
            coverageGeneration: 1,
            freshnessToken: freshnessToken
        )
        snapshot = value
        return .verified(value)
    }

    func materializedAnchor(
        conversation: ArchiveConversationKey,
        locator: ArchiveWindowLocator,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor? {
        nil
    }

    func commitAnchorWindow(
        intent: ArchiveWindowIntent,
        anchor: ArchiveMaterializedAnchor,
        exactPage: ValidatedArchiveTransportPage,
        olderPage: ValidatedArchiveTransportPage,
        newerPage: ValidatedArchiveTransportPage,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot {
        throw ArchiveTransportError.protocolViolation
    }

    func extendLiveEdge(
        for intent: ArchiveWindowIntent,
        primaryID: String,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot? {
        nil
    }
}

private actor UnreadContinuationFixtureBackoffs {
    private(set) var counts: [Int] = []
    func record(_ count: Int) { counts.append(count) }
}

private actor UnreadContinuationFixtureRecorder {
    private(set) var published: [ArchiveWindowSnapshot] = []

    func record(_ state: ArchiveWindowState) {
        if case .verified(let snapshot) = state { published.append(snapshot) }
    }
}

private actor UnreadContinuationFixtureTransport: ArchiveTransport {
    let archiveIDs: [String]
    let incompleteEmptyNewerPage: Bool
    private(set) var requests: [ArchiveTransportRequest] = []

    init(archiveIDs: [String], incompleteEmptyNewerPage: Bool = false) {
        self.archiveIDs = archiveIDs
        self.incompleteEmptyNewerPage = incompleteEmptyNewerPage
    }

    func request(_ request: ArchiveTransportRequest, priority: ArchiveIntentPriority) async throws -> ArchiveTransportReceipt {
        requests.append(request)
        let matching: [String]
        let selected: [String]
        switch request.locator {
        case .archiveID(let cursor):
            matching = archiveIDs.filter { $0 == cursor.rawValue }
            selected = matching
        case .older(let cursor):
            guard let index = archiveIDs.firstIndex(of: cursor.rawValue) else { throw ArchiveTransportError.malformedCursor }
            matching = Array(archiveIDs[..<index])
            selected = Array(matching.suffix(request.pageSize))
        case .newer(let cursor):
            guard let index = archiveIDs.firstIndex(of: cursor.rawValue) else { throw ArchiveTransportError.malformedCursor }
            matching = Array(archiveIDs.suffix(from: index + 1))
            selected = Array(matching.prefix(request.pageSize))
        default:
            throw ArchiveTransportError.protocolViolation
        }
        let complete: Bool
        if case .newer = request.locator, selected.isEmpty, incompleteEmptyNewerPage { complete = false }
        else { complete = selected.count == matching.count }
        return ArchiveTransportReceipt(
            queryID: request.queryID,
            connectionGeneration: request.connectionGeneration,
            resultArchiveIDs: selected,
            messagePrimaryIDs: selected.map { "unread-primary-\($0)" },
            first: selected.first ?? "", last: selected.last ?? "",
            complete: complete,
            cheapPageCount: matching.count,
            deliveredResultCount: selected.count,
            persistedResultCount: selected.count,
            intentionallyConsumedResultCount: 0, failedPersistenceCount: 0,
            finalReceived: true
        )
    }

    func searchPage(_ request: ArchiveSearchTransportRequest, priority: ArchiveIntentPriority) async throws -> ArchiveSearchTransportReceipt {
        throw ArchiveTransportError.protocolViolation
    }

    func promote(descriptor: ArchiveIntentDescriptor, connectionGeneration: UInt64, to priority: ArchiveIntentPriority) async {}
}

private actor ArchiveEngineTransportSpy: ArchiveTransport {
    private(set) var referenceRequests: [ArchiveStanzaReferenceResolutionRequest] = []
    private(set) var requestCount = 0
    private(set) var promotedPriorities: [ArchiveIntentPriority] = []
    private(set) var promotedConnectionGenerations: [UInt64] = []
    private(set) var requestedConversationTypes:
        [ClientSynchronizationManager.ConversationType] = []
    private var isSuspended = false
    private var continuation: CheckedContinuation<ArchiveTransportReceipt, Error>?
    private var immediateReceipt: ArchiveTransportReceipt?
    private var referenceError: ArchiveTransportError?

    func resolveStanzaReference(
        _ request: ArchiveStanzaReferenceResolutionRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveCursor? {
        referenceRequests.append(request)
        if let referenceError { throw referenceError }
        return ArchiveCursor(rawValue: "2002")
    }

    func setReferenceError(_ error: ArchiveTransportError?) {
        referenceError = error
    }

    func suspendRequests() {
        isSuspended = true
    }

    func setImmediateReceipt(_ receipt: ArchiveTransportReceipt?) {
        immediateReceipt = receipt
    }

    func resumeRequests(with receipt: ArchiveTransportReceipt) {
        isSuspended = false
        continuation?.resume(returning: receipt)
        continuation = nil
    }

    func request(_ request: ArchiveTransportRequest, priority: ArchiveIntentPriority) async throws -> ArchiveTransportReceipt {
        requestCount += 1
        requestedConversationTypes.append(request.conversation.conversationType)
        if let immediateReceipt {
            return immediateReceipt.replacingIdentity(from: request)
        }
        if isSuspended {
            let receipt = try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
            return receipt.replacingIdentity(from: request)
        }
        return .emptyLatest(
            generation: request.connectionGeneration
        ).replacingIdentity(from: request)
    }

    func searchPage(
        _ request: ArchiveSearchTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveSearchTransportReceipt {
        throw ArchiveTransportError.protocolViolation
    }

    func promote(
        descriptor: ArchiveIntentDescriptor,
        connectionGeneration: UInt64,
        to priority: ArchiveIntentPriority
    ) async {
        promotedConnectionGenerations.append(connectionGeneration)
        promotedPriorities.append(priority)
    }
}

private actor ReplacementArchiveTransportSpy: ArchiveTransport {
    private struct PendingRequest {
        let request: ArchiveTransportRequest
        let continuation: CheckedContinuation<ArchiveTransportReceipt, Error>
    }

    private var pending: [PendingRequest] = []
    private(set) var requestCount = 0
    private(set) var requestedLocators: [ArchiveWindowLocator] = []

    func request(
        _ request: ArchiveTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveTransportReceipt {
        _ = priority
        requestCount += 1
        requestedLocators.append(request.locator)
        return try await withCheckedThrowingContinuation { continuation in
            pending.append(PendingRequest(
                request: request,
                continuation: continuation
            ))
        }
    }

    func searchPage(
        _ request: ArchiveSearchTransportRequest,
        priority: ArchiveIntentPriority
    ) async throws -> ArchiveSearchTransportReceipt {
        _ = request
        _ = priority
        throw ArchiveTransportError.protocolViolation
    }

    func promote(
        descriptor: ArchiveIntentDescriptor,
        connectionGeneration: UInt64,
        to priority: ArchiveIntentPriority
    ) async {
        _ = descriptor
        _ = connectionGeneration
        _ = priority
    }

    func waitForRequestCount(_ expected: Int) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if requestCount >= expected { return true }
            // Yielding alone can repeatedly resume this polling actor before
            // the engine hands the replacement over to transport.
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return requestCount >= expected
    }

    func resume(
        locator: ArchiveWindowLocator,
        archiveIDs: [String],
        primaryIDs: [String],
        complete: Bool
    ) {
        guard let index = pending.firstIndex(where: {
            $0.request.locator == locator
        }) else {
            return
        }
        let value = pending.remove(at: index)
        value.continuation.resume(returning: ArchiveTransportReceipt(
            queryID: value.request.queryID,
            connectionGeneration: value.request.connectionGeneration,
            resultArchiveIDs: archiveIDs,
            messagePrimaryIDs: primaryIDs,
            first: archiveIDs.first ?? "",
            last: archiveIDs.last ?? "",
            complete: complete,
            cheapPageCount: archiveIDs.count,
            deliveredResultCount: archiveIDs.count,
            persistedResultCount: primaryIDs.count,
            intentionallyConsumedResultCount: 0,
            failedPersistenceCount: 0,
            finalReceived: true
        ))
    }
}

private actor SupersededAnchorArchiveRepositorySpy: ArchiveCoverageRepository {
    private(set) var committedLocators: [ArchiveWindowLocator] = []

    func verifiedAdmission(
        for intent: ArchiveWindowIntent,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryAdmission? { nil }

    func commit(
        _ page: ValidatedArchiveTransportPage,
        request: ArchiveTransportRequest,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryCommit {
        committedLocators.append(request.locator)
        return page.isAuthoritativeEmpty
            ? .authoritativeEmpty
            : .materializedWithoutCoverage
    }

    func materializedAnchor(
        conversation: ArchiveConversationKey,
        locator: ArchiveWindowLocator,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor? {
        guard case .archiveID(let cursor) = locator else { return nil }
        return ArchiveMaterializedAnchor(cursor: cursor, primaryID: "p500")
    }

    func commitAnchorWindow(
        intent: ArchiveWindowIntent,
        anchor: ArchiveMaterializedAnchor,
        exactPage: ValidatedArchiveTransportPage,
        olderPage: ValidatedArchiveTransportPage,
        newerPage: ValidatedArchiveTransportPage,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot {
        throw ArchiveTransportError.protocolViolation
    }

    func extendLiveEdge(
        for intent: ArchiveWindowIntent,
        primaryID: String,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot? { nil }
}

private actor SuspendingLiveEdgeArchiveRepositorySpy: ArchiveCoverageRepository {
    private let admission: ArchiveWindowSnapshot
    private let liveSnapshot: ArchiveWindowSnapshot
    private var suspendsLiveEdge = false
    private var didRequestLiveEdge = false
    private(set) var liveEdgeIntentLocators: [ArchiveWindowLocator] = []
    private(set) var liveEdgeContextBefore: [Int] = []
    private var liveEdgeContinuation: CheckedContinuation<Void, Never>?

    init(
        admission: ArchiveWindowSnapshot,
        liveSnapshot: ArchiveWindowSnapshot
    ) {
        self.admission = admission
        self.liveSnapshot = liveSnapshot
    }

    func suspendLiveEdge() {
        suspendsLiveEdge = true
    }

    func waitForLiveEdgeRequest() async -> Bool {
        for _ in 0..<2_000 {
            if didRequestLiveEdge { return true }
            await Task.yield()
        }
        return didRequestLiveEdge
    }

    func resumeLiveEdge() {
        suspendsLiveEdge = false
        liveEdgeContinuation?.resume()
        liveEdgeContinuation = nil
    }

    func verifiedAdmission(
        for intent: ArchiveWindowIntent,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryAdmission? {
        guard case .latest = intent.locator,
              freshnessToken.fingerprint == admission.freshnessToken.fingerprint else {
            return nil
        }
        return .verified(
            ArchiveWindowSnapshot(
                messagePrimaryIDs: admission.messagePrimaryIDs,
                target: admission.target,
                verifiedSegment: admission.verifiedSegment,
                coverageGeneration: admission.coverageGeneration,
                freshnessToken: freshnessToken
            )
        )
    }

    func commit(
        _ page: ValidatedArchiveTransportPage,
        request: ArchiveTransportRequest,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveRepositoryCommit {
        page.isAuthoritativeEmpty ? .authoritativeEmpty : .materializedWithoutCoverage
    }

    func materializedAnchor(
        conversation: ArchiveConversationKey,
        locator: ArchiveWindowLocator,
        candidateArchiveIDs: [String]
    ) async throws -> ArchiveMaterializedAnchor? { nil }

    func commitAnchorWindow(
        intent: ArchiveWindowIntent,
        anchor: ArchiveMaterializedAnchor,
        exactPage: ValidatedArchiveTransportPage,
        olderPage: ValidatedArchiveTransportPage,
        newerPage: ValidatedArchiveTransportPage,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot {
        throw ArchiveTransportError.protocolViolation
    }

    func extendLiveEdge(
        for intent: ArchiveWindowIntent,
        primaryID: String,
        freshnessToken: ArchiveFreshnessToken
    ) async throws -> ArchiveWindowSnapshot? {
        didRequestLiveEdge = true
        liveEdgeIntentLocators.append(intent.locator)
        liveEdgeContextBefore.append(intent.contextBefore)
        if suspendsLiveEdge {
            await withCheckedContinuation { continuation in
                liveEdgeContinuation = continuation
            }
        }
        return ArchiveWindowSnapshot(
            messagePrimaryIDs: liveSnapshot.messagePrimaryIDs,
            target: liveSnapshot.target,
            verifiedSegment: liveSnapshot.verifiedSegment,
            coverageGeneration: liveSnapshot.coverageGeneration,
            freshnessToken: freshnessToken
        )
    }
}

private extension ArchiveTransportReceipt {
    static func emptyLatest(generation: UInt64) -> ArchiveTransportReceipt {
        ArchiveTransportReceipt(
            queryID: "placeholder",
            connectionGeneration: generation,
            resultArchiveIDs: [],
            messagePrimaryIDs: [],
            first: "",
            last: "",
            complete: true,
            cheapPageCount: 0,
            deliveredResultCount: 0,
            persistedResultCount: 0,
            intentionallyConsumedResultCount: 0,
            failedPersistenceCount: 0,
            finalReceived: true
        )
    }

    func replacingIdentity(from request: ArchiveTransportRequest) -> ArchiveTransportReceipt {
        var copy = self
        copy.queryID = request.queryID
        copy.connectionGeneration = request.connectionGeneration
        return copy
    }
}
