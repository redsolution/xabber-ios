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
import XMPPFramework
import AVFoundation
import WebRTC
import CocoaLumberjack

extension VoIPManager: CXProviderDelegate {
    func providerDidBegin(_ provider: CXProvider) {
        DDLogDebug("VoIPManager: CallKit provider did begin")
    }

    func providerDidReset(_ provider: CXProvider) {
        if currentSession != nil {
            finishCurrentCall(reason: .connectionError, trigger: .connectionFailure, shouldReportToCallKit: false)
        } else {
            reset()
        }
    }

    func provider(_ provider: CXProvider, execute transaction: CXTransaction) -> Bool {
        return false
    }
   
    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard currentSession?.callUUID == action.callUUID, currentCall?.outgoing == true else {
            action.fail()
            return
        }
        SoundManager.configureAudioSession()
        action.fulfill()
    }
   
    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard let call = self.currentCall,
              let context = self.currentSession, context.callUUID == action.callUUID else {
            action.fulfill(withDateEnded: Date())
            return
        }
        context.localEndRequested = true
        let reason = self.terminationReasonForLocalEnd(call: call, context: context)
        self.finishCurrentCall(reason: reason, trigger: .localEnd, shouldReportToCallKit: false)
        action.fulfill(withDateEnded: Date())
    }
       
    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let call = self.currentCall,
              let context = self.currentSession,
              context.callUUID == action.callUUID, !call.outgoing, !context.localEndRequested,
              !context.localAnswerRequested, !context.pendingAnswerRequested,
              XMPPJID(string: call.jid) != nil else {
            action.fail()
            return
        }
       
        requestIncomingAnswer(call: call, context: context, action: action)
        presentAnsweredCallIfNeeded()
    }

    func shouldPresentAnsweredCall(isProtected: Bool) -> Bool {
        guard !isProtected, callScreenDelegate == nil, let context = currentSession,
              currentCall?.callUUID == context.callUUID, !context.outgoing, !context.localEndRequested,
              context.phase != .ending, context.phase != .ended else { return false }
        return context.pendingAnswerRequested || context.localAnswerRequested
    }

    func presentAnsweredCallIfNeeded() {
        guard shouldPresentAnsweredCall(isProtected: PasscodeLockCoordinator.shared.isProtected),
              UIApplication.shared.applicationState == .active, let context = currentSession,
              let jid = XMPPJID(string: context.jid)?.bare else { return }
        let presenter = CallScreenPresenter(jid: jid, owner: context.owner, hideAppTabBar: true)
        callScreenDelegate = presenter.present(animated: true, initiallyMuted: context.muted,
                                               connectedAt: context.connectedAt, completion: nil)
        if let state = currentCall?.state { callScreenDelegate?.didChangeState(to: state) }
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        guard currentCall?.callUUID == action.callUUID else {
            action.fail()
            return
        }
        if action.isMuted {
            self.disableAudio()
        } else {
            self.enableAudio()
        }
        self.callScreenDelegate?.didChangeMicState(to: !action.isMuted)
        action.fulfill()
    }
   
    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        // A timed-out CXAction is already failed by CallKit.
        guard let callAction = action as? CXCallAction, let context = currentSession,
              callAction.callUUID == context.callUUID else { return }
        let trigger: CallTerminationTrigger
        switch action {
        case is CXEndCallAction:
            trigger = .endActionTimeout
        case is CXAnswerCallAction:
            guard !context.localAnswerRequested else { return }
            if let pending = context.pendingAnswerAction, pending.uuid != action.uuid { return }
            context.clearPendingAnswerRequest(failAction: false)
            trigger = .answerActionTimeout
        case is CXStartCallAction:
            guard context.phase == .startingSignaling else { return }
            trigger = .appAcceptFailure
        default:
            return
        }
        self.finishCurrentCall(reason: .signalingError, trigger: trigger, shouldReportToCallKit: true)
    }
   
    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail()
    }
   
    func provider(_ provider: CXProvider, perform action: CXSetGroupCallAction) {
        action.fail()
    }
   
    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.audioSessionDidActivate(audioSession)
        rtcSession.isAudioEnabled = true
    }
   
    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        let rtcSession = RTCAudioSession.sharedInstance()
        rtcSession.isAudioEnabled = false
        rtcSession.audioSessionDidDeactivate(audioSession)
    }
}
