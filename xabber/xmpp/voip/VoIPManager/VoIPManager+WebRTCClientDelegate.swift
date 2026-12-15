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
import WebRTC

extension VoIPManager: WebRTCClientDelegate {
    func webRTCClient(_ client: WebRTCClient, didDiscoverLocalCandidate candidate: RTCIceCandidate) {
        DispatchQueue.main.async { [weak self, weak client] in
            guard let self, let client, self.webRTC === client else { return }
            self.currentCall?.candidate(iceCandidate: candidate)
        }
    }

    func webRTCClient(_ client: WebRTCClient, didUpdateState state: RTCIceConnectionState) {
        DispatchQueue.main.async { [weak self, weak client] in
            guard let self, let client, self.webRTC === client else { return }
            self.handleWebRTCStateUpdate(state)
        }
    }

    private func handleWebRTCStateUpdate(_ state: RTCIceConnectionState) {
        guard let call = currentCall, let context = currentSession,
              context.callUUID == call.callUUID, !context.localEndRequested, context.phase != .ending, context.phase != .ended else { return }

        switch state {
        case .new, .checking:
            // Gathering and ICE rechecks must not disable the signaling deadline.
            guard context.phase == .creatingLocalOffer || context.phase == .connectingMedia ||
                    (context.phase == .waitingRemoteOffer && context.remoteAcceptReceived) else { return }
            if call.outgoing && call.state != .connecting {
                provider.reportOutgoingCall(with: call.callUUID, startedConnectingAt: Date())
            }
            call.state = .connecting
            context.phase = .connectingMedia
        case .connected, .completed:
            let firstConnection = context.phase != .connected
            #if DEBUG
            let startRecording = context.connectedAt == nil && RecordingPreferences(owner: call.owner).shouldAutoStart
            #endif
            if firstConnection { context.connectedAt = Date() }
            context.cancelTimers()
            context.phase = .connected
            #if DEBUG
            if startRecording, let client = webRTC {
                do {
                    try client.recording.start(upload: .forCall(owner: call.owner, sid: call.callId,
                                                               peer: call.jid, outgoing: call.outgoing))
                } catch {
                    ToastPresenter().presentError(message: L10n.text("calls__recording__start_failed", fallback: "Could not start recording"))
                }
            }
            #endif
            call.state = .connected
            if firstConnection && call.outgoing {
                provider.reportOutgoingCall(with: call.callUUID, connectedAt: Date())
            }
        case .disconnected:
            // ICE may recover on its own during a Wi-Fi/cellular handover.
            // Keep the hang-up button active instead of offering a second call.
            guard context.phase == .connected, context.recoveryTask == nil else { return }
            context.recoveryTask = timeoutScheduler.schedule(after: 15) { [weak self, weak context] in
                guard let self, let context, self.currentSession === context,
                      context.recoveryTask != nil else { return }
                self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
            }
        case .failed, .closed:
            self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
        default:
            break
        }
    }

    func webRTCClient(_ client: WebRTCClient, didFail error: Error) {
        DispatchQueue.main.async { [weak self, weak client] in
            guard let self, let client, self.webRTC === client else { return }
            self.finishCurrentCall(reason: .webRTCFailure, trigger: .mediaFailure, shouldReportToCallKit: true)
        }
    }

    func webRTCClient(_ client: WebRTCClient, didUpdateCameraResolution resolution: CameraResolution) {}
}
