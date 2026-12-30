import XCTest
import RealmSwift
@testable import xabber

final class ChatArchiveEnginePresentationTests: XCTestCase {
    @MainActor
    func testScrollDownAnimatesOnlyTheRequestedLatestWindowOnce() throws {
        let controller = try controllerWithCommittedMessage()
        controller.timelineSession = nil
        let previousUsers = AccountManager.shared.users
        let account = Account(jid: controller.owner, queue: DispatchQueue(label: "ScrollDownLatest"))
        AccountManager.shared.users = [account]
        defer {
            controller.stopArchiveEnginePresentationSubscription()
            account.messages.updateSendingMessagesTimer?.invalidate()
            AccountManager.shared.users = previousUsers
        }

        XCTAssertNil(controller.takeScrollDownTransition(request: nil, reduceMotion: false))
        controller.scrollToLatestFromScrollDownButton(animated: true)
        XCTAssertTrue(controller.hasPendingScrollDownTransition)
        let transition = try XCTUnwrap(controller.takeScrollDownTransition(request: nil, reduceMotion: false))
        XCTAssertEqual(transition.type, .push)
        XCTAssertEqual(transition.subtype, .fromTop)
        XCTAssertFalse(controller.hasPendingScrollDownTransition)
        XCTAssertNil(controller.takeScrollDownTransition(request: nil, reduceMotion: false))

        controller.scrollToLatestFromScrollDownButton(animated: true)
        controller.archiveWindowIntent = ChatArchiveWindowPresentationPolicy.latestTargetIntent(conversation: conversation)
        XCTAssertNil(controller.takeScrollDownTransition(request: nil, reduceMotion: false))
    }

    @MainActor
    func testUnreadScrollDownAnimatesOnlyWithButtonHooksAndMotionEnabled() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "10")
        controller.pendingOpenMessageRequest = request
        XCTAssertNil(controller.takeScrollDownTransition(request: request, reduceMotion: false))
        controller.activeAnchorExecutionHooks = ChatAnchorExecutionHooks(
            direction: .down, animatedScroll: true, onFailed: nil, onPositioned: nil
        )
        XCTAssertTrue(controller.hasPendingScrollDownTransition)
        XCTAssertNil(controller.takeScrollDownTransition(request: request, reduceMotion: true))
        XCTAssertNotNil(controller.takeScrollDownTransition(request: request, reduceMotion: false))
    }

    @MainActor
    func testScrollDownVisibilityChangesBeforeScrollingStops() throws {
        let controller = try controllerWithCommittedMessage()
        let collection = controller.messagesCollectionView
        collection.frame = controller.view.bounds
        collection.contentSize = CGSize(width: 390, height: 2_000)

        collection.contentOffset = CGPoint(x: 0, y: 700)
        controller.scrollViewDidScroll(collection)
        XCTAssertTrue(controller.shouldShowScrollDownButton.value)

        collection.contentOffset = CGPoint(x: 0, y: 1_500)
        controller.scrollViewDidScroll(collection)
        XCTAssertFalse(controller.shouldShowScrollDownButton.value)
    }

    func testOpeningRequiresOnlyMissingVisibleContext() {
        XCTAssertEqual(ChatOpeningWindowPolicy.missingSide(before: 100, after: 140,
            height: 600, reachesStart: false, reachesEnd: true, alignment: .top), .older)
        XCTAssertNil(ChatOpeningWindowPolicy.missingSide(before: 100, after: 140,
            height: 600, reachesStart: true, reachesEnd: true, alignment: .top))
        XCTAssertNil(ChatOpeningWindowPolicy.missingSide(before: 0, after: 700,
            height: 600, reachesStart: false, reachesEnd: false, alignment: .top))
        XCTAssertEqual(ChatOpeningWindowPolicy.missingSide(before: 700, after: 140,
            height: 600, reachesStart: true, reachesEnd: false, alignment: .top), .newer)
    }

    func testUnverifiedOpeningIncludesFirstUnreadExactAndContextGaps() throws {
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "opaque:α"))
        for target in [ArchiveWindowLocator.firstUnread(after: cursor), .archiveID(cursor), .latest] {
            let state = ArchiveWindowState.skeleton(reason: .boundaryGap, target: target)
            XCTAssertTrue(ChatArchiveWindowPresentationPolicy.shouldPresentOpeningSkeleton(
                state: state, hasDirtyLatest: false, isAlreadyPresenting: false, isSuppressed: false))
            XCTAssertFalse(ChatArchiveWindowPresentationPolicy.shouldPresentOpeningSkeleton(
                state: state, hasDirtyLatest: true, isAlreadyPresenting: true, isSuppressed: true))
        }
    }

    func testOpeningSkeletonRequiresPendingWindowOrDirtyLatest() {
        let opening = ArchiveWindowState.skeleton(reason: .opening, target: .latest)
        func shows(_ state: ArchiveWindowState, dirty: Bool = true,
                   alreadyPresenting: Bool = false, suppressed: Bool = false) -> Bool {
            ChatArchiveWindowPresentationPolicy.shouldPresentOpeningSkeleton(
                state: state, hasDirtyLatest: dirty, isAlreadyPresenting: alreadyPresenting,
                isSuppressed: suppressed
            )
        }
        XCTAssertTrue(shows(opening))
        XCTAssertFalse(shows(opening, dirty: false))
        XCTAssertTrue(shows(opening, dirty: false, alreadyPresenting: true))
        XCTAssertFalse(shows(opening, suppressed: true))
        XCTAssertFalse(shows(.skeleton(reason: .loadingTarget, target: .latest)))
        XCTAssertFalse(shows(.skeleton(reason: .offline, target: .latest)))
        XCTAssertTrue(shows(.skeleton(reason: .offline, target: .latest), alreadyPresenting: true))
        XCTAssertTrue(shows(.skeleton(reason: .boundaryGap, target: .latest)))
        let terminal = ArchiveRetryableFailure(message: "terminal", retryCount: 4, canRetry: false)
        XCTAssertFalse(shows(.retryableFailure(terminal, target: .latest), alreadyPresenting: true))
        let token = ArchiveFreshnessToken.sessionMAM(connectionGeneration: 1, queryID: "empty")
        XCTAssertFalse(shows(.authoritativeEmpty(target: .latest, freshnessToken: token), alreadyPresenting: true))
    }

    @MainActor
    func testLocalRetractPublishesImmediatelyAndRejectsPreviouslyMappedHistory() throws {
        let controller = try controllerWithCommittedMessage()
        let stale = controller.datasource
        let primary = try XCTUnwrap(stale.first { !$0.isFakeMessage }?.primary)

        controller.publishLocalRetractions([primary])

        XCTAssertFalse(controller.datasource.contains { $0.primary == primary })
        XCTAssertFalse(controller.showSkeletonObserver.value)
        controller.applyChatDatasource(stale, mode: .targetedDiff, animated: false,
                                       suppressDefaultBottomScroll: true, presentationOwner: .archiveEngine)
        XCTAssertFalse(controller.datasource.contains { $0.primary == primary })
    }

    @MainActor
    func testColdOpenWithoutDirtyTailDoesNotInstallFakeRows() {
        let controller = ChatViewController()
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.archiveWindowState = .skeleton(reason: .opening, target: .latest)

        controller.setSkeletonVisible(true)
        XCTAssertTrue(controller.commitArchiveEngineOpeningSkeletonSynchronously())

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.isEmpty)
        XCTAssertNil(controller.committedTimelineScope())
    }

    @MainActor
    func testStaleSynchronizedUnreadProofCannotReplaceVisibleHistory() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "stale-unread-ui-\(UUID().uuidString)")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let controller = try controllerWithCommittedMessage()
        let oldRevision = UUID()
        let head = ChatArchiveSyncHead(stanzaID: "10", messageID: "retained-message",
            awaitsFirstPage: false, revision: oldRevision)
        let chat = LastChatsStorageItem()
        chat.owner = conversation.owner
        chat.jid = conversation.jid
        chat.conversationType = conversation.conversationType
        chat.primary = LastChatsStorageItem.genPrimary(jid: conversation.jid,
            owner: conversation.owner, conversationType: conversation.conversationType)
        chat.archiveSyncHead = head
        chat.isSynced = true
        chat.isInitialArchiveLoaded = true
        try realm.write { realm.add(chat) }
        let old = try makeSnapshot(generation: 7)
        let target = ArchiveWindowLocator.firstUnread(after: ArchiveCursor(rawValue: "10")!)
        let stale = ArchiveWindowSnapshot(messagePrimaryIDs: old.messagePrimaryIDs, target: target,
            verifiedSegment: old.verifiedSegment, coverageGeneration: old.coverageGeneration,
            freshnessToken: .synchronizedHead(connectionGeneration: 1, revision: oldRevision,
                fingerprint: old.freshnessToken.fingerprint))
        XCTAssertTrue(controller.isSynchronizedArchiveSnapshotCurrent(stale))
        try realm.write {
            chat.archiveSyncHead = ChatArchiveSyncHead(stanzaID: "20", messageID: "new",
                awaitsFirstPage: true)
            chat.isSynced = false
        }
        XCTAssertFalse(controller.isSynchronizedArchiveSnapshotCurrent(stale))
        let visibleBefore = controller.datasource.map(\.primary)
        let previousState = controller.archiveWindowState
        controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation, locator: target,
            contextBefore: 30, contextAfter: 30, priority: .target)
        controller.archiveWindowStateTask = Task {}

        controller.receiveArchiveWindowState(.verified(stale))

        XCTAssertEqual(controller.datasource.map(\.primary), visibleBefore)
        XCTAssertEqual(controller.archiveWindowState, previousState)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertNotNil(controller.timelineSession?.verifiedScope,
            "A stale incoming result must not revoke a different committed window")

        controller.archiveWindowState = .verified(stale)
        controller.archiveWindowCommittedCoverageGeneration = stale.coverageGeneration
        let offsetBefore = controller.messagesCollectionView.contentOffset
        controller.receiveArchiveWindowState(.verified(stale))

        XCTAssertEqual(controller.datasource.map(\.primary), visibleBefore)
        XCTAssertEqual(controller.messagesCollectionView.contentOffset, offsetBefore)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.archiveWindowState,
            .skeleton(reason: .staleFingerprint, target: target))
        XCTAssertNil(controller.archiveWindowCommittedCoverageGeneration)
        XCTAssertNil(controller.timelineSession?.verifiedScope)
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        controller.archiveWindowStateTask?.cancel()
        controller.archiveWindowStateTask = nil
    }

    private let conversation = ArchiveConversationKey(
        owner: "romeo@example.org",
        jid: "juliet@example.org",
        conversationType: .regular
    )

    @MainActor
    func testBotStartWaitsForAuthoritativeEmptyArchiveAndTracksState() throws {
        try withBotStartFixture { controller, _ in
            XCTAssertFalse(controller.xabberInputView.botStartVisible, "An archive that has not loaded is not known to be empty")
            controller.archiveWindowState = .authoritativeEmpty(target: .latest,
                freshnessToken: .sessionMAM(connectionGeneration: 1, queryID: "empty-bot"))
            XCTAssertTrue(controller.xabberInputView.botStartVisible)
            controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
            XCTAssertFalse(controller.xabberInputView.botStartVisible, "A stale empty result must not survive loss of archive authority")
        }
    }

    @MainActor
    func testReplyKeyboardToggleRevalidatesAnExpiredSnapshot() throws {
        try withBotStartFixture { controller, realm in
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else {
                throw XCTSkip("A foreground window scene is required")
            }
            let previousWindow = UIApplication.shared.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = controller
            controller.view.addSubview(controller.xabberInputView)
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previousWindow?.makeKey()
            }

            let source = message(primary: "reply-expiry-source", archiveID: "1")
            source.outgoing = false
            source.date = Date()
            source.botKeyboardRevision = 1
            source.autoDeleteExpiresAt = Date().addingTimeInterval(60).timeIntervalSince1970
            let reference = MessageReferenceStorageItem()
            reference.kind = .keyboard
            let button = BotKeyboard.Button(id: nil, label: "Choice", action: .send("Choice"), documentIndex: 0)
            try reference.setBotKeyboard(.init(kind: .reply, begin: 0, end: 1,
                language: nil, oneTime: false, placeholder: nil,
                rows: [[button]], hasRejectedButtons: false))
            BotKeyboardReferenceAdmission.markValidated(reference)
            source.references.append(reference)
            try realm.write { realm.add(source) }
            pumpBotStartNotifications()
            XCTAssertTrue(controller.xabberInputView.botReplyKeyboardAvailable)
            XCTAssertTrue(controller.xabberInputView.botReplyPanel.isExpanded)

            controller.xabberInputView.botReplyKeyboardAction?(false)
            XCTAssertFalse(controller.xabberInputView.botReplyPanel.isExpanded)
            try realm.write { source.autoDeleteExpiresAt = Date().addingTimeInterval(-1).timeIntervalSince1970 }
            // Do not pump notifications: the tap must revalidate on its own.
            controller.xabberInputView.botReplyKeyboardAction?(false)
            XCTAssertFalse(controller.xabberInputView.botReplyPanelEnabled)
            XCTAssertFalse(controller.xabberInputView.botReplyKeyboardAvailable)
            XCTAssertTrue(controller.xabberInputView.botReplyPanel.isHidden)
        }
    }

    @MainActor
    func testMiniAppComposerAvailabilityFollowsPublishedCatalogAndBlocking() throws {
        try withBotStartFixture { controller, realm in
            XCTAssertFalse(controller.xabberInputView.botMiniAppAvailable)
            let command = BotCommand(node: "dashboard", kind: "webapp", category: nil,
                                     names: [.init(languageTag: nil, value: "Dashboard")],
                                     descriptions: [], usages: [], icon: nil)
            let store = BotCatalogStore(owner: conversation.owner)
            try store.replace(jid: conversation.jid, itemID: "v1", data: JSONEncoder().encode([command]), realm: realm)
            pumpBotStartNotifications()
            XCTAssertTrue(controller.xabberInputView.botMiniAppAvailable)
            let blocked = BlockStorageItem()
            blocked.set(jid: conversation.jid, owner: conversation.owner)
            try realm.write { realm.add(blocked) }
            pumpBotStartNotifications()
            XCTAssertFalse(controller.xabberInputView.botMiniAppAvailable)
            try realm.write { realm.delete(blocked) }
            pumpBotStartNotifications()
            XCTAssertTrue(controller.xabberInputView.botMiniAppAvailable)
            try store.deny(jid: conversation.jid, realm: realm)
            pumpBotStartNotifications()
            XCTAssertFalse(controller.xabberInputView.botMiniAppAvailable)
        }
    }

    @MainActor
    func testBotStartDisappearsWhenAnyIncomingOrOutgoingHistoryArrives() throws {
        for outgoing in [false, true] {
            try withBotStartFixture { controller, realm in
                controller.archiveWindowState = .authoritativeEmpty(target: .latest,
                    freshnessToken: .sessionMAM(connectionGeneration: 1, queryID: "empty-bot"))
                XCTAssertTrue(controller.xabberInputView.botStartVisible)
                let item = message(primary: "bot-history-\(outgoing)", archiveID: "5")
                item.body = outgoing ? "Hi" : "Welcome"
                item.outgoing = outgoing
                try realm.write { realm.add(item) }
                pumpBotStartNotifications()
                XCTAssertFalse(controller.xabberInputView.botStartVisible, "Any real history must remove Start")
            }
        }
    }

    @MainActor
    func testBotStartDoesNotHideDraftOrKnownRemoteHistory() throws {
        try withBotStartFixture { controller, realm in
            let chat = LastChatsStorageItem()
            chat.jid = conversation.jid
            chat.conversationType = .regular
            chat.setPrimary(withOwner: conversation.owner)
            chat.draftMessage = "unsent draft"
            try realm.write { realm.add(chat) }
            controller.archiveWindowState = .authoritativeEmpty(target: .latest,
                freshnessToken: .sessionMAM(connectionGeneration: 1, queryID: "empty-bot"))
            pumpBotStartNotifications()
            XCTAssertFalse(controller.xabberInputView.botStartVisible, "Existing drafts must remain editable")

            try realm.write {
                chat.draftMessage = nil
                chat.lastMessageId = "server-has-history"
            }
            pumpBotStartNotifications()
            XCTAssertFalse(controller.xabberInputView.botStartVisible, "A sync preview is evidence of existing history")
        }
    }

    @MainActor
    private func withBotStartFixture(_ body: (ChatViewController, Realm) throws -> Void) throws {
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "bot-start-history-\(UUID().uuidString)")
        let previousAccounts = AccountManager.shared.users
        let account = Account(jid: conversation.owner, queue: DispatchQueue(label: "bot-start-history-account"))
        AccountManager.shared.users = previousAccounts.filter { $0.jid != conversation.owner } + [account]
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = .regular
        controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation,
            locator: .latest, contextBefore: 20, contextAfter: 0, priority: .target)
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.xabberInputView = ModernXabberInputView(frame: CGRect(x: 0, y: 800, width: 390, height: 44))
        defer {
            controller.setBotCommandObservationForTests(active: false)
            account.queue.sync {}
            AccountManager.shared.users = previousAccounts
            Realm.Configuration.defaultConfiguration = previousConfiguration
        }
        let realm = try WRealm.safe()
        try BotCatalogStore(owner: conversation.owner).confirmBot(jid: conversation.jid, realm: realm)
        controller.setBotCommandObservationForTests(active: true)
        pumpBotStartNotifications()
        XCTAssertTrue(controller.xabberInputView.botCommandsAllowed, "Fixture must confirm the bot before checking Start")
        try body(controller, realm)
    }

    @MainActor
    private func pumpBotStartNotifications() {
        let end = Date().addingTimeInterval(0.3)
        while Date() < end {
            _ = RunLoop.current.run(mode: .default, before: min(end, Date().addingTimeInterval(0.01)))
        }
    }

    @MainActor
    func testCachedMessagesStayVisibleWithoutFailureOverlayWhenArchiveIsUnavailable() throws {
        for state: ArchiveWindowState in [
            .skeleton(reason: .offline, target: .latest),
            .retryableFailure(.init(message: "invalid remote page", retryCount: 1, canRetry: false), target: .latest)
        ] {
            let controller = try controllerWithCommittedMessage()
            let primaries = controller.datasource.map(\.primary)
            controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation,
                locator: .latest, contextBefore: 80, contextAfter: 0, priority: .target)
            controller.archiveWindowState = state

            controller.setSkeletonVisible(true)
            controller.refreshArchiveHistoryRecoveryPresentation()

            XCTAssertFalse(controller.showSkeletonObserver.value)
            XCTAssertEqual(controller.datasource.map(\.primary), primaries)
            assertNoChatArchiveFailureOverlay(controller)
            XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        }
    }

    @MainActor
    func testCachedMessagesRemainVisibleDuringOpeningRefreshWithoutFreshAuthority() throws {
        let controller = try controllerWithCommittedMessage()
        let primaries = controller.datasource.map(\.primary)
        controller.retainArchiveHistoryVisibleMessages()
        controller.archiveWindowState = .skeleton(reason: .opening, target: .latest)
        controller.timelineSession?.invalidateVerifiedScope()
        controller.archiveWindowCommittedCoverageGeneration = nil

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()

        XCTAssertFalse(controller.showSkeletonObserver.value,
            "Accepted cached display is usable while current-session archive proof refreshes")
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canRequestTimelineBoundary(direction: .older))
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
    }

    @MainActor
    func testShortViewportIgnoresPassiveBounceButKeepsDeliberateUnknownEdgePull() throws {
        let controller = ChatViewController()
        let snapshot = try makeSnapshot(generation: 8, reachesArchiveStart: false, reachesLiveEdge: false)
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 8
        controller.showSkeletonObserver.accept(false)
        try installTimelineSession(on: controller, snapshot: snapshot)
        controller.messagesCollectionView.frame = CGRect(x: 0, y: 0, width: 638, height: 820)
        controller.messagesCollectionView.contentSize = CGSize(width: 638, height: 80)
        let visible = ChatHistoryPagingBoundaryContext(firstRealSection: 0, lastRealSection: 0, visibleRealSections: [0])

        XCTAssertTrue(controller.shouldSuppressPassiveRemoteTimelineBoundary(direction: .older))
        XCTAssertNil(controller.interactiveBoundaryPagingDirection(
            isUserScrolling: true, gestureTranslationY: 18, boundaryContext: visible))
        XCTAssertNil(controller.interactiveBoundaryPagingDirection(
            isUserScrolling: true, gestureTranslationY: -18, boundaryContext: visible))
        XCTAssertEqual(controller.interactiveBoundaryPagingDirection(
            isUserScrolling: true, gestureTranslationY: 80, boundaryContext: visible), .older)
        XCTAssertEqual(controller.interactiveBoundaryPagingDirection(
            isUserScrolling: true, gestureTranslationY: -80, boundaryContext: visible), .newer)
        XCTAssertTrue(controller.canRequestTimelineBoundary(direction: .older),
            "Suppressing incidental geometry work must not manufacture an authoritative archive end")
    }

    @MainActor
    func testHostedTwoCachedMessagesRemainUsableWithoutHistoryBannerAcrossUnavailableStates() throws {
        try withRecoveryBannerGeometryFixture(size: CGSize(width: 638, height: 820), useForegroundScene: true) { controller, window in
            let two = Array(controller.datasource.filter {
                guard !$0.isFakeMessage else { return false }
                if case .attributedText = $0.kind { return true }
                return false
            }.prefix(2))
            XCTAssertEqual(two.count, 2)
            let context = controller.captureDatasourceMappingContext()
            let layouts = ChatMessageLayoutPrewarmer.prewarm(items: two,
                context: context.layoutContext, reuse: .empty,
                capacity: context.layoutCacheCapacity,
                operationCounter: context.layoutOperationCounter)
            controller.applyChatDatasource(two, mode: .fullReload(keepOffset: false), animated: false,
                preparedLayouts: layouts, suppressDefaultBottomScroll: true, presentationOwner: .archiveEngine)
            controller.archiveHistoryFailureVisibleSnapshot = ChatArchiveFailureVisibleSnapshot(
                conversation: controller.chatTimelineConversationKey, items: two, layouts: layouts, persistedPrimaries: [])
            controller.archiveWindowIntent = ArchiveWindowIntent(conversation: controller.archiveEngineConversationKey,
                locator: .latest, contextBefore: 80, contextAfter: 0, priority: .target)
            for (phase, state): (String, ArchiveWindowState) in [
                ("offline", .skeleton(reason: .offline, target: .latest)),
                ("failure", .retryableFailure(.init(message: "transport unavailable", retryCount: 8, canRetry: false), target: .latest)),
                ("reopening", .skeleton(reason: .opening, target: .latest))
            ] {
                controller.archiveWindowState = state
                controller.setSkeletonVisible(true)
                controller.refreshArchiveHistoryRecoveryPresentation()
                window.layoutIfNeeded()
                controller.messagesCollectionView.layoutIfNeeded()
                window.makeKeyAndVisible()
                controller.messagesCollectionView.setContentOffset(
                    CGPoint(x: 0, y: -controller.messagesCollectionView.adjustedContentInset.top), animated: false)
                controller.messagesCollectionView.layoutIfNeeded()
                XCTAssertEqual(controller.datasource.map(\.primary), two.map(\.primary))
                XCTAssertFalse(controller.showSkeletonObserver.value)
                assertNoChatArchiveFailureOverlay(controller)
                XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
                XCTAssertEqual(Set(self.recoveryVisibleCellRects(controller, window: window).map(\.primary)), Set(two.map(\.primary)))
                for path in controller.messagesCollectionView.indexPathsForVisibleItems {
                    let cell = try XCTUnwrap(controller.messagesCollectionView.cellForItem(at: path) as? TextMessageCell)
                    guard case .attributedText(let expected) = controller.datasource[path.section].kind else {
                        return XCTFail("Screenshot must contain real text messages")
                    }
                    XCTAssertFalse(expected.string.isEmpty)
                    XCTAssertEqual(cell.messageLabel.attributedText?.string, expected.string)
                    XCTAssertGreaterThan(cell.messageLabel.bounds.width, 1)
                    XCTAssertGreaterThan(cell.messageLabel.bounds.height, 1,
                        "Emergency fallback geometry has no text frame and cannot prove readable messages")
                    XCTAssertFalse(cell.messageLabel.isHidden)
                    XCTAssertGreaterThan(cell.messageLabel.alpha, 0.99)
                    cell.messageLabel.setNeedsDisplay()
                    cell.messageLabel.layer.displayIfNeeded()
                }
                CATransaction.flush()
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "two-cached-messages-no-archive-banner-\(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")-\(phase)"
                attachment.lifetime = .keepAlways
                self.add(attachment)
            }
        }
    }

    func testUnreadScrollTargetKeepsOpaqueBoundaryWithoutNumericInterpretation() {
        let boundary = "uid/non-numeric:Ω"
        XCTAssertEqual(ChatScrollDownTargetPolicy.target(
            chat: .init(unread: 2, syncUnreadCount: 2, syncUnreadAfterId: boundary, lastReadId: nil),
            visibleMessages: []), .unreadBoundary(boundary))
        XCTAssertEqual(ChatScrollDownTargetPolicy.target(
            chat: .init(unread: 2, syncUnreadCount: 2, syncUnreadAfterId: boundary, lastReadId: nil),
            visibleMessages: [.init(archivedId: boundary, rowKind: .message, isFakeMessage: false)]), .latest)
    }

    @MainActor
    func testOpeningWaitLimitKeepsUnknownChatNeutralWithoutNewArchiveIntentOrAuthority() {
        let controller = ChatViewController()
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 638, height: 820))
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        let intent = ArchiveWindowIntent(conversation: conversation, locator: .latest,
            contextBefore: 80, contextAfter: 0, priority: .visibleIntegrity)
        controller.archiveWindowIntent = intent
        controller.archiveWindowState = .skeleton(reason: .opening, target: .latest)
        controller.refreshArchiveHistoryRecoveryPresentation()

        controller.expireArchiveOpeningWaitForTesting()
        controller.expireArchiveOpeningWaitForTesting()
        controller.setSkeletonVisible(true)
        XCTAssertTrue(controller.commitArchiveEngineOpeningSkeletonSynchronously())

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.isEmpty,
            "Repeated commits for the same pending intent must not restart fake loading rows")
        XCTAssertFalse(controller.archiveHistoryPendingLabel.isHidden)
        XCTAssertEqual(controller.archiveWindowIntent?.id, intent.id)
        XCTAssertEqual(controller.archiveWindowState, .skeleton(reason: .opening, target: .latest))
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        controller.stopArchiveEnginePresentationSubscription()
    }

    @MainActor
    func testRecoveryBannerCannotCoverVisibleMessageCellsWhilePhoneAndPadScroll() throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 638, height: 820)] {
            try withRecoveryBannerGeometryFixture(size: size) { controller, window in
                controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
                controller.refreshArchiveHistoryRecoveryPresentation()
                window.layoutIfNeeded()
                for fraction in [CGFloat(0.25), 0.55, 0.9] {
                    scrollRecoveryGeometryFixture(controller, fraction: fraction)
                    try assertRecoveryBannerDoesNotCoverVisibleCells(controller, window: window)
                }
            }
        }
    }

    @MainActor
    func testTerminalFailurePreservesRealCellFramesWithoutOverlayOnPhoneAndPad() throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 638, height: 820)] {
            try withRecoveryBannerGeometryFixture(size: size) { controller, window in
                scrollRecoveryGeometryFixture(controller, fraction: 0.55)
                let before = recoveryVisibleCellRects(controller, window: window)
                XCTAssertFalse(before.isEmpty)
                let primaries = controller.datasource.map(\.primary)
                let offset = controller.messagesCollectionView.contentOffset
                let collectionFrame = controller.messagesCollectionView.frame
                controller.archiveWindowIntent = ArchiveWindowIntent(
                    conversation: controller.archiveEngineConversationKey, locator: .latest,
                    contextBefore: 80, contextAfter: 0, priority: .target)
                controller.archiveWindowState = .retryableFailure(.init(
                    message: "terminal archive failure", retryCount: 1, canRetry: false), target: .latest)

                controller.refreshArchiveHistoryRecoveryPresentation()
                window.layoutIfNeeded()
                controller.messagesCollectionView.layoutIfNeeded()

                assertNoChatArchiveFailureOverlay(controller)
                XCTAssertEqual(controller.messagesCollectionView.frame, collectionFrame)
                XCTAssertEqual(controller.messagesCollectionView.contentOffset, offset)
                XCTAssertEqual(controller.datasource.map(\.primary), primaries)
                let after = recoveryVisibleCellRects(controller, window: window)
                for cell in before {
                    let unchanged = try XCTUnwrap(after.first { $0.primary == cell.primary })
                    XCTAssertEqual(unchanged.rect.minY, cell.rect.minY, accuracy: 1)
                    XCTAssertEqual(unchanged.rect.height, cell.rect.height, accuracy: 1)
                }
                controller.archiveWindowState = nil
                controller.refreshArchiveHistoryRecoveryPresentation()
                window.layoutIfNeeded()
                assertNoChatArchiveFailureOverlay(controller)
                XCTAssertEqual(controller.messagesCollectionView.contentOffset, offset)
            }
        }
    }

    @MainActor
    func testRecoveryBannerShowAndRecoveryPreserveVisibleMessageAnchor() throws {
        try withRecoveryBannerGeometryFixture(size: CGSize(width: 390, height: 844)) { controller, window in
            scrollRecoveryGeometryFixture(controller, fraction: 0.55)
            let cells = recoveryVisibleCellRects(controller, window: window)
            let anchor = try XCTUnwrap(cells.sorted { $0.rect.minY < $1.rect.minY }.dropFirst(cells.count / 2).first)
            let primaries = controller.datasource.map(\.primary)

            controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
            controller.refreshArchiveHistoryRecoveryPresentation()
            window.layoutIfNeeded()
            try assertRecoveryBannerDoesNotCoverVisibleCells(controller, window: window)
            let afterShow = try XCTUnwrap(recoveryVisibleCellRects(controller, window: window).first { $0.primary == anchor.primary })
            XCTAssertEqual(afterShow.rect.minY, anchor.rect.minY, accuracy: 1)

            controller.archiveWindowState = nil
            controller.refreshArchiveHistoryRecoveryPresentation()
            window.layoutIfNeeded()
            let afterRecovery = try XCTUnwrap(recoveryVisibleCellRects(controller, window: window).first { $0.primary == anchor.primary })
            XCTAssertEqual(afterRecovery.rect.minY, anchor.rect.minY, accuracy: 1)
            assertNoChatArchiveFailureOverlay(controller)
            XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        }
    }

    @MainActor
    func testRecoveryBannerRemainsOutsideVisibleCellsAfterViewportResize() throws {
        try withRecoveryBannerGeometryFixture(size: CGSize(width: 638, height: 820)) { controller, window in
            controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
            controller.refreshArchiveHistoryRecoveryPresentation()
            for size in [CGSize(width: 820, height: 638), CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)] {
                window.frame = CGRect(origin: .zero, size: size)
                window.setNeedsLayout()
                window.layoutIfNeeded()
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                scrollRecoveryGeometryFixture(controller, fraction: 0.55)
                try assertRecoveryBannerDoesNotCoverVisibleCells(controller, window: window)
            }
        }
    }

    @MainActor
    func testRecoveryBannerTracksFloatingHeaderShrinkAcrossResizeAndRecovery() throws {
        let animationsWereEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(animationsWereEnabled) }
        try withRecoveryBannerGeometryFixture(size: CGSize(width: 638, height: 820)) { controller, window in
            controller.showTopPanelBubble(with: UIView(), contentHeight: 80)
            window.layoutIfNeeded()
            let headerHeight = controller.floatingBubblesHeight
            XCTAssertGreaterThan(headerHeight, 0)
            controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
            controller.refreshArchiveHistoryRecoveryPresentation()
            scrollRecoveryGeometryFixture(controller, fraction: 0.55)
            try assertRecoveryBannerDoesNotCoverVisibleCells(controller, window: window)
            let visible = recoveryVisibleCellRects(controller, window: window).sorted { $0.rect.minY < $1.rect.minY }
            let anchor = try XCTUnwrap(visible.dropFirst(visible.count / 2).first)

            controller.hideTopPanelBubble(animated: false)
            window.layoutIfNeeded()
            XCTAssertLessThan(controller.floatingBubblesHeight, headerHeight,
                "The test must actually remove a floating header before checking the status position")
            try assertRecoveryBannerDoesNotCoverVisibleCells(controller, window: window)
            let afterShrink = try XCTUnwrap(recoveryVisibleCellRects(controller, window: window).first { $0.primary == anchor.primary })
            XCTAssertEqual(afterShrink.rect.minY, anchor.rect.minY, accuracy: 1)

            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.setNeedsLayout()
            window.layoutIfNeeded()
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            scrollRecoveryGeometryFixture(controller, fraction: 0.55)
            try assertRecoveryBannerDoesNotCoverVisibleCells(controller, window: window)
            let resized = recoveryVisibleCellRects(controller, window: window).sorted { $0.rect.minY < $1.rect.minY }
            let recoveryAnchor = try XCTUnwrap(resized.dropFirst(resized.count / 2).first)
            controller.archiveWindowState = nil
            controller.refreshArchiveHistoryRecoveryPresentation()
            window.layoutIfNeeded()
            assertNoChatArchiveFailureOverlay(controller)
            let recovered = try XCTUnwrap(recoveryVisibleCellRects(controller, window: window).first { $0.primary == recoveryAnchor.primary })
            XCTAssertEqual(recovered.rect.minY, recoveryAnchor.rect.minY, accuracy: 1)
        }
    }

    @MainActor
    private func withRecoveryBannerGeometryFixture(
        size: CGSize,
        useForegroundScene: Bool = false,
        verify: (ChatPerformanceFixtureViewController, UIWindow) throws -> Void
    ) throws {
        let controller = ChatPerformanceFixtureViewController(descriptor: .init(scale: .small))
        let window: UIWindow
        let previousKeyWindow: UIWindow?
        if useForegroundScene {
            let deadline = Date().addingTimeInterval(5)
            while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
                  Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }, "Whole-window snapshots require a foreground scene")
            previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = scene.coordinateSpace.bounds
        } else {
            previousKeyWindow = nil
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.rootViewController = UINavigationController(rootViewController: controller)
        defer {
            controller.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        let deadline = Date().addingTimeInterval(5)
        while (controller.datasource.isEmpty || controller.showSkeletonObserver.value || controller.messagesCollectionView.visibleCells.isEmpty), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        window.layoutIfNeeded()
        XCTAssertEqual(controller.view.bounds.width, useForegroundScene ? window.bounds.width : size.width, accuracy: 1)
        XCTAssertFalse(controller.datasource.isEmpty)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertFalse(controller.messagesCollectionView.visibleCells.isEmpty)
        try verify(controller, window)
    }

    @MainActor
    private func scrollRecoveryGeometryFixture(_ controller: ChatViewController, fraction: CGFloat) {
        let collection = controller.messagesCollectionView
        let minimum = -collection.adjustedContentInset.top
        let maximum = max(minimum, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        collection.setContentOffset(CGPoint(x: 0, y: minimum + (maximum - minimum) * fraction), animated: false)
        collection.layoutIfNeeded()
    }

    @MainActor
    private func recoveryVisibleCellRects(
        _ controller: ChatViewController,
        window: UIWindow
    ) -> [(primary: String, rect: CGRect)] {
        let collection = controller.messagesCollectionView
        let viewport = collection.convert(collection.bounds, to: window).intersection(window.bounds)
        return collection.indexPathsForVisibleItems.compactMap { path in
            guard controller.datasource.indices.contains(path.section),
                  let cell = collection.cellForItem(at: path) else { return nil }
            let item = controller.datasource[path.section]
            guard !item.isFakeMessage else { return nil }
            switch item.kind {
            case .date(_), .unread(_), .initial(_): return nil
            default: break
            }
            let visibleRect = cell.convert(cell.bounds, to: window).intersection(viewport)
            guard !visibleRect.isNull, visibleRect.width > 0, visibleRect.height > 0 else { return nil }
            return (item.primary, visibleRect)
        }
    }

    @MainActor
    private func assertRecoveryBannerDoesNotCoverVisibleCells(
        _ controller: ChatViewController,
        window: UIWindow,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        controller.view.layoutIfNeeded()
        XCTAssertTrue(controller.messagesCollectionView.clipsToBounds,
            "Viewport intersection is valid only when actual cell drawing is clipped", file: file, line: line)
        assertNoChatArchiveFailureOverlay(controller, file: file, line: line)
        XCTAssertFalse(recoveryVisibleCellRects(controller, window: window).isEmpty,
            "Accepted messages must remain visible without a history-status overlay", file: file, line: line)
    }

    @MainActor
    func testOfflineArchiveShowsNetworkStatusWhileKeepingSkeleton() throws {
        let controller = ChatViewController()
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
        controller.refreshArchiveHistoryRecoveryPresentation()
        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
    }

    @MainActor
    func testOfflineArchiveRestoresCommittedMessagesAndShowsEdgeNetworkStatusWithoutAuthority() throws {
        let controller = try controllerWithCommittedMessage()
        let primaries = controller.datasource.map(\.primary)
        controller.timelineSession?.invalidateVerifiedScope()
        controller.archiveWindowCommittedCoverageGeneration = nil
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertTrue(controller.archiveHistoryFailureFallbackIsVisible)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canRequestTimelineBoundary(direction: .older))
        assertNoChatArchiveFailureOverlay(controller)
    }

    @MainActor
    func testOfflineRetryPreservesMessagesThroughLoadingAndPendingVerifiedApply() throws {
        let controller = try controllerWithCommittedMessage()
        let primaries = controller.datasource.map(\.primary)
        controller.timelineSession?.invalidateVerifiedScope()
        controller.archiveWindowCommittedCoverageGeneration = nil
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
        let incoming = try makeSnapshot(generation: 8)
        controller.archiveWindowState = .verified(incoming)
        controller.archiveWindowPendingSnapshot = incoming

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertTrue(controller.archiveHistoryFailureFallbackIsVisible)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        try installTimelineSession(on: controller, snapshot: incoming)
        controller.archiveWindowPendingSnapshot = nil
        controller.archiveWindowCommittedCoverageGeneration = 8
        controller.datasource = controller.mapDataset(dataset: controller.timelineSession?.snapshot.items ?? [])
        controller.setSkeletonVisible(false)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertFalse(controller.archiveHistoryFailureFallbackIsVisible)
    }

    @MainActor
    func testAccountOfflineIngressRetainsCurrentViewportIncludingPersistedLocalOutgoing() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "OfflineCurrentViewport-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let controller = try controllerWithCommittedMessage()
        let covered = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        let outgoing = message(primary: "visible-local-outgoing", archiveID: "20")
        outgoing.archivedId = ""
        outgoing.mamArchiveId = ""
        outgoing.messageId = outgoing.primary
        outgoing.outgoing = true
        outgoing.body = "Durably queued local outgoing content"
        outgoing.legacyBody = outgoing.body
        try realm.write { realm.add([covered, outgoing]) }
        controller.setSkeletonVisible(false)
        controller.applyChatDatasource(controller.mapDataset(dataset: [covered, outgoing]),
            mode: .fullReload(keepOffset: true), animated: false,
            suppressDefaultBottomScroll: true, presentationOwner: .archiveEngine)
        XCTAssertFalse(controller.timelineSession?.snapshot.items.contains { $0.primary == outgoing.primary } == true)
        controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation, locator: .latest,
            contextBefore: ArchivePageSizing.initial, contextAfter: 0, priority: .visibleIntegrity)
        controller.archiveWindowStateTask = Task {}

        controller.receiveArchiveWindowState(.skeleton(reason: .offline, target: .latest))
        let settled = expectation(description: "offline viewport remapping settles")
        controller.datasetMappingQueue.async { DispatchQueue.main.async { settled.fulfill() } }
        await fulfillment(of: [settled], timeout: 3)

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.contains { $0.primary == covered.primary })
        XCTAssertTrue(controller.datasource.contains { $0.primary == outgoing.primary },
            "Account-driven offline must capture the currently rendered local row, not an older retained subset")
        XCTAssertTrue(controller.archiveHistoryFailureVisibleSnapshot?.persistedPrimaries.contains(outgoing.primary) == true)
        XCTAssertNil(controller.timelineSession?.verifiedScope)
        XCTAssertNil(controller.archiveWindowCommittedCoverageGeneration)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        controller.stopArchiveEnginePresentationSubscription()
    }

    @MainActor
    func testColdLatestCacheFallbackCommitsAtLiveBottomWithoutArchiveAuthority() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "ColdLatestCacheBottom-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let rows = (0..<80).map { index in
            let row = message(primary: "cold-latest-\(index)", archiveID: "\(1000 + index)")
            row.messageId = "cold-message-\(index)"
            row.body = "Cached message \(index): this conversation must open at its newest visible message."
            row.legacyBody = row.body
            row.sentDate = row.date
            row.historyPositionOrdinal = Int64(index + 1)
            return row
        }
        try realm.write { realm.add(rows) }
        let controller = ChatViewController()
        controller.owner = conversation.owner; controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.ownerSender = Sender(id: conversation.owner, displayName: conversation.owner)
        controller.opponentSender = Sender(id: conversation.jid, displayName: conversation.jid)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.stopArchiveEnginePresentationSubscription()
        defer {
            controller.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        controller.archiveHistoryFailureVisibleSnapshot = nil
        controller.archiveHistoryFailureFallbackIsVisible = false
        controller.archiveHistoryFailureFallbackRequestID = nil
        controller.pendingOpenMessageRequest = nil
        controller.initialTargetFirstFrameContext = nil
        controller.applyChatDatasource([], mode: .fullReload(keepOffset: false), animated: false,
            suppressDefaultBottomScroll: true, presentationOwner: .archiveEngine)
        controller.archiveWindowIntent = .init(conversation: conversation, locator: .latest,
            contextBefore: ArchivePageSizing.initial, contextAfter: 0, priority: .visibleIntegrity)
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
        let published = expectation(description: "cold cached latest rows reach the hosted collection")
        published.assertForOverFulfill = false
        controller.datasourceDidSetForTests = { mapped in
            if mapped.contains(where: { $0.primary == rows.last?.primary && !$0.isFakeMessage }) { published.fulfill() }
        }

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
        await fulfillment(of: [published], timeout: 3)
        for _ in 0..<200 where controller.isChatDatasourceStructuralTransactionActive {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        controller.messagesCollectionView.layoutIfNeeded()

        let collection = controller.messagesCollectionView
        XCTAssertGreaterThan(collection.contentSize.height, collection.bounds.height * 2)
        let expectedBottom = max(-collection.adjustedContentInset.top,
            collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        XCTAssertEqual(collection.contentOffset.y, expectedBottom, accuracy: 0.5,
            "A cold latest fallback must not reveal the oldest row at the prior skeleton offset")
        XCTAssertTrue(controller.archiveHistoryFailureFallbackIsVisible)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
    }

    @MainActor
    func testRetainedCacheRecoveryKeepsExistingReadingViewport() throws {
        try withRecoveryBannerGeometryFixture(size: CGSize(width: 390, height: 844)) { controller, window in
            scrollRecoveryGeometryFixture(controller, fraction: 0.45)
            let beforeOffset = controller.messagesCollectionView.contentOffset.y
            let visible = recoveryVisibleCellRects(controller, window: window).sorted { $0.rect.minY < $1.rect.minY }
            let anchor = try XCTUnwrap(visible.dropFirst(visible.count / 2).first)
            let layout = try XCTUnwrap(controller.messagesCollectionView.collectionViewLayout as? MessagesCollectionViewFlowLayout)
            // This synthetic fixture has no archive state to retain from; give
            // recovery the actual accepted rendered window it must preserve.
            controller.archiveHistoryFailureVisibleSnapshot = .init(
                conversation: controller.chatTimelineConversationKey,
                items: controller.datasource, layouts: layout.cache.reuseSnapshot(), persistedPrimaries: [])
            controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)

            controller.setSkeletonVisible(true)
            window.layoutIfNeeded()
            controller.messagesCollectionView.layoutIfNeeded()

            let after = try XCTUnwrap(recoveryVisibleCellRects(controller, window: window).first { $0.primary == anchor.primary })
            XCTAssertEqual(controller.messagesCollectionView.contentOffset.y, beforeOffset, accuracy: 0.5)
            XCTAssertEqual(after.rect.minY, anchor.rect.minY, accuracy: 1)
            XCTAssertFalse(controller.showSkeletonObserver.value)
            XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        }
    }

    @MainActor
    func testColdOfflineEncryptedArchiveShowsOnlyScopedAcceptedRowsWithoutArchiveAuthority() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "OfflineArchiveVisibility-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let accepted = message(primary: "accepted-offline", archiveID: "10")
        accepted.conversationType = .omemo
        accepted.body = "Accepted cached encrypted conversation content"
        accepted.legacyBody = accepted.body
        let wrongType = message(primary: "regular-same-peer", archiveID: "20")
        let wrongPeer = message(primary: "other-peer", archiveID: "30")
        wrongPeer.conversationType = .omemo
        wrongPeer.opponent = "another@example.org"
        let wrongOwner = message(primary: "other-owner", archiveID: "40")
        wrongOwner.conversationType = .omemo
        wrongOwner.owner = "another-owner@example.org"
        let hidden = message(primary: "hidden-offline", archiveID: "50")
        hidden.conversationType = .omemo
        hidden.isLocallyHiddenByReport = true
        let expired = message(primary: "expired-offline", archiveID: "60")
        expired.conversationType = .omemo
        expired.autoDeleteExpiresAt = 1
        try realm.write { realm.add([accepted, wrongType, wrongPeer, wrongOwner, hidden, expired]) }
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = .omemo
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.messagesCollectionView.messagesDataSource = controller
        controller.messagesCollectionView.dataSource = controller
        controller.xabberInputView = ModernXabberInputView(frame: CGRect(x: 0, y: 800, width: 390, height: 44))
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
        let published = expectation(description: "scoped persisted offline row reaches UIKit")
        controller.datasourceDidSetForTests = { rows in
            if rows.contains(where: { $0.primary == accepted.primary }) { published.fulfill() }
        }

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
        await fulfillment(of: [published], timeout: 2)

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.archiveHistoryFailureFallbackIsVisible)
        let realPrimaries = controller.datasource.filter {
            if case .date = $0.kind { return false }
            return !$0.isFakeMessage
        }.map(\.primary)
        XCTAssertEqual(realPrimaries, [accepted.primary])
        XCTAssertNil(controller.timelineSession?.verifiedScope)
        XCTAssertNil(controller.archiveWindowCommittedCoverageGeneration)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canRequestTimelineBoundary(direction: .older))
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
    }

    @MainActor
    func testArchiveFailureShowsNeutralPendingStatusWithoutGenericFailureOverlay() throws {
        let controller = ChatViewController()
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.archiveWindowState = .retryableFailure(
            .init(message: "private diagnostic", retryCount: 8, canRetry: false), target: .latest)
        controller.showNeutralArchivePendingStateIfNeeded()
        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertFalse(controller.archiveHistoryPendingLabel.isHidden)
        XCTAssertEqual(controller.archiveHistoryPendingLabel.text,
            L10n.text("chat__history__not_loaded_yet", fallback: "Messages aren’t loaded yet"))
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
    }

    @MainActor
    func testRetryableArchiveFailureDoesNotCoverPreviouslyCommittedMessagesWithSkeleton() throws {
        let controller = try controllerWithCommittedMessage()
        let retainedPrimaries = controller.datasource.map(\.primary)
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true),
            target: .latest
        )

        controller.setSkeletonVisible(true)

        XCTAssertFalse(controller.showSkeletonObserver.value,
            "An archive error must not replace already committed messages with an empty skeleton")
        XCTAssertEqual(controller.datasource.map(\.primary), retainedPrimaries)
        XCTAssertEqual(controller.timelineSession?.snapshot.items.map(\.primary), ["p10"])
        XCTAssertEqual(controller.archiveWindowCommittedCoverageGeneration, 7)
    }

    @MainActor
    func testArchiveFailureLeavesRetainedMessagesAndCollectionInsetsUndisturbed() throws {
        let controller = try controllerWithCommittedMessage()
        controller.updateChatCollectionInsets()
        let originalTopInset = controller.messagesCollectionView.contentInset.top
        controller.archiveWindowState = .retryableFailure(
            .init(message: "private diagnostic", retryCount: 8, canRetry: false), target: .latest)
        controller.refreshArchiveHistoryRecoveryPresentation()
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertFalse(controller.datasource.isEmpty)
        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertEqual(controller.messagesCollectionView.contentInset.top, originalTopInset)
    }

    @MainActor
    func testPendingExactTargetRetainsExistingTimelineWithoutCompletingTheTarget() throws {
        for reason: ArchiveSkeletonReason in [.opening, .loadingTarget, .staleFingerprint, .unverifiedCoverage, .boundaryGap] {
            let controller = try controllerWithCommittedMessage()
            let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "200"))
            let request = ChatOpenMessageRequest(chatJid: conversation.jid, owner: conversation.owner,
                conversationType: conversation.conversationType,
                anchor: .init(messagePrimary: "requested-target", archivedId: "requested-stanza",
                    archiveCursor: cursor, messageId: nil, authorId: nil, bodyFingerprint: nil, sourceDate: nil),
                highlight: false, markReadOnVisible: false, source: .directOpenAtMessage)
            controller.pendingOpenMessageRequest = request
            controller.archiveWindowTargetOpenRequest = request
            var completed = 0
            controller.initialTargetFirstFrameContext = .init(request: request) { completed += 1 }
            controller.isPreparingStackedNavigationPresentation = true
            controller.archiveWindowState = .skeleton(reason: reason, target: .archiveID(cursor))
            controller.timelineSession?.invalidateVerifiedScope()
            controller.archiveWindowCommittedCoverageGeneration = nil
            let currentPrimaries = controller.datasource.map(\.primary)

            controller.setSkeletonVisible(true)
            _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()

            XCTAssertFalse(controller.showSkeletonObserver.value, "\(reason)")
            XCTAssertEqual(controller.datasource.map(\.primary), currentPrimaries, "\(reason)")
            XCTAssertNil(controller.committedTimelineScope())
            XCTAssertFalse(controller.archiveHistoryFailureFallbackIsVisible)
            XCTAssertEqual(controller.initialTargetFirstFrameContext?.request, request)
            XCTAssertEqual(completed, 0, "Cached content at another row cannot finish this target's navigation")
        }
    }

    @MainActor
    func testPendingExactTargetOpeningDeadlineKeepsPreparationWithoutSkeleton() throws {
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.ownerSender = Sender(id: conversation.owner, displayName: conversation.owner)
        controller.opponentSender = Sender(id: conversation.jid, displayName: conversation.jid)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.stopArchiveEnginePresentationSubscription()
        defer {
            controller.performTerminalChatResourceTeardownForTesting()
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        controller.archiveHistoryFailureVisibleSnapshot = nil
        controller.archiveHistoryFailureFallbackIsVisible = false
        controller.archiveHistoryFailureFallbackRequestID = nil
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "200"))
        let request = ChatOpenMessageRequest(chatJid: conversation.jid, owner: conversation.owner,
            conversationType: conversation.conversationType,
            anchor: .init(messagePrimary: "requested-target", archivedId: "requested-stanza",
                archiveCursor: cursor, messageId: nil, authorId: nil, bodyFingerprint: nil, sourceDate: nil),
            highlight: false, markReadOnVisible: false, source: .directOpenAtMessage)
        controller.pendingOpenMessageRequest = request
        controller.archiveWindowTargetOpenRequest = request
        controller.archiveWindowIntent = .init(conversation: conversation, locator: .archiveID(cursor),
            contextBefore: 40, contextAfter: 40, priority: .target)
        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .archiveID(cursor))
        var completed = 0
        controller.initialTargetFirstFrameContext = .init(request: request) { completed += 1 }
        controller.setSkeletonVisible(true)
        XCTAssertTrue(controller.commitArchiveEngineOpeningSkeletonSynchronously())
        XCTAssertTrue(controller.datasource.isEmpty)
        let intentID = controller.archiveWindowIntent?.id
        let preparation = try XCTUnwrap(controller.initialTargetFirstFrameContext)
        controller.refreshArchiveHistoryRecoveryPresentation()
        XCTAssertNotNil(controller.archiveOpeningWaitToken, "The actual opening timer must be installed before expiry")

        controller.expireArchiveOpeningWaitForTesting()
        controller.expireArchiveOpeningWaitForTesting()
        controller.setSkeletonVisible(true)
        XCTAssertTrue(controller.commitArchiveEngineOpeningSkeletonSynchronously())

        XCTAssertTrue(controller.archiveOpeningWaitExpired)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.isEmpty)
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertEqual(controller.initialTargetFirstFrameContext?.request, request)
        XCTAssertTrue(controller.initialTargetFirstFrameContext === preparation)
        XCTAssertEqual(controller.archiveWindowIntent?.id, intentID)
        XCTAssertEqual(completed, 0)
        controller.stopArchiveEnginePresentationSubscription()
    }

    @MainActor
    func testPendingExactTargetOfflineOrTerminalFailureStillAllowsAcceptedCachedContent() throws {
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "200"))
        for state: ArchiveWindowState in [
            .skeleton(reason: .offline, target: .archiveID(cursor)),
            .retryableFailure(.init(message: "timeout", retryCount: 1, canRetry: true), target: .archiveID(cursor))
        ] {
            let controller = try controllerWithCommittedMessage()
            let primaries = controller.datasource.map(\.primary)
            let request = ChatOpenMessageRequest(chatJid: conversation.jid, owner: conversation.owner,
                conversationType: conversation.conversationType,
                anchor: .init(messagePrimary: "requested-target", archivedId: "requested-stanza",
                    archiveCursor: cursor, messageId: nil, authorId: nil, bodyFingerprint: nil, sourceDate: nil),
                highlight: false, markReadOnVisible: false, source: .directOpenAtMessage)
            controller.pendingOpenMessageRequest = request
            controller.archiveWindowTargetOpenRequest = request
            controller.archiveWindowState = state
            controller.timelineSession?.invalidateVerifiedScope()
            controller.archiveWindowCommittedCoverageGeneration = nil

            controller.setSkeletonVisible(true)

            XCTAssertFalse(controller.showSkeletonObserver.value)
            XCTAssertEqual(controller.datasource.map(\.primary), primaries)
            XCTAssertTrue(controller.archiveHistoryFailureFallbackIsVisible)
            XCTAssertEqual(controller.pendingOpenMessageRequest, request)
            XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        }
    }

    @MainActor
    func testAutomaticRetryKeepsFailureFallbackMessagesVisibleUntilVerifiedContentCommits() throws {
        let controller = try controllerWithCommittedMessage()
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 1, canRetry: true), target: .latest)
        controller.setSkeletonVisible(true)
        let primaries = controller.datasource.map(\.primary)
        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
        controller.timelineSession?.invalidateVerifiedScope()
        controller.archiveWindowCommittedCoverageGeneration = nil

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        XCTAssertNil(controller.committedTimelineScope())
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 2, canRetry: true), target: .latest)
        controller.setSkeletonVisible(true)
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
    }

    @MainActor
    func testRetryVerifiedResponseKeepsFailureFallbackVisibleUntilItsUIKitCommit() throws {
        let controller = try controllerWithCommittedMessage()
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 1, canRetry: true), target: .latest)
        controller.setSkeletonVisible(true)
        controller.timelineSession?.invalidateVerifiedScope()
        controller.archiveWindowCommittedCoverageGeneration = nil
        let primaries = controller.datasource.map(\.primary)
        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
        controller.setSkeletonVisible(true)
        let incoming = try makeSnapshot(generation: 8)
        controller.archiveWindowState = .verified(incoming)
        controller.archiveWindowPendingSnapshot = incoming

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.datasource.map(\.primary), primaries)
        XCTAssertTrue(controller.archiveHistoryFailureFallbackIsVisible)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        try installTimelineSession(on: controller, snapshot: incoming)
        controller.archiveWindowPendingSnapshot = nil
        controller.archiveWindowCommittedCoverageGeneration = 8
        controller.datasource = controller.mapDataset(dataset: controller.timelineSession?.snapshot.items ?? [])
        controller.setSkeletonVisible(false)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertFalse(controller.archiveHistoryFailureFallbackIsVisible,
            "Only the actual winning verified UIKit commit ends visibility fallback mode")
    }

    @MainActor
    func testArchiveFailureRestoresCommittedMessagesAfterLoadingInvalidatesArchiveScope() throws {
        let controller = try controllerWithCommittedMessage()
        let retainedPrimaries = controller.datasource.map(\.primary)
        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
        controller.archiveWindowCommittedCoverageGeneration = nil
        controller.timelineSession?.invalidateVerifiedScope()
        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
        XCTAssertEqual(controller.datasource.map(\.primary), retainedPrimaries)
        XCTAssertFalse(controller.showSkeletonObserver.value,
            "Opening refresh must retain committed messages without waiting for its failure")
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true),
            target: .latest
        )

        controller.setSkeletonVisible(true)

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(controller.datasource.map(\.primary), retainedPrimaries)
        XCTAssertNil(controller.timelineSession?.verifiedScope,
            "Visibility recovery must not recreate an archive proof")
        XCTAssertNil(controller.archiveWindowCommittedCoverageGeneration)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canRequestTimelineBoundary(direction: .older))
    }

    @MainActor
    func testColdArchiveFailureShowsOnlyPersistedMessagesForItsConversationWithoutArchiveAuthority() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "ArchiveErrorFallback-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let retained = message(primary: "cached-same-chat", archiveID: "10")
        retained.messageId = retained.primary
        retained.body = "Previously accepted plaintext from local history"
        retained.legacyBody = retained.body
        let otherChat = message(primary: "cached-other-chat", archiveID: "20")
        otherChat.opponent = "different@example.org"
        otherChat.body = "Another conversation"
        let otherOwner = message(primary: "cached-other-owner", archiveID: "30")
        otherOwner.owner = "different-owner@example.org"
        otherOwner.body = "Another account"
        let otherType = message(primary: "cached-other-type", archiveID: "40")
        otherType.conversationType = .omemo
        otherType.body = "Another conversation type"
        let deleted = message(primary: "cached-deleted", archiveID: "50")
        deleted.isDeleted = true
        deleted.body = "Deleted content"
        try realm.write { realm.add([retained, otherChat, otherOwner, otherType, deleted]) }
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.messagesCollectionView.messagesDataSource = controller
        controller.xabberInputView = ModernXabberInputView(frame: CGRect(x: 0, y: 800, width: 390, height: 44))
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "protocol failure", retryCount: 1, canRetry: false),
            target: .latest
        )

        let presented = expectation(description: "previously persisted messages become visible on archive error")
        controller.datasourceDidSetForTests = { items in
            if items.contains(where: { $0.primary == retained.primary }) { presented.fulfill() }
        }
        controller.setSkeletonVisible(true)
        await fulfillment(of: [presented], timeout: 3)
        controller.datasourceDidSetForTests = nil

        XCTAssertFalse(controller.showSkeletonObserver.value)
        let realPrimaries = controller.datasource.filter { item in
            if case .date = item.kind { return false }
            return !item.isFakeMessage
        }.map(\.primary)
        XCTAssertEqual(realPrimaries, [retained.primary])
        XCTAssertNil(controller.timelineSession?.verifiedScope)
        XCTAssertNil(controller.archiveWindowCommittedCoverageGeneration)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canRequestTimelineBoundary(direction: .older))
        guard case .retryableFailure? = controller.archiveWindowState else {
            return XCTFail("Showing accepted local plaintext must not publish a fresh verified archive state")
        }
    }

    @MainActor
    func testCommittedLiveMessageRemainsVisibleAfterReplacementTargetFailure() throws {
        let controller = try controllerWithCommittedMessage()
        let first = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        let live = message(primary: "p20", archiveID: "20")
        live.messageId = "live-message"
        live.body = "New authenticated live content"
        live.legacyBody = live.body
        let store = ChatArchiveBoundaryDecisionStore(items: [first, live])
        let session = makeTimelineSession(store: store)
        controller.timelineSession = session
        let initial = try makeSnapshot(generation: 7)
        _ = try XCTUnwrap(session.installArchiveEngineVerifiedWindow(initial))
        let intent = ArchiveWindowIntent(conversation: conversation, locator: .latest,
            contextBefore: ArchivePageSizing.initial, contextAfter: 0, priority: .target)
        controller.archiveWindowIntent = intent
        let latest = ArchiveWindowSnapshot(messagePrimaryIDs: ["p10", "p20"], target: .latest,
            verifiedSegment: try makeSegment(oldest: "10", newest: "20"), coverageGeneration: 8,
            freshnessToken: .sessionMAM(connectionGeneration: 1, queryID: "live-8"))
        let admission = ArchiveLiveEdgeAdmission(conversation: conversation, primaryID: "p20",
            latestWindow: latest, presentationIntent: intent.semanticDescriptor)
        let prepared = try XCTUnwrap(session.prepareArchiveLiveEdgeAdmission(admission))
        let committed = try XCTUnwrap(session.commitPreparedArchiveLiveEdgeAdmission(prepared))
        controller.archiveWindowPendingLiveEdgeAdmission = admission
        controller.applyChatDatasource(controller.mapDataset(dataset: committed.snapshot.items),
            mode: .fullReload(keepOffset: true), animated: false, suppressDefaultBottomScroll: true,
            presentationOwner: .archiveEngine)
        controller.finishCommittedArchiveLiveEdgeAdmission(admission, committed: committed, session: session)
        XCTAssertTrue(controller.datasource.contains { $0.primary == "p20" })
        XCTAssertEqual(controller.archiveWindowCommittedCoverageGeneration, 8)
        XCTAssertTrue(controller.archiveHistoryFailureVisibleSnapshot?.items.contains { $0.primary == "p20" } == true)

        _ = controller.submitArchiveEngineLatestTarget()
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 1, canRetry: true), target: .latest)
        controller.setSkeletonVisible(true)

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(Set(controller.datasource.filter { !$0.isFakeMessage }.map(\.primary)).intersection(["p10", "p20"]),
            ["p10", "p20"], "The failure must retain every message in the last winning UIKit commit")
        XCTAssertTrue(controller.datasource.contains { $0.primary == "p20" })
        XCTAssertNil(controller.committedTimelineScope())
    }

    @MainActor
    func testArchiveFailureDoesNotRevealRetainedMessagesFromAnotherConversation() throws {
        let controller = try controllerWithCommittedMessage()
        controller.jid = "different@example.org"
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true),
            target: .latest
        )

        controller.setSkeletonVisible(true)

        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.isEmpty,
            "Keeping messages on error must not leak the previous conversation's presentation")
    }

    @MainActor
    func testRetainedArchiveErrorPresentationDoesNotReviveDeletedHiddenOrExpiredMessages() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        defer { Realm.Configuration.defaultConfiguration = previous }
        for mutation in ["delete", "hide", "expire"] {
            Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "RetainedVisibility-\(mutation)-\(UUID())")
            let realm = try WRealm.safe()
            let controller = try controllerWithCommittedMessage()
            let item = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
            try realm.write { realm.add(item) }
            controller.setSkeletonVisible(false)
            controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
            controller.timelineSession?.invalidateVerifiedScope()
            controller.archiveWindowCommittedCoverageGeneration = nil
            controller.setSkeletonVisible(true)
            _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
            try realm.write {
                switch mutation {
                case "delete": realm.delete(item)
                case "hide": item.isLocallyHiddenByReport = true
                default: item.autoDeleteExpiresAt = 1
                }
            }
            controller.archiveWindowState = .retryableFailure(
                ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true), target: .latest
            )

            controller.setSkeletonVisible(true)
            let settled = expectation(description: "fallback mapping settles before changing Realm configuration")
            controller.datasetMappingQueue.async { DispatchQueue.main.async { settled.fulfill() } }
            await fulfillment(of: [settled], timeout: 3)

            XCTAssertFalse(controller.datasource.contains { $0.primary == "p10" },
                "An archive error must not revive \(mutation) content from a retained rendering")
            XCTAssertNil(controller.committedTimelineScope())
        }
    }

    func testUnresolvedDirectOpenReferenceDoesNotInventCurrentTime() throws {
        let request = try XCTUnwrap(ChatOpenMessageRequest.openAtMessage(
            jid: conversation.jid, owner: conversation.owner,
            conversationType: conversation.conversationType, stanzaId: "opaque-server-reference"
        ))
        XCTAssertNil(request.anchor.sourceDate)
        XCTAssertNil(request.anchor.archiveCursor)
        XCTAssertEqual(request.anchor.archivedId, "opaque-server-reference")
    }

    @MainActor
    func testUnresolvedPinnedReferenceDoesNotInventCurrentTime() throws {
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        let request = try XCTUnwrap(controller.pinnedMessageOpenRequest(archivedId: "missing-pinned-reference"))
        XCTAssertNil(request.anchor.sourceDate)
        XCTAssertNil(request.anchor.archiveCursor)
    }

    func testInitialUnreadBoundaryDoesNotInventTimestampFromProtocolID() throws {
        for boundary in ["1711283295000000", "1"] {
            let state = ChatInitialPositionPolicy.ChatState(
                owner: conversation.owner, jid: conversation.jid,
                conversationType: conversation.conversationType,
                unread: 1, syncUnreadCount: 1, syncUnreadAfterId: boundary,
                lastReadId: boundary, lastMessageId: "last-message",
                syncSnapshotLastArchiveId: "snapshot-last",
                messageDate: Date(timeIntervalSince1970: 42),
                savedPosition: nil, savedAtLastMessageId: nil,
                savedAtSnapshotLastArchiveId: nil
            )
            guard case .open(let request) = ChatInitialPositionPolicy.decision(for: state, explicitRequest: nil) else {
                return XCTFail("Expected exact unread-boundary navigation")
            }
            XCTAssertEqual(request.anchor.archivedId, boundary)
            XCTAssertEqual(request.targetResolution, .firstIncomingAfterBoundary(boundary))
            XCTAssertNil(request.anchor.sourceDate,
                "A raw protocol ID and unrelated conversation date are not message timestamp sources")
            XCTAssertNil(request.anchor.archiveCursor,
                "A protocol ID alone must not be promoted to a MAM cursor")
        }
    }

    @MainActor
    func testScrollDownUnreadBoundaryUsesScopedPersistedMAMCursorWithoutInventingTime() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "UnreadMAMCursor-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let boundary = message(primary: "read-boundary", archiveID: "99")
        boundary.mamArchiveId = "uid-boundary"
        boundary.outgoing = true
        let firstIncoming = message(primary: "first-incoming", archiveID: "100")
        firstIncoming.mamArchiveId = "uid-next"
        try realm.write { realm.add([boundary, firstIncoming]) }
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType

        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "99")

        XCTAssertEqual(request.anchor.archivedId, "99")
        XCTAssertEqual(request.targetResolution, .firstIncomingAfterBoundary("99"))
        XCTAssertEqual(request.anchor.archiveCursor, ArchiveCursor(rawValue: "uid-boundary"),
            "Resolve the boundary itself; using uid-next would skip the first unread incoming row")
        XCTAssertNil(request.anchor.sourceDate)
    }

    @MainActor
    func testMentionHintDoesNotInventTimeOrBorrowLastChatMessageDate() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "UnknownMentionTime-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let controller = try controllerWithCommittedMessage()
        controller.conversationType = .group
        let chat = LastChatsStorageItem()
        chat.primary = LastChatsStorageItem.genPrimary(jid: controller.jid, owner: controller.owner, conversationType: .group)
        chat.owner = controller.owner
        chat.jid = controller.jid
        chat.mentionId = "opaque-mention"
        chat.messageDate = Date(timeIntervalSince1970: 1_700_000_000)
        try realm.write { realm.add(chat) }

        controller.rebuildUnreadMentionItems()

        let item = try XCTUnwrap(controller.unreadMentionItems.first)
        XCTAssertEqual(item.archivedId, "opaque-mention")
        XCTAssertEqual(item.date, Date(timeIntervalSince1970: 0),
            "A reference-only hint has no message timestamp of its own")
    }

    @MainActor
    func testMentionNavigationWithUnknownTimeKeepsOnlyProtocolReference() throws {
        let controller = try controllerWithCommittedMessage()
        controller.conversationType = .group
        controller.timelineInteractionState.unlock()
        controller.isNavigationTransitionActive = true
        let target = ChatUnreadMentionNavigationTarget(notificationPrimary: nil, messagePrimary: nil,
            archivedId: "opaque-mention", messageId: nil, authorId: nil,
            date: Date(timeIntervalSince1970: 0), observerIndex: nil)

        controller.navigateToUnreadMention(target, direction: .up)

        let request = try XCTUnwrap(controller.pendingOpenMessageRequest)
        XCTAssertEqual(request.anchor.archivedId, "opaque-mention")
        XCTAssertNil(request.anchor.sourceDate)
    }

    @MainActor
    func testUnreadBoundaryCannotBorrowAnotherConversationsMAMCursor() throws {
        let controller = try controllerWithCommittedMessage()
        let firstIncoming = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        firstIncoming.archivedId = "100"
        firstIncoming.mamArchiveId = "900"
        controller.jid = "different@example.org"

        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "99")

        XCTAssertNil(request.anchor.archiveCursor)
        XCTAssertNil(request.anchor.sourceDate)
    }

    @MainActor
    func testNewArchiveAttemptHidesOfflineStatusWithoutShowingSkeleton() throws {
        let controller = ChatViewController()
        let rootView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.view = rootView
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)
        controller.showNeutralArchivePendingStateIfNeeded()
        XCTAssertFalse(controller.archiveHistoryPendingLabel.isHidden)

        controller.archiveWindowState = .skeleton(reason: .loadingTarget, target: .latest)
        controller.setSkeletonVisible(true)

        assertNoChatArchiveFailureOverlay(controller)
        XCTAssertTrue(controller.archiveHistoryPendingLabel.isHidden)
        XCTAssertFalse(controller.showSkeletonObserver.value)
    }

    @MainActor
    func testLocalUnreadBoundarySubmissionUsesFirstUnreadLocator() throws {
        let controller = try controllerWithCommittedMessage()
        let boundary = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        boundary.archivedId = "opaque-read-boundary"
        boundary.mamArchiveId = "2002"
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: boundary.archivedId)
        controller.pendingOpenMessageRequest = request
        let previousUsers = AccountManager.shared.users
        let account = Account(jid: conversation.owner, queue: DispatchQueue(label: "LocalUnreadBoundarySubmission"))
        AccountManager.shared.users = [account]
        defer {
            controller.stopArchiveEnginePresentationSubscription()
            account.messages.updateSendingMessagesTimer?.invalidate()
            account.messages.updateSendingMessagesTimer = nil
            AccountManager.shared.users = previousUsers
        }

        _ = controller.submitArchiveEngineTarget(request)

        XCTAssertEqual(controller.archiveWindowIntent?.locator, .firstUnread(after: try XCTUnwrap(ArchiveCursor(rawValue: "2002"))),
            "The persisted cursor identifies the read boundary; the requested target is the following incoming row")
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
    }

    @MainActor
    func testInitialLocalUnreadBoundaryUsesFirstUnreadLocatorBeforeSubscription() throws {
        let controller = try controllerWithCommittedMessage()
        let boundary = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        boundary.archivedId = "opaque-read-boundary"
        boundary.mamArchiveId = "2002"
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: boundary.archivedId)
        controller.pendingOpenMessageRequest = request
        defer { controller.stopArchiveEnginePresentationSubscription() }

        controller.startArchiveEnginePresentationIfNeeded()

        XCTAssertEqual(controller.archiveWindowIntent?.locator, .firstUnread(after: try XCTUnwrap(ArchiveCursor(rawValue: "2002"))))
    }

    @MainActor
    func testMatchingAuthoritativeEmptyUnreadTargetTerminatesWithoutResubmittingBoundary() throws {
        let controller = try controllerWithCommittedMessage()
        let boundary = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        boundary.archivedId = "opaque-read-boundary"
        boundary.mamArchiveId = "2002"
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: boundary.archivedId)
        controller.pendingOpenMessageRequest = request
        var observedAction: ChatAuthoritativeEmptyPendingTargetAction?
        controller.authoritativeEmptyPendingTargetActionObserverForTests = { observedAction = $0 }

        _ = controller.resolvePendingOpenMessageRequestAfterAuthoritativeEmpty(
            target: .firstUnread(after: try XCTUnwrap(ArchiveCursor(rawValue: "2002"))))

        XCTAssertEqual(observedAction, .failTargetMissing,
            "An authoritative empty result for this exact unread locator is terminal, not a disjoint archive-ID retry")
    }

    @MainActor
    func testUnreadTargetDoesNotFallBackToBoundaryWhenOnlyOutgoingRowsFollowIt() throws {
        let controller = try controllerWithCommittedMessage()
        let boundary = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        boundary.archivedId = "opaque-read-boundary"
        boundary.mamArchiveId = "2002"
        let outgoing = message(primary: "outgoing-after-boundary", archiveID: "2003")
        outgoing.messageId = "outgoing-after-boundary"
        outgoing.body = "Outgoing after read boundary"
        outgoing.legacyBody = outgoing.body
        outgoing.outgoing = true
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: boundary.archivedId)
        let rows = controller.mapDataset(dataset: [boundary, outgoing])

        XCTAssertNil(ChatLoadedMessageNavigationPolicy.index(in: rows, for: request),
            "Missing first incoming target must keep resolution pending, never position the read boundary itself")
    }

    @MainActor
    func testSavedVisiblePositionResolvesPersistedMAMCursorInsteadOfTimestamp() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "SavedVisiblePositionCursor-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let stored = message(primary: "saved-primary", archiveID: "2002")
        stored.archivedId = "opaque-saved-message"
        stored.messageId = "saved-message"
        try realm.write { realm.add(stored) }
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        let request = ChatOpenMessageRequest(chatJid: conversation.jid, owner: conversation.owner,
            conversationType: conversation.conversationType,
            anchor: .init(messagePrimary: stored.primary, archivedId: stored.mamArchiveId,
                messageId: stored.messageId, authorId: nil, bodyFingerprint: nil,
                sourceDate: Date(timeIntervalSince1970: 99)),
            highlight: false, markReadOnVisible: false, source: .savedVisiblePosition)

        let resolved = controller.resolvedArchiveAnchor(for: request)

        XCTAssertEqual(resolved.archiveCursor, ArchiveCursor(rawValue: stored.mamArchiveId))
        XCTAssertEqual(ChatAnchorArchiveLocatorPolicy.locator(for: resolved), .archiveID(try XCTUnwrap(ArchiveCursor(rawValue: "2002"))),
            "The saved row's owned cursor must select archive context even when timestamps are skewed")
        XCTAssertNil(request.anchor.archiveCursor, "Resolution must not mutate the pending request identity")
        XCTAssertNil(controller.timelineSession?.verifiedScope, "Persisted identity is not current archive coverage")
    }

    @MainActor
    func testSavedVisiblePositionCannotBorrowForeignHiddenOrMismatchedStoredCursor() throws {
        for invalid in ["owner", "peer", "type", "messageID", "deleted", "hidden", "tombstone", "expired"] {
            let previous = Realm.Configuration.defaultConfiguration
            Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "SavedVisiblePositionInvalid-\(invalid)-\(UUID())")
            defer { Realm.Configuration.defaultConfiguration = previous }
            let realm = try WRealm.safe()
            let stored = message(primary: "saved-primary", archiveID: "2002")
            stored.messageId = "saved-message"
            switch invalid {
            case "owner": stored.owner = "foreign@example.org"
            case "peer": stored.opponent = "foreign@example.org"
            case "type": stored.conversationType = .group
            case "messageID": stored.messageId = "another-message"
            case "deleted": stored.isDeleted = true
            case "hidden": stored.isLocallyHiddenByReport = true
            case "tombstone": stored.deleteState = .autoDeleted
            default: stored.autoDeleteExpiresAt = 1
            }
            try realm.write { realm.add(stored) }
            let controller = ChatViewController()
            controller.owner = conversation.owner
            controller.jid = conversation.jid
            controller.conversationType = conversation.conversationType
            let request = ChatOpenMessageRequest(chatJid: conversation.jid, owner: conversation.owner,
                conversationType: conversation.conversationType,
                anchor: .init(messagePrimary: "saved-primary", archivedId: "2002",
                    messageId: "saved-message", authorId: nil, bodyFingerprint: nil,
                    sourceDate: Date(timeIntervalSince1970: 99)),
                highlight: false, markReadOnVisible: false, source: .savedVisiblePosition)

            XCTAssertEqual(controller.resolvedArchiveAnchor(for: request), request.anchor, invalid)
        }
    }

    @MainActor
    func testRemoteUnreadReferenceUsesResolvedBoundaryExclusivelyWithoutInventingTime() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "2002"))

        let result = controller.completeArchiveReferenceResolution(
            cursor, request: request, resolutionID: resolution, expectedIntentID: intent
        )

        XCTAssertEqual(result?.locator, .firstUnread(after: cursor))
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertNil(request.anchor.sourceDate)
        XCTAssertNil(controller.committedTimelineScope(), "Resolving an identity must not create archive coverage")
    }

    @MainActor
    func testMissingRemoteReferenceFallsBackToLatestAndCompletesPreparationOnlyAfterContentCommit() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        var preparationFinished = false
        controller.isPreparingStackedNavigationPresentation = true
        controller.initialTargetFirstFrameContext = ChatInitialTargetFirstFrameContext(request: request) {
            preparationFinished = true
        }

        let result = controller.completeArchiveReferenceResolution(
            nil, request: request, resolutionID: resolution, expectedIntentID: intent
        )

        XCTAssertEqual(result?.locator, .latest)
        XCTAssertNil(controller.pendingOpenMessageRequest)
        XCTAssertFalse(preparationFinished, "A terminal lookup must not release navigation onto an empty skeleton")
        controller.finishUnavailableArchiveTargetPreparationIfNeeded()
        XCTAssertFalse(preparationFinished)
        let snapshot = try makeSnapshot(generation: 7)
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 7
        try installTimelineSession(on: controller, snapshot: snapshot)
        controller.datasource = controller.mapDataset(dataset: controller.timelineSession?.snapshot.items ?? [])
        controller.setSkeletonVisible(false)
        XCTAssertTrue(preparationFinished, "A committed normal latest page must release the unavailable target")
        XCTAssertFalse(controller.isPreparingStackedNavigationPresentation)
    }

    @MainActor
    func testRemoteReferenceResultCannotReplaceAnotherConversation() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        controller.jid = "other@example.org"

        XCTAssertNil(controller.completeArchiveReferenceResolution(
            ArchiveCursor(rawValue: "2002"), request: request,
            resolutionID: resolution, expectedIntentID: intent
        ))
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertEqual(controller.archiveWindowIntent?.id, intent)
    }

    @MainActor
    func testLateRemoteReferenceResultCannotClearNewerTarget() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        let newer = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "8002")
        controller.pendingOpenMessageRequest = newer

        XCTAssertNil(controller.completeArchiveReferenceResolution(
            nil, request: request, resolutionID: resolution, expectedIntentID: intent
        ))
        XCTAssertEqual(controller.pendingOpenMessageRequest, newer)
        XCTAssertEqual(controller.archiveWindowIntent?.id, intent)
    }

    @MainActor
    func testTransientReferenceFailureRetainsTargetAndVisibleMessagesWithoutReadAuthority() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)

        XCTAssertTrue(controller.failArchiveReferenceResolution(
            .timeout, request: request, resolutionID: resolution, expectedIntentID: intent
        ))

        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.contains { $0.primary == "p10" })
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        guard case .retryableFailure(let failure, _)? = controller.archiveWindowState else {
            return XCTFail("A transient resolver failure must leave a retryable visible state")
        }
        XCTAssertTrue(failure.canRetry)
    }

    @MainActor
    func testInvalidInitialUnreadReferenceFallsBackToVerifiedLatest() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        controller.isPreparingStackedNavigationPresentation = true
        controller.initialTargetFirstFrameContext = ChatInitialTargetFirstFrameContext(request: request) {
            XCTFail("The unresolved reference cannot finish navigation")
        }

        let latest = controller.recoverInitialUnreadFromInvalidArchiveReference(
            .protocolViolation, request: request, resolutionID: resolution, expectedIntentID: intent
        )

        XCTAssertEqual(latest?.locator, .latest)
        XCTAssertNil(controller.pendingOpenMessageRequest)
        XCTAssertNil(controller.archiveReferenceResolutionID)
        XCTAssertTrue(controller.archiveUnavailableTargetFirstFrameContext?.isAwaitingPreparationCompletion == true)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertNil(controller.recoverInitialUnreadFromInvalidArchiveReference(
            .protocolViolation, request: request, resolutionID: resolution, expectedIntentID: intent
        ))
    }

    @MainActor
    func testInvalidUnreadReferenceAfterOpeningPreservesReadingPosition() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        let visiblePrimaries = controller.datasource.map(\.primary)

        XCTAssertNil(controller.recoverInitialUnreadFromInvalidArchiveReference(
            .protocolViolation, request: request, resolutionID: resolution, expectedIntentID: intent
        ))

        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertEqual(controller.archiveWindowIntent?.id, intent)
        XCTAssertEqual(controller.datasource.map(\.primary), visiblePrimaries)
    }

    @MainActor
    func testAutomaticUnreadReferenceArrivalAfterInteractionDoesNotRecenter() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        controller.setSkeletonVisible(false)
        controller.archiveAutomaticallyRetriedReferenceID = resolution
        let visiblePrimaries = controller.datasource.map(\.primary)
        controller.preserveArchivePresentationDuringInteraction()

        let result = controller.completeArchiveReferenceResolution(
            try XCTUnwrap(ArchiveCursor(rawValue: "2002")), request: request,
            resolutionID: resolution, expectedIntentID: intent
        )

        XCTAssertEqual(result?.locator, .latest)
        XCTAssertNil(controller.pendingOpenMessageRequest)
        XCTAssertEqual(controller.datasource.map(\.primary), visiblePrimaries)
        XCTAssertNil(controller.committedTimelineScope())
    }

    func testAutomaticArchiveRecoveryBacksOffAndWaitsForNewConnectionOnPermanentReferenceFailure() {
        XCTAssertEqual((0...8).map(ChatArchiveAutomaticRecoveryPolicy.delay),
            [1, 2, 4, 8, 16, 32, 60, 60, 60])
        XCTAssertFalse(ChatArchiveAutomaticRecoveryPolicy.mayAttempt(
            canRetry: true, isReference: false, failedGeneration: 10, readyGeneration: nil))
        XCTAssertTrue(ChatArchiveAutomaticRecoveryPolicy.mayAttempt(
            canRetry: true, isReference: false, failedGeneration: 10, readyGeneration: 10))
        XCTAssertFalse(ChatArchiveAutomaticRecoveryPolicy.mayAttempt(
            canRetry: false, isReference: true, failedGeneration: 10, readyGeneration: 10))
        XCTAssertTrue(ChatArchiveAutomaticRecoveryPolicy.mayAttempt(
            canRetry: false, isReference: true, failedGeneration: 10, readyGeneration: 11))
        XCTAssertFalse(ChatArchiveAutomaticRecoveryPolicy.mayAttempt(
            canRetry: false, isReference: false, failedGeneration: 10, readyGeneration: 11))
    }

    @MainActor
    func testRemoteDirectReferenceUsesActualMAMCursor() throws {
        let controller = try controllerWithCommittedMessage()
        let request = try XCTUnwrap(ChatOpenMessageRequest.openAtMessage(
            jid: controller.jid, owner: controller.owner, conversationType: controller.conversationType,
            stanzaId: "opaque-reference"
        ))
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "2002"))

        XCTAssertEqual(controller.completeArchiveReferenceResolution(
            cursor, request: request, resolutionID: resolution, expectedIntentID: intent
        )?.locator, .archiveID(cursor))
        XCTAssertNil(request.anchor.sourceDate)
    }

    @MainActor
    func testUnavailableTargetPreparationCannotCompleteAfterTimeoutRestartOrCancellation() throws {
        for terminal in ["timeout", "restart", "cancel"] {
            let controller = try controllerWithCommittedMessage()
            let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
            let (resolution, intent) = prepareReferenceResolution(controller, request: request)
            var oldCompletionCount = 0
            controller.isPreparingStackedNavigationPresentation = true
            controller.initialTargetFirstFrameContext = ChatInitialTargetFirstFrameContext(request: request) {
                oldCompletionCount += 1
            }
            _ = controller.completeArchiveReferenceResolution(nil, request: request,
                resolutionID: resolution, expectedIntentID: intent)
            XCTAssertNotNil(controller.archiveUnavailableTargetFirstFrameContext)

            switch terminal {
            case "timeout": controller.stackedNavigationPresentationPreparationDidTimeOut()
            case "restart":
                controller.prepareForStackedNavigationPresentation(
                    targetBounds: CGRect(x: 0, y: 0, width: 390, height: 844), completion: {})
            default: controller.cancelStackedNavigationPresentationPreparation()
            }

            XCTAssertNil(controller.archiveUnavailableTargetFirstFrameContext, terminal)
            let snapshot = try makeSnapshot(generation: 7)
            controller.archiveWindowState = .verified(snapshot)
            controller.archiveWindowCommittedCoverageGeneration = 7
            try installTimelineSession(on: controller, snapshot: snapshot)
            controller.datasource = controller.mapDataset(dataset: controller.timelineSession?.snapshot.items ?? [])
            controller.setSkeletonVisible(false)
            XCTAssertEqual(oldCompletionCount, 0, "A late page cannot revive the \(terminal) navigation completion")
            controller.stopArchiveEnginePresentationSubscription()
        }
    }

    @MainActor
    func testUnavailableReferenceThenLatestFailureCompletesNavigationAfterCachedUIKitCommit() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "UnavailableCachedFrame-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let controller = try controllerWithCommittedMessage()
        controller.messagesCollectionView.dataSource = controller
        let item = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        try realm.write { realm.add(item) }
        controller.setSkeletonVisible(false)
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        var completionCount = 0
        controller.isPreparingStackedNavigationPresentation = true
        controller.initialTargetFirstFrameContext = ChatInitialTargetFirstFrameContext(request: request) {
            completionCount += 1
            XCTAssertFalse(controller.showSkeletonObserver.value)
            XCTAssertTrue(controller.datasource.contains { $0.primary == "p10" })
            XCTAssertEqual(controller.messagesCollectionView.numberOfSections, controller.datasource.count)
        }
        _ = controller.completeArchiveReferenceResolution(nil, request: request,
            resolutionID: resolution, expectedIntentID: intent)
        XCTAssertEqual(completionCount, 0)
        XCTAssertNotNil(controller.archiveUnavailableTargetFirstFrameContext)
        let published = expectation(description: "accepted cached row published into UIKit")
        controller.datasourceDidSetForTests = { rows in
            if rows.contains(where: { $0.primary == "p10" }) { published.fulfill() }
        }
        controller.archiveWindowState = .retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 1, canRetry: true), target: .latest)

        controller.setSkeletonVisible(true)
        _ = controller.commitArchiveEngineOpeningSkeletonSynchronously()
        XCTAssertEqual(completionCount, 0, "Navigation must await the cache-to-UIKit transaction")
        await fulfillment(of: [published], timeout: 3)

        XCTAssertEqual(completionCount, 1)
        XCTAssertFalse(controller.isPreparingStackedNavigationPresentation)
        XCTAssertNil(controller.archiveUnavailableTargetFirstFrameContext)
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
    }

    @MainActor
    private func prepareReferenceResolution(
        _ controller: ChatViewController, request: ChatOpenMessageRequest
    ) -> (UUID, UUID) {
        let intent = ArchiveWindowIntent(conversation: conversation, locator: .latest,
            contextBefore: ArchivePageSizing.initial, contextAfter: 0, priority: .target)
        let resolution = UUID()
        controller.pendingOpenMessageRequest = request
        controller.archiveReferenceResolutionID = resolution
        controller.archiveWindowIntent = intent
        return (resolution, intent.id)
    }

    @MainActor
    func testExhaustedOwnedUnreadTargetShowsLatestWithoutHidingFailureFallback() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        controller.pendingOpenMessageRequest = request
        controller.archiveWindowTargetOpenRequest = request
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "2002"))
        controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation,
            locator: .firstUnread(after: cursor), contextBefore: 40, contextAfter: 40, priority: .target)
        controller.archiveWindowState = .retryableFailure(ArchiveRetryableFailure(
            message: "target missing", retryCount: 0, canRetry: false, recoveryAction: .showLatest),
            target: .firstUnread(after: cursor))
        controller.setSkeletonVisible(true)

        _ = controller.showLatestAfterUnavailableUnreadTarget()

        XCTAssertNil(controller.pendingOpenMessageRequest)
        XCTAssertEqual(controller.archiveWindowIntent?.locator, .latest)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertTrue(controller.datasource.contains { $0.primary == "p10" })
        XCTAssertNil(controller.committedTimelineScope())
    }

    @MainActor
    func testExhaustedUnreadTerminalCannotClearNewerOrNonUnreadTarget() throws {
        let controller = try controllerWithCommittedMessage()
        let old = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let newer = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "8002")
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "2002"))
        controller.archiveWindowIntent = ArchiveWindowIntent(conversation: conversation,
            locator: .firstUnread(after: cursor), contextBefore: 40, contextAfter: 40, priority: .target)
        controller.archiveWindowTargetOpenRequest = old
        controller.pendingOpenMessageRequest = newer
        XCTAssertFalse(controller.showLatestAfterUnavailableUnreadTarget())
        XCTAssertEqual(controller.pendingOpenMessageRequest, newer)
        let direct = try XCTUnwrap(ChatOpenMessageRequest.openAtMessage(jid: controller.jid,
            owner: controller.owner, conversationType: controller.conversationType, stanzaId: "opaque"))
        controller.pendingOpenMessageRequest = direct
        controller.archiveWindowTargetOpenRequest = direct
        XCTAssertFalse(controller.showLatestAfterUnavailableUnreadTarget())
        XCTAssertEqual(controller.pendingOpenMessageRequest, direct)
    }

    @MainActor
    func testOfflineStatusDoesNotForceChatViewToLoad() {
        let controller = ChatViewController()
        controller.archiveWindowState = .skeleton(reason: .offline, target: .latest)

        controller.setSkeletonVisible(true)

        XCTAssertFalse(controller.isViewLoaded)
        XCTAssertFalse(controller.showSkeletonObserver.value)
    }

    func testReplacementTargetRejectsLateStateFromPreviousDescriptor() throws {
        let latest = ChatArchiveWindowPresentationPolicy.latestTargetIntent(
            conversation: conversation
        )
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "100"))
        let replacement = ArchiveWindowIntent(
            conversation: conversation,
            locator: .archiveID(cursor),
            contextBefore: 30,
            contextAfter: 30,
            priority: .target
        )
        let lateLatest = ArchiveWindowState.skeleton(
            reason: .unverifiedCoverage,
            target: latest.locator
        )
        let currentTarget = ArchiveWindowState.skeleton(
            reason: .loadingTarget,
            target: replacement.locator
        )

        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldAccept(
                state: lateLatest,
                for: replacement
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldAccept(
                state: currentTarget,
                for: replacement
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldAccept(
                state: currentTarget,
                for: nil
            )
        )
    }

    @MainActor
    func testBoundaryLoadingIndicatorAnimatesAboveTimelineContent() {
        let controller = ChatViewController()
        let rootView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.view = rootView
        rootView.addSubview(controller.messageLoadingActivityIndicator)
        let timelineContent = UIView(frame: rootView.bounds)
        rootView.addSubview(timelineContent)
        controller.messageLoadingActivityIndicator.stopAnimating()
        controller.messageLoadingActivityIndicator.isHidden = true

        controller.setArchiveLoading(true)

        XCTAssertFalse(controller.messageLoadingActivityIndicator.isHidden)
        XCTAssertTrue(controller.messageLoadingActivityIndicator.isAnimating)
        XCTAssertTrue(rootView.subviews.last === controller.messageLoadingActivityIndicator)

        controller.setArchiveLoading(false)

        XCTAssertTrue(controller.messageLoadingActivityIndicator.isHidden)
        XCTAssertFalse(controller.messageLoadingActivityIndicator.isAnimating)
    }

    @MainActor
    func testBoundaryLoadingIndicatorCoversIntentThroughUIKitApplyCompletion() throws {
        let controller = ChatViewController()
        let rootView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.view = rootView
        rootView.addSubview(controller.messageLoadingActivityIndicator)
        controller.messageLoadingActivityIndicator.stopAnimating()
        controller.messageLoadingActivityIndicator.isHidden = true
        controller.showSkeletonObserver.accept(false)
        let target = ArchiveWindowLocator.older(
            before: try XCTUnwrap(ArchiveCursor(rawValue: "10"))
        )

        controller.beginArchiveBoundaryLoadingIndicator(for: target)

        XCTAssertFalse(
            controller.messageLoadingActivityIndicator.isHidden,
            "Paging intent must show feedback synchronously, before the engine activity stream arrives"
        )
        XCTAssertTrue(controller.messageLoadingActivityIndicator.isAnimating)

        controller.archiveWindowActivity = .idle
        controller.archiveWindowPendingSnapshot = try makeSnapshot(
            generation: 8,
            target: target
        )
        controller.refreshArchiveBoundaryLoadingIndicator()

        XCTAssertFalse(
            controller.messageLoadingActivityIndicator.isHidden,
            "An engine receipt cannot hide feedback while the verified page is still awaiting UIKit apply"
        )

        controller.archiveWindowPendingSnapshot = nil
        controller.completeArchiveBoundaryLoadingIndicator(for: target)

        XCTAssertTrue(controller.messageLoadingActivityIndicator.isHidden)
        XCTAssertFalse(controller.messageLoadingActivityIndicator.isAnimating)
    }

    func testBoundarySpinnerFollowsEngineActivityWithoutCoveringFullSkeleton() {
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryLoadingIndicator(
                activity: .idle,
                isShowingFullSkeleton: false
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryLoadingIndicator(
                activity: .idle,
                pendingRequestTarget: .older(
                    before: ArchiveCursor(rawValue: "10")!
                ),
                isShowingFullSkeleton: false
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryLoadingIndicator(
                activity: .idle,
                pendingPresentationTarget: .older(
                    before: ArchiveCursor(rawValue: "10")!
                ),
                isShowingFullSkeleton: false
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryLoadingIndicator(
                activity: ArchiveWindowActivity(activeBoundaryRequestCount: 1),
                isShowingFullSkeleton: false
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryLoadingIndicator(
                activity: ArchiveWindowActivity(activeBoundaryRequestCount: 1),
                isShowingFullSkeleton: true
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldReplaceCommittedContentWithSkeleton(
                for: .older(before: ArchiveCursor(rawValue: "10")!)
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldReplaceCommittedContentWithSkeleton(
                for: .archiveID(ArchiveCursor(rawValue: "10")!)
            )
        )
    }

    func testAuthoritativeEmptyCommitsSessionOnlyFromAtomicUIKitAuthorization() throws {
        let source = try archiveEngineSource()
        let start = try XCTUnwrap(
            source.range(of: "private func applyArchiveEngineAuthoritativeEmpty")
        )
        let tail = source[start.lowerBound...]
        let end = tail.range(of: "func recordArchiveSkeletonTerminalIfNeeded")?
            .lowerBound ?? tail.endIndex
        let method = String(tail[..<end])
        let authorization = try XCTUnwrap(
            method.range(of: "transactionCommitAuthorization:")
        )
        let install = try XCTUnwrap(
            method.range(of: "installArchiveEngineAuthoritativeEmpty(")
        )

        XCTAssertGreaterThan(
            install.lowerBound,
            authorization.lowerBound,
            "The session must not become empty before the winning UIKit transaction is authorized"
        )
    }

    func testAuthoritativeEmptyUsesInitialPresentationTransactionOnlyForInitialTargets() throws {
        let source = try archiveEngineSource()
        let start = try XCTUnwrap(
            source.range(of: "private func applyArchiveEngineAuthoritativeEmpty")
        )
        let tail = source[start.lowerBound...]
        let end = try XCTUnwrap(
            tail.range(
                of: "func performArchiveEngineInitialPresentationTransactionIfNeeded"
            )
        ).lowerBound
        let method = String(tail[..<end])

        XCTAssertTrue(
            method.contains("case .authoritativeEmpty(") &&
                method.contains("let target") &&
                method.contains("let freshnessToken")
        )
        XCTAssertTrue(
            method.contains(
                "performArchiveEngineInitialPresentationTransactionIfNeeded(\n                    for: target,\n                    receipt: .empty"
            )
        )
        XCTAssertFalse(
            method.contains("performChatOpenPerformancePresentationTransaction("),
            "Boundary empty receipts must pass through the target-aware helper instead of rearming initial presentation directly"
        )

        let helper = String(source[end...])
        let boundaryGuard = try XCTUnwrap(
            helper.range(of: "ChatArchiveWindowPresentationPolicy.boundaryDirection")
        )
        let directUpdate = try XCTUnwrap(helper.range(of: "updates()"))
        let beginPresenting = try XCTUnwrap(helper.range(of: "beginPresenting("))
        XCTAssertLessThan(boundaryGuard.lowerBound, directUpdate.lowerBound)
        XCTAssertLessThan(directUpdate.lowerBound, beginPresenting.lowerBound)
    }

    func testVerifiedStoreObservationStartsOnlyAfterWinningUIKitCompletion() throws {
        let source = try archiveEngineSource()
        let start = try XCTUnwrap(
            source.range(of: "private func applyArchiveEngineVerifiedSnapshot")
        )
        let tail = source[start.lowerBound...]
        let end = try XCTUnwrap(
            tail.range(of: "private func captureArchiveEngineBoundaryAnchor")
        ).lowerBound
        let method = String(tail[..<end])
        let completionStart = try XCTUnwrap(
            method.range(of: "completion: { [weak self, weak session] in")
        )
        let beforeCompletion = String(method[..<completionStart.lowerBound])
        let completion = String(method[completionStart.lowerBound...])
        let winningGuard = try XCTUnwrap(
            completion.range(of: "guard self.timelineSession === session")
        )
        let datasourceReady = try XCTUnwrap(
            completion.range(of: "self.setDatasourceLoadingEnabled(true)")
        )
        let activation = try XCTUnwrap(
            completion.range(of: "session.activateStoreObservation()")
        )

        XCTAssertFalse(beforeCompletion.contains("activateStoreObservation"))
        XCTAssertEqual(
            method.components(separatedBy: "session.activateStoreObservation()").count - 1,
            1
        )
        XCTAssertGreaterThan(activation.lowerBound, winningGuard.lowerBound)
        XCTAssertGreaterThan(
            activation.lowerBound,
            datasourceReady.lowerBound,
            "Realm observation may start only after the verified UIKit apply has won and presentation state is committed"
        )
    }

    func testAuthoritativeEmptyObservationUsesTrustedBaselineAfterWinningUIKitCompletion() throws {
        let source = try archiveEngineSource()
        let start = try XCTUnwrap(
            source.range(of: "private func applyArchiveEngineAuthoritativeEmpty")
        )
        let tail = source[start.lowerBound...]
        let end = try XCTUnwrap(
            tail.range(
                of: "func performArchiveEngineInitialPresentationTransactionIfNeeded"
            )
        ).lowerBound
        let method = String(tail[..<end])
        let completionStart = try XCTUnwrap(
            method.range(of: "completion: { [weak self] in")
        )
        let beforeCompletion = String(method[..<completionStart.lowerBound])
        let completion = String(method[completionStart.lowerBound...])
        let winningGuard = try XCTUnwrap(
            completion.range(of: "guard let self,")
        )
        let datasourceReady = try XCTUnwrap(
            completion.range(of: "self.setDatasourceLoadingEnabled(true)")
        )
        let activation = try XCTUnwrap(
            completion.range(of: "session.activateStoreObservation(")
        )

        XCTAssertFalse(beforeCompletion.contains("activateStoreObservation"))
        XCTAssertEqual(
            method.components(separatedBy: "session.activateStoreObservation").count - 1,
            1
        )
        XCTAssertTrue(completion.contains("authoritativeEmptyBaseline: true"))
        XCTAssertGreaterThan(activation.lowerBound, winningGuard.lowerBound)
        XCTAssertGreaterThan(
            activation.lowerBound,
            datasourceReady.lowerBound,
            "An empty Realm baseline is authoritative only after the empty UIKit apply wins"
        )
    }

    func testDeferredObservationUsesCommittedVerifiedRuntimeBaseline() throws {
        let item = message(primary: "p10", archiveID: "10")
        let store = ChatArchiveBoundaryDecisionStore(items: [item])
        let session = makeTimelineSession(store: store)

        XCTAssertTrue(store.observedBaselines.isEmpty)
        XCTAssertNotNil(
            session.installArchiveEngineVerifiedWindow(
                try makeSnapshot(generation: 11)
            )
        )
        XCTAssertTrue(
            store.observedBaselines.isEmpty,
            "Committing proof must not expose Realm observation before UIKit wins"
        )

        session.activateStoreObservation()

        XCTAssertEqual(store.observedBaselines.count, 1)
        let baseline = try XCTUnwrap(store.observedBaselines.first)
        XCTAssertFalse(baseline.isAuthoritative)
        XCTAssertEqual(baseline.residentPrimaryKeys, ["p10"])
    }

    func testDeferredObservationUsesAuthoritativeEmptyRuntimeBaseline() throws {
        let store = ChatArchiveBoundaryDecisionStore(items: [])
        let session = makeTimelineSession(store: store)

        _ = session.installArchiveEngineAuthoritativeEmpty()
        XCTAssertTrue(store.observedBaselines.isEmpty)

        session.activateStoreObservation(authoritativeEmptyBaseline: true)

        XCTAssertEqual(store.observedBaselines.count, 1)
        let baseline = try XCTUnwrap(store.observedBaselines.first)
        XCTAssertTrue(baseline.isAuthoritative)
        XCTAssertTrue(baseline.residentPrimaryKeys.isEmpty)
    }

    func testStoreObservationBindingUsesCurrentStoreChangesAndTargetedOffMainApply()
        throws {
        let source = try chatViewControllerSource()
        let binding = try sourceMethod(
            named: "private func replaceTimelineStoreSnapshotBinding(",
            in: source
        )
        XCTAssertTrue(binding.contains("previousSession?.onSnapshot = nil"))
        XCTAssertTrue(binding.contains(
            "session.onSnapshot = { [weak self, weak session] snapshot in"
        ))
        XCTAssertTrue(binding.contains("snapshot.cause == .storeChange"))
        XCTAssertTrue(binding.contains("DispatchQueue.main.async"))

        let drain = try sourceMethod(
            named: "func drainPendingTimelineStoreSnapshot()",
            in: source
        )
        XCTAssertTrue(drain.contains("self.timelineSession === session"))
        XCTAssertTrue(drain.contains("datasetMappingQueue.async"))
        XCTAssertTrue(drain.contains("self.mapDataset("))
        XCTAssertTrue(drain.contains("DispatchQueue.main.async"))

        let policyBridge = try sourceMethod(
            named: "private func timelineStoreSnapshotPresentationAction(",
            in: source
        )
        XCTAssertTrue(policyBridge.contains(
            "ChatTimelineStoreSnapshotPresentationPolicy.action("
        ))
        XCTAssertTrue(policyBridge.contains(
            "archiveWindowPendingLiveEdgeAdmission != nil"
        ))
        XCTAssertTrue(policyBridge.contains(
            "archiveWindowLiveEdgeApplyGeneration != nil"
        ))

        let apply = try sourceMethod(
            named: "private func applyMappedTimelineStoreSnapshot(",
            in: source
        )
        XCTAssertTrue(apply.contains(
            "session.snapshot.generation == snapshot.generation"
        ))
        XCTAssertTrue(apply.contains("mode: .targetedDiff"))
        XCTAssertTrue(apply.contains("animated: false"))
        XCTAssertTrue(apply.contains("presentationOwner: .archiveEngine"))
        XCTAssertTrue(apply.contains(
            "presentationCommitMode: .atomicInitialFrame"
        ))
        XCTAssertTrue(apply.contains("transactionCommitAuthorization:"))
        XCTAssertTrue(apply.contains("let shouldAlignToNewest"))
        XCTAssertTrue(apply.contains(
            "snapshot.provisionalLocalOutgoingPrimaryIDs"
        ))
        XCTAssertTrue(apply.contains(
            "forceBottomAlignmentTarget: pinsBottom"
        ))
        XCTAssertTrue(apply.contains(
            "session.reprepareLivePresentation("
        ))

        let implementation = binding + drain + apply
        XCTAssertFalse(implementation.contains("handleTimelineSessionRefresh"))
        XCTAssertFalse(implementation.contains("initialLocalFirstFramePhase"))
        XCTAssertFalse(implementation.contains("pendingArchiveObserverRefresh"))
    }

    func testStoreSnapshotCoordinatorRejectsWrongBindingAndCoalescesLatestGeneration() {
        var coordinator = ChatTimelineStoreSnapshotApplyCoordinator()
        let binding = coordinator.replaceBinding()
        let command = timelineSnapshot(generation: 1, cause: .command)
        let first = timelineSnapshot(generation: 2, cause: .storeChange)
        let latest = timelineSnapshot(generation: 3, cause: .storeChange)

        XCTAssertEqual(
            coordinator.receive(command, bindingGeneration: binding),
            .ignored
        )
        XCTAssertEqual(
            coordinator.receive(first, bindingGeneration: binding),
            .queued
        )
        XCTAssertEqual(
            coordinator.beginPending(bindingGeneration: binding)?.generation,
            first.generation
        )
        XCTAssertEqual(
            coordinator.receive(latest, bindingGeneration: binding),
            .supersededActive
        )
        XCTAssertTrue(coordinator.complete(
            generation: first.generation,
            bindingGeneration: binding,
            applied: false
        ))
        XCTAssertEqual(
            coordinator.beginPending(bindingGeneration: binding)?.generation,
            latest.generation
        )

        let replacementBinding = coordinator.replaceBinding()
        XCTAssertNotEqual(binding, replacementBinding)
        XCTAssertEqual(
            coordinator.receive(latest, bindingGeneration: binding),
            .ignored
        )
        XCTAssertNil(coordinator.beginPending(
            bindingGeneration: replacementBinding
        ))
    }

    func testLocalOutgoingRemainsApplicableWhenStoreUpdateSupersedesItBeforeUIKitApply() {
        let presented = Set(["p10"])
        let local = timelineSnapshot(
            generation: 2,
            cause: .localOutgoingAdmission,
            primaries: ["p10", "p11"],
            provisionalPrimaries: ["p11"]
        )
        let supersedingStoreChange = timelineSnapshot(
            generation: 3,
            cause: .storeChange,
            primaries: ["p10", "p11"],
            provisionalPrimaries: ["p11"]
        )

        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: local,
                currentSessionGeneration: local.generation,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: false,
                hasPendingArchiveApply: false
            ),
            .apply
        )
        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: supersedingStoreChange,
                currentSessionGeneration: supersedingStoreChange.generation,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: false,
                hasPendingArchiveApply: false
            ),
            .apply,
            "A typed provisional row must survive an upload/error observer update before its first UIKit apply"
        )
    }

    func testLocalOutgoingEventIsRetainedUntilVerifiedLiveTailAuthorityExists()
        throws {
        let source = try archiveEngineSource()
        let receive = try sourceMethod(
            named: "func receiveLocalOutgoingAdmission(",
            in: source
        )
        let drain = try sourceMethod(
            named: "func drainPendingLocalOutgoingAdmissions()",
            in: source
        )

        XCTAssertTrue(receive.contains(
            "archivePendingLocalOutgoingAdmissions[admission.primaryID]"
        ))
        XCTAssertTrue(receive.contains("drainPendingLocalOutgoingAdmissions()"))
        XCTAssertTrue(drain.contains(
            "session.snapshot.authoritativeEmptyLiveTailAuthority != nil"
        ))
        XCTAssertTrue(drain.contains("session.admitLocalOutgoing(admission)"))
        XCTAssertGreaterThanOrEqual(
            source.components(separatedBy: "drainPendingLocalOutgoingAdmissions()")
                .count - 1,
            3,
            "The queue must drain on receipt and after verified/empty UIKit authority commits"
        )
    }

    @MainActor
    func testControllerAutomaticallyReplaysPreProofOutgoingAfterEmptyProof()
        async throws {
        let outgoing = message(primary: "local-p1", archiveID: "")
        outgoing.messageId = "local-message-1"
        outgoing.outgoing = true
        outgoing.state = .sending
        let store = ChatArchiveBoundaryDecisionStore(items: [outgoing])
        let session = makeTimelineSession(store: store)
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.timelineSession = session
        controller.archiveLocalOutgoingAdmissionTask = Task {}
        defer {
            controller.archiveLocalOutgoingAdmissionTask?.cancel()
            controller.archiveLocalOutgoingAdmissionTask = nil
        }
        let admission = ChatTimelineLocalOutgoingAdmission(
            conversation: conversation,
            primaryID: outgoing.primary
        )
        let published = expectation(description: "pre-proof outgoing replayed")
        session.onSnapshot = { snapshot in
            if snapshot.cause == .localOutgoingAdmission,
               snapshot.item(primary: outgoing.primary) != nil {
                published.fulfill()
            }
        }

        controller.receiveLocalOutgoingAdmission(admission)
        XCTAssertNotNil(
            controller.archivePendingLocalOutgoingAdmissions[outgoing.primary]
        )
        XCTAssertNil(session.snapshot.item(primary: outgoing.primary))

        _ = session.installArchiveEngineAuthoritativeEmpty(
            freshnessToken: .sessionMAM(
                connectionGeneration: 1,
                queryID: "empty-proof"
            )
        )
        controller.drainPendingLocalOutgoingAdmissions()

        await fulfillment(of: [published], timeout: 1)
        XCTAssertNotNil(session.snapshot.item(primary: outgoing.primary))
        // Admission publishes from its dedicated queue and schedules the
        // controller-owned bookkeeping cleanup on MainActor immediately
        // afterwards. Wait for that second hop instead of racing it.
        for _ in 0..<20
        where controller.archivePendingLocalOutgoingAdmissions[
            outgoing.primary
        ] != nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNil(
            controller.archivePendingLocalOutgoingAdmissions[outgoing.primary]
        )
    }

    func testStoreSnapshotPresentationRejectsStaleAndUnseenRowsAndDefersBlockedUI() {
        let snapshot = timelineSnapshot(
            generation: 4,
            cause: .storeChange,
            primaries: ["p10"]
        )
        let presented = Set(["p10"])

        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: snapshot,
                currentSessionGeneration: 4,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: false,
                hasPendingArchiveApply: false
            ),
            .apply
        )
        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: snapshot,
                currentSessionGeneration: 5,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: false,
                hasPendingArchiveApply: false
            ),
            .reject
        )
        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: timelineSnapshot(
                    generation: 4,
                    cause: .storeChange,
                    primaries: ["p11"]
                ),
                currentSessionGeneration: 4,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: false,
                hasPendingArchiveApply: false
            ),
            .reject
        )
        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: snapshot,
                currentSessionGeneration: 4,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: true,
                hasPendingArchiveApply: false
            ),
            .deferUntilPresentationSettles
        )
        XCTAssertEqual(
            ChatTimelineStoreSnapshotPresentationPolicy.action(
                for: snapshot,
                currentSessionGeneration: 4,
                presentedPrimaryIDs: presented,
                hasCommittedArchivePresentation: true,
                isShowingSkeleton: false,
                hasPendingArchiveApply: true
            ),
            .deferUntilPresentationSettles
        )
    }

    func testStoreSnapshotBindingLifecycleRequiresRebindAfterInvalidation() {
        var coordinator = ChatTimelineStoreSnapshotApplyCoordinator()

        XCTAssertFalse(coordinator.isBindingActive)
        let firstBinding = coordinator.replaceBinding()
        XCTAssertTrue(coordinator.isBindingActive)

        coordinator.invalidateBinding()
        XCTAssertFalse(coordinator.isBindingActive)

        let rebound = coordinator.replaceBinding()
        XCTAssertTrue(coordinator.isBindingActive)
        XCTAssertGreaterThan(rebound, firstBinding)
    }

    func testSameSessionReappearanceReinstallsStoreSnapshotBinding() throws {
        let source = try chatViewControllerSource()
        let ensure = try sourceMethod(
            named: "internal func ensureTimelineStoreSnapshotBindingForCurrentAppearance()",
            in: source
        )
        let willAppear = try sourceMethod(
            named: "override func viewWillAppear(",
            in: source
        )
        let invalidate = try sourceMethod(
            named: "private func invalidateTimelineStoreSnapshotBinding()",
            in: source
        )

        XCTAssertTrue(ensure.contains("!timelineStoreSnapshotApplyCoordinator.isBindingActive"))
        XCTAssertTrue(ensure.contains("replaceTimelineStoreSnapshotBinding("))
        XCTAssertTrue(willAppear.contains(
            "ensureTimelineStoreSnapshotBindingForCurrentAppearance()"
        ))
        XCTAssertTrue(invalidate.contains(
            "timelineStoreSnapshotApplyCoordinator.invalidateBinding()"
        ))
    }

    @MainActor
    func testSameSessionReappearanceReceivesStoreChangeAfterRuntimeRebind()
        async throws {
        let item = message(primary: "p10", archiveID: "10")
        let store = ChatArchiveBoundaryDecisionStore(items: [item])
        let session = makeTimelineSession(store: store)
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.timelineSession = session
        XCTAssertNotNil(session.installArchiveEngineVerifiedWindow(
            try makeSnapshot(generation: 1)
        ))
        session.activateStoreObservation()

        controller.invalidateTimelineStoreSnapshotBindingForTests()
        XCTAssertNil(session.onSnapshot)

        let received = expectation(description: "rebound store snapshot")
        var receivedGeneration: UInt64?
        controller.timelineStoreSnapshotReceiveObserverForTests = {
            snapshot,
            disposition in
            guard disposition != .ignored else { return }
            XCTAssertTrue(Thread.isMainThread)
            receivedGeneration = snapshot.generation
            received.fulfill()
        }
        controller.ensureTimelineStoreSnapshotBindingForCurrentAppearance()
        XCTAssertNotNil(session.onSnapshot)

        store.emit(.residentChanged)

        await fulfillment(of: [received], timeout: 1)
        XCTAssertEqual(receivedGeneration, session.snapshot.generation)
        XCTAssertEqual(session.snapshot.cause, .storeChange)
    }

    @MainActor
    func testDeferredLiveIncomingDrainsWhenReaderReturnsToBottom() async throws {
        let existing = message(primary: "p10", archiveID: "10")
        let incoming = message(primary: "live-return-to-bottom", archiveID: "")
        incoming.outgoing = false
        let session = makeTimelineSession(store: ChatArchiveBoundaryDecisionStore(items: [existing, incoming]))
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.timelineSession = session
        controller.archiveLiveIncomingAdmissionTask = Task {}
        controller.archiveWindowCommittedCoverageGeneration = 1
        controller.showSkeletonObserver.accept(false)
        defer { controller.archiveLiveIncomingAdmissionTask?.cancel() }
        _ = try XCTUnwrap(session.installArchiveEngineVerifiedWindow(try makeSnapshot(generation: 1)))
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 500))
        let collection = controller.messagesCollectionView
        collection.frame = controller.view.bounds
        collection.contentSize = CGSize(width: 390, height: 2_000)
        collection.contentOffset = .zero
        controller.archivePendingLiveIncomingConnectionGeneration = 1
        controller.archivePendingLiveIncomingPrimaryIDs = (0..<session.snapshot.residentHardLimit).map { "missing-\($0)" } + [incoming.primary]

        controller.drainPendingLiveIncomingAdmissions()
        XCTAssertNil(session.snapshot.item(primary: incoming.primary))
        XCTAssertNil(controller.archiveLiveIncomingAdmissionInFlightID)

        collection.contentOffset = CGPoint(x: 0, y: 1_500)
        controller.scrollViewDidScroll(collection)
        for _ in 0..<100 where controller.archiveLiveIncomingAdmissionInFlightID != nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNotNil(session.snapshot.item(primary: incoming.primary))
        XCTAssertFalse(controller.archivePendingLiveIncomingPrimaryIDs.contains(incoming.primary))
    }

    @MainActor
    func testLiveIncomingPartialMaterializationRetainsMissingRowForRetry() async throws {
        let existing = message(primary: "p10", archiveID: "10")
        let available = message(primary: "live-available", archiveID: "")
        let delayed = message(primary: "live-delayed", archiveID: "")
        available.outgoing = false
        delayed.outgoing = false
        let store = ChatArchiveBoundaryDecisionStore(items: [existing, available])
        let session = makeTimelineSession(store: store)
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.timelineSession = session
        controller.archiveLiveIncomingAdmissionTask = Task {}
        controller.archiveWindowCommittedCoverageGeneration = 1
        controller.showSkeletonObserver.accept(false)
        defer { controller.archiveLiveIncomingAdmissionTask?.cancel() }
        _ = try XCTUnwrap(session.installArchiveEngineVerifiedWindow(try makeSnapshot(generation: 1)))
        controller.archivePendingLiveIncomingConnectionGeneration = 1
        controller.archivePendingLiveIncomingPrimaryIDs = [available.primary, delayed.primary]

        controller.drainPendingLiveIncomingAdmissions()
        for _ in 0..<100 where controller.archiveLiveIncomingAdmissionInFlightID != nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNotNil(session.snapshot.item(primary: available.primary))
        XCTAssertEqual(controller.archivePendingLiveIncomingPrimaryIDs, [delayed.primary])
        XCTAssertNil(session.snapshot.item(primary: delayed.primary))

        store.append(delayed)
        controller.drainPendingLiveIncomingAdmissions()
        for _ in 0..<100 where controller.archiveLiveIncomingAdmissionInFlightID != nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNotNil(session.snapshot.item(primary: delayed.primary))
        XCTAssertTrue(controller.archivePendingLiveIncomingPrimaryIDs.isEmpty)
    }

    @MainActor
    func testLiveIncomingSurvivesAReadCommandBeforeTheQueuedUIKitDrain() async throws {
        let existing = message(primary: "p10", archiveID: "10")
        let incoming = message(primary: "p11", archiveID: "11")
        incoming.mamArchiveId = ""
        incoming.outgoing = false
        let session = makeTimelineSession(store: ChatArchiveBoundaryDecisionStore(items: [existing, incoming]))
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.timelineSession = session
        XCTAssertNotNil(session.installArchiveEngineVerifiedWindow(try makeSnapshot(generation: 1)))
        controller.ensureTimelineStoreSnapshotBindingForCurrentAppearance()
        let rebased = expectation(description: "live snapshot rebased onto current read generation")
        controller.timelineStoreSnapshotReceiveObserverForTests = { snapshot, disposition in
            guard snapshot.generation == session.snapshot.generation,
                  disposition != .ignored else { return }
            XCTAssertNotNil(snapshot.item(primary: incoming.primary))
            XCTAssertEqual(snapshot.cause, .liveIncomingAdmission)
            rebased.fulfill()
        }

        _ = try XCTUnwrap(session.admitLiveIncoming(ChatTimelineLiveIncomingAdmission(
            conversation: conversation, primaryIDs: [incoming.primary], connectionGeneration: 1
        )))
        XCTAssertTrue(session.advanceReadBoundary(toPrimary: existing.primary))

        await fulfillment(of: [rebased], timeout: 1)
        controller.timelineStoreSnapshotReceiveObserverForTests = nil
    }

    func testStorePresentationEpochRejectsDatasourceLayoutAndMappingContextDrift() {
        let captured = storePresentationEpoch(
            datasourceGeneration: 10,
            layoutGeneration: 3,
            width: 320,
            searchText: nil
        )

        XCTAssertTrue(ChatTimelineStorePresentationEpochPolicy.isCurrent(
            captured,
            current: captured
        ))
        XCTAssertFalse(ChatTimelineStorePresentationEpochPolicy.isCurrent(
            captured,
            current: storePresentationEpoch(
                datasourceGeneration: 11,
                layoutGeneration: 3,
                width: 320,
                searchText: nil
            )
        ))
        XCTAssertFalse(ChatTimelineStorePresentationEpochPolicy.isCurrent(
            captured,
            current: storePresentationEpoch(
                datasourceGeneration: 10,
                layoutGeneration: 4,
                width: 390,
                searchText: nil
            )
        ))
        XCTAssertFalse(ChatTimelineStorePresentationEpochPolicy.isCurrent(
            captured,
            current: storePresentationEpoch(
                datasourceGeneration: 10,
                layoutGeneration: 3,
                width: 320,
                searchText: "archive"
            )
        ))
        XCTAssertFalse(ChatTimelineStorePresentationEpochPolicy.isCurrent(
            captured,
            current: storePresentationEpoch(
                datasourceGeneration: 10,
                layoutGeneration: 3,
                width: 320,
                searchText: nil,
                botInlineAllowed: true
            )
        ))
    }

    @MainActor
    func testInlineKeyboardRemapsWhenIdentityAndBlockChangeWithoutMovingTimeline() async throws {
        let previousConfiguration = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(
            inMemoryIdentifier: "inline-remap-\(UUID().uuidString)"
        )
        let previousAccounts = AccountManager.shared.users
        let account = Account(jid: conversation.owner, queue: DispatchQueue(label: "inline-remap-account"))
        AccountManager.shared.users = previousAccounts.filter { $0.jid != conversation.owner } + [account]
        defer {
            account.queue.sync {}
            AccountManager.shared.users = previousAccounts
            Realm.Configuration.defaultConfiguration = previousConfiguration
        }
        let realm = try WRealm.safe()
        let controller = try controllerWithCommittedMessage()
        let item = message(primary: "p10", archiveID: "10")
        item.messageId = "retained-message"
        item.body = "Previously authenticated and committed content"
        item.legacyBody = item.body
        let reference = MessageReferenceStorageItem()
        reference.primary = "inline-reference"
        reference.kind = .keyboard
        let button = BotKeyboard.Button(id: nil, label: "Go", action: .send("Go"), documentIndex: 0)
        try reference.setBotKeyboard(BotKeyboard(kind: .inline, begin: 0, end: 2,
            language: nil, oneTime: false, placeholder: nil, rows: [[button]], hasRejectedButtons: false))
        BotKeyboardReferenceAdmission.markValidated(reference)
        item.references.append(reference)
        item.botKeyboardRevision = 1
        try realm.write { realm.add(item) }
        let session = makeTimelineSession(store: ChatArchiveBoundaryDecisionStore(items: [item.freeze()]))
        controller.timelineSession = session
        _ = try XCTUnwrap(session.installArchiveEngineVerifiedWindow(makeSnapshot(generation: 7)))
        controller.datasource = controller.mapDataset(dataset: session.snapshot.items)
        XCTAssertEqual(controller.datasource.first { $0.primary == item.primary }?.botKeyboardPreviewEnabled, false)
        XCTAssertEqual(controller.datasource.first { $0.primary == item.primary }?.botKeyboards.count, 1)
        XCTAssertTrue(controller.datasource.contains { $0.isFakeMessage }, "The real mapping includes a date separator")
        let generation = session.snapshot.generation
        controller.setBotCommandObservationForTests(active: true)
        defer { controller.setBotCommandObservationForTests(active: false) }

        let shown = expectation(description: "identity confirmation remaps the committed message")
        var didShow = false
        controller.datasourceDidSetForTests = { rows in
            if !didShow, rows.first(where: { $0.primary == item.primary })?.botKeyboardPreviewEnabled == true {
                didShow = true
                shown.fulfill()
            }
        }
        try BotCatalogStore(owner: conversation.owner).confirmBot(jid: conversation.jid, realm: realm)
        await fulfillment(of: [shown], timeout: 3)
        XCTAssertEqual(session.snapshot.generation, generation)

        let hidden = expectation(description: "blocking remaps the committed message")
        var didHide = false
        controller.datasourceDidSetForTests = { rows in
            if !didHide, rows.first(where: { $0.primary == item.primary })?.botKeyboardPreviewEnabled == false {
                didHide = true
                hidden.fulfill()
            }
        }
        let block = BlockStorageItem()
        block.set(jid: conversation.jid, owner: conversation.owner)
        try realm.write { realm.add(block) }
        await fulfillment(of: [hidden], timeout: 3)
        XCTAssertEqual(session.snapshot.generation, generation)

        let shownAgain = expectation(description: "unblocking restores the committed keyboard")
        var didShowAgain = false
        controller.datasourceDidSetForTests = { rows in
            if !didShowAgain, rows.first(where: { $0.primary == item.primary })?.botKeyboardPreviewEnabled == true {
                didShowAgain = true
                shownAgain.fulfill()
            }
        }
        try realm.write { realm.delete(block) }
        await fulfillment(of: [shownAgain], timeout: 3)
        XCTAssertEqual(session.snapshot.generation, generation)
        controller.datasourceDidSetForTests = nil
    }

    func testStoreMappingCarriesPresentationEpochAndRemapsStaleResult() throws {
        let source = try chatViewControllerSource()
        let drain = try sourceMethod(
            named: "func drainPendingTimelineStoreSnapshot()",
            in: source
        )
        let apply = try sourceMethod(
            named: "private func applyMappedTimelineStoreSnapshot(",
            in: source
        )

        XCTAssertTrue(drain.contains("let presentationEpoch ="))
        XCTAssertTrue(drain.contains("presentationEpoch: presentationEpoch"))
        XCTAssertTrue(apply.contains(
            "ChatTimelineStorePresentationEpochPolicy.isCurrent("
        ))
        XCTAssertTrue(apply.contains(
            "timelineStoreSnapshotApplyCoordinator.deferActive("
        ))
        XCTAssertTrue(apply.contains("drainPendingTimelineStoreSnapshot()"))
        XCTAssertTrue(apply.contains(
            "anchorRestorePhase: restoreAnchor == nil ? .none : .applyTransaction"
        ))
        XCTAssertTrue(apply.contains("restoreAnchor: restoreAnchor"))
    }

    func testStalePresentationEpochRequeuesNewestCoordinatorSnapshot() {
        var coordinator = ChatTimelineStoreSnapshotApplyCoordinator()
        let binding = coordinator.replaceBinding()
        let mapped = timelineSnapshot(generation: 8, cause: .storeChange)
        let newest = timelineSnapshot(generation: 9, cause: .storeChange)
        XCTAssertEqual(
            coordinator.receive(mapped, bindingGeneration: binding),
            .queued
        )
        XCTAssertEqual(
            coordinator.beginPending(bindingGeneration: binding)?.generation,
            mapped.generation
        )
        XCTAssertEqual(
            coordinator.receive(newest, bindingGeneration: binding),
            .supersededActive
        )

        let captured = storePresentationEpoch(
            datasourceGeneration: 10,
            layoutGeneration: 3,
            width: 320,
            searchText: nil
        )
        let current = storePresentationEpoch(
            datasourceGeneration: 11,
            layoutGeneration: 3,
            width: 320,
            searchText: nil
        )
        XCTAssertFalse(ChatTimelineStorePresentationEpochPolicy.isCurrent(
            captured,
            current: current
        ))
        coordinator.deferActive(mapped, bindingGeneration: binding)

        XCTAssertEqual(
            coordinator.beginPending(bindingGeneration: binding)?.generation,
            newest.generation
        )
    }

    func testRemoteApplyExclusionDefersLatestAndDrainsExactlyOnce() {
        var gate = ChatTimelineStoreRemoteApplyExclusionGate()
        let token = ChatTimelineStoreUIKitApplyToken(
            bindingGeneration: 2,
            snapshotGeneration: 8
        )

        XCTAssertTrue(gate.beginStoreApply(token: token))
        XCTAssertEqual(gate.admitRemote(applyGeneration: 20), .deferred)
        XCTAssertEqual(gate.admitRemote(applyGeneration: 21), .coalesced)
        var drainedGenerations: [UInt64] = []
        if let generation = gate.finishStoreApply(token: token) {
            drainedGenerations.append(generation)
        }
        if let generation = gate.finishStoreApply(token: token) {
            drainedGenerations.append(generation)
        }
        XCTAssertEqual(drainedGenerations, [21])
        XCTAssertEqual(gate.admitRemote(applyGeneration: 22), .start)
    }

    func testVerifiedRemoteApplyUsesStoreExclusionBeforeMapping() throws {
        let source = try archiveEngineSource()
        let apply = try sourceMethod(
            named: "private func applyArchiveEngineVerifiedSnapshot(",
            in: source
        )
        let exclusion = try XCTUnwrap(
            apply.range(
                of: "deferArchiveEnginePresentationIfTimelineStoreApplyActive("
            )
        )
        let mapping = try XCTUnwrap(apply.range(of: "let mappingJob ="))

        XCTAssertLessThan(exclusion.lowerBound, mapping.lowerBound)
        XCTAssertTrue(apply.contains("applyGeneration: applyGeneration"))
    }

    @MainActor
    func testInteractiveBoundaryDecisionUsesCommittedVerifiedSessionScope() throws {
        let controller = ChatViewController()
        let snapshot = try makeSnapshot(
            generation: 7,
            reachesArchiveStart: false,
            reachesLiveEdge: true
        )
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 7
        controller.archiveWindowPendingSnapshot = nil
        controller.showSkeletonObserver.accept(false)
        try installTimelineSession(on: controller, snapshot: snapshot)
        let olderBoundary = ChatHistoryPagingBoundaryContext(
            firstRealSection: 4,
            lastRealSection: 40,
            visibleRealSections: [4, 5, 6]
        )

        XCTAssertEqual(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: 20,
                boundaryContext: olderBoundary
            ),
            .older
        )
        XCTAssertNil(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: false,
                gestureTranslationY: 20,
                boundaryContext: olderBoundary
            ),
            "Programmatic collection movement must not submit an archive page"
        )

        controller.archiveWindowCommittedCoverageGeneration = 6
        XCTAssertNil(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: 20,
                boundaryContext: olderBoundary
            ),
            "An uncommitted coverage generation must not page beyond the visible proof"
        )
    }

    @MainActor
    func testInteractiveAndPrefetchAuthorizeAuthoritativeEmptyLiveScope() throws {
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        let items = (1...601).map {
            message(primary: "p\($0)", archiveID: String($0))
        }
        let store = ChatArchiveBoundaryDecisionStore(items: items)
        let session = makeTimelineSession(store: store)
        controller.timelineSession = session
        _ = session.installArchiveEngineAuthoritativeEmpty()
        let freshnessToken = ArchiveFreshnessToken.sessionMAM(
            connectionGeneration: 1,
            queryID: "empty-live"
        )
        let segment = try XCTUnwrap(ArchiveCoverageSegment(
            oldest: try XCTUnwrap(ArchiveCursor(rawValue: "1")),
            newest: try XCTUnwrap(ArchiveCursor(rawValue: "601")),
            reachesArchiveStart: true,
            reachesLiveEdge: true,
            fingerprint: freshnessToken.fingerprint,
            isVerified: true,
            orderedArchiveIDs: (1...601).map { ArchiveCursor(rawValue: String($0))! }
        ))
        let admission = ArchiveLiveEdgeAdmission(
            conversation: conversation,
            primaryID: "p601",
            latestWindow: ArchiveWindowSnapshot(
                messagePrimaryIDs: items.map(\.primary),
                target: .latest,
                verifiedSegment: segment,
                coverageGeneration: 1,
                freshnessToken: freshnessToken
            ),
            presentationIntent: ArchiveIntentDescriptor(
                conversation: conversation,
                locator: .latest,
                contextBefore: ArchivePageSizing.initial,
                contextAfter: 0
            )
        )
        let prepared = try XCTUnwrap(
            session.prepareArchiveLiveEdgeAdmission(admission)
        )
        _ = try XCTUnwrap(
            session.commitPreparedArchiveLiveEdgeAdmission(prepared)
        )
        controller.archiveWindowState = .authoritativeEmpty(
            target: .latest,
            freshnessToken: freshnessToken
        )
        controller.archiveWindowCommittedCoverageGeneration = 1
        controller.archiveWindowPendingSnapshot = nil
        controller.showSkeletonObserver.accept(false)

        XCTAssertEqual(
            controller.committedTimelineScope()?.coverageGeneration,
            1
        )
        XCTAssertTrue(controller.canRequestTimelineBoundary(direction: .older))
        XCTAssertEqual(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: 20,
                boundaryContext: ChatHistoryPagingBoundaryContext(
                    firstRealSection: 0,
                    lastRealSection: 599,
                    visibleRealSections: [0, 1, 2]
                )
            ),
            .older
        )

        controller.archiveWindowCommittedCoverageGeneration = 0
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertFalse(controller.canRequestTimelineBoundary(direction: .older))
    }

    func testCommittedTimelineScopeAuthorizationBindsStateProofAndConversation() throws {
        let actorSnapshot = try makeSnapshot(generation: 7)
        let scope = try XCTUnwrap(ChatTimelineVerifiedScope(
            conversationKey: ChatTimelineConversationKey(
                owner: conversation.owner,
                jid: conversation.jid,
                conversationType: conversation.conversationType
            ),
            segment: actorSnapshot.verifiedSegment,
            coverageGeneration: 8,
            freshnessToken: actorSnapshot.freshnessToken
        ))
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
                state: .verified(actorSnapshot),
                committedCoverageGeneration: 8,
                sessionScope: scope,
                requiredScope: scope,
                conversationKey: scope.conversationKey,
                isShowingSkeleton: false,
                hasPendingPresentation: false
            ),
            "An older actor snapshot from the same session must not revoke a newer live proof"
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
                state: .authoritativeEmpty(
                    target: .latest,
                    freshnessToken: actorSnapshot.freshnessToken
                ),
                committedCoverageGeneration: 8,
                sessionScope: scope,
                requiredScope: scope,
                conversationKey: scope.conversationKey,
                isShowingSkeleton: false,
                hasPendingPresentation: false
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
                state: .authoritativeEmpty(
                    target: .latest,
                    freshnessToken: actorSnapshot.freshnessToken
                ),
                committedCoverageGeneration: 0,
                sessionScope: nil,
                requiredScope: nil,
                conversationKey: scope.conversationKey,
                isShowingSkeleton: false,
                hasPendingPresentation: false
            ),
            "The authoritative-empty baseline is not a paging or local-target proof"
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
                state: .verified(actorSnapshot),
                committedCoverageGeneration: 8,
                sessionScope: scope,
                requiredScope: scope,
                conversationKey: ChatTimelineConversationKey(
                    owner: conversation.owner,
                    jid: "other@example.org",
                    conversationType: conversation.conversationType
                ),
                isShowingSkeleton: false,
                hasPendingPresentation: false
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
                state: .verified(actorSnapshot),
                committedCoverageGeneration: 8,
                sessionScope: scope,
                requiredScope: scope,
                conversationKey: scope.conversationKey,
                isShowingSkeleton: false,
                hasPendingPresentation: true
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.authorizesCommittedTimelineScope(
                state: .authoritativeEmpty(
                    target: .latest,
                    freshnessToken: .sessionMAM(
                        connectionGeneration: 2,
                        queryID: "stale-session"
                    )
                ),
                committedCoverageGeneration: 8,
                sessionScope: scope,
                requiredScope: scope,
                conversationKey: scope.conversationKey,
                isShowingSkeleton: false,
                hasPendingPresentation: false
            ),
            "A reconnect token cannot authorize the previous session scope"
        )
    }

    @MainActor
    func testCommittedLocalPresentationTokenExcludesStoreAndRejectsStaleApply() throws {
        let controller = ChatViewController()
        let snapshot = try makeSnapshot(generation: 7)
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 7
        controller.showSkeletonObserver.accept(false)
        try installTimelineSession(on: controller, snapshot: snapshot)
        let session = try XCTUnwrap(controller.timelineSession)
        let scope = try XCTUnwrap(session.verifiedScope)
        controller.archiveWindowApplyGeneration = 11
        let token = ChatCommittedTimelineLocalPresentationToken(
            id: UUID(),
            purpose: .sensitiveReveal,
            scope: scope,
            sessionGeneration: session.snapshot.generation,
            applyGeneration: 11
        )

        XCTAssertTrue(controller.beginCommittedTimelineLocalPresentation(token))
        XCTAssertNil(controller.committedTimelineScope())
        XCTAssertEqual(
            controller.committedTimelineScope(
                matching: scope,
                allowingLocalPresentationID: token.id
            ),
            scope
        )

        controller.archiveWindowApplyGeneration = 12
        XCTAssertNil(controller.committedTimelineScope(
            matching: scope,
            allowingLocalPresentationID: token.id
        ))
        controller.invalidateCommittedTimelineLocalPresentation()
        XCTAssertNil(controller.committedTimelineLocalPresentationToken)
    }

    @MainActor
    func testQueuedLiveProofDoesNotRevokeActiveRevealOrLocalTargetOwner() throws {
        let controller = ChatViewController()
        let snapshot = try makeSnapshot(generation: 7)
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 7
        controller.showSkeletonObserver.accept(false)
        try installTimelineSession(on: controller, snapshot: snapshot)
        let session = try XCTUnwrap(controller.timelineSession)
        let scope = try XCTUnwrap(session.verifiedScope)
        let queuedLiveAdmission = ArchiveLiveEdgeAdmission(
            conversation: conversation,
            primaryID: "p10",
            latestWindow: snapshot,
            presentationIntent: ArchiveIntentDescriptor(
                conversation: conversation,
                locator: .latest,
                contextBefore: ArchivePageSizing.initial,
                contextAfter: 0
            )
        )

        for (offset, purpose) in [
            ChatCommittedTimelineLocalPresentationPurpose.sensitiveReveal,
            .localTarget,
        ].enumerated() {
            let applyGeneration = UInt64(13 + offset)
            controller.archiveWindowApplyGeneration = applyGeneration
            let token = ChatCommittedTimelineLocalPresentationToken(
                id: UUID(),
                purpose: purpose,
                scope: scope,
                sessionGeneration: session.snapshot.generation,
                applyGeneration: applyGeneration
            )
            XCTAssertTrue(
                controller.beginCommittedTimelineLocalPresentation(token)
            )
            controller.archiveWindowPendingLiveEdgeAdmission =
                queuedLiveAdmission
            XCTAssertNil(
                controller.committedTimelineScope(
                    matching: scope,
                    allowingLocalPresentationID: token.id
                ),
                "Queued live proof requires explicit owner-lane admission"
            )
            XCTAssertEqual(
                controller.committedTimelineScope(
                    matching: scope,
                    allowingLocalPresentationID: token.id,
                    allowsPendingLiveEdgeAdmission: true
                ),
                scope,
                "Queued proof-only live admission cannot revoke \(purpose)"
            )
            controller.archiveWindowPendingLiveEdgeAdmission = nil
            controller.invalidateCommittedTimelineLocalPresentation()
        }
    }

    func testLiveEdgeReprepareRetriesOnceOnlyWhileSameAdmissionRemainsCurrent() {
        XCTAssertTrue(ChatArchiveLiveEdgeRepreparePolicy.shouldReprepare(
            remainsCurrent: true,
            completedRetryCount: 0
        ))
        XCTAssertFalse(ChatArchiveLiveEdgeRepreparePolicy.shouldReprepare(
            remainsCurrent: true,
            completedRetryCount: 1
        ))
        XCTAssertFalse(ChatArchiveLiveEdgeRepreparePolicy.shouldReprepare(
            remainsCurrent: false,
            completedRetryCount: 0
        ))
    }

    func testSensitiveRevealFailureRetriesOnceOnlyWhileScopeRemainsCurrent() {
        XCTAssertTrue(
            ChatCommittedTimelineSensitiveRevealRetryPolicy.shouldRetry(
                remainsInCommittedScope: true,
                hasNewRevealRequest: false,
                didFail: true,
                retryCount: 0
            )
        )
        XCTAssertFalse(
            ChatCommittedTimelineSensitiveRevealRetryPolicy.shouldRetry(
                remainsInCommittedScope: true,
                hasNewRevealRequest: false,
                didFail: true,
                retryCount: 1
            )
        )
        XCTAssertTrue(
            ChatCommittedTimelineSensitiveRevealRetryPolicy.shouldRetry(
                remainsInCommittedScope: true,
                hasNewRevealRequest: true,
                didFail: false,
                retryCount: 1
            )
        )
        XCTAssertFalse(
            ChatCommittedTimelineSensitiveRevealRetryPolicy.shouldRetry(
                remainsInCommittedScope: false,
                hasNewRevealRequest: true,
                didFail: true,
                retryCount: 0
            )
        )
    }

    func testAuthoritativeEmptyPendingTargetRetriesOnlyWhenTargetIsDisjoint() throws {
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "42"))

        XCTAssertEqual(
            ChatAuthoritativeEmptyPendingTargetPolicy.action(
                emptyTarget: .latest,
                requestedTarget: .archiveID(cursor)
            ),
            .submitArchiveTarget
        )
        XCTAssertEqual(
            ChatAuthoritativeEmptyPendingTargetPolicy.action(
                emptyTarget: .archiveID(cursor),
                requestedTarget: .archiveID(cursor)
            ),
            .failTargetMissing
        )
        XCTAssertEqual(
            ChatAuthoritativeEmptyPendingTargetPolicy.action(
                emptyTarget: .latest,
                requestedTarget: nil
            ),
            .failTargetMissing
        )
    }

    @MainActor
    func testCancelledAuthoritativeEmptyMappingNeverShowsSkeleton() {
        let controller = ChatViewController()
        controller.loadViewIfNeeded()
        controller.showSkeletonObserver.accept(true)
        let stateTask = Task<Void, Never> {}
        controller.archiveWindowStateTask = stateTask
        defer {
            stateTask.cancel()
            controller.archiveWindowStateTask = nil
        }
        controller.archiveWindowApplyGeneration = 9
        controller.archiveWindowAuthoritativeEmptyApplyGeneration = 9
        controller.archiveWindowAuthoritativeEmptyMappingGeneration = 44
        controller.archiveWindowState = .authoritativeEmpty(
            target: .latest,
            freshnessToken: .sessionMAM(
                connectionGeneration: 1,
                queryID: "cancelled-empty"
            )
        )

        controller.finishCancelledArchiveEngineAuthoritativeEmptyApply(
            applyGeneration: 9,
            mappingGeneration: 44
        )

        XCTAssertNil(controller.archiveWindowAuthoritativeEmptyApplyGeneration)
        XCTAssertNil(controller.archiveWindowAuthoritativeEmptyMappingGeneration)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertEqual(
            controller.archiveWindowState,
            .authoritativeEmpty(
                target: .latest,
                freshnessToken: .sessionMAM(
                    connectionGeneration: 1,
                    queryID: "cancelled-empty"
                )
            )
        )
    }

    @MainActor
    func testInteractiveShortWindowChoosesOpenBoundaryFromGestureDirection() throws {
        let controller = ChatViewController()
        let snapshot = try makeSnapshot(
            generation: 8,
            reachesArchiveStart: false,
            reachesLiveEdge: false
        )
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 8
        controller.archiveWindowPendingSnapshot = nil
        controller.showSkeletonObserver.accept(false)
        try installTimelineSession(on: controller, snapshot: snapshot)
        let entireWindow = ChatHistoryPagingBoundaryContext(
            firstRealSection: 0,
            lastRealSection: 6,
            visibleRealSections: Array(0...6)
        )

        XCTAssertEqual(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: 18,
                boundaryContext: entireWindow
            ),
            .older
        )
        XCTAssertEqual(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: -18,
                boundaryContext: entireWindow
            ),
            .newer
        )
        XCTAssertNil(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: 0,
                boundaryContext: entireWindow
            )
        )
    }

    @MainActor
    func testBoundaryDecisionWaitsForPendingAtomicApplyInsteadOfCrossingUnknownWindow() throws {
        let controller = ChatViewController()
        let current = try makeSnapshot(
            generation: 9,
            reachesArchiveStart: false,
            reachesLiveEdge: true
        )
        controller.archiveWindowState = .verified(current)
        controller.archiveWindowCommittedCoverageGeneration = 9
        controller.archiveWindowPendingSnapshot = try makeSnapshot(
            generation: 10,
            target: .older(before: XCTUnwrap(ArchiveCursor(rawValue: "10"))),
            reachesArchiveStart: false,
            reachesLiveEdge: true
        )
        controller.showSkeletonObserver.accept(false)

        XCTAssertNil(
            controller.interactiveBoundaryPagingDirection(
                isUserScrolling: true,
                gestureTranslationY: 18,
                boundaryContext: ChatHistoryPagingBoundaryContext(
                    firstRealSection: 0,
                    lastRealSection: 30,
                    visibleRealSections: [0, 1, 2]
                )
            ),
            "Paging must resume only after the previous verified page is atomically presented"
        )
    }

    func testUserLatestJumpBuildsAnEngineTargetInsteadOfRematerializingLocalArchive() {
        let intent = ChatArchiveWindowPresentationPolicy.latestTargetIntent(
            conversation: conversation
        )

        XCTAssertEqual(intent.conversation, conversation)
        XCTAssertEqual(intent.locator, .latest)
        XCTAssertEqual(intent.contextBefore, ArchivePageSizing.initial)
        XCTAssertEqual(intent.contextAfter, 0)
        XCTAssertEqual(intent.priority, .target)
    }

    @MainActor
    func testCleanLatestStackedPreparationCommitsBoundedLocalFrameBeforeBackgroundMapping() async throws {
        try await assertLatestStackedPreparationCommitsBoundedLocalFrame(hasSyncHead: true)
    }

    @MainActor
    func testPreviouslyLoadedLatestWithoutSyncHeadCommitsBoundedLocalFrame() async throws {
        try await assertLatestStackedPreparationCommitsBoundedLocalFrame(hasSyncHead: false)
    }

    @MainActor
    private func assertLatestStackedPreparationCommitsBoundedLocalFrame(hasSyncHead: Bool) async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "InitialCachedFrame-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let rows = (0..<320).map { index in
            let row = message(primary: "opening-cached-\(index)", archiveID: "\(1000 + index)")
            row.messageId = "opening-cached-id-\(index)"
            row.body = "Cached message \(index): the first visible screen must already include the newest message."
            row.legacyBody = row.body
            row.sentDate = row.date
            row.historyPositionOrdinal = Int64(index + 1)
            return row
        }
        let newest = try XCTUnwrap(rows.last)
        let chat = LastChatsStorageItem()
        chat.primary = LastChatsStorageItem.genPrimary(jid: conversation.jid, owner: conversation.owner,
            conversationType: conversation.conversationType)
        chat.owner = conversation.owner
        chat.jid = conversation.jid
        chat.conversationType = conversation.conversationType
        chat.lastMessage = newest
        chat.messageDate = newest.date
        chat.lastMessageId = newest.messageId
        chat.isInitialArchiveLoaded = true
        if hasSyncHead {
            chat.archiveSyncHead = .init(stanzaID: newest.archivedId, messageID: newest.messageId, awaitsFirstPage: false)
        }
        let segment = try XCTUnwrap(ArchiveCoverageSegment(
            orderedArchiveIDs: rows.compactMap { ArchiveCursor(rawValue: $0.mamArchiveId) },
            reachesArchiveStart: true, reachesLiveEdge: true, fingerprint: "session:1", isVerified: true))
        try realm.write {
            realm.add(rows)
            realm.add(chat)
            let storage = ConversationArchiveCoverageStorageItem.ensure(key: conversation, in: realm)
            storage.archiveFreshnessFingerprint = segment.fingerprint
            storage.coverageGeneration = 1
            storage.segments = [segment]
        }

        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        defer { controller.performTerminalChatResourceTeardownForTesting() }

        let barrierEntered = expectation(description: "the local mapping queue is held before preparation")
        let releaseMapping = DispatchSemaphore(value: 0)
        controller.datasetMappingQueue.async(flags: .barrier) {
            barrierEntered.fulfill()
            _ = releaseMapping.wait(timeout: .now() + 5)
        }
        defer { releaseMapping.signal() }
        await fulfillment(of: [barrierEntered], timeout: 3)

        let prepared = expectation(description: "navigation receives a committed first frame")
        var completionCount = 0
        controller.prepareForStackedNavigationPresentation(
            targetBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
        ) {
            completionCount += 1
            defer { prepared.fulfill() }
            let collection = controller.messagesCollectionView
            XCTAssertEqual(controller.datasource.last(where: { !$0.isFakeMessage })?.primary, newest.primary)
            XCTAssertEqual(controller.datasourceSnapshot.items.last(where: { !$0.isFakeMessage })?.primary, newest.primary)
            XCTAssertLessThan(controller.datasource.filter { !$0.isFakeMessage }.count, ArchivePageSizing.initial)
            XCTAssertEqual(collection.numberOfSections, controller.datasource.count)
            XCTAssertFalse(controller.showSkeletonObserver.value)
            XCTAssertGreaterThan(collection.contentSize.height, collection.bounds.height)
            let bottom = max(-collection.adjustedContentInset.top,
                collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
            XCTAssertEqual(collection.contentOffset.y, bottom, accuracy: 0.5)
            XCTAssertNil(controller.committedTimelineScope())
            XCTAssertFalse(controller.canAdvanceReadStateFromVisiblePresentation())
        }

        XCTAssertEqual(completionCount, 1, "A locally available first frame must not wait for background mapping")
        XCTAssertFalse(controller.datasource.isEmpty)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        releaseMapping.signal()

        await fulfillment(of: [prepared], timeout: 5)
        XCTAssertEqual(completionCount, 1)
    }

    @MainActor
    func testCancelledOrdinaryStackedPreparationCannotFinishWhenDelayedCacheReturns() async throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "CancelledCachedFrame-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let row = message(primary: "cancelled-opening-cached", archiveID: "1000")
        row.messageId = "cancelled-opening-id"
        row.body = "Cached message from the cancelled chat opening."
        row.legacyBody = row.body
        row.sentDate = row.date
        row.historyPositionOrdinal = 1
        try realm.write { realm.add(row) }

        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        defer { controller.performTerminalChatResourceTeardownForTesting() }

        let barrierEntered = expectation(description: "cache work cannot finish during navigation preparation")
        let releaseMapping = DispatchSemaphore(value: 0)
        controller.datasetMappingQueue.async(flags: .barrier) {
            barrierEntered.fulfill()
            _ = releaseMapping.wait(timeout: .now() + 5)
        }
        defer { releaseMapping.signal() }
        await fulfillment(of: [barrierEntered], timeout: 3)

        var completionCount = 0
        controller.prepareForStackedNavigationPresentation(
            targetBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
        ) { completionCount += 1 }
        XCTAssertTrue(controller.isPreparingStackedNavigationPresentation)
        XCTAssertEqual(completionCount, 0)
        controller.cancelStackedNavigationPresentationPreparation()

        let drained = expectation(description: "the cancelled map and its main queue callback have drained")
        controller.datasetMappingQueue.async(flags: .barrier) {
            DispatchQueue.main.async { drained.fulfill() }
        }
        releaseMapping.signal()
        await fulfillment(of: [drained], timeout: 5)

        XCTAssertFalse(controller.isPreparingStackedNavigationPresentation)
        XCTAssertEqual(completionCount, 0, "Late cached rows cannot push a cancelled destination")
    }

    @MainActor
    func testSkeletonTracksConsecutiveWidthsBeforeRemappingFinishes() throws {
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = .group
        controller.loadViewIfNeeded()
        controller.stopArchiveEnginePresentationSubscription()
        defer { controller.performTerminalChatResourceTeardownForTesting() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.view.layoutIfNeeded()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "resize-test")
        controller.pendingOpenMessageRequest = request
        controller.archiveWindowState = .skeleton(reason: .boundaryGap, target: .firstUnread(after: nil))
        let ready = expectation(description: "Initial skeleton installed")
        controller.isPreparingStackedNavigationPresentation = true
        controller.initialTargetFirstFrameContext = .init(request: request) { ready.fulfill() }
        controller.setSkeletonVisible(true)
        XCTAssertTrue(controller.commitArchiveEngineOpeningSkeletonSynchronously())
        wait(for: [ready], timeout: 5)

        let overlay = controller.skeletonView
        let generation = overlay.generation
        let trailing = overlay.bounds.width - (try XCTUnwrap(overlay.shapes.first { $0.tone == .outgoing })).frame.maxX
        let leading = try XCTUnwrap(overlay.shapes.first { $0.avatar == .message }).frame.minX
        // Do not yield the main queue between changes. No completed remap can
        // replace the visible mask until after all these assertions.
        for width: CGFloat in [350, 768, 320] {
            let previous = try XCTUnwrap(controller.skeletonPreparation)
            controller.view.frame.size.width = width
            controller.view.layoutIfNeeded()
            controller.refreshOpeningSkeletonLayout()
            XCTAssertTrue(previous.token.isCancelled)
            XCTAssertFalse(controller.hasPreparedOpeningSkeleton)
            XCTAssertEqual(overlay.generation, generation)
            XCTAssertEqual(overlay.frame.width, width)
            let outgoing = try XCTUnwrap(overlay.shapes.first { $0.tone == .outgoing })
            XCTAssertEqual(width - outgoing.frame.maxX, trailing, accuracy: 0.5)
            XCTAssertEqual(try XCTUnwrap(overlay.shapes.first { $0.avatar == .message }).frame.minX,
                           leading, accuracy: 0.5)
            XCTAssertTrue(overlay.shapes.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
            XCTAssertFalse(controller.messagesCollectionView.isScrollEnabled)
        }

        let remapped = expectation(description: "Only the final layout releases navigation")
        controller.isPreparingStackedNavigationPresentation = true
        controller.initialTargetFirstFrameContext = .init(request: request) { remapped.fulfill() }
        wait(for: [remapped], timeout: 5)
        XCTAssertTrue(controller.hasPreparedOpeningSkeleton)
        XCTAssertEqual(overlay.bounds.width, 320)
        XCTAssertEqual(overlay.generation, generation)
    }

    @MainActor
    func testUnreadGapReleasesNavigationWithInstalledOverlayButRetainsTarget() throws {
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.loadViewIfNeeded()
        controller.stopArchiveEnginePresentationSubscription()
        defer { controller.performTerminalChatResourceTeardownForTesting() }
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.view.layoutIfNeeded()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "unread-gap-test")
        let locator = ArchiveWindowLocator.firstUnread(after: try XCTUnwrap(ArchiveCursor(rawValue: "mam:α")))
        controller.archiveWindowIntent = .init(conversation: conversation, locator: locator,
            contextBefore: 30, contextAfter: 30, priority: .target)
        controller.pendingOpenMessageRequest = request
        controller.archiveWindowTargetOpenRequest = request
        controller.isPreparingStackedNavigationPresentation = true
        controller.archiveWindowState = .skeleton(reason: .boundaryGap, target: locator)
        let ready = expectation(description: "Installed unread skeleton")
        controller.initialTargetFirstFrameContext = .init(request: request) {
            XCTAssertTrue(controller.hasPreparedOpeningSkeleton)
            XCTAssertFalse(controller.messagesCollectionView.isScrollEnabled)
            XCTAssertTrue(controller.datasource.isEmpty)
            ready.fulfill()
        }
        controller.setSkeletonVisible(true)
        XCTAssertTrue(controller.commitArchiveEngineOpeningSkeletonSynchronously())
        wait(for: [ready], timeout: 5)
        XCTAssertEqual(controller.pendingOpenMessageRequest, request)
        XCTAssertFalse(controller.initialTargetFirstFrameContext?.isAwaitingPreparationCompletion ?? true)
        controller.dismissOpeningSkeleton()
        XCTAssertFalse(controller.skeletonView.isInstalled)
    }

    @MainActor
    func testDirtyLatestStackedPreparationCommitsSkeletonBeforeCompletionAndDoesNotExpire() throws {
        let previous = Realm.Configuration.defaultConfiguration
        let previousAccounts = AccountManager.shared.users
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "DirtyOpeningSkeleton-\(UUID())")
        let account = Account(jid: conversation.owner, queue: DispatchQueue(label: "DirtyOpeningSkeleton"))
        AccountManager.shared.users = [account]
        defer {
            account.queue.sync {}
            AccountManager.shared.users = previousAccounts
            Realm.Configuration.defaultConfiguration = previous
        }
        let realm = try WRealm.safe()
        let chat = LastChatsStorageItem()
        chat.primary = LastChatsStorageItem.genPrimary(jid: conversation.jid, owner: conversation.owner,
            conversationType: conversation.conversationType)
        chat.owner = conversation.owner
        chat.jid = conversation.jid
        chat.conversationType = conversation.conversationType
        chat.archiveSyncHead = .init(stanzaID: "synced-head", messageID: nil, awaitsFirstPage: true)
        try realm.write { realm.add(chat) }
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.loadViewIfNeeded()
        defer { controller.performTerminalChatResourceTeardownForTesting() }

        let ready = expectation(description: "Measured skeleton before navigation")
        let archived = message(primary: "cached", archiveID: "41")
        archived.body = "Local history"
        archived.outgoing = true
        let hidden = message(primary: "hidden", archiveID: "42")
        hidden.isLocallyHiddenByReport = true
        let expired = message(primary: "expired", archiveID: "43")
        expired.autoDeleteExpiresAt = 1
        let deleted = message(primary: "deleted", archiveID: "44")
        deleted.isDeleted = true
        try realm.write { realm.add([archived, hidden, expired, deleted]) }
        let started = ProcessInfo.processInfo.systemUptime
        controller.prepareForStackedNavigationPresentation(
            targetBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
        ) {
            XCTAssertTrue(controller.skeletonView.isInstalled)
            XCTAssertFalse(controller.messagesCollectionView.isScrollEnabled)
            XCTAssertTrue(controller.datasource.isEmpty)
            XCTAssertTrue(controller.datasourceSnapshot.items.isEmpty)
            XCTAssertEqual(controller.messagesCollectionView.numberOfSections, 0)
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            print("Chat skeleton first frame in milliseconds = \(elapsed * 1_000)")
            let bubbles = controller.skeletonPreparation?.composition?.local.filter { $0.kind == .bubble }
            XCTAssertEqual(bubbles?.count, 1, "Only the visible archived message belongs to the measured suffix")
            let overlay = controller.skeletonView
            XCTAssertLessThanOrEqual(overlay.shapes.map(\.frame.minY).min() ?? .infinity, 8,
                                     "Short histories must cover the viewport up to the header")
            let local = ChatSkeletonRow.shapes(rows: controller.skeletonPreparation?.composition?.local ?? [],
                                                size: overlay.bounds.size, section: .zero)
            XCTAssertGreaterThan(overlay.shapes.count, local.count)
            XCTAssertEqual(Array(overlay.shapes.prefix(local.count)).map(\.frame), local.map(\.frame))
            for (visible, measured) in zip(overlay.shapes, local) {
                XCTAssertEqual(visible.path, measured.path)
            }
            XCTAssertEqual(bubbles?.first?.side, .right)
            XCTAssertEqual(overlay.shapes.first?.tone, .outgoing)
            ready.fulfill()
        }
        wait(for: [ready], timeout: 3)
        XCTAssertTrue(controller.showSkeletonObserver.value)
        XCTAssertNil(controller.archiveOpeningWaitToken)
        controller.expireArchiveOpeningWaitForTesting()
        XCTAssertTrue(controller.skeletonView.isInstalled)
        XCTAssertFalse(controller.shouldShowInitialMessage.value)
    }

    func testOpeningSkeletonOnlyReadsLocalHistoryWithoutSubmittingArchiveWork() throws {
        let preparation = try sourceMethod(named: "private func prepareOpeningSkeletonIfNeeded()",
                                           in: chatDatasetSource())
        XCTAssertTrue(preparation.contains(".initialLatestWindow(limit: limit)"))
        for operation in ["submit(", "submitArchiveEngine", "attachArchiveEnginePresentationDemand(",
                          "markAsRead(", "applyChatDatasource(", "realm.write"] {
            XCTAssertFalse(preparation.contains(operation), operation)
        }
    }

    @MainActor
    func testCancelledOpeningCannotInstallLateLocalGeometry() throws {
        let controller = ChatViewController()
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        controller.loadViewIfNeeded()
        defer { controller.performTerminalChatResourceTeardownForTesting() }
        controller.archiveWindowState = .skeleton(reason: .opening, target: .latest)
        controller.archiveSkeletonBeganAt = Date()
        controller.showSkeletonObserver.accept(true)
        controller.messagesCollectionView.frame = .zero
        controller.commitArchiveEngineOpeningSkeletonSynchronously()
        XCTAssertNil(controller.skeletonPreparation)
        controller.messagesCollectionView.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.refreshOpeningSkeletonLayout()
        let job = try XCTUnwrap(controller.skeletonPreparation)
        controller.cancelStackedNavigationPresentationPreparation()
        XCTAssertTrue(job.token.isCancelled)
        XCTAssertNil(controller.skeletonPreparation)
        controller.refreshOpeningSkeletonLayout()
        XCTAssertNil(controller.skeletonPreparation)
        XCTAssertFalse(controller.skeletonView.isInstalled)
    }

    func testOpeningOwnsInteractiveLaneAndReplacementTargetsCommitPresentationBeforeArchiveSubmit() throws {
        let source = try archiveEngineSource()
        let opening = try sourceMethod(named: "internal func startArchiveEnginePresentationIfNeeded()", in: source)
        XCTAssertLessThan(
            try XCTUnwrap(opening.range(of: "beginArchiveInteractiveCriticalSection()")).lowerBound,
            try XCTUnwrap(opening.range(of: "commitArchiveEngineOpeningSkeletonSynchronously()")).lowerBound,
            "Loaded opening still owns the interactive lane before committing its presentation"
        )
        let earlyOpening = try sourceMethod(
            named: "internal func prepareArchiveEngineRequestBeforeLoadingViewIfNeeded()", in: source)
        XCTAssertLessThan(
            try XCTUnwrap(earlyOpening.range(of: "beginArchiveInteractiveCriticalSection()")).lowerBound,
            try XCTUnwrap(earlyOpening.range(of: "attachArchiveEnginePresentationDemand(")).lowerBound,
            "Cold opening dispatch owns the interactive lane while UIKit prepares independently"
        )
        let dispatch = try sourceMethod(named: "private func attachArchiveEnginePresentationDemand(", in: source)
        XCTAssertNotNil(dispatch.range(of: "submit(intent)"))
        for marker in [
            "internal func submitArchiveEngineLatestTarget()",
        ] {
            let method = try sourceMethod(named: marker, in: source)
            let skeletonCommit = try XCTUnwrap(
                method.range(
                    of: "commitArchiveEngineOpeningSkeletonSynchronously()"
                )
            )
            let gateAcquire = try XCTUnwrap(
                method.range(of: "beginArchiveInteractiveCriticalSection()")
            )
            let archiveSubmit = try XCTUnwrap(method.range(of: "submit(intent)"))
            XCTAssertLessThan(
                gateAcquire.lowerBound,
                skeletonCommit.lowerBound,
                "\(marker) must synchronously own the interactive lane before committing cached content or loading presentation"
            )
            XCTAssertLessThan(
                skeletonCommit.lowerBound,
                archiveSubmit.lowerBound,
                marker
            )
        }
        let target = try sourceMethod(named: "internal func submitArchiveEngineTarget(", in: source)
        let preparation = try sourceMethod(named: "private func prepareArchiveEngineTargetIntent(", in: source)
        XCTAssertLessThan(
            try XCTUnwrap(preparation.range(of: "beginArchiveInteractiveCriticalSection()")).lowerBound,
            try XCTUnwrap(preparation.range(of: "commitArchiveEngineOpeningSkeletonSynchronously()")).lowerBound
        )
        XCTAssertLessThan(
            try XCTUnwrap(target.range(of: "guard prepareArchiveEngineTargetIntent(intent)")).lowerBound,
            try XCTUnwrap(target.range(of: "submit(intent)")).lowerBound
        )
    }

    func testSkeletonRemainsFullUntilMatchingUIKitGenerationCommits() throws {
        let snapshot = try makeSnapshot(generation: 7)
        let state = ArchiveWindowState.verified(snapshot)

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
                for: state,
                committedCoverageGeneration: nil
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
                for: state,
                committedCoverageGeneration: 6
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
                for: state,
                committedCoverageGeneration: 7
            )
        )
    }

    func testOfflineAndRetryStateWithoutVerifiedScopeNeverRevealPreviouslyCommittedCache() throws {
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
                for: .skeleton(reason: .offline, target: .latest),
                committedCoverageGeneration: 99
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
                for: .retryableFailure(
                    ArchiveRetryableFailure(
                        message: "timeout",
                        retryCount: 7,
                        canRetry: true
                    ),
                    target: .latest
                ),
                committedCoverageGeneration: 99
            )
        )
    }

    @MainActor
    func testRetryableArchiveFailureRetainsMatchingCommittedVerifiedScope() throws {
        let controller = try controllerWithCommittedMessage()
        let scope = try XCTUnwrap(controller.timelineSession?.verifiedScope)
        let failure = ArchiveWindowState.retryableFailure(
            ArchiveRetryableFailure(message: "timeout", retryCount: 8, canRetry: true),
            target: .latest
        )

        XCTAssertFalse(ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
            for: failure,
            committedCoverageGeneration: 7,
            verifiedScope: scope
        ))
        XCTAssertTrue(ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
            for: failure,
            committedCoverageGeneration: nil,
            verifiedScope: scope
        ), "Uncommitted materialization must not become visible because a request failed")
        XCTAssertTrue(ChatArchiveWindowPresentationPolicy.shouldShowFullSkeleton(
            for: failure,
            committedCoverageGeneration: 6,
            verifiedScope: scope
        ), "A different generation must not authorize retained content")
    }

    func testVerifiedTimelineFactoryRejectsMissingOrOutOfCoverageRows() throws {
        let segment = try makeSegment(oldest: "10", newest: "30")
        let key = ChatTimelineConversationKey(
            owner: conversation.owner,
            jid: conversation.jid,
            conversationType: conversation.conversationType
        )
        let p10 = message(primary: "p10", archiveID: "10")
        let p20 = message(primary: "p20", archiveID: "20")
        let p40 = message(primary: "p40", archiveID: "40")

        XCTAssertNil(
            ChatArchiveVerifiedTimelineStateFactory.make(
                items: [p10],
                expectedPrimaryIDs: ["p10", "p20"],
                segment: segment,
                conversationKey: key
            )
        )
        XCTAssertNil(
            ChatArchiveVerifiedTimelineStateFactory.make(
                items: [p10, p40],
                expectedPrimaryIDs: ["p10", "p40"],
                segment: segment,
                conversationKey: key
            )
        )
    }

    func testVerifiedTimelineFactoryRejectsLegacyRawProtocolIDWithoutMAMResultID() throws {
        let segment = try makeSegment(oldest: "20", newest: "20")
        let key = ChatTimelineConversationKey(
            owner: conversation.owner,
            jid: conversation.jid,
            conversationType: conversation.conversationType
        )
        let legacy = message(primary: "legacy-p20", archiveID: "20")
        legacy.mamArchiveId = ""

        XCTAssertNil(ChatArchiveVerifiedTimelineStateFactory.make(
            items: [legacy],
            expectedPrimaryIDs: [legacy.primary],
            segment: segment,
            conversationKey: key
        ))
    }

    func testVerifiedTimelineFactoryOrdersRowsAndRepresentsBothUnknownEdges() throws {
        let segment = try makeSegment(
            oldest: "10",
            newest: "30",
            reachesArchiveStart: false,
            reachesLiveEdge: false,
            orderedArchiveIDs: ["10", "20", "30"]
        )
        let key = ChatTimelineConversationKey(
            owner: conversation.owner,
            jid: conversation.jid,
            conversationType: conversation.conversationType
        )
        let snapshot = try XCTUnwrap(
            ChatArchiveVerifiedTimelineStateFactory.make(
                items: [
                    message(primary: "p30", archiveID: "30"),
                    message(primary: "p10", archiveID: "10"),
                    message(primary: "p20", archiveID: "20"),
                ],
                expectedPrimaryIDs: ["p10", "p20", "p30"],
                segment: segment,
                conversationKey: key
            )
        )

        XCTAssertEqual(snapshot.items.map(\.primary), ["p10", "p20", "p30"])
        XCTAssertEqual(snapshot.state.residentPrimaryKeys, ["p10", "p20", "p30"])
        XCTAssertEqual(
            snapshot.state.segments,
            [
                .unknownOlder,
                .loadedRange(oldestArchiveId: "10", newestArchiveId: "30"),
                .unknownNewer,
            ]
        )
        XCTAssertFalse(snapshot.state.isResidentAtLiveTail)
    }

    func testVerifiedTimelineFactoryRepresentsConsumedOnlyArchiveWindowWithoutRows() throws {
        let segment = try makeSegment(
            oldest: "10",
            newest: "20",
            reachesArchiveStart: true,
            reachesLiveEdge: true
        )
        let key = ChatTimelineConversationKey(
            owner: conversation.owner,
            jid: conversation.jid,
            conversationType: conversation.conversationType
        )

        let snapshot = try XCTUnwrap(
            ChatArchiveVerifiedTimelineStateFactory.make(
                items: [],
                expectedPrimaryIDs: [],
                segment: segment,
                conversationKey: key
            )
        )

        XCTAssertEqual(snapshot.items, [])
        XCTAssertEqual(snapshot.state.residentPrimaryKeys, [])
        XCTAssertEqual(
            snapshot.state.segments,
            [
                .loadedRange(oldestArchiveId: "10", newestArchiveId: "20"),
                .liveTail,
            ]
        )
        XCTAssertTrue(snapshot.state.isResidentAtLiveTail)
    }

    func testConsumedOnlyLatestWindowDoesNotRequireANonexistentBottomMessage() throws {
        XCTAssertNil(
            ChatArchiveWindowPresentationPolicy.forceBottomAlignmentTarget(
                for: .latest,
                itemCount: 0
            )
        )
        XCTAssertEqual(
            ChatArchiveWindowPresentationPolicy.forceBottomAlignmentTarget(
                for: .latest,
                itemCount: 1
            ),
            .newestRealMessage
        )
        XCTAssertNil(
            ChatArchiveWindowPresentationPolicy.forceBottomAlignmentTarget(
                for: .older(before: try XCTUnwrap(ArchiveCursor(rawValue: "10"))),
                itemCount: 1
            )
        )
    }

    func testVerifiedPrefetchCanKeepAlreadyCommittedWindowVisibleDuringAtomicApply() throws {
        let current = try makeSnapshot(generation: 7)
        let incoming = try makeSnapshot(
            generation: 8,
            target: .older(before: XCTUnwrap(ArchiveCursor(rawValue: "10")))
        )

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldPreserveCommittedContent(
                currentState: .verified(current),
                committedCoverageGeneration: 7,
                incoming: incoming
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldPreserveCommittedContent(
                currentState: .skeleton(reason: .boundaryGap, target: incoming.target),
                committedCoverageGeneration: nil,
                incoming: incoming
            )
        )
    }

    func testRepeatedPresentationStartForSameSemanticIntentPreservesCommittedProof() {
        let current = ArchiveWindowIntent(
            conversation: conversation,
            locator: .latest,
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: .visibleIntegrity
        )
        let duplicate = ArchiveWindowIntent(
            conversation: conversation,
            locator: .latest,
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: .visibleIntegrity
        )

        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldResetForStart(
                isPresentationActive: true,
                currentIntent: current,
                incomingIntent: duplicate
            )
        )
    }

    func testPresentationStartResetsOnlyForFirstLifecycleAdmission() throws {
        let current = ArchiveWindowIntent(
            conversation: conversation,
            locator: .latest,
            contextBefore: ArchivePageSizing.initial,
            contextAfter: 0,
            priority: .visibleIntegrity
        )
        let target = ArchiveWindowIntent(
            conversation: conversation,
            locator: .older(before: try XCTUnwrap(ArchiveCursor(rawValue: "10"))),
            contextBefore: ArchivePageSizing.history,
            contextAfter: ArchivePageSizing.initial,
            priority: .visibleIntegrity
        )

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldResetForStart(
                isPresentationActive: false,
                currentIntent: nil,
                incomingIntent: current
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldResetForStart(
                isPresentationActive: true,
                currentIntent: current,
                incomingIntent: target
            )
        )
    }

    func testDuplicateVerifiedEmissionIsCoalescedWhilePendingAndAfterCommit() throws {
        let snapshot = try makeSnapshot(generation: 7)
        let state = ArchiveWindowState.verified(snapshot)

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldCoalesceVerifiedState(
                currentState: state,
                committedCoverageGeneration: nil,
                pendingSnapshot: snapshot,
                incoming: snapshot
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldCoalesceVerifiedState(
                currentState: state,
                committedCoverageGeneration: 7,
                pendingSnapshot: nil,
                incoming: snapshot
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldCoalesceVerifiedState(
                currentState: state,
                committedCoverageGeneration: nil,
                pendingSnapshot: nil,
                incoming: snapshot
            )
        )
    }

    func testMissingVerifiedPrimaryFailsClosedBeforePresentation() throws {
        let segment = try makeSegment(oldest: "10", newest: "11")

        XCTAssertNil(ChatArchiveVerifiedTimelineStateFactory.make(
            items: [message(primary: "p10", archiveID: "10")],
            expectedPrimaryIDs: ["p10", "missing-p11"],
            segment: segment,
            conversationKey: ChatTimelineConversationKey(
                owner: conversation.owner,
                jid: conversation.jid,
                conversationType: conversation.conversationType
            )
        ))
    }

    func testInvalidMaterializationPreservesCurrentPresentationAndRetriesSilently() throws {
        let source = try archiveEngineSource()
        let method = try sourceMethod(
            named: "private func finishArchiveEngineVerifiedMaterializationFailure(",
            in: source
        )

        XCTAssertFalse(method.contains("presentArchiveBoundaryRetry("))
        XCTAssertFalse(method.contains("archiveEngineRetryView.present"))
        XCTAssertFalse(method.contains("retryArchiveEngineWindow()"))
        XCTAssertTrue(method.contains("retryArchiveEngineVerifiedMaterialization("))
        XCTAssertTrue(method.contains("setSkeletonVisible(false)"))
        XCTAssertTrue(method.contains("setSkeletonVisible(true)"))
    }

    func testBenignLocalBoundaryDriftNeverEscalatesToEdgeRetry() {
        let benignFailures: [ChatTimelineLocalBoundaryFailure] = [
            .sessionGenerationChanged,
            .mappingCancelled,
            .atomicApplySuperseded,
            .transientAtomicApplyFailure,
        ]

        for failure in benignFailures {
            XCTAssertEqual(
                ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
                    for: failure,
                    isVisible: true,
                    retainsVerifiedProof: true,
                    completedRetryCount: 0
                ),
                .retryLocal,
                "\(failure) must remain an internal proof-scoped recovery"
            )
            XCTAssertEqual(
                ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
                    for: failure,
                    isVisible: false,
                    retainsVerifiedProof: true,
                    completedRetryCount: 0
                ),
                .dropSilent
            )
            XCTAssertEqual(
                ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
                    for: failure,
                    isVisible: true,
                    retainsVerifiedProof: true,
                    completedRetryCount:
                        ChatTimelineLocalBoundaryRecoveryPolicy.maximumRetryCount
                ),
                .dropSilent,
                "Persistent Realm/UIKit churn must terminate while preserving already verified content"
            )
        }
        XCTAssertEqual(
            ChatTimelineLocalBoundaryRecoveryPolicy.retryDelay(forAttempt: 1),
            0.05,
            accuracy: 0.000_1
        )
        XCTAssertEqual(
            ChatTimelineLocalBoundaryRecoveryPolicy.retryDelay(forAttempt: 99),
            0.5,
            accuracy: 0.000_1,
            "Repeated local drift must use capped backoff"
        )
    }

    func testProofConnectionOrTargetReplacementStillFailsClosed() {
        XCTAssertEqual(
            ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
                for: .invalidProof,
                isVisible: true,
                retainsVerifiedProof: true,
                completedRetryCount: 0
            ),
            .failClosed
        )
        XCTAssertEqual(
            ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
                for: .connectionOrTargetReplaced,
                isVisible: false,
                retainsVerifiedProof: true,
                completedRetryCount: 0
            ),
            .failClosed
        )
        XCTAssertEqual(
            ChatTimelineLocalBoundaryRecoveryPolicy.disposition(
                for: .sessionGenerationChanged,
                isVisible: true,
                retainsVerifiedProof: false,
                completedRetryCount: 0
            ),
            .failClosed
        )
    }

    func testBenignLocalBoundaryRecoveryCannotReenterPagingGatewayOrExposeRetry() throws {
        let source = try archiveEngineSource()
        let retry = try sourceMethod(
            named: "private func retryTimelineBoundaryLocally(",
            in: source
        )
        let recoveryRouter = try sourceMethod(
            named: "private func handleTimelineBoundaryLocalFailure(",
            in: source
        )
        let drop = try sourceMethod(
            named: "private func dropSilentTimelineBoundaryRequest(",
            in: source
        )

        for method in [retry, recoveryRouter, drop] {
            XCTAssertFalse(method.contains("submitArchiveEngineLatestTarget"))
            XCTAssertFalse(method.contains("submitArchiveEngineBoundaryExpansion"))
            XCTAssertFalse(method.contains("setSkeletonVisible(true)"))
            XCTAssertFalse(method.contains("archiveEngineRetryView.present"))
            XCTAssertFalse(method.contains("presentArchiveBoundaryRetry("))
        }
        XCTAssertFalse(
            retry.contains("requestTimelineBoundary("),
            "A proof-scoped local retry must not re-enter the gateway that can submit a second MAM"
        )
        XCTAssertFalse(
            retry.contains("preserveTimelineBoundaryContentWithRetry("),
            "Benign UIKit/Realm drift must not fall through to a user-facing edge retry"
        )
        XCTAssertTrue(retry.contains("localRecoveryAttempt"))
        XCTAssertTrue(retry.contains("let retryDelay"))
        XCTAssertTrue(
            recoveryRouter.contains(
                "completedRetryCount: request.localRecoveryAttempt"
            ),
            "Every failed local attempt must consume the bounded recovery budget"
        )
        XCTAssertTrue(
            retry.contains("asyncAfter"),
            "Repeated Realm/UIKit drift must use capped local backoff instead of spinning on main"
        )
        XCTAssertFalse(
            recoveryRouter.contains(".preserveContentWithEdgeRetry"),
            "The local failure router must keep verified generation, mapping and atomic-apply drift internal"
        )
        XCTAssertTrue(drop.contains("setSkeletonVisible(false)"))
    }

    func testLocalBoundaryInvalidationCallSitesUseTypedRecoveryRouter() throws {
        let source = try archiveEngineSource()
        let receive = try sourceMethod(
            named: "private func receiveTimelineBoundaryPreparation(",
            in: source
        )
        XCTAssertTrue(receive.contains("failure: .sessionGenerationChanged"))
        XCTAssertTrue(receive.contains("failure: .mappingCancelled"))
        XCTAssertTrue(receive.contains("classifyTimelineBoundaryInvalidProof("))
        XCTAssertFalse(receive.contains("failTimelineBoundaryClosed("))

        let classify = try sourceMethod(
            named: "private func classifyTimelineBoundaryInvalidProof(",
            in: source
        )
        XCTAssertTrue(classify.contains("session.verifiedScope == request.scope"))
        XCTAssertTrue(classify.contains("? .sessionGenerationChanged"))

        let apply = try sourceMethod(
            named: "private func applyPreparedTimelineBoundary(",
            in: source
        )
        XCTAssertTrue(apply.contains("validationFailure = .mappingCancelled"))
        XCTAssertTrue(apply.contains("validationFailure = .sessionGenerationChanged"))
        XCTAssertTrue(apply.contains("handleTimelineBoundaryLocalFailure("))
        XCTAssertFalse(apply.contains("failTimelineBoundaryClosed("))

        let atomic = try sourceMethod(
            named: "private func handlePreparedTimelineBoundaryApplyResult(",
            in: source
        )
        XCTAssertTrue(atomic.contains("localFailure = .atomicApplySuperseded"))
        XCTAssertTrue(atomic.contains("handleTimelineBoundaryLocalFailure("))
        XCTAssertFalse(atomic.contains("failTimelineBoundaryClosed("))
    }

    func testStaleBoundaryProofFailsClosedWithoutSubmittingMAM() throws {
        let source = try archiveEngineSource()
        let failClosed = try sourceMethod(
            named: "private func failTimelineBoundaryClosed(",
            in: source
        )
        XCTAssertTrue(
            failClosed.contains("hasNewerTimelineBoundaryPresentationOwner(request)")
        )
        XCTAssertTrue(failClosed.contains("invalidateArchiveEngineVerifiedScope()"))
        XCTAssertTrue(failClosed.contains("setSkeletonVisible(true)"))
        XCTAssertTrue(failClosed.contains("setDatasourceLoadingEnabled(false)"))
        XCTAssertFalse(failClosed.contains("submitArchiveEngineLatestTarget()"))
        XCTAssertFalse(failClosed.contains("submitArchiveEngineBoundaryExpansion"))
        XCTAssertFalse(failClosed.contains("archiveEngine.submit"))
        XCTAssertFalse(failClosed.contains("requestTimelineBoundary("))
    }

    func testSkeletonStateCommitFailureAndOfflineReleaseInteractiveGate() throws {
        let source = try archiveEngineSource()
        let handler = try sourceMethod(
            named: "internal func receiveArchiveWindowState(",
            in: source
        )

        XCTAssertTrue(handler.contains("let didCommitSkeleton"))
        XCTAssertTrue(handler.contains("if !didCommitSkeleton || reason == .offline"))
        XCTAssertTrue(handler.contains("let didCommitFailureSkeleton"))
        XCTAssertTrue(handler.contains("if !didCommitFailureSkeleton"))
        XCTAssertTrue(handler.contains("endArchiveInteractiveCriticalSection()"))
    }

    func testFailurePathsDoNotPresentLegacyRetryViews() throws {
        let source = try archiveEngineSource()
        let methods = [
            try sourceMethod(
                named: "private func handleTimelineBoundaryLocalFailure(",
                in: source
            ),
            try sourceMethod(
                named: "internal func receiveArchiveBoundaryTerminal(",
                in: source
            ),
            try sourceMethod(
                named: "private func finishArchiveEngineVerifiedMaterializationFailure(",
                in: source
            ),
            try sourceMethod(
                named: "internal func receiveArchiveWindowState(",
                in: source
            ),
            try sourceMethod(
                named: "private func applyArchiveEngineAuthoritativeEmpty(",
                in: source
            ),
            try sourceMethod(
                named: "internal func finishCancelledArchiveEngineAuthoritativeEmptyApply(",
                in: source
            ),
        ]

        for method in methods {
            XCTAssertFalse(method.contains("presentArchiveBoundaryRetry("))
            XCTAssertFalse(method.contains("archiveBoundaryRetryView.present"))
            XCTAssertFalse(method.contains("archiveEngineRetryView.present"))
        }
    }

    func testActivityIdleCannotSynthesizeBoundaryFailureOrFinishRequest() throws {
        let source = try archiveEngineSource()
        let method = try sourceMethod(
            named: "private func receiveArchiveWindowActivity(",
            in: source
        )

        XCTAssertFalse(method.contains("timelineBoundaryRequest = nil"))
        XCTAssertFalse(method.contains("archiveEngineRetryView.present"))
        XCTAssertFalse(method.contains("presentArchiveBoundaryRetry("))
        XCTAssertFalse(method.contains("endArchiveInteractiveCriticalSection()"))
    }

    func testBoundaryTerminalIsRequestKeyedAndSuccessWaitsForWinningUIKitApply() throws {
        let source = try archiveEngineSource()
        let receive = try sourceMethod(
            named: "internal func receiveArchiveBoundaryTerminal(",
            in: source
        )
        let completion = try sourceMethod(
            named: "private func completeSucceededRemoteTimelineBoundaryIfReady(",
            in: source
        )

        XCTAssertTrue(receive.contains("outcome.requestID"))
        XCTAssertTrue(receive.contains("request.remoteIntentID"))
        XCTAssertTrue(receive.contains("case .succeeded"))
        XCTAssertTrue(receive.contains("case .failed(let failure)"))
        XCTAssertTrue(receive.contains("case .cancelled"))
        let failedStart = try XCTUnwrap(
            receive.range(of: "case .failed(let failure):")
        ).lowerBound
        let cancelledStart = try XCTUnwrap(
            receive.range(
                of: "case .cancelled:",
                range: failedStart..<receive.endIndex
            )
        ).lowerBound
        let failed = String(receive[failedStart..<cancelledStart])
        let actionSwitch = try XCTUnwrap(
            failed.range(of: "switch failure.recoveryAction")
        )
        let beforeActionSwitch = String(failed[..<actionSwitch.lowerBound])
        let retryStart = try XCTUnwrap(
            failed.range(of: "case .retry:")
        ).lowerBound
        let recoverStart = try XCTUnwrap(
            failed.range(of: "case .recoverAccount:")
        ).lowerBound
        let retryBranch = String(failed[retryStart..<recoverStart])

        XCTAssertFalse(beforeActionSwitch.contains("timelineBoundaryRequest = nil"))
        XCTAssertTrue(retryBranch.contains("timelineBoundaryRequest = nil"))
        XCTAssertTrue(retryBranch.contains("completeArchiveBoundaryLoadingIndicator("))
        XCTAssertFalse(retryBranch.contains("requestTimelineBoundary("))
        XCTAssertFalse(retryBranch.contains("retryArchiveEngineWindow()"))
        XCTAssertFalse(failed.contains("presentArchiveBoundaryRetry("))
        XCTAssertFalse(failed.contains("archiveEngineRetryView.present"))
        XCTAssertFalse(failed.contains("setSkeletonVisible(true)"))
        XCTAssertFalse(failed.contains("archiveWindowCommittedCoverageGeneration = nil"))
        XCTAssertFalse(failed.contains("datasource ="))
        XCTAssertTrue(failed.contains("CredentialsExpiredPresenter"))
        XCTAssertTrue(completion.contains("request.didWinUIKitApply"))
        XCTAssertTrue(completion.contains("case .succeeded = request.remoteTerminal"))
        XCTAssertTrue(completion.contains("timelineBoundaryRequest = nil"))
    }

    @MainActor
    func testDetachedChatDoesNotStartAutomaticArchiveRecovery() throws {
        let controller = try controllerWithCommittedMessage()
        let request = controller.makeScrollDownUnreadBoundaryRequest(boundaryId: "7002")
        let (resolution, intent) = prepareReferenceResolution(controller, request: request)
        controller.detachArchiveEnginePresentationDemand()

        XCTAssertTrue(controller.failArchiveReferenceResolution(
            .timeout, request: request, resolutionID: resolution, expectedIntentID: intent
        ))
        controller.scheduleArchiveAutomaticRecoveryIfNeeded()

        XCTAssertNil(controller.archiveAutomaticRecoveryTask)
        XCTAssertEqual(controller.archiveAutomaticRecoveryAttempt, 0)
        XCTAssertTrue(controller.datasource.contains { $0.primary == "p10" })
    }

    func testFailureStateRetainsCachedDisplayBeforeRevokingArchiveAuthority() throws {
        let source = try archiveEngineSource()
        let handler = try sourceMethod(named: "internal func receiveArchiveWindowState(", in: source)
        let retain = try XCTUnwrap(handler.range(of: "retainArchiveHistoryVisibleMessages()"))
        let stateReplacement = try XCTUnwrap(handler.range(of: "archiveWindowState = state"))
        let revoke = try XCTUnwrap(handler.range(of: "invalidateArchiveEngineVerifiedScope()"))
        XCTAssertLessThan(retain.lowerBound, stateReplacement.lowerBound)
        XCTAssertLessThan(retain.lowerBound, revoke.lowerBound)
        XCTAssertTrue(handler.contains("archiveWindowCommittedCoverageGeneration = nil"))
        XCTAssertTrue(handler.contains("showNeutralArchivePendingStateIfNeeded()"))
    }

    func testOpeningWaitExpiresOnlyCurrentPresentationWithoutStartingArchiveWork() throws {
        let source = try archiveEngineSource()
        let expiry = try sourceMethod(named: "private func finishArchiveOpeningWait(", in: source)
        XCTAssertTrue(expiry.contains("archiveOpeningWaitToken == token"))
        XCTAssertTrue(expiry.contains("archiveOpeningWaitDescriptor == archiveWindowIntent?.semanticDescriptor"))
        XCTAssertTrue(expiry.contains("case .skeleton? = archiveWindowState"))
        XCTAssertTrue(expiry.contains("!datasource.contains(where: { !$0.isFakeMessage })"))
        XCTAssertTrue(expiry.contains("archiveOpeningWaitExpired = true"))
        XCTAssertTrue(expiry.contains("showNeutralArchivePendingStateIfNeeded(allowPendingRequest: true)"))
        XCTAssertFalse(expiry.contains("submit("))
        XCTAssertFalse(expiry.contains("retry("))
        XCTAssertFalse(expiry.contains("archiveWindowState ="))
        let cancel = try sourceMethod(named: "private func cancelArchiveOpeningWait()", in: source)
        XCTAssertTrue(cancel.contains("archiveOpeningWaitWorkItem?.cancel()"))
        XCTAssertTrue(cancel.contains("archiveOpeningWaitToken = nil"))
    }

    func testExpiredOpeningWaitPrecedesAnySkeletonMappingOrCommit() throws {
        let source = try chatDatasetSource()
        let commit = try sourceMethod(named: "internal func commitArchiveEngineOpeningSkeletonSynchronously()", in: source)
        let expiryGuard = try XCTUnwrap(commit.range(of: "if archiveOpeningWaitExpired,"))
        let neutral = try XCTUnwrap(commit.range(of: "showNeutralArchivePendingStateIfNeeded(allowPendingRequest: true)"))
        let mapping = try XCTUnwrap(commit.range(of: "prepareOpeningSkeletonIfNeeded()"))
        XCTAssertLessThan(expiryGuard.lowerBound, neutral.lowerBound)
        XCTAssertLessThan(neutral.lowerBound, mapping.lowerBound)
        XCTAssertTrue(commit.contains("archiveOpeningWaitDescriptor == archiveWindowIntent?.semanticDescriptor"))
        XCTAssertTrue(commit.contains("if restoreArchiveHistoryFailurePresentationIfNeeded() { return true }"))
    }

    func testPrefetchRequiresMatchingCommittedProof() throws {
        let snapshot = try makeSnapshot(generation: 7)

        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.canPrefetch(
                snapshot: snapshot,
                committedCoverageGeneration: nil,
                isShowingSkeleton: true
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.canPrefetch(
                snapshot: snapshot,
                committedCoverageGeneration: 6,
                isShowingSkeleton: false
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.canPrefetch(
                snapshot: snapshot,
                committedCoverageGeneration: 7,
                isShowingSkeleton: false
            )
        )
    }

    func testPendingOpenRequestWaitsForVerifiedPresentationCommit() throws {
        let snapshot = try makeSnapshot(generation: 7)
        let state = ArchiveWindowState.verified(snapshot)

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldDeferOpenMessageRequest(
                isPresentationActive: true,
                state: state,
                committedCoverageGeneration: nil,
                pendingSnapshot: snapshot,
                isShowingSkeleton: true
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldDeferOpenMessageRequest(
                isPresentationActive: true,
                state: state,
                committedCoverageGeneration: 7,
                pendingSnapshot: nil,
                isShowingSkeleton: false
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldDeferOpenMessageRequest(
                isPresentationActive: false,
                state: nil,
                committedCoverageGeneration: nil,
                pendingSnapshot: nil,
                isShowingSkeleton: false
            )
        )
    }

    func testOnlyBoundaryExpansionPreservesTheExistingViewportAnchor() throws {
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "10"))

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldCapturePagingAnchor(
                for: .older(before: cursor)
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldCapturePagingAnchor(
                for: .newer(after: cursor)
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldCapturePagingAnchor(
                for: .latest
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldCapturePagingAnchor(
                for: .archiveID(cursor)
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldCapturePagingAnchor(
                for: .timestamp(Date())
            )
        )
    }

    func testOlderBoundaryApplyNeverDropsOffsetWhenLiveAnchorIsTemporarilyUnavailable() throws {
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "10"))
        let retainedAnchor = ChatHistoryPageAnchor(
            primary: "visible-message",
            viewportRelativeMinY: 37
        )

        XCTAssertEqual(
            ChatArchiveWindowPresentationPolicy.resolveBoundaryAnchor(
                for: .older(before: cursor),
                live: nil,
                retained: retainedAnchor
            ),
            retainedAnchor
        )

        let retainedPlan = ChatArchiveWindowPresentationPolicy.boundaryApplyPlan(
            for: .older(before: cursor),
            hasCapturedAnchor: true
        )
        XCTAssertFalse(retainedPlan.keepOffset)
        XCTAssertEqual(retainedPlan.restorePhase, .applyTransaction)

        let offsetFallbackPlan = ChatArchiveWindowPresentationPolicy.boundaryApplyPlan(
            for: .older(before: cursor),
            hasCapturedAnchor: false
        )
        XCTAssertTrue(offsetFallbackPlan.keepOffset)
        XCTAssertEqual(offsetFallbackPlan.restorePhase, .none)
    }

    func testCurrentBoundaryAnchorSupersedesAnchorCapturedAtRequestStart() throws {
        let cursor = try XCTUnwrap(ArchiveCursor(rawValue: "10"))
        let retainedAnchor = ChatHistoryPageAnchor(
            primary: "request-start-message",
            viewportRelativeMinY: 20
        )
        let liveAnchor = ChatHistoryPageAnchor(
            primary: "current-visible-message",
            viewportRelativeMinY: 44
        )

        XCTAssertEqual(
            ChatArchiveWindowPresentationPolicy.resolveBoundaryAnchor(
                for: .older(before: cursor),
                live: liveAnchor,
                retained: retainedAnchor
            ),
            liveAnchor
        )
        XCTAssertNil(
            ChatArchiveWindowPresentationPolicy.resolveBoundaryAnchor(
                for: .latest,
                live: liveAnchor,
                retained: retainedAnchor
            )
        )
    }

    func testMissingBoundaryAnchorFallsBackToSkeletonInsteadOfJumpingTheViewport() throws {
        let locator = ArchiveWindowLocator.older(
            before: try XCTUnwrap(ArchiveCursor(rawValue: "10"))
        )

        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryRecoverySkeleton(
                for: locator,
                hasUsableAnchor: false,
                hasCommittedContent: true
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryRecoverySkeleton(
                for: locator,
                hasUsableAnchor: true,
                hasCommittedContent: true
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldShowBoundaryRecoverySkeleton(
                for: .latest,
                hasUsableAnchor: false,
                hasCommittedContent: true
            )
        )
    }

    func testBoundaryPresentationRetriesTransientAtomicFailuresOnlyTwice() {
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldRetryAtomicApply(
                failure: .alignmentUnresolved(target: "anchor", error: 2),
                completedRetryCount: 0
            )
        )
        XCTAssertTrue(
            ChatArchiveWindowPresentationPolicy.shouldRetryAtomicApply(
                failure: .targetMissing(primary: "anchor"),
                completedRetryCount: 1
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldRetryAtomicApply(
                failure: .alignmentUnresolved(target: "anchor", error: 2),
                completedRetryCount: 2
            )
        )
        XCTAssertFalse(
            ChatArchiveWindowPresentationPolicy.shouldRetryAtomicApply(
                failure: .superseded,
                completedRetryCount: 0
            )
        )
    }

    func testPrependViewportFallbackAdmitsOnlyAnExactOldSuffix() {
        XCTAssertTrue(
            ChatPrependViewportFallbackPolicy.isEligible(
                previousPrimaryIDs: ["m67", "m68", "m69"],
                nextPrimaryIDs: ["m1", "m2", "m67", "m68", "m69"],
                anchorPrimary: "m68"
            )
        )
        XCTAssertFalse(
            ChatPrependViewportFallbackPolicy.isEligible(
                previousPrimaryIDs: ["m67", "m68", "m69"],
                nextPrimaryIDs: ["m1", "m67", "inserted", "m68", "m69"],
                anchorPrimary: "m68"
            )
        )
        XCTAssertFalse(
            ChatPrependViewportFallbackPolicy.isEligible(
                previousPrimaryIDs: ["m67", "m68", "m69"],
                nextPrimaryIDs: ["m1", "m2", "m67", "m68", "m69"],
                anchorPrimary: "missing"
            )
        )
    }

    func testPrependViewportFallbackUsesContentHeightDeltaAndClamps() {
        XCTAssertEqual(
            ChatPrependViewportFallbackPolicy.targetContentOffsetY(
                previousContentOffsetY: 120,
                previousContentHeight: 700,
                nextContentHeight: 1_100,
                minimumContentOffsetY: -20,
                maximumContentOffsetY: 900
            ),
            520,
            accuracy: 0.001
        )
        XCTAssertEqual(
            ChatPrependViewportFallbackPolicy.targetContentOffsetY(
                previousContentOffsetY: 800,
                previousContentHeight: 700,
                nextContentHeight: 1_100,
                minimumContentOffsetY: -20,
                maximumContentOffsetY: 900
            ),
            900,
            accuracy: 0.001
        )
    }

    @MainActor
    private func controllerWithCommittedMessage() throws -> ChatViewController {
        let controller = ChatViewController()
        controller.view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        controller.messagesCollectionView.messagesDataSource = controller
        controller.xabberInputView = ModernXabberInputView(frame: CGRect(x: 0, y: 800, width: 390, height: 44))
        let snapshot = try makeSnapshot(generation: 7)
        controller.archiveWindowState = .verified(snapshot)
        controller.archiveWindowCommittedCoverageGeneration = 7
        try installTimelineSession(on: controller, snapshot: snapshot)
        let item = try XCTUnwrap(controller.timelineSession?.snapshot.items.first)
        item.messageId = "retained-message"
        item.body = "Previously authenticated and committed content"
        item.legacyBody = item.body
        controller.datasource = controller.mapDataset(dataset: [item])
        controller.setSkeletonVisible(false)
        XCTAssertFalse(controller.showSkeletonObserver.value)
        XCTAssertFalse(controller.datasource.isEmpty)
        return controller
    }

    private func makeSnapshot(
        generation: UInt64,
        target: ArchiveWindowLocator = .latest,
        reachesArchiveStart: Bool = true,
        reachesLiveEdge: Bool = true
    ) throws -> ArchiveWindowSnapshot {
        ArchiveWindowSnapshot(
            messagePrimaryIDs: ["p10"],
            target: target,
            verifiedSegment: try makeSegment(
                oldest: "10",
                newest: "10",
                reachesArchiveStart: reachesArchiveStart,
                reachesLiveEdge: reachesLiveEdge
            ),
            coverageGeneration: generation,
            freshnessToken: .sessionMAM(
                connectionGeneration: 1,
                queryID: "presentation-\(generation)"
            )
        )
    }

    private func makeSegment(
        oldest: String,
        newest: String,
        reachesArchiveStart: Bool = true,
        reachesLiveEdge: Bool = true,
        orderedArchiveIDs: [String]? = nil
    ) throws -> ArchiveCoverageSegment {
        try XCTUnwrap(
            ArchiveCoverageSegment(
                oldest: XCTUnwrap(ArchiveCursor(rawValue: oldest)),
                newest: XCTUnwrap(ArchiveCursor(rawValue: newest)),
                reachesArchiveStart: reachesArchiveStart,
                reachesLiveEdge: reachesLiveEdge,
                fingerprint: "session:1",
                isVerified: true,
                orderedArchiveIDs: (orderedArchiveIDs ?? (oldest == newest ? [oldest] : [oldest, newest])).map {
                    try XCTUnwrap(ArchiveCursor(rawValue: $0))
                }
            )
        )
    }

    private func message(primary: String, archiveID: String) -> MessageStorageItem {
        let value = MessageStorageItem()
        value.primary = primary
        value.owner = conversation.owner
        value.opponent = conversation.jid
        value.conversationType = conversation.conversationType
        value.archivedId = archiveID
        value.mamArchiveId = archiveID
        value.date = Date(timeIntervalSince1970: TimeInterval(archiveID) ?? 0)
        return value
    }

    private func archiveEngineSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(
                "xabber/controllers/chats/chat/extension/ChatViewController+ArchiveEngine.swift"
            ),
            encoding: .utf8
        )
    }

    private func chatViewControllerSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(
                "xabber/controllers/chats/chat/ChatViewController.swift"
            ),
            encoding: .utf8
        )
    }

    private func chatDatasetSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(
                "xabber/controllers/chats/chat/extension/ChatViewController+Dataset.swift"
            ),
            encoding: .utf8
        )
    }

    private func sourceMethod(
        named marker: String,
        in source: String
    ) throws -> String {
        let markerRange = try XCTUnwrap(source.range(of: marker))
        let openingBrace = try XCTUnwrap(
            source[markerRange.lowerBound...].firstIndex(of: "{")
        )
        var depth = 0
        var cursor = openingBrace
        while cursor < source.endIndex {
            switch source[cursor] {
            case "{":
                depth += 1
            case "}":
                depth -= 1
                if depth == 0 {
                    return String(source[markerRange.lowerBound...cursor])
                }
            default:
                break
            }
            cursor = source.index(after: cursor)
        }
        XCTFail("Unterminated source method: \(marker)")
        return ""
    }

    private func timelineSnapshot(
        generation: UInt64,
        cause: ChatTimelineSessionSnapshotCause,
        primaries: [String] = [],
        provisionalPrimaries: Set<String> = []
    ) -> ChatTimelineSessionSnapshot {
        let items = primaries.enumerated().map { offset, primary in
            let item = message(primary: primary, archiveID: String(offset + 1))
            if provisionalPrimaries.contains(primary) {
                item.archivedId = ""
                item.outgoing = true
            }
            return item
        }
        return ChatTimelineSessionSnapshot(
            generation: generation,
            cause: cause,
            items: items,
            state: .empty(
                owner: conversation.owner,
                jid: conversation.jid,
                conversationType: conversation.conversationType
            ),
            anchorRestore: nil,
            pageSize: ArchivePageSizing.history,
            residentIndex: ChatTimelineResidentIndex(items: items),
            readBoundary: nil,
            unreadMetadata: .empty,
            residentHardLimit: 600,
            residentChangeSet: nil,
            provisionalLocalOutgoingPrimaryIDs: provisionalPrimaries
        )
    }

    private func storePresentationEpoch(
        datasourceGeneration: UInt64,
        layoutGeneration: Int,
        width: CGFloat,
        searchText: String?,
        botInlineAllowed: Bool = false
    ) -> ChatTimelineStorePresentationEpoch {
        ChatTimelineStorePresentationEpoch(
            datasourceGeneration: datasourceGeneration,
            layoutGeneration: layoutGeneration,
            layoutContext: ChatMessageLayoutContext(
                width: width,
                contentSizeCategory: UIContentSizeCategory.large.rawValue,
                localeIdentifier: "en_US",
                interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
                messageStyle: "noTail",
                cornerRadius: "16",
                avatarMode: "bottom"
            ),
            displayContext: ChatDisplayModelCacheContext(
                searchText: searchText,
                localeIdentifier: "en_US",
                contentSizeCategory: UIContentSizeCategory.large.rawValue,
                bodyFontName: "System",
                bodyFontPointSize: 17,
                interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue
            ),
            inSearchMode: searchText != nil,
            revealedSensitiveMediaPrimaries: [],
            canPinMessages: false,
            botInlineAllowed: botInlineAllowed
        )
    }

    private func makeTimelineSession(
        store: ChatTimelineSessionStore
    ) -> ChatTimelineSession {
        ChatTimelineSession(
            store: store,
            pageSize: ArchivePageSizing.history,
            conversationKey: ChatTimelineConversationKey(
                owner: conversation.owner,
                jid: conversation.jid,
                conversationType: conversation.conversationType
            ),
            observesStoreImmediately: false
        )
    }

    @MainActor
    private func installTimelineSession(
        on controller: ChatViewController,
        snapshot: ArchiveWindowSnapshot
    ) throws {
        controller.owner = conversation.owner
        controller.jid = conversation.jid
        controller.conversationType = conversation.conversationType
        let item = message(primary: "p10", archiveID: "10")
        let store = ChatArchiveBoundaryDecisionStore(items: [item])
        let session = ChatTimelineSession(
            store: store,
            pageSize: ArchivePageSizing.history,
            conversationKey: ChatTimelineConversationKey(
                owner: conversation.owner,
                jid: conversation.jid,
                conversationType: conversation.conversationType
            ),
            observesStoreImmediately: false
        )
        controller.timelineSession = session
        XCTAssertNotNil(session.installArchiveEngineVerifiedWindow(snapshot))
    }
}

private final class ChatArchiveBoundaryDecisionStore: ChatTimelineSessionStore {
    private var storedItems: [MessageStorageItem]
    private(set) var observedBaselines: [ChatTimelineStoreObservationBaseline] = []
    private var onChange: ((ChatTimelineStoreChange) -> Void)?

    init(items: [MessageStorageItem]) {
        storedItems = ChatTimelineOrdering.deduplicatedChronological(items)
    }

    var diagnosticsSnapshot: ChatTimelineStoreDiagnosticsSnapshot { .empty }

    func append(_ item: MessageStorageItem) {
        storedItems.append(item)
        storedItems = ChatTimelineOrdering.deduplicatedChronological(storedItems)
    }

    func latest(limit: Int) -> [MessageStorageItem] {
        Array(storedItems.suffix(max(0, limit)))
    }

    func older(
        before boundary: ChatTimelineBoundary,
        limit: Int
    ) -> [MessageStorageItem] {
        Array(storedItems.filter {
            ChatTimelinePositionKey(message: $0) <
                ChatTimelinePositionKey(boundary: boundary)
        }.suffix(max(0, limit)))
    }

    func newer(
        after boundary: ChatTimelineBoundary,
        limit: Int
    ) -> [MessageStorageItem] {
        Array(storedItems.filter {
            ChatTimelinePositionKey(message: $0) >
                ChatTimelinePositionKey(boundary: boundary)
        }.prefix(max(0, limit)))
    }

    func around(
        anchor: MessageStorageItem,
        before: Int,
        after: Int
    ) -> [MessageStorageItem] {
        guard let index = storedItems.firstIndex(where: {
            $0.primary == anchor.primary
        }) else { return [] }
        let lower = max(0, index - max(0, before))
        let upper = min(storedItems.count, index + max(0, after) + 1)
        return Array(storedItems[lower..<upper])
    }

    func message(
        primary: String?,
        archivedId: String?,
        messageId: String?
    ) -> MessageStorageItem? {
        storedItems.first {
            (primary?.isNotEmpty == true && $0.primary == primary) ||
                (archivedId?.isNotEmpty == true && $0.archivedId == archivedId) ||
                (messageId?.isNotEmpty == true && $0.messageId == messageId)
        }
    }

    func items(primaryKeys: [String]) -> [MessageStorageItem] {
        let keys = Set(primaryKeys)
        return storedItems.filter { keys.contains($0.primary) }
    }

    func unreadMetadata(limit: Int) -> ChatTimelineUnreadMetadata { .empty }

    func firstIncoming(
        afterArchiveBoundaryId boundaryArchivedId: String
    ) -> MessageStorageItem? {
        nil
    }

    func observe(
        baseline: ChatTimelineStoreObservationBaseline,
        onChange: @escaping (ChatTimelineStoreChange) -> Void
    ) -> ChatTimelineStoreObservation {
        observedBaselines.append(baseline)
        self.onChange = onChange
        return ChatArchiveBoundaryDecisionObservation()
    }

    func emit(_ change: ChatTimelineStoreChange) {
        onChange?(change)
    }
}

private final class ChatArchiveBoundaryDecisionObservation:
    ChatTimelineStoreObservation {
    func replaceResidentItems(_ items: [MessageStorageItem]) {}
    func invalidate() {}
}
