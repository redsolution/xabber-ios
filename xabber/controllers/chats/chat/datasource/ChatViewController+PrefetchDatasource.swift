//
//
//
//  This program is free software; you can redistribute it and/or
//  modify it under the terms of the GNU General Public License as
//  published by the Free Software Foundation; either version 3 of the
//  License.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
//  General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//
//

import Foundation
import UIKit
import RxSwift
import RxCocoa
import RxRealm

extension ChatViewController: UICollectionViewDataSourcePrefetching {

    internal func interactiveBoundaryPagingDirection(
        isUserScrolling: Bool,
        gestureTranslationY: CGFloat,
        boundaryContext: ChatHistoryPagingBoundaryContext
    ) -> ChatHistoryPageDirection? {
        guard isUserScrolling,
              !boundaryContext.visibleRealSections.isEmpty,
              committedTimelineScope(
                allowingLocalPresentationID: timelineBoundaryRequest?.id,
                allowsPendingLiveEdgeAdmission:
                    timelineBoundaryRequest != nil
              ) != nil else {
            return nil
        }

        let minimumVisibleSection = boundaryContext.visibleRealSections.min()
        let maximumVisibleSection = boundaryContext.visibleRealSections.max()
        let isOlderBoundaryVisible = minimumVisibleSection.flatMap { visibleSection in
            boundaryContext.firstRealSection.map { visibleSection <= $0 }
        } ?? false
        let isNewerBoundaryVisible = maximumVisibleSection.flatMap { visibleSection in
            boundaryContext.lastRealSection.map { visibleSection >= $0 }
        } ?? false
        // Server edge flags describe the complete verified scope, not the
        // currently resident UIKit window. A direction may still be locally
        // pageable after the opposite edge was evicted from the bounded
        // resident window, even when the scope itself reaches the archive
        // edge. The session is the only owner of that distinction.
        let canRequestOlder = isOlderBoundaryVisible &&
            canRequestTimelineBoundary(direction: .older) &&
            (!shouldSuppressPassiveRemoteTimelineBoundary(direction: .older) || gestureTranslationY >= 64)
        let canRequestNewer = isNewerBoundaryVisible &&
            canRequestTimelineBoundary(direction: .newer) &&
            (!shouldSuppressPassiveRemoteTimelineBoundary(direction: .newer) || gestureTranslationY <= -64)

        switch (canRequestOlder, canRequestNewer) {
        case (true, false):
            return .older
        case (false, true):
            return .newer
        case (true, true):
            if gestureTranslationY > 0 {
                return .older
            }
            if gestureTranslationY < 0 {
                return .newer
            }
            return nil
        case (false, false):
            return nil
        }
    }

    private func requestTimelineBoundaryIfNeeded(_ request: ChatScrollWorkRequest) {
        let boundaryContext = request.visibleMetadata.boundaryContext
        let pageDirection = self.interactiveBoundaryPagingDirection(
            isUserScrolling: request.isUserScrolling,
            gestureTranslationY: request.gestureTranslationY,
            boundaryContext: boundaryContext
        )
        guard let pageDirection else {
            return
        }

        self.requestTimelineBoundary(direction: pageDirection, visible: true)
    }

    private func requestTimelineBoundaryAfterDragIfNeeded(_ scrollView: UIScrollView) {
        let boundaryContext = self.pagingBoundaryContext(
            visibleSections: self.messagesCollectionView.indexPathsForVisibleItems.map(\.section)
        )
        let pageDirection = self.interactiveBoundaryPagingDirection(
            isUserScrolling: true,
            gestureTranslationY: scrollView.panGestureRecognizer.translation(in: scrollView).y,
            boundaryContext: boundaryContext
        )
        guard let pageDirection else {
            return
        }

        self.requestTimelineBoundary(direction: pageDirection, visible: true)
    }

    private func currentVisibleIndexPaths(including indexPath: IndexPath? = nil) -> [IndexPath] {
        var indexPaths = self.messagesCollectionView.indexPathsForVisibleItems
        if let indexPath,
           !indexPaths.contains(indexPath) {
            indexPaths.append(indexPath)
        }
        return indexPaths
    }

    private func scrollWorkRequest(
        for scrollView: UIScrollView,
        visibleIndexPaths: [IndexPath],
        work: ChatScrollWorkOptions
    ) -> ChatScrollWorkRequest {
        self.synchronizeReadVisibleGeometryEpoch()
        let meaningfullyVisibleReadPrimaries =
            self.meaningfullyVisibleRealMessagePrimariesForRead(
                indexPaths: visibleIndexPaths
            )
        return ChatScrollWorkRequest(
            contentOffsetY: scrollView.contentOffset.y,
            gestureTranslationY: scrollView.panGestureRecognizer.translation(in: scrollView).y,
            isUserScrolling: scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking,
            visibleIndexPaths: visibleIndexPaths,
            visibleMetadata: self.scrollResidentMetadata.capture(indexPaths: visibleIndexPaths),
            meaningfullyVisibleReadPrimaries: meaningfullyVisibleReadPrimaries,
            work: work
        )
    }

    private func enqueueScrollWork(
        visibleIndexPaths: [IndexPath],
        work: ChatScrollWorkOptions
    ) {
        self.scrollWorkScheduler.enqueue(
            scrollWorkRequest(
                for: self.messagesCollectionView,
                visibleIndexPaths: visibleIndexPaths,
                work: work
            )
        )
    }

    internal func flushPendingScrollWork() {
        self.scrollWorkScheduler.flush()
    }

    internal func performCoalescedScrollWork(_ request: ChatScrollWorkRequest) {
        var scrollSignpost = ChatPerformanceSignposts.begin(.scrollProcessing)
        defer {
            scrollSignpost.end()
        }
        let effectiveWork = request.effectiveWork(
            isInteractionGateActive: ChatUIResponsivenessGate.shared.isActive,
            currentVisibleMetadataGeneration: self.scrollResidentMetadata.generation
        )
        let frameDecision = self.scrollFramePlanner.plan(
            request: request,
            currentReadPosition: self.currentViewportReadBoundaryPosition(),
            effectiveWork: effectiveWork
        )

        if effectiveWork.contains(.updateScrollPosition) {
            if self.timelineInteractionState.isUnlocked {
                if request.contentOffsetY > self.previousContentOffsetY {
                    self.chatScrollDirection = .down
                } else {
                    self.chatScrollDirection = .up
                }
                self.contentOffsetObserver.accept(request.contentOffsetY)
            }
            self.previousContentOffsetY = request.contentOffsetY
        }

        if effectiveWork.contains(.evaluateBoundaryPaging),
           request.isUserScrolling {
            self.requestTimelineBoundaryIfNeeded(request)
        }

        if effectiveWork.contains(.updateFloatingDate) {
            if let floatingDate = frameDecision.floatingDate {
                if !self.preventHidingDate {
                    self.pinnedDateView.hide()
                }
                self.setFloatingDateVisible(true)
                self.updateFloatingDate(floatingDate)
            }
        }

        if effectiveWork.contains(.advanceReadBoundary),
           let readTarget = frameDecision.readTarget {
            self.advanceReadBoundaryIfStillMeaningfullyVisible(to: readTarget)
        }

        if effectiveWork.contains(.advanceReadBoundary) {
            self.scheduleExactVisibleReads(frameDecision.visibleUnreadForExactRead)
        }

        if ChatVisibleMentionReadScrollTriggerPolicy.shouldFlush(
            pendingMessagePrimaries:
                self.readVisiblePresentationCoordinator.pendingMessagePrimaries,
            meaningfullyVisibleMessagePrimaries:
                request.meaningfullyVisibleReadPrimaries,
            effectiveWork: effectiveWork
        ), self.canAdvanceReadStateFromVisiblePresentation() {
#if DEBUG || CHAT_PERFORMANCE_LAB
            self.visibleMentionReadScrollTriggerForTests?()
#endif
            // The request only provides a bounded trigger. The flush
            // synchronously re-samples exact row identity, geometry and
            // structural presentation before creating a mutation permit.
            self.flushPendingVisibleUnreadMentionReconciliationIfPossible()
        }

        if effectiveWork.contains(.updateVoiceQueue),
           let voiceDescriptors = frameDecision.voiceDescriptors {
            VoiceMessagePlaybackCoordinator.shared.setVisibleVoiceMessages(voiceDescriptors)
        }
    }
    
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        collectionPrefetchCoordinator.prefetchItems(at: indexPaths)
        prefetchTimelineBoundaryIfNeeded(indexPaths: indexPaths)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        collectionPrefetchCoordinator.cancelPrefetchingForItems(at: indexPaths)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === messagesCollectionView {
            preserveArchivePresentationDuringInteraction()
            cancelMentionHighlight()
        }
        self.retainedMessageAnchor = nil
        unreadViewport.followsArrivals = false
        self.scrollFramePlanner.invalidateFloatingDate()
    }

    @objc internal func handleStickerPanelChatPan(_ gesture: UIPanGestureRecognizer) {
        let translationY = gesture.translation(in: view).y
        let initialTouchY = gesture.location(in: view).y - translationY
        let panelTop = inlineStickerPanel?.viewIfLoaded?.frame.minY ?? initialTouchY
        updateFallbackStickerPanelDrag(
            state: gesture.state,
            translationY: translationY,
            velocityY: gesture.velocity(in: view).y,
            activationDistance: max(0, panelTop - initialTouchY)
        )
    }

    /// Move the in-chat panel with the scroll gesture and keep it visible
    /// until the gesture commits its dismissal.
    internal func updateFallbackStickerPanelDrag(
        state: UIGestureRecognizer.State,
        translationY: CGFloat,
        velocityY: CGFloat,
        activationDistance: CGFloat = 0
    ) {
        guard isInlineStickerPanelVisible,
              let panelView = inlineStickerPanel?.viewIfLoaded,
              let input = xabberInputView else {
            cancelFallbackStickerPanelInteractiveDismissal()
            return
        }

        let height = max(0, inlineStickerPanelHeightConstraint?.constant ?? panelView.bounds.height)
        switch state {
        case .began:
            guard height > 0, !fallbackStickerPanelDragSettling else { return }
            fallbackStickerPanelDragActive = true
            fallbackStickerPanelDragOffset = 0
            fallbackStickerPanelActivationDistance = max(0, activationDistance)
            fallbackStickerPanelDragBoundsSize = view.bounds.size
        case .changed, .ended:
            guard fallbackStickerPanelDragActive else { return }
            let offset = min(height, max(0, translationY - fallbackStickerPanelActivationDistance))
            fallbackStickerPanelDragOffset = offset
            panelView.transform = CGAffineTransform(translationX: 0, y: offset)
            // Reveal the resting composer underneath as the panel slides away.
            input.isHidden = offset == 0
            input.accessibilityElementsHidden = offset > 0 ? true : fallbackStickerPanelComposerAccessibilityHidden
            let restingHeight = chatComposerVisualHeight + view.safeAreaInsets.bottom +
                input.botReplyObstruction
            let panelObstruction = currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight
            applyChatComposerFrameUpdate(
                inputHeight: max(restingHeight, panelObstruction - offset),
                source: .keyboardFrame,
                wasNearBottom: false,
                visibleAnchor: nil
            )
            guard state == .ended else { return }
            let shouldDismiss = offset >= height / 2 || (offset > 0 && velocityY > 500)
            if shouldDismiss {
                fallbackStickerPanelDragActive = false
                fallbackStickerPanelDragOffset = 0
                fallbackStickerPanelActivationDistance = 0
                input.accessibilityElementsHidden = fallbackStickerPanelComposerAccessibilityHidden
                setInlineStickerPanelVisible(false)
            } else {
                restoreFallbackStickerPanelAfterDrag()
            }
        case .cancelled, .failed:
            guard fallbackStickerPanelDragActive else { return }
            restoreFallbackStickerPanelAfterDrag()
        default:
            break
        }
    }

    private func restoreFallbackStickerPanelAfterDrag() {
        guard let panelView = inlineStickerPanel?.viewIfLoaded,
              let input = xabberInputView else { return }
        fallbackStickerPanelDragActive = false
        fallbackStickerPanelDragSettling = true
        fallbackStickerPanelDragGeneration &+= 1
        let generation = fallbackStickerPanelDragGeneration
        fallbackStickerPanelDragOffset = 0
        fallbackStickerPanelActivationDistance = 0
        if !input.isHidden { input.accessibilityElementsHidden = true }
        let updates = {
            panelView.transform = .identity
            self.applyChatComposerFrameUpdate(
                inputHeight: self.currentChatComposerKeyboardLayoutMetrics().collectionObstructionHeight,
                source: .keyboardFrame,
                wasNearBottom: false,
                visibleAnchor: nil
            )
        }
        let completion: (Bool) -> Void = { [weak self, weak panelView, weak input] _ in
            guard let self, let panelView, let input,
                  self.fallbackStickerPanelDragGeneration == generation,
                  self.fallbackStickerPanelDragSettling,
                  self.isInlineStickerPanelVisible,
                  self.inlineStickerPanel?.viewIfLoaded === panelView else { return }
            self.fallbackStickerPanelDragSettling = false
            input.isHidden = true
            input.accessibilityElementsHidden = self.fallbackStickerPanelComposerAccessibilityHidden
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation(updates)
            completion(true)
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: updates, completion: completion)
        }
    }

    internal func cancelFallbackStickerPanelInteractiveDismissal() {
        guard fallbackStickerPanelDragActive || fallbackStickerPanelDragSettling else { return }
        fallbackStickerPanelDragActive = false
        fallbackStickerPanelDragSettling = false
        fallbackStickerPanelDragGeneration &+= 1
        fallbackStickerPanelDragOffset = 0
        fallbackStickerPanelActivationDistance = 0
        xabberInputView?.accessibilityElementsHidden = fallbackStickerPanelComposerAccessibilityHidden
    }

    internal func reconcileFallbackStickerPanelInteractiveBounds() {
        guard (fallbackStickerPanelDragActive || fallbackStickerPanelDragSettling),
              fallbackStickerPanelDragBoundsSize != view.bounds.size else { return }
        cancelFallbackStickerPanelInteractiveDismissal()
        guard isInlineStickerPanelVisible,
              let panelView = inlineStickerPanel?.viewIfLoaded else { return }
        UIView.performWithoutAnimation {
            panelView.layer.removeAllAnimations()
            panelView.transform = .identity
            xabberInputView?.isHidden = true
            updateChatCollectionInsets()
        }
    }

    
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        self.flushPendingScrollWork()
        if scrollView === messagesCollectionView {
            if atVisibleLiveBottom { unreadViewport.release() }
            resumeDeferredLatestViewportApplyIfNeeded()
        }
        self.requestTimelineBoundaryAfterDragIfNeeded(scrollView)
    }
    
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        self.flushPendingScrollWork()
        guard !decelerate else { return }
        if scrollView === messagesCollectionView {
            if atVisibleLiveBottom { unreadViewport.release() }
            resumeDeferredLatestViewportApplyIfNeeded()
        }
        self.requestTimelineBoundaryAfterDragIfNeeded(scrollView)
    }
    
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? ChatOffscreenWorkManaging)?.resumeOnscreenWork()
        if let current = mentionHighlight, datasourceItem(at: indexPath)?.primary == current.primary {
            DispatchQueue.main.async { [weak self, weak current] in
                guard let self, let current, self.mentionHighlight === current else { return }
                self.reconcileMentionHighlight()
            }
        }
        if collectionView.window != nil { showUnreadTintIfNeeded(cell, at: indexPath) }
        enqueueDataStoragePreloads(for: indexPath)

        self.enqueueScrollWork(
            visibleIndexPaths: self.currentVisibleIndexPaths(including: indexPath),
            work: [.updateFloatingDate, .advanceReadBoundary, .updateVoiceQueue]
        )
    }

    func refreshVisibleUnreadTints() {
        guard isViewLoaded else { return }
        for indexPath in messagesCollectionView.indexPathsForVisibleItems {
            if let cell = messagesCollectionView.cellForItem(at: indexPath) {
                showUnreadTintIfNeeded(cell, at: indexPath)
            }
        }
    }

    private func showUnreadTintIfNeeded(_ cell: UICollectionViewCell, at indexPath: IndexPath) {
        guard messagesCollectionView.window != nil, !showSkeletonObserver.value,
              UIApplication.shared.applicationState == .active,
              let cell = cell as? MessageContentCell,
              let item = datasourceItem(at: indexPath), !item.isFakeMessage, !item.isOutgoing,
              !item.isRead, ChatVisiblePositionPolicy.rowKind(for: item.kind) == .message,
              !unreadViewport.faded.contains(item.primary) else { return }
        cell.showUnreadTint(primary: item.primary, color: accountPallete.tint600) { [weak self] primary in
            self?.unreadViewport.faded.insert(primary)
        }
    }

    func enqueueDataStoragePreloads(for indexPath: IndexPath) {
        if let message = datasourceItem(at: indexPath), !message.isOutgoing, DataStoragePreferences.shared.maximumBytes > 0 {
            let kind = DataStorageChatKind(conversationType: conversationType)
            let prefs = DataStoragePreferences.shared
            let videos = message.videos.filter { !$0.isSensitive || $0.isSensitiveRevealed }.compactMap(\.downloadDescriptor).filter {
                DataStorageMediaPolicy.shouldPreload(media: .video, kind: kind, preferences: prefs, bytes: $0.sizeInBytes)
            }
            let voices = message.audios.compactMap(\.downloadDescriptor).filter {
                DataStorageMediaPolicy.shouldPreload(media: .voice, kind: kind, preferences: prefs, bytes: $0.sizeInBytes)
            }
            let files = message.files.compactMap { attachment -> ChatEncryptedAttachmentDescriptor? in
                guard let descriptor = attachment.downloadDescriptor else { return nil }
                let type: DataStorageDownloadKind = attachment.presentation.mimeType.lowercased().hasPrefix("audio/") ? .audio : .file
                return DataStorageMediaPolicy.shouldPreload(media: type, kind: kind, preferences: prefs, bytes: descriptor.sizeInBytes) ? descriptor : nil
            }
            dataStoragePreloader.enqueue(videos + voices + files, limitMB: prefs.preloadMegabytes(kind))
        }
    }
    
    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? MessageContentCell)?.stopUnreadTint()
        (cell as? ChatOffscreenWorkManaging)?.cancelOffscreenWork()
        self.enqueueScrollWork(
            visibleIndexPaths: self.currentVisibleIndexPaths(),
            work: [.updateFloatingDate, .advanceReadBoundary, .updateVoiceQueue]
        )
    }
    
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === messagesCollectionView, timelineInteractionState.isUnlocked {
            refreshUnreadViewportControls()
        }
        if scrollView === messagesCollectionView,
           !archivePendingLiveIncomingPrimaryIDs.isEmpty,
           isNearBottom() {
            drainPendingLiveIncomingAdmissions()
        }
        self.enqueueScrollWork(
            visibleIndexPaths: self.currentVisibleIndexPaths(),
            work: [
                .updateScrollPosition,
                .updateFloatingDate,
                .advanceReadBoundary,
                .updateVoiceQueue,
                .evaluateBoundaryPaging
            ]
        )
    }
    
    
}
