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
import WebRTC
import CocoaLumberjack

extension VoIPManager: VoIPCallDelegate {
    private func activeContext(for call: VoIPCall) -> CallSessionContext? {
        guard self.currentCall === call,
              self.currentSession?.callUUID == call.callUUID else {
            return nil
        }
        return self.session(for: call.callId)
    }

    private func isRemoteSessionUnavailable(condition: String?, text: String?) -> Bool {
        return condition == "service-unavailable" ||
            (text?.range(of: "User session not found", options: [.caseInsensitive, .diacriticInsensitive]) != nil)
    }

    private func terminationReasonForReject(
        call: VoIPCall,
        context: CallSessionContext,
        endReason: String?,
        callInitiator: String?,
        isCarbon: Bool,
        fromCurrentDevice: Bool
    ) -> CallTerminationReason {
        if isCarbon && !fromCurrentDevice {
            return call.outgoing ? .canceledByCaller : .declinedElsewhere
        }

        if context.phase == .awaitingConfirmation && !call.outgoing {
            return .canceledByCaller
        }

        if call.outgoing {
            if context.phase == .connected || call.isMade {
                return .remoteHangup
            }
            return self.terminationReasonFromRejectMessage(
                endReason: endReason,
                callInitiator: callInitiator,
                owner: call.owner,
                currentCallDirection: call.outgoing,
                stanzaDirection: false,
                duration: call.end?.timeIntervalSince(call.start ?? call.end ?? Date()) ?? 0,
                context: context
            )
        }

        if context.localAnswerRequested || context.phase == .connected || call.isMade {
            return .remoteHangup
        }

        return self.terminationReasonFromRejectMessage(
            endReason: endReason,
            callInitiator: callInitiator,
            owner: call.owner,
            currentCallDirection: call.outgoing,
            stanzaDirection: false,
            duration: call.end?.timeIntervalSince(call.start ?? call.end ?? Date()) ?? 0,
            context: context
        )
    }

    private func terminationReasonFor(error: Error?) -> CallTerminationReason {
        guard let error else { return .signalingError }
        if let voipError = error as? VoIPCallError {
            switch voipError {
            case .xmppErrorConnectionFailed, .xmppErrorInvalidPassword, .xmppErrorAuthenticationFailed:
                return .connectionError
            case .callAcceptedButNotConfirmed:
                return .signalingError
            }
        }
        return .signalingError
    }

    func VoIPCallEndCallAnswerElsewhere(_ call: VoIPCall) {
        guard activeContext(for: call) != nil else { return }
        self.finishCurrentCall(reason: .answeredElsewhere, trigger: .remoteEvent, shouldReportToCallKit: true)
    }
    
    func VoIPCallEndCallRejected(_ call: VoIPCall) {
        guard activeContext(for: call) != nil else { return }
        self.finishCurrentCall(reason: .declinedElsewhere, trigger: .remoteEvent, shouldReportToCallKit: true)
    }
    
    func VoIPCallDidChangeState(_ call: VoIPCall, to state: VoIPCall.State) {
        guard let context = activeContext(for: call), !context.localEndRequested else { return }

        switch state {
        case .confirmed:
            if !call.outgoing {
                guard context.phase == .awaitingConfirmation, context.didReportIncomingCall else { return }
                context.confirmationTimeoutTask?.cancel()
                context.confirmationTimeoutTask = nil
                context.phase = .ringing
                if context.pendingAnswerRequested {
                    startConfirmedIncomingAnswer(call: call, context: context, action: context.pendingAnswerAction)
                    return
                }
                scheduleIncomingTimeout(for: context)
            } else if context.remoteAcceptReceived {
                return
            }
        case .accepted:
            if call.outgoing { VoIPCallDidAccepted(call) }
        case .connecting:
            if context.phase != .connected {
                context.phase = .connectingMedia
            }
        case .connected:
            if context.phase != .connected { context.cancelTimers() }
            context.phase = .connected
        case .ended:
            if context.phase == .ending {
                context.phase = .ended
            }
        default:
            break
        }
        callScreenDelegate?.didChangeState(to: state)
    }
   
    func VoIPCallDidAccepted(_ call: VoIPCall) {
        guard let context = activeContext(for: call), call.outgoing, !context.localEndRequested, !context.remoteAcceptReceived,
              context.phase == .startingSignaling || context.phase == .waitingRemoteOffer else { return }
        context.proposeSendTimeoutTask?.cancel()
        context.proposeSendTimeoutTask = nil
        context.remoteAcceptReceived = true
        context.outgoingTimeoutTask?.cancel()
        context.outgoingTimeoutTask = nil
        context.phase = .waitingRemoteOffer
        self.scheduleMediaSetupTimeout(for: context)
    }

    func VoIPCallDidSendPropose(_ call: VoIPCall) {
        guard let context = activeContext(for: call),
              call.outgoing,
              context.phase == .startingSignaling else {
            return
        }
        DDLogDebug("VoIPManager: sent propose acknowledged owner=\(context.owner) callId=\(context.callId) phase=\(context.phase)")
        context.proposeSendTimeoutTask?.cancel()
        context.proposeSendTimeoutTask = nil
        context.phase = .waitingRemoteOffer
        self.scheduleOutgoingTimeout(for: context)
    }
   
    func VoIPCallDidExpired(_ call: VoIPCall) {
        guard activeContext(for: call)?.phase == .awaitingConfirmation else { return }
        self.finishCurrentCall(reason: .signalingError, trigger: .confirmationFailure, shouldReportToCallKit: true)
    }
   
    func VoIPCallDidHeld(_ call: VoIPCall) {}
   
    func VoIPCallDidEndWith(_ call: VoIPCall, error: Error?, byActiveStream: Bool) {
        guard activeContext(for: call) != nil else { return }
        let reason = terminationReasonFor(error: error)
        self.finishCurrentCall(reason: reason, trigger: .connectionFailure, shouldReportToCallKit: true)

    }

    func VoIPCallDidReceive(_ call: VoIPCall, sessionDescription: RTCSessionDescription) {
        guard let context = activeContext(for: call) else { return }

        guard !context.localEndRequested, context.phase != .connected else { return }
        switch sessionDescription.type {
        case .offer:
            guard call.outgoing, context.remoteAcceptReceived else {
                self.finishCurrentCall(reason: .signalingError, trigger: .confirmationFailure, shouldReportToCallKit: true)
                return
            }
            guard !context.remoteOfferReceived else { return }
            context.remoteOfferReceived = true
            self.webRTC?.set(remoteSdp: sessionDescription) { [weak self, weak call, weak context] error in
                guard let self, let call, let context,
                      let activeContext = self.activeContext(for: call),
                      activeContext === context else { return }
                if let error {
                    DDLogDebug(error.localizedDescription)
                    self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                    return
                }
                self.webRTC?.answer { [weak self, weak call, weak context] sdp, answerError in
                    guard let self, let call, let context,
                          let activeContext = self.activeContext(for: call),
                          activeContext === context else { return }
                    if let answerError {
                        DDLogDebug(answerError.localizedDescription)
                        self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                        return
                    }
                    guard let sdp else {
                        self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                        return
                    }
                    if context.phase != .connected { context.phase = .connectingMedia }
                    call.sessionDescription(sessionDescription: sdp)
                    self.scheduleMediaSetupTimeout(for: context)
                }
            }
               
        case .prAnswer:
            self.webRTC?.set(remoteSdp: sessionDescription) { [weak self, weak call] error in
                guard let self, let call,
                      self.activeContext(for: call) != nil else { return }
                if let error {
                    DDLogDebug(error.localizedDescription)
                    self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                }
            }
               
        case .answer:
            guard !call.outgoing, context.localAnswerRequested, context.localOfferSent else {
                self.finishCurrentCall(reason: .signalingError, trigger: .confirmationFailure, shouldReportToCallKit: true)
                return
            }
            guard !context.applyingRemoteAnswer, !context.remoteAnswerReceived else { return }
            context.applyingRemoteAnswer = true
            self.webRTC?.set(remoteSdp: sessionDescription) { [weak self, weak call, weak context] error in
                guard let self, let call, let context,
                      let activeContext = self.activeContext(for: call),
                      activeContext === context else { return }
                if let error {
                    DDLogDebug(error.localizedDescription)
                    self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
                    return
                }
                context.applyingRemoteAnswer = false
                context.remoteAnswerReceived = true
                if context.phase != .connected { context.phase = .connectingMedia }
                self.scheduleMediaSetupTimeout(for: context)
            }
        default:
            break
        }
    }
   
    func VoIPCallDidReceive(_ call: VoIPCall, iceCandidate: RTCIceCandidate) {
        guard activeContext(for: call) != nil else { return }
        self.webRTC?.set(remoteCandidate: iceCandidate)
    }
   
    func VoIPCallDidChangeVideoState(_ call: VoIPCall, to state: VoIPCall.VideoState, myself: Bool) {
        guard let context = activeContext(for: call) else { return }
        if myself {
            self.callScreenDelegate?.didChangeMyVideoMode(to: state)
        } else {
            guard context.remoteVideoState != state else { return }
            context.remoteVideoState = state
            self.callScreenDelegate?.didChangeOpponentVideoMode(to: state)
        }
    }
   
    func VoIPCallDidUpdateContactJid(_ call: VoIPCall) {
        guard let context = activeContext(for: call) else { return }
        context.jid = call.jid
        DispatchQueue.main.async {
            if self.currentCall === call, self.shouldChangeVideoModeAfterConnecting {
                _ = call.changeVideoState(to: self.isVideoEnabled ? .enabled : .disabled)
                self.shouldChangeVideoModeAfterConnecting = false
            }
        }
    }
   
    func VoIPCallDidReceiveRejectMessage(_ call: VoIPCall, endReason: String?, callInitiator: String?, isCarbon: Bool, fromCurrentDevice: Bool) {
        guard let context = activeContext(for: call) else { return }
        if context.phase == .ending || context.phase == .ended {
            return
        }
        let reason = terminationReasonForReject(
            call: call,
            context: context,
            endReason: endReason,
            callInitiator: callInitiator,
            isCarbon: isCarbon,
            fromCurrentDevice: fromCurrentDevice
        )
        self.finishCurrentCall(reason: reason, trigger: .remoteEvent, shouldReportToCallKit: true)
    }

    func VoIPCallDidReceiveJingleError(_ call: VoIPCall, action: String, condition: String?, text: String?) {
        guard let context = activeContext(for: call),
              isRemoteSessionUnavailable(condition: condition, text: text) else {
            return
        }

        switch action {
        case "session-initiate" where context.phase != .connected,
             "session-accept" where context.phase != .connected:
            self.finishCurrentCall(reason: .signalingError, trigger: .mediaFailure, shouldReportToCallKit: true)
        case "session-info" where context.phase != .connected:
            self.finishCurrentCall(reason: .signalingError, trigger: .mediaFailure, shouldReportToCallKit: true)
        default:
            break
        }
    }
}
