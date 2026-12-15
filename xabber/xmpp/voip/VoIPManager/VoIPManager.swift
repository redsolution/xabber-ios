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
import CallKit
import UIKit
import CryptoSwift
import RealmSwift
import RxSwift
import RxCocoa
import XMPPFramework
import CocoaLumberjack
import WebRTC

protocol VoIPScheduledTask {
    func cancel()
}

protocol VoIPCallTimeoutScheduling {
    @discardableResult
    func schedule(after interval: TimeInterval, _ block: @escaping () -> Void) -> VoIPScheduledTask
}

final class DispatchVoIPScheduledTask: VoIPScheduledTask {
    private var workItem: DispatchWorkItem?

    init(workItem: DispatchWorkItem) {
        self.workItem = workItem
    }

    func cancel() {
        workItem?.cancel()
        workItem = nil
    }
}

final class DispatchVoIPCallTimeoutScheduler: VoIPCallTimeoutScheduling {
    @discardableResult
    func schedule(after interval: TimeInterval, _ block: @escaping () -> Void) -> VoIPScheduledTask {
        let workItem = DispatchWorkItem(block: block)
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: workItem)
        return DispatchVoIPScheduledTask(workItem: workItem)
    }
}

enum CallSessionPhase {
    case awaitingConfirmation
    case startingSignaling
    case ringing
    case waitingRemoteOffer
    case creatingLocalOffer
    case connectingMedia
    case connected
    case ending
    case ended
}

enum CallTerminationTrigger {
    case localEnd
    case incomingUnansweredTimeout
    case outgoingUnansweredTimeout
    case confirmationFailure
    case mediaFailure
    case appAcceptFailure
    case answerActionTimeout
    case endActionTimeout
    case remoteEvent
    case connectionFailure
}

enum CallTerminationReason: String {
    case missed
    case rejectedByCallee
    case canceledByCaller
    case incomingUnansweredTimeout
    case outgoingUnansweredTimeout
    case remoteHangup
    case localHangup
    case connectionError
    case signalingError
    case webRTCFailure
    case answeredElsewhere
    case declinedElsewhere

    func legacyState(outgoing: Bool) -> MessageStorageItem.VoIPCallState {
        switch self {
        case .missed, .incomingUnansweredTimeout:
            return .missed
        case .canceledByCaller:
            return outgoing ? .noanswer : .missed
        case .rejectedByCallee, .declinedElsewhere:
            return .busy
        case .outgoingUnansweredTimeout:
            return .noanswer
        case .remoteHangup, .localHangup, .answeredElsewhere:
            return .made
        case .connectionError, .signalingError, .webRTCFailure:
            return outgoing ? .noanswer : .missed
        }
    }

    func callKitReason(outgoing: Bool) -> CXCallEndedReason {
        switch self {
        case .incomingUnansweredTimeout, .outgoingUnansweredTimeout, .missed:
            return .unanswered
        case .answeredElsewhere:
            return .answeredElsewhere
        case .rejectedByCallee, .canceledByCaller, .remoteHangup, .declinedElsewhere:
            return .remoteEnded
        case .localHangup:
            return .remoteEnded
        case .connectionError, .signalingError, .webRTCFailure:
            return .failed
        }
    }
}

final class CallSessionContext {
    let callId: String
    let callUUID: UUID
    let owner: String
    var jid: String
    let outgoing: Bool

    var phase: CallSessionPhase {
        didSet {
            if oldValue != phase {
                DDLogDebug("VoIP session \(callUUID) \(oldValue) -> \(phase)")
            }
        }
    }
    var endDeadline: VoIPScheduledTask?
    var incomingTimeoutTask: VoIPScheduledTask?
    var proposeSendTimeoutTask: VoIPScheduledTask?
    var outgoingTimeoutTask: VoIPScheduledTask?
    var confirmationTimeoutTask: VoIPScheduledTask?
    var mediaSetupTimeoutTask: VoIPScheduledTask?
    var recoveryTask: VoIPScheduledTask?
    var connectedAt: Date?
    var muted = false
    var remoteVideoState: VoIPCall.VideoState?
    var applyingRemoteAnswer = false
    var didReportIncomingCall: Bool = false
    var localEndRequested: Bool = false
    var localAnswerRequested: Bool = false
    var remoteAcceptReceived: Bool = false
    var remoteOfferReceived: Bool = false
    var localOfferSent: Bool = false
    var remoteAnswerReceived: Bool = false
    var lastTerminationReason: CallTerminationReason?
    var pendingAnswerRequested: Bool = false
    var pendingAnswerAction: CXAnswerCallAction?

    init(callId: String, callUUID: UUID, owner: String, jid: String, outgoing: Bool, phase: CallSessionPhase) {
        self.callId = callId
        self.callUUID = callUUID
        self.owner = owner
        self.jid = jid
        self.outgoing = outgoing
        self.phase = phase
    }

    func cancelTimers() {
        recoveryTask?.cancel()
        recoveryTask = nil
        incomingTimeoutTask?.cancel()
        proposeSendTimeoutTask?.cancel()
        outgoingTimeoutTask?.cancel()
        confirmationTimeoutTask?.cancel()
        mediaSetupTimeoutTask?.cancel()
        incomingTimeoutTask = nil
        proposeSendTimeoutTask = nil
        outgoingTimeoutTask = nil
        confirmationTimeoutTask = nil
        mediaSetupTimeoutTask = nil
    }

    func setPendingAnswerAction(_ action: CXAnswerCallAction?) {
        pendingAnswerAction?.fail()
        pendingAnswerRequested = true
        pendingAnswerAction = action
    }

    func clearPendingAnswerRequest(failAction: Bool) {
        if failAction {
            pendingAnswerAction?.fail()
        }
        pendingAnswerAction = nil
        pendingAnswerRequested = false
    }
}

class VoIPManager: NSObject {
   
    open class var shared: VoIPManager {
        struct VoIPManagerSingleton {
            static let instance = VoIPManager()
        }
        return VoIPManagerSingleton.instance
    }
   
    class CameraResolution {
        var height: Float
        var width: Float
       
        var horizontalAspectRatio: Float {
            return width / height
        }
        var verticalAspectRatio: Float {
            return height / width
        }
       
        init(height: Float, width: Float) {
            self.height = height
            self.width = width
        }
    }
   
    internal var provider: CXProvider
    internal var controller: CXCallController
    internal var update: CXCallUpdate? = nil
    internal var webRTC: WebRTCClient? = nil
   
    internal var callOwner: String?
    internal var callOpponent: String?
    internal var timeoutScheduler: VoIPCallTimeoutScheduling = DispatchVoIPCallTimeoutScheduler()
    internal var sessionsByCallId: [String: CallSessionContext] = [:]
    internal var currentSession: CallSessionContext? = nil
    private struct IncomingID: Hashable {
        let owner: String
        let peer: String
        let sid: String
    }
    private var recentIncoming: [IncomingID: (uuid: UUID, time: TimeInterval)] = [:]
    private var pendingSignalingCalls: [UUID: VoIPCall] = [:]
   
    internal var hasActiveCall: Bool = false
   
    internal var inCallingProcess: Bool = false
    internal var isCallAccepted: Bool = false
   
    internal var isCallEnded: Bool = false
   
    internal var currentCall: VoIPCall? = nil {
        didSet {
            #if DEBUG
            if currentCall != nil {
                DispatchQueue.main.async { VoiceMessagePlaybackCoordinator.shared.interruptRecordingPlayback() }
            }
            #endif
        }
    }

    internal var callScreenDelegate: VoIPCallManagerDelegate? {
        didSet {
            if let context = currentSession, currentCall?.callUUID == context.callUUID,
               let state = context.remoteVideoState {
                callScreenDelegate?.didChangeOpponentVideoMode(to: state)
            }
        }
    }
   
    public var cameraPosition: AVCaptureDevice.Position = .front
       
    internal final var isVideoEnabled: Bool = false
    internal final var shouldChangeVideoModeAfterConnecting: Bool = false
   
    public var cameraResolution: BehaviorRelay<CameraResolution> = BehaviorRelay(value: CameraResolution(height: 640, width: 480))
   
    static func providerConfiguration() -> CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportsVideo = true
        configuration.supportedHandleTypes = [.emailAddress]
        configuration.includesCallsInRecents = false
        configuration.iconTemplateImageData = UIImage(named: "xabber_icon_call_kit")?.pngData()
        return configuration
    }

    static func callUpdate() -> CXCallUpdate {
        let update = CXCallUpdate()
        configureCallUpdateCapabilities(update)
        return update
    }

    static func configureCallUpdateCapabilities(_ update: CXCallUpdate) {
        update.hasVideo = true
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
    }
   
    override init() {
        let configuration = VoIPManager.providerConfiguration()
        self.provider = CXProvider(configuration: configuration)
        self.controller = CXCallController(queue: DispatchQueue.main)
       
        super.init()
        provider.setDelegate(self, queue: DispatchQueue.main)
        addObservers()
    }

    deinit {
        // `disconnect()` transfers ownership to main when destruction ever
        // arrives from another queue, so native WebRTC resources never take
        // their final release on a signaling callback stack.
        webRTC?.disconnect()
        removeObservers()
    }
   
    private func addObservers() {
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(willEnterForeground),
                                               name: UIApplication.willEnterForegroundNotification,
                                               object: UIApplication.shared)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(willEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification,
                                               object: UIApplication.shared)
    }
   
    @objc private func willEnterForeground() {
        if let callState = self.currentCall?.state {
            self.callScreenDelegate?.didChangeState(to: callState)
        } else if self.currentCall == nil && self.callScreenDelegate != nil {
            self.callScreenDelegate?.shouldDismiss()
            self.endCall()
        }
    }
   
    @objc private func willEnterBackground() {}
   
    private func removeObservers() {
        NotificationCenter.default.removeObserver(self)
    }

    internal func session(for callId: String?) -> CallSessionContext? {
        guard let callId else { return nil }
        return sessionsByCallId[callId]
    }

    @discardableResult
    internal func registerSession(
        callId: String,
        callUUID: UUID,
        owner: String,
        jid: String,
        outgoing: Bool,
        phase: CallSessionPhase
    ) -> CallSessionContext {
        let context = CallSessionContext(
            callId: callId,
            callUUID: callUUID,
            owner: owner,
            jid: jid,
            outgoing: outgoing,
            phase: phase
        )
        DDLogDebug("VoIP session \(callUUID) start \(phase)")
        sessionsByCallId[callId] = context
        currentSession = context
        return context
    }

    internal func scheduleIncomingTimeout(for context: CallSessionContext) {
        context.incomingTimeoutTask?.cancel()
        context.incomingTimeoutTask = timeoutScheduler.schedule(after: 30.0) { [weak self] in
            guard let self,
                  self.currentSession === context,
                  context.phase == .ringing else { return }
            self.finishCurrentCall(
                reason: .incomingUnansweredTimeout,
                trigger: .incomingUnansweredTimeout,
                shouldReportToCallKit: true
            )
        }
    }

    internal func scheduleOutgoingTimeout(for context: CallSessionContext) {
        context.outgoingTimeoutTask?.cancel()
        context.outgoingTimeoutTask = timeoutScheduler.schedule(after: 30.0) { [weak self] in
            guard let self,
                  self.currentSession === context,
                  context.phase == .waitingRemoteOffer, !context.remoteAcceptReceived else { return }
            self.finishCurrentCall(
                reason: .outgoingUnansweredTimeout,
                trigger: .outgoingUnansweredTimeout,
                shouldReportToCallKit: true
            )
        }
    }

    internal func scheduleProposeSendTimeout(for context: CallSessionContext) {
        context.proposeSendTimeoutTask?.cancel()
        context.proposeSendTimeoutTask = timeoutScheduler.schedule(after: 30.0) { [weak self] in
            guard let self,
                  let call = self.currentCall,
                  self.currentSession === context,
                  context.phase == .startingSignaling else { return }
            DDLogDebug("VoIPManager: propose send timeout owner=\(context.owner) callId=\(context.callId) phase=\(context.phase) queued=\(call.stanzaQueue.count)")
            call.clearQueuedPropose()
            self.finishCurrentCall(
                reason: .connectionError,
                trigger: .connectionFailure,
                shouldReportToCallKit: true
            )
        }
    }

    internal func scheduleConfirmationTimeout(for context: CallSessionContext) {
        context.confirmationTimeoutTask?.cancel()
        context.confirmationTimeoutTask = timeoutScheduler.schedule(after: 5.0) { [weak self] in
            guard let self,
                  self.currentSession === context,
                  context.phase == .awaitingConfirmation else { return }
            self.finishCurrentCall(
                reason: .signalingError,
                trigger: .confirmationFailure,
                shouldReportToCallKit: true
            )
        }
    }

    internal func scheduleMediaSetupTimeout(for context: CallSessionContext) {
        guard context.phase != .connected else { return }
        context.mediaSetupTimeoutTask?.cancel()
        context.mediaSetupTimeoutTask = timeoutScheduler.schedule(after: 30.0) { [weak self] in
            guard let self,
                  self.currentSession === context,
                  [.waitingRemoteOffer, .creatingLocalOffer, .connectingMedia].contains(context.phase) else { return }
            let reason: CallTerminationReason = (context.remoteAnswerReceived || context.remoteOfferReceived) ? .webRTCFailure : .signalingError
            self.finishCurrentCall(reason: reason, trigger: .mediaFailure, shouldReportToCallKit: true)
        }
    }

    internal func callWasOutgoing(
        callInitiator: String?,
        owner: String,
        fallbackOutgoing: Bool
    ) -> Bool {
        guard let callInitiator,
              let initiatorBare = XMPPJID(string: callInitiator)?.bare else {
            return fallbackOutgoing
        }
        let ownerBare = XMPPJID(string: owner)?.bare ?? owner
        return initiatorBare == ownerBare
    }

    internal func terminationReasonForLocalEnd(call: VoIPCall, context: CallSessionContext) -> CallTerminationReason {
        if call.isMade || context.phase == .connected || context.phase == .connectingMedia || context.localAnswerRequested {
            return .localHangup
        }

        return call.outgoing ? .canceledByCaller : .rejectedByCallee
    }

    internal func terminationReasonFromRejectMessage(
        endReason: String?,
        callInitiator: String?,
        owner: String,
        currentCallDirection: Bool?,
        stanzaDirection: Bool,
        duration: TimeInterval,
        context: CallSessionContext? = nil
    ) -> CallTerminationReason {
        let originalCallOutgoing = callWasOutgoing(
            callInitiator: callInitiator,
            owner: owner,
            fallbackOutgoing: currentCallDirection ?? stanzaDirection
        )

        switch endReason {
        case MessageStorageItem.VoIPCallState.missed.rawValue:
            return originalCallOutgoing ? .outgoingUnansweredTimeout : .incomingUnansweredTimeout
        case MessageStorageItem.VoIPCallState.noanswer.rawValue:
            return .canceledByCaller
        case MessageStorageItem.VoIPCallState.busy.rawValue:
            return .rejectedByCallee
        default:
            _ = duration
            if let context,
               context.phase != .connected,
               !context.localAnswerRequested,
               !context.remoteAnswerReceived,
               !context.remoteOfferReceived,
               !context.outgoing {
                return .canceledByCaller
            }
            return stanzaDirection ? .localHangup : .remoteHangup
        }
    }

    internal func terminationReasonFromRejectMessage(
        endReason: String?,
        outgoing: Bool,
        duration: TimeInterval
    ) -> CallTerminationReason {
        return terminationReasonFromRejectMessage(
            endReason: endReason,
            callInitiator: nil,
            owner: "",
            currentCallDirection: outgoing,
            stanzaDirection: outgoing,
            duration: duration,
            context: nil
        )
    }

    internal func legacyStateFromRejectMessage(
        endReason: String?,
        outgoing: Bool,
        duration: TimeInterval
    ) -> MessageStorageItem.VoIPCallState {
        return terminationReasonFromRejectMessage(
            endReason: endReason,
            outgoing: outgoing,
            duration: duration
        ).legacyState(outgoing: outgoing)
    }

    internal func shouldDismissCallScreenAfterFinish(reason: CallTerminationReason, outgoing: Bool) -> Bool {
        switch reason {
        case .outgoingUnansweredTimeout:
            return outgoing
        default:
            return false
        }
    }

    internal func notifyCallScreenDidFinish(reason: CallTerminationReason, outgoing: Bool) {
        self.callScreenDelegate?.didChangeState(to: .ended)
        if shouldDismissCallScreenAfterFinish(reason: reason, outgoing: outgoing) {
            self.callScreenDelegate?.shouldDismiss()
        }
    }

    internal func shouldSendReject(
        trigger: CallTerminationTrigger,
        call: VoIPCall,
        context: CallSessionContext
    ) -> Bool {
        guard call.shouldSendReject,
              context.phase != .ending,
              context.phase != .ended else {
            return false
        }

        switch trigger {
        case .localEnd, .endActionTimeout:
            return true
        case .outgoingUnansweredTimeout:
            return context.phase == .waitingRemoteOffer
        case .incomingUnansweredTimeout,
             .confirmationFailure,
             .mediaFailure,
             .appAcceptFailure,
             .answerActionTimeout,
             .remoteEvent,
             .connectionFailure:
            return false
        }
    }
   
    public final func reset() {
        guard Thread.isMainThread else {
            let retainedManager = self
            DispatchQueue.main.async {
                retainedManager.reset()
            }
            return
        }

        currentCall?.delegate = nil
        sessionsByCallId.values.forEach {
            $0.endDeadline?.cancel()
            $0.endDeadline = nil
            $0.clearPendingAnswerRequest(failAction: true)
            $0.cancelTimers()
        }
        sessionsByCallId.removeAll()
        currentSession = nil
        self.callScreenDelegate = nil
        self.hasActiveCall = false
        self.callOwner = nil
        self.callOpponent = nil
        self.update = nil
        self.releaseWebRTC()
        self.inCallingProcess = false
        self.isCallAccepted = false
        self.currentCall = nil
        self.isVideoEnabled = false
        self.shouldChangeVideoModeAfterConnecting = false

       
        AccountManager.shared.users.forEach {
            if !$0.xmppStream.isAuthenticated { return }
            $0.action { (user, stream) in
                user.csi.active(stream, by: .voip)
            }
        }
        AccountManager.shared.load(true)
    }

    internal final func releaseWebRTC() {
        guard Thread.isMainThread else {
            let retainedManager = self
            DispatchQueue.main.async {
                retainedManager.releaseWebRTC()
            }
            return
        }

        guard let client = self.webRTC else { return }
        client.delegate = nil
        client.disconnect()
        self.webRTC = nil
    }

    internal func finishCurrentCall(
        reason: CallTerminationReason,
        trigger: CallTerminationTrigger,
        shouldReportToCallKit: Bool
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.finishCurrentCall(
                    reason: reason,
                    trigger: trigger,
                    shouldReportToCallKit: shouldReportToCallKit
                )
            }
            return
        }
        guard let call = self.currentCall,
              let context = self.session(for: call.callId) else { return }
        let sendReject = self.shouldSendReject(trigger: trigger, call: call, context: context)
        self.finishCurrentCall(
            reason: reason,
            sendReject: sendReject,
            shouldReportToCallKit: shouldReportToCallKit
        )
    }

    internal func finishCurrentCall(
        reason: CallTerminationReason,
        sendReject: Bool,
        shouldReportToCallKit: Bool
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.finishCurrentCall(
                    reason: reason,
                    sendReject: sendReject,
                    shouldReportToCallKit: shouldReportToCallKit
                )
            }
            return
        }
        guard let call = self.currentCall,
              let context = self.session(for: call.callId) else { return }
        guard context.phase != .ending && context.phase != .ended else { return }

        context.phase = .ending
        DDLogDebug("VoIP session \(context.callUUID) finished \(reason)")
        context.lastTerminationReason = reason
        context.cancelTimers()
        context.clearPendingAnswerRequest(failAction: true)

        if call.end == nil {
            call.end = Date()
        }

        if sendReject && call.shouldSendReject {
            sendFinalReject(call, reason: reason.legacyState(outgoing: call.outgoing))
        } else {
            call.shouldSendReject = false
            call.disconnect()
        }

        var duration: TimeInterval?
        if let end = call.end, let start = call.start {
            let calculatedDuration = TimeInterval(Int(end.timeIntervalSince1970 - start.timeIntervalSince1970))
            duration = calculatedDuration > 1 ? calculatedDuration : nil
        }

        self.updateMessage(
            call.callId,
            jid: call.jid,
            owner: call.owner,
            callStqte: reason.legacyState(outgoing: call.outgoing),
            duration: duration,
            terminationReason: reason
        )

        context.phase = .ended
        self.releaseWebRTC()

        if shouldReportToCallKit {
            self.provider.reportCall(
                with: call.callUUID,
                endedAt: Date(),
                reason: reason.callKitReason(outgoing: call.outgoing)
            )
        }

        self.notifyCallScreenDidFinish(reason: reason, outgoing: call.outgoing)
        self.reset()
    }

    private func sendFinalReject(_ call: VoIPCall, reason: MessageStorageItem.VoIPCallState) {
        let uuid = call.callUUID
        pendingSignalingCalls[uuid] = call
        call.queuedRejectDidFinish = { [weak self] in
            self?.pendingSignalingCalls.removeValue(forKey: uuid)
        }
        call.rejectCall(reason: reason)
        if !call.shouldDisconnectAfterQueuedRejectSend {
            call.queuedRejectDidFinish = nil
            pendingSignalingCalls.removeValue(forKey: uuid)
        }
    }

    internal func requestIncomingAnswer(
        call: VoIPCall,
        context: CallSessionContext,
        action: CXAnswerCallAction?
    ) {
        guard currentSession === context, currentCall === call,
              !context.localEndRequested, !context.localAnswerRequested, !context.pendingAnswerRequested else {
            action?.fail()
            return
        }
        guard !call.outgoing else {
            action?.fail()
            self.finishCurrentCall(
                reason: .signalingError,
                trigger: .appAcceptFailure,
                shouldReportToCallKit: true
            )
            return
        }

        if context.phase == .awaitingConfirmation {
            context.incomingTimeoutTask?.cancel()
            context.incomingTimeoutTask = nil
            context.setPendingAnswerAction(action)
            return
        }

        guard context.phase == .ringing, call.isConfirmed else {
            action?.fail()
            self.finishCurrentCall(
                reason: .signalingError,
                trigger: .appAcceptFailure,
                shouldReportToCallKit: true
            )
            return
        }

        self.startConfirmedIncomingAnswer(call: call, context: context, action: action)
    }

    internal func startConfirmedIncomingAnswer(
        call: VoIPCall,
        context: CallSessionContext,
        action: CXAnswerCallAction?
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self, weak call, weak context] in
                guard let self, let call, let context else {
                    action?.fail()
                    return
                }
                self.startConfirmedIncomingAnswer(call: call, context: context, action: action)
            }
            return
        }

        guard currentSession === context, currentCall === call, context.phase == .ringing,
              !context.localAnswerRequested else { action?.fail(); return }
        context.clearPendingAnswerRequest(failAction: false)
        context.incomingTimeoutTask?.cancel()
        context.incomingTimeoutTask = nil

        guard !call.outgoing, call.isConfirmed else {
            action?.fail()
            self.finishCurrentCall(
                reason: .signalingError,
                trigger: .appAcceptFailure,
                shouldReportToCallKit: true
            )
            return
        }

        guard call.acceptCall() else {
            action?.fail()
            self.finishCurrentCall(
                reason: .signalingError,
                trigger: .appAcceptFailure,
                shouldReportToCallKit: true
            )
            return
        }

        context.localAnswerRequested = true
        self.isCallAccepted = true
        self.inCallingProcess = true
        context.phase = .creatingLocalOffer
        self.scheduleMediaSetupTimeout(for: context)

        self.releaseWebRTC()
        self.webRTC = WebRTCClient()
        self.webRTC?.delegate = self
        if context.muted { self.disableAudio() }
        self.webRTC?.offer { [weak self, weak call, weak context] sdp, error in
            guard let self, let call, let context,
                  self.currentCall === call,
                  self.currentSession === context, !context.localEndRequested else {
                return
            }
            if let error {
                print(error.localizedDescription)
                self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                return
            }
            guard let sdp else {
                self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                return
            }
            context.phase = .connectingMedia
            context.localOfferSent = true
            self.currentCall?.sessionDescription(sessionDescription: sdp)
        }

        action?.fulfill()
    }
   
    private final func internalStartCall(owner: String, jid: String) {
        guard Thread.isMainThread else {
            let retainedManager = self
            DispatchQueue.main.async {
                retainedManager.internalStartCall(owner: owner, jid: jid)
            }
            return
        }

        guard currentSession == nil, currentCall == nil else { return }
        SoundManager.configureAudioSession()
       
        AccountManager.shared.users.forEach {
            if !$0.xmppStream.isAuthenticated { return }
            $0.action { (user, stream) in
                user.csi.inactive(stream, by: .voip)
            }
        }
       
        let callUUID = UUID()
        let handle = CXHandle(type: .emailAddress, value: jid)
        let action = CXStartCallAction(call: callUUID, handle: handle)
        let transaction = CXTransaction(action: action)
       
        self.callScreenDelegate?.shouldDismiss()
       
        let callScreenPresenter = CallScreenPresenter(jid: jid, owner: owner, hideAppTabBar: true)
        if callScreenPresenter.asyncGetPresenter() != nil {
            self.callScreenDelegate = callScreenPresenter.present(animated: true) {}
        }
        self.currentCall = VoIPCall(owner: owner, fullJid: jid, callId: callUUID.uuidString, callUUID: callUUID, outgoing: true)
        self.currentCall?.delegate = self
        let context = self.registerSession(
            callId: callUUID.uuidString,
            callUUID: callUUID,
            owner: owner,
            jid: jid,
            outgoing: true,
            phase: .startingSignaling
        )
       
        self.scheduleProposeSendTimeout(for: context)
        self.controller.request(transaction) { error in
            guard self.currentSession === context, !context.localEndRequested else { return }
            if let error = error {
                DDLogDebug(error.localizedDescription)
                let screen = self.callScreenDelegate
                self.finishCurrentCall(reason: .connectionError, trigger: .connectionFailure, shouldReportToCallKit: false)
                screen?.shouldDismiss()
                return
            }
           
            self.inCallingProcess = true
            self.update = Self.callUpdate()
           
            do {
                let realm = try WRealm.safe()
                if let name = realm.object(ofType: RosterStorageItem.self, forPrimaryKey: [jid, owner].prp())?.displayName {
                    self.update?.localizedCallerName = name
                }
            } catch {
                DDLogDebug("VoIPManager: \(#function). \(error.localizedDescription)")
            }
           
            self.provider.reportCall(with: callUUID, updated: self.update!)
           
            self.releaseWebRTC()
            self.webRTC = WebRTCClient()
            self.webRTC?.delegate = self
            if context.muted { self.disableAudio() }
            self.currentCall?.start(shouldConfirmOnAuthenticate: false)
            self.currentCall?.proposeCall()
           
            let messageItem = MessageStorageItem()
            messageItem.configureVoIPCallMessage(
                opponent: jid,
                owner: owner,
                date: Date(),
                isRead: true,
                callId: callUUID.uuidString,
                archivedId: nil,
                outgoing: true,
                duration: 0,
                callState: .none
            )
           
            if !messageItem.isInStorage() {
                _ = messageItem.save(commitTransaction: true, silentNotifications: true)
            }
        }
    }
   
    public final func startCall(owner: String, jid: String) {
        self.internalStartCall(owner: owner, jid: jid)
    }
   
    // Keep CallKit reporting synchronous with PushKit delivery. Its callback may
    // arrive after a cancel, a provider reset or even the next call.
    func reportToCallKit(uuid: UUID, update: CXCallUpdate, completion: @escaping (Error?) -> Void) {
        provider.reportNewIncomingCall(with: uuid, update: update, completion: completion)
    }

    private func reportPush(uuid: UUID, update: CXCallUpdate, completion: @escaping () -> Void,
                            result: @escaping (Bool) -> Void) {
        var resolved = false
        let deadline = timeoutScheduler.schedule(after: 5) {
            guard !resolved else { return }
            resolved = true
            result(false)
            completion()
        }
        reportToCallKit(uuid: uuid, update: update) { [weak self] error in
            let handle = {
                guard !resolved else {
                    if error == nil, self?.currentCall?.callUUID != uuid {
                        self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
                    }
                    return
                }
                resolved = true
                deadline.cancel()
                result(error == nil)
                completion()
            }
            if Thread.isMainThread { handle() } else { DispatchQueue.main.async(execute: handle) }
        }
    }

    public final func receiveCall(payload: [AnyHashable: Any], completion: @escaping () -> Void) {
        guard let body = payload["body"] as? String,
              let target = payload["target"] as? String,
              let credentials = try? CredentialsManager.staticGetPushCredentials(for: target),
              let key = credentials.keyBytes, !credentials.jid.isEmpty,
              let decrypted = EncryptedPushDate(body).payloadStanza(key: key),
              case .call? = PushPayloadXML.classify(decrypted),
              let from = decrypted.attributeStringValue(forName: "from"),
              let peer = XMPPJID(string: from), peer.isFull,
              let propose = decrypted.element(forName: "propose", xmlns: VoIPCall.namespace),
              let callId = propose.attributeStringValue(forName: "id") else {
            reportFailedIncomingPush(callUUID: UUID(), completion: completion)
            return
        }

        handleProposal(decrypted, owner: credentials.jid, peer: peer, callId: callId, pushCompletion: completion)
    }

    private func handleProposal(_ message: DDXMLElement, owner: String, peer: XMPPJID,
                                callId: String, pushCompletion: (() -> Void)?) {
        let completion = pushCompletion ?? {}
        let keyID = IncomingID(owner: owner, peer: peer.bare, sid: callId)
        let incoming = Self.callUpdate()
        incoming.localizedCallerName = peer.bare
        incoming.remoteHandle = CXHandle(type: .emailAddress, value: peer.bare)

        if let active = currentSession, active.owner == owner, active.callId == callId,
           XMPPJID(string: active.jid)?.bare == peer.bare {
            // Every VoIP push needs a report. A duplicate UUID must not create
            // another session, restart timers or fail the original call.
            guard pushCompletion != nil else { return }
            reportPush(uuid: active.callUUID, update: update ?? incoming, completion: completion) { _ in }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        recentIncoming = recentIncoming.filter { now - $0.value.time < 60 }
        if let previous = recentIncoming[keyID] {
            guard pushCompletion != nil else { return }
            reportPush(uuid: previous.uuid, update: incoming, completion: completion) { [weak self] reported in
                if reported {
                    self?.provider.reportCall(with: previous.uuid, endedAt: Date(), reason: .remoteEnded)
                }
            }
            return
        }

        let uuid = UUID()
        recentIncoming[keyID] = (uuid, now)
        let call = VoIPCall(owner: owner, fullJid: peer.full, callId: callId, callUUID: uuid, outgoing: false)
        if currentSession != nil {
            reportPush(uuid: uuid, update: incoming, completion: completion) { [weak self] reported in
                guard let self else { return }
                if reported { self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed) }
                self.sendFinalReject(call, reason: .busy)
                self.saveIncomingHistory(call, peer: peer.bare, stanzaID: nil, busy: true)
            }
            return
        }

        update = incoming
        let context = registerSession(callId: callId, callUUID: uuid, owner: owner, jid: peer.full,
                                      outgoing: false, phase: .awaitingConfirmation)
        currentCall = call
        call.delegate = self
        let stanzaID = message.elements(forName: "stanza-id")
            .first { $0.attributeStringValue(forName: "by") == owner }?.attributeStringValue(forName: "id")
        reportPush(uuid: uuid, update: incoming, completion: completion) { [weak self] reported in
            guard let self else { return }
            guard self.currentSession === context, self.currentCall === call else {
                if reported { self.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded) }
                return
            }
            guard reported else {
                self.recentIncoming.removeValue(forKey: keyID)
                self.finishCurrentCall(reason: .signalingError, trigger: .confirmationFailure, shouldReportToCallKit: true)
                return
            }
            context.didReportIncomingCall = true
            self.scheduleConfirmationTimeout(for: context)
            call.start(shouldConfirmOnAuthenticate: true)
            self.saveIncomingHistory(call, peer: peer.bare, stanzaID: stanzaID, busy: false)
        }
    }

    private func saveIncomingHistory(_ call: VoIPCall, peer: String, stanzaID: String?, busy: Bool) {
        do {
            let realm = try WRealm.safe()
            if !busy, let name = realm.object(ofType: RosterStorageItem.self,
                                               forPrimaryKey: RosterStorageItem.genPrimary(jid: peer, owner: call.owner))?.displayName {
                update?.localizedCallerName = name
                if let update { provider.reportCall(with: call.callUUID, updated: update) }
            }
            let item = MessageStorageItem()
            item.configureVoIPCallMessage(opponent: peer, owner: call.owner, date: Date(), isRead: true,
                                          callId: call.callId, archivedId: stanzaID, outgoing: false, duration: 0,
                                          callState: busy ? .busy : .none,
                                          terminationReason: busy ? CallTerminationReason.rejectedByCallee.rawValue : nil)
            let save = {
                if realm.object(ofType: MessageStorageItem.self, forPrimaryKey: item.primary) == nil {
                    _ = item.save(commitTransaction: false, silentNotifications: true)
                }
            }
            if realm.isInWriteTransaction { save() } else { try realm.write { save() } }
        } catch {
            DDLogWarn("VoIPManager: incoming call history unavailable")
        }
    }

    private func reportFailedIncomingPush(callUUID: UUID, completion: @escaping () -> Void) {
        let failedUpdate = Self.callUpdate()
        failedUpdate.localizedCallerName = L10n.format(
            "voice_call_message",
            fallback: "%1$@ voice call",
            arguments: [CommonConfigManager.shared.config.app_name]
        )
        failedUpdate.remoteHandle = CXHandle(type: .emailAddress, value: "unknown")
        reportPush(uuid: callUUID, update: failedUpdate, completion: completion) { [weak self] reported in
            if reported { self?.provider.reportCall(with: callUUID, endedAt: Date(), reason: .failed) }
        }
    }

    public final func cancelCall(uuid: String) {
        guard currentCall?.callUUID == UUID(uuidString: uuid) else { return }
        self.endCall()
    }

    internal func scheduleLocalEnd(for context: CallSessionContext) {
        context.localEndRequested = true
        context.cancelTimers()
        context.endDeadline = timeoutScheduler.schedule(after: 5) { [weak self, weak context] in
            guard let self, let context, self.currentSession === context, let call = self.currentCall else { return }
            let reason = self.terminationReasonForLocalEnd(call: call, context: context)
            self.finishCurrentCall(reason: reason, trigger: .endActionTimeout, shouldReportToCallKit: true)
        }
    }

    public final func endCall() {
        guard let call = self.currentCall, let context = self.currentSession,
              !context.localEndRequested else { return }
        let callUUID = call.callUUID
        scheduleLocalEnd(for: context)
        let transaction = CXTransaction(action: CXEndCallAction(call: callUUID))
        self.controller.request(transaction) { error in
            guard self.currentSession === context, self.currentCall === call else { return }
            if let error {
                DDLogDebug(error.localizedDescription)
                let reason = self.terminationReasonForLocalEnd(call: call, context: context)
                self.finishCurrentCall(reason: reason, trigger: .localEnd, shouldReportToCallKit: true)
            }
        }
    }
   
    public final func enableVideo() {
        self.isVideoEnabled = true
        self.webRTC?.enableVideo()
        if (self.currentCall?.changeVideoState(to: .enabled) ?? false) {
            self.shouldChangeVideoModeAfterConnecting = false
        } else {
            self.shouldChangeVideoModeAfterConnecting = true
        }
    }
   
    public final func disableVideo() {
        self.isVideoEnabled = false
        self.webRTC?.disableVideo()
        if (self.currentCall?.changeVideoState(to: .disabled) ?? false) {
            self.shouldChangeVideoModeAfterConnecting = false
        } else {
            self.shouldChangeVideoModeAfterConnecting = true
        }
    }
   
    public final func enableAudio() {
        currentSession?.muted = false
        self.webRTC?.unmuteAudio()
    }
   
    public final func disableAudio() {
        currentSession?.muted = true
        self.webRTC?.muteAudio()
    }
   
    public final func enableRemoteVideo(_ renderer: RTCVideoRenderer) {
        self.webRTC?.renderRemoteVideo(to: renderer)
    }
   
    public final func disableRemoteVideo(_ renderer: RTCVideoRenderer, completionHandler: (() -> Void)?) {
        self.webRTC?.stopRenderRemoteVideo(renderer)
        completionHandler?()
    }
   
    open func enableLocalVideo(_ renderer: RTCVideoRenderer) {
        self.webRTC?.enableVideo()
        self.webRTC?.startCaptureLocalVideo(renderer: renderer, camera: self.cameraPosition)
    }
   
    open func disableLocalVideo(_ completionHandler: (() -> Void)?) {
        self.webRTC?.disableVideo()
        self.webRTC?.stopCaptureLocalVideo(completionHandler)
    }
   
    open func switchCamera(local: RTCVideoRenderer) {
        self.webRTC?.stopCaptureLocalVideo {
            self.cameraPosition = self.cameraPosition == .front ? .back : .front
            self.webRTC?.startCaptureLocalVideo(renderer: local, camera: self.cameraPosition)
        }
    }

    internal func shouldFinishAcceptAsAnsweredElsewhere(
        owner: String,
        fromJid: String?,
        fromDeviceId: String?,
        currentDeviceId: String?,
        acceptCallId: String,
        currentCall: VoIPCall?
    ) -> Bool {
        guard let currentCall,
              currentCall.owner == owner, !currentCall.outgoing,
              currentCall.callId == acceptCallId,
              let currentDeviceId,
              currentDeviceId.isNotEmpty,
              let fromDeviceId,
              fromDeviceId.isNotEmpty,
              currentDeviceId != fromDeviceId,
              let fromJid,
              let fromBare = XMPPJID(string: fromJid)?.bare else {
            return false
        }

        let ownerBare = XMPPJID(string: owner)?.bare ?? owner
        return fromBare == ownerBare
    }
   
    public final func onReceiveMessage(_ message: DDXMLElement, owner: String, archivedDate: Date?,
                                       commitTransaction: Bool = true, runtime: Bool = false, outgoing: Bool = false,
                                       realm activeRealm: Realm? = nil, allowLiveProposal: Bool = false) -> Bool {
        // Account streams deliver on their own queues. Keep live call mutation
        // on main and never move the caller's Realm transaction across queues.
        if runtime, !Thread.isMainThread, Self.isVoIPMessage(message) {
            guard let copy = message.copy() as? DDXMLElement else { return false }
            DispatchQueue.main.async {
                _ = self.onReceiveMessage(copy, owner: owner, archivedDate: archivedDate,
                                          runtime: true, outgoing: outgoing, allowLiveProposal: allowLiveProposal)
            }
            return true
        }
        do {
            if message.element(forName: "propose", xmlns: VoIPCall.namespace) != nil {
                guard let fromJidUnwr = message.attributeStringValue(forName: "from"),
                      let fromJid = XMPPJID(string: fromJidUnwr)?.bare,
                      let toJidUnwr = message.attributeStringValue(forName: "to"),
                      let toJid = XMPPJID(string: toJidUnwr)?.bare else {
                    return false
                }
               
                if runtime {
                    // Only the authenticated primary stream may supplement PushKit.
                    // Archive replay, forwarded copies and offline delivery must never ring.
                    guard allowLiveProposal, !outgoing, archivedDate == nil, toJid == owner, fromJid != owner,
                          let peer = XMPPJID(string: fromJidUnwr), peer.isFull,
                          [nil, "chat", "normal"].contains(message.attributeStringValue(forName: "type")),
                          message.element(forName: "delay", xmlns: "urn:xmpp:delay") == nil,
                          message.element(forName: "x", xmlns: "jabber:x:delay") == nil,
                          case .call? = PushPayloadXML.classify(message),
                          let sid = message.element(forName: "propose", xmlns: VoIPCall.namespace)?
                            .attributeStringValue(forName: "id") else { return true }
                    handleProposal(message, owner: owner, peer: peer, callId: sid, pushCompletion: nil)
                    return true
                }
               
                let instance = MessageStorageItem()
                let isOutgoing = owner == fromJid
               
                guard let callId = message.element(forName: "propose", xmlns: VoIPCall.namespace)?
                        .attributeStringValue(forName: "id") else {
                    return true
                }
               
                instance.configureVoIPCallMessage(
                    opponent: isOutgoing ? toJid : fromJid,
                    owner: owner,
                    date: archivedDate ?? Date(),
                    isRead: true,
                    callId: callId,
                    archivedId: getStanzaId(XMPPMessage(from: message), owner: owner),
                    outgoing: isOutgoing,
                    duration: 0,
                    callState: .received
                )
                instance.archivedId = getUniqueMessageId(XMPPMessage(from: message), owner: owner)
               
                if instance.isInStorage() { return true }
               
                _ = instance.save(commitTransaction: commitTransaction, silentNotifications: true)
                return true
            } else if let accept = message.element(forName: "accept", xmlns: VoIPCall.namespace),
                      let callId = accept.attributeStringValue(forName: "id") {
                let fromJidRaw = message.attributeStringValue(forName: "from")
                if runtime,
                   self.shouldFinishAcceptAsAnsweredElsewhere(
                    owner: owner,
                    fromJid: fromJidRaw,
                    fromDeviceId: message.element(forName: "device")?.attributeStringValue(forName: "id"),
                    currentDeviceId: AccountManager.shared.find(for: owner)?.devices.deviceId,
                    acceptCallId: callId,
                    currentCall: self.currentCall
                   ),
                   let currentCall = self.currentCall {
                    currentCall.shouldSendReject = false
                    self.finishCurrentCall(reason: .answeredElsewhere, trigger: .remoteEvent, shouldReportToCallKit: true)
                    return true
                }

                guard let fromJidUnwr = fromJidRaw,
                      let fromJid = XMPPJID(string: fromJidUnwr)?.bare,
                      let toJidUnwr = message.attributeStringValue(forName: "to"),
                      let toJid = XMPPJID(string: toJidUnwr)?.bare else {
                    return true
                }

                let outgoing = owner == fromJid
                let jid = outgoing ? toJid : fromJid
                self.updateMessage(
                    callId,
                    jid: jid,
                    owner: owner,
                    callStqte: .made,
                    duration: nil,
                    terminationReason: nil,
                    realm: activeRealm
                )
                return true
            } else if let reject = message.element(forName: "reject", xmlns: VoIPCall.namespace) {
                if runtime, let call = self.currentCall, call.owner == owner,
                   call.onReject(XMPPMessage(from: message)) {
                    return true
                }
                guard let callId = reject.attributeStringValue(forName: "id") else {
                    return true
                }
                let liveContext = runtime && currentSession?.owner == owner ? session(for: callId) : nil
                let call = reject.element(forName: "call")
                let duration = call?.attributeDoubleValue(forName: "duration") ?? 0
                let endReason = call?.attributeStringValue(forName: "end-reason")
                let callInitiator = call?.attributeStringValue(forName: "initiator")
                if let date = archivedDate {
                    guard let fromJidUnwr = message.attributeStringValue(forName: "from"),
                        let fromJid = XMPPJID(string: fromJidUnwr)?.bare,
                        let toJidUnwr = message.attributeStringValue(forName: "to"),
                        let toJid = XMPPJID(string: toJidUnwr)?.bare else {
                        return false
                    }
                    let instance = MessageStorageItem()
                    let stanzaDirection: Bool = owner == fromJid
                    let currentCallDirection = liveContext?.outgoing
                    let originalCallOutgoing = self.callWasOutgoing(
                        callInitiator: callInitiator,
                        owner: owner,
                        fallbackOutgoing: currentCallDirection ?? stanzaDirection
                    )
                    let terminationReason = self.terminationReasonFromRejectMessage(
                        endReason: endReason,
                        callInitiator: callInitiator,
                        owner: owner,
                        currentCallDirection: originalCallOutgoing,
                        stanzaDirection: stanzaDirection,
                        duration: duration,
                        context: liveContext
                    )

                    instance.configureVoIPCallMessage(
                        opponent: stanzaDirection ? toJid : fromJid,
                        owner: owner,
                        date: date,
                        isRead: true,
                        callId: callId,
                        archivedId: getStanzaId(XMPPMessage(from: message), owner: owner),
                        outgoing: originalCallOutgoing,
                        duration: duration,
                        callState: terminationReason.legacyState(outgoing: originalCallOutgoing),
                        terminationReason: terminationReason.rawValue
                    )
                    if instance.isInStorage() {
                        self.updateMessage(
                            callId,
                            jid: stanzaDirection ? toJid : fromJid,
                            owner: owner,
                            callStqte: terminationReason.legacyState(outgoing: originalCallOutgoing),
                            duration: duration > 0 ? duration : nil,
                            terminationReason: terminationReason,
                            realm: activeRealm
                        )
                        return true
                    }
                    _ = instance.save(commitTransaction: commitTransaction, silentNotifications: true)

                    return true
                }

                guard let fromJidUnwr = message.attributeStringValue(forName: "from"),
                      let fromJid = XMPPJID(string: fromJidUnwr)?.bare,
                      let toJidUnwr = message.attributeStringValue(forName: "to"),
                      let toJid = XMPPJID(string: toJidUnwr)?.bare else {
                    return true
                }

                let stanzaDirection = owner == fromJid
                let jid = stanzaDirection ? toJid : fromJid
                let currentCallDirection = liveContext?.outgoing
                let originalCallOutgoing = self.callWasOutgoing(
                    callInitiator: callInitiator,
                    owner: owner,
                    fallbackOutgoing: currentCallDirection ?? stanzaDirection
                )
                let terminationReason = self.terminationReasonFromRejectMessage(
                    endReason: endReason,
                    callInitiator: callInitiator,
                    owner: owner,
                    currentCallDirection: originalCallOutgoing,
                    stanzaDirection: stanzaDirection,
                    duration: duration,
                    context: liveContext
                )
                self.updateMessage(
                    callId,
                    jid: jid,
                    owner: owner,
                    callStqte: terminationReason.legacyState(outgoing: originalCallOutgoing),
                    duration: duration > 0 ? duration : nil,
                    terminationReason: terminationReason,
                    realm: activeRealm
                )
                return true
            }
              
        } catch {
            return false
        }
       
        return false
    }
   
    public final func onReceivePushUpdate(_ payload: [AnyHashable: Any]) -> Bool {
        guard let body = payload["body"] as? String,
              let target = payload["target"] as? String,
              let credentials = try? CredentialsManager.staticGetPushCredentials(for: target),
              let key = credentials.keyBytes,
              let decrypted = EncryptedPushDate(body).payloadStanza(key: key) else { return false }
        return onReceivePushUpdate(decrypted, owner: credentials.jid)
    }

    /// Both the canonical envelope and app-server JSON relay enter this owner-scoped path.
    internal final func onReceivePushUpdate(_ decrypted: DDXMLElement, owner: String) -> Bool {
        guard let currentCall = self.currentCall, currentCall.owner == owner,
              case .callUpdate? = PushPayloadXML.classify(decrypted),
              decrypted.uri == VoIPCall.namespace,
              let callId = decrypted.attributeStringValue(forName: "id"),
              callId == currentCall.callId else { return false }
        guard let fullJid = currentCall.jid.isEmpty ? nil : currentCall.jid,
              let jid = XMPPJID(string: fullJid)?.bare else {
            return false
        }
        switch decrypted.localName {
        case "accept":
            // The server relays bare local-device accepts through this account's push node.
            // A peer accepting an outgoing call must keep that live call active.
            guard !currentCall.outgoing, let context = currentSession,
                  !context.localAnswerRequested,
                  context.phase == .awaitingConfirmation || context.phase == .ringing else { return false }
            currentCall.shouldSendReject = false
            self.finishCurrentCall(reason: .answeredElsewhere, trigger: .remoteEvent, shouldReportToCallKit: true)
        case "reject":
            let call = decrypted.element(forName: "call")
            let duration = call?.attributeDoubleValue(forName: "duration") ?? 0
            let endReason = call?.attributeStringValue(forName: "end-reason")
            let callInitiator = call?.attributeStringValue(forName: "initiator")
            let context = self.session(for: callId)
            let terminationReason = self.terminationReasonFromRejectMessage(
                endReason: endReason,
                callInitiator: callInitiator,
                owner: owner,
                currentCallDirection: currentCall.outgoing,
                stanzaDirection: false,
                duration: duration,
                context: context
            )

            self.updateMessage(
                callId,
                jid: jid,
                owner: owner,
                callStqte: terminationReason.legacyState(outgoing: currentCall.outgoing),
                duration: duration > 0 ? duration : nil,
                terminationReason: terminationReason
            )

            currentCall.shouldSendReject = false
            self.finishCurrentCall(reason: terminationReason, trigger: .remoteEvent, shouldReportToCallKit: true)
        default:
            return false
        }
        return true
    }
   
    internal final func updateMessage(
        _ callId: String,
        jid: String,
        owner: String,
        callStqte: MessageStorageItem.VoIPCallState? = nil,
        duration: TimeInterval? = nil,
        terminationReason: CallTerminationReason? = nil,
        realm activeRealm: Realm? = nil
    ) {
        guard let jid = XMPPJID(string: jid)?.bare else { return }
        do {
            let realm = try activeRealm ?? WRealm.safe()
            if let referencePrimary = realm
                .object(ofType: MessageStorageItem.self,
                        forPrimaryKey: MessageStorageItem.messageIdForVoIPCall(owner: owner, jid: jid, callId: callId))?
                .references.first?.primary,
               let instance = realm.object(ofType: MessageReferenceStorageItem.self, forPrimaryKey: referencePrimary) {
                let updateBlock = {
                    if instance.isInvalidated { return }
                    if let callState = callStqte {
                        instance.metadata?["callState"] = callState.rawValue
                    }
                    if let duration = duration {
                        instance.metadata?["duration"] = duration
                    }
                    if let terminationReason = terminationReason {
                        instance.metadata?["terminationReason"] = terminationReason.rawValue
                    }
                    realm.object(ofType: MessageStorageItem.self,
                                 forPrimaryKey: MessageStorageItem.messageIdForVoIPCall(owner: owner, jid: jid, callId: callId))?.isRead = true
                }
                if realm.isInWriteTransaction {
                    updateBlock()
                } else {
                    try realm.write {
                        updateBlock()
                    }
                }
            }
        } catch {
            DDLogDebug("VoIPManager: \(#function). \(error.localizedDescription)")
        }
    }
   
    public static func isVoIPMessage(_ message: DDXMLElement) -> Bool {
        return message.element(forName: "reject", xmlns: VoIPCall.namespace) != nil ||
               message.element(forName: "accept", xmlns: VoIPCall.namespace) != nil ||
               message.element(forName: "propose", xmlns: VoIPCall.namespace) != nil
    }
}
